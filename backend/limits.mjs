// Pro caps, anti-spam and cost protection (release 1.5).
//
// Owner decisions (2026-12-11):
// - **Unlimited interviews, bounded per interview.** Pro AI actions — smarter Generate, Fix answer,
//   Steer, Ask Next — are counted together per interview (the session id the app sends) per UTC day:
//   `PRO_PER_INTERVIEW_DAILY_CAP` (100). Behind it, a hidden per-installation ceiling across all
//   interviews, `PRO_DAILY_CEILING` (500), never shown in the app. Sub-limits: Fix answer per interview
//   (`PRO_FIX_PER_INTERVIEW_DAILY_CAP`), a minimum gap between Ask Next calls (`ASK_NEXT_MIN_GAP_MS`),
//   and a burst limit per installation (`PRO_BURST_PER_MINUTE`, `PRO_MIN_GAP_MS`).
// - **A cap is a clear 429, never a crash and never a free draft.** Plain Generate is never refused by
//   these limits: it falls back to the free model.
// - **A call that produced nothing is given back** (a failure, an empty result).
// - **Global daily spend breaker.** `DAILY_BUDGET_HARD` (USD; unset = off) and `DAILY_BUDGET_SOFT`
//   (default 80% of hard). Soft: non-Pro Generate uses the cheapest configured model. Hard: free drafts
//   stop with a clear message; Pro keeps working. Both are logged loudly, once per day.
// - **Cost log** per installation per day (USD and call count, no content), and an alert webhook
//   (`COST_ALERT_WEBHOOK`) when one installation's day goes past `COST_ALERT_INSTALLATION_USD`, or the
//   global soft/hard budget is reached. The webhook carries no installation id, only a short hash.

import { createHash } from "node:crypto";

const MINUTE = 60_000;

export function limitSettingsFromEnv(env = process.env) {
  const number = (name, fallback, { min = 0 } = {}) => {
    const raw = env[name];
    if (raw === undefined || raw === "") return fallback;
    const value = Number(raw);
    return Number.isFinite(value) && value >= min ? value : fallback;
  };
  const hard = number("DAILY_BUDGET_HARD", null);
  return {
    perInterviewDailyCap: Math.floor(number("PRO_PER_INTERVIEW_DAILY_CAP", 100)),
    dailyCeiling: Math.floor(number("PRO_DAILY_CEILING", 500)),
    fixPerInterviewDailyCap: Math.floor(number("PRO_FIX_PER_INTERVIEW_DAILY_CAP", 20)),
    askNextMinGapMs: number("ASK_NEXT_MIN_GAP_MS", 20_000),
    burstPerMinute: Math.floor(number("PRO_BURST_PER_MINUTE", 12)),
    // Background lookups (Did they ask…? and misheard words, 2026-12-17): their own daily cap and
    // per-minute limit, never the Pro ceiling or the burst gap a user's tap must clear.
    lookupsPerDay: Math.floor(number("PRO_LOOKUPS_PER_DAY", 300)),
    lookupsPerMinute: Math.floor(number("PRO_LOOKUPS_PER_MINUTE", 20)),
    minGapMs: number("PRO_MIN_GAP_MS", 800),
    budgetHardUSD: hard,
    budgetSoftUSD: hard === null ? null : number("DAILY_BUDGET_SOFT", hard * 0.8),
    alertWebhook: (env.COST_ALERT_WEBHOOK ?? "").trim() || null,
    alertInstallationUSD: number("COST_ALERT_INSTALLATION_USD", 1),
  };
}

export const utcDay = (ms) => new Date(ms).toISOString().slice(0, 10);
const nextUtcMidnight = (ms) => { const d = new Date(ms); d.setUTCHours(24, 0, 0, 0); return d.getTime(); };
export const shortHash = (id) => createHash("sha256").update(`neverblank-alert:${id}`).digest("hex").slice(0, 8);

/** What the app shows for each refusal. Friendly, short, and never a number it cannot keep. */
export const LIMIT_MESSAGES = {
  interview_cap: "You've used today's Pro actions for this interview. They reset at midnight UTC. Generate keeps working.",
  daily_ceiling: "You've reached today's Pro limit. It resets at midnight UTC. Generate keeps working.",
  fix_cap: "You've fixed a lot of answers in this interview today. Generate a new answer, or try again tomorrow.",
  burst: "That was a lot at once. Try again in a few seconds.",
  too_soon: "Ask Next will have new ideas in a moment.",
};

/** The body of a 429 for `reason`. */
export function limitRefusal(reason, retryAfterMs) {
  return { error: "limit_reached", reason, message: LIMIT_MESSAGES[reason] ?? LIMIT_MESSAGES.burst, retry_after_ms: Math.max(0, Math.round(retryAfterMs ?? 0)) };
}

/**
 * Counters for Pro actions. Daily counts live in SQLite (durable across deploys); burst and gap
 * timing are in memory (a restart forgets only the last minute).
 */
export class ProLimits {
  constructor(db, settings, { now = () => Date.now() } = {}) {
    this.db = db;
    this.settings = settings;
    this.now = now;
    this.recent = new Map();     // installation → timestamps of actions in the last minute
    this.askNextAt = new Map();  // installation|interview → last Ask Next time
    this.lookupRecent = new Map(); // installation → background lookups in the last minute
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS pro_interview_usage (
        installation_id TEXT NOT NULL,
        interview_key TEXT NOT NULL,
        day TEXT NOT NULL,
        actions INTEGER NOT NULL DEFAULT 0,
        fixes INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (installation_id, interview_key, day)
      );
      CREATE TABLE IF NOT EXISTS pro_lookup_usage (
        installation_id TEXT NOT NULL,
        day TEXT NOT NULL,
        lookups INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (installation_id, day)
      );
      CREATE TABLE IF NOT EXISTS pro_daily_usage (
        installation_id TEXT NOT NULL,
        day TEXT NOT NULL,
        actions INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (installation_id, day)
      );
    `);
  }

  /** The interview key: the app's session id, bounded; one shared bucket when none is sent. */
  static interviewKey(raw) {
    const key = typeof raw === "string" ? raw.trim().slice(0, 80) : "";
    return key || "none";
  }

  usage(installationID, interviewKey) {
    const day = utcDay(this.now());
    const interview = this.db.prepare("SELECT actions, fixes FROM pro_interview_usage WHERE installation_id = ? AND interview_key = ? AND day = ?")
      .get(installationID, interviewKey, day) ?? { actions: 0, fixes: 0 };
    const daily = this.db.prepare("SELECT actions FROM pro_daily_usage WHERE installation_id = ? AND day = ?").get(installationID, day)?.actions ?? 0;
    return { day, interviewActions: interview.actions, interviewFixes: interview.fixes, dailyActions: daily };
  }

  /**
   * Takes one Pro action of `kind` ("generate" | "fix" | "steer" | "ask_next" | "alternatives") for an
   * interview. "alternatives" (Fix answer's "Did they ask…?", 2026-12-14) obeys the burst limit and the
   * daily ceiling and counts toward the ceiling, but not toward the per-interview allowance the user sees.
   * Returns `{ ticket }` or `{ refused: reason, retryAfterMs }`. Atomic for the daily counts.
   */
  take(installationID, interviewKey, kind) {
    const at = this.now();
    const s = this.settings;
    if (kind === "alternatives") return this.takeLookup(installationID, interviewKey, at);
    // Burst: per installation, in memory.
    const recent = (this.recent.get(installationID) ?? []).filter((t) => at - t < MINUTE);
    const last = recent.at(-1);
    if (last !== undefined && at - last < s.minGapMs) return { refused: "burst", retryAfterMs: s.minGapMs - (at - last) };
    if (recent.length >= s.burstPerMinute) return { refused: "burst", retryAfterMs: MINUTE - (at - recent[0]) };
    // Ask Next: a minimum gap per interview.
    const gapKey = `${installationID}|${interviewKey}`;
    if (kind === "ask_next") {
      const previous = this.askNextAt.get(gapKey);
      if (previous !== undefined && at - previous < s.askNextMinGapMs) return { refused: "too_soon", retryAfterMs: s.askNextMinGapMs - (at - previous) };
    }

    const day = utcDay(at);
    const untilMidnight = nextUtcMidnight(at) - at;
    this.db.exec("BEGIN IMMEDIATE");
    try {
      const usage = this.usage(installationID, interviewKey);
      let refused = null;
      if (usage.dailyActions >= s.dailyCeiling) refused = "daily_ceiling";
      else if (kind !== "alternatives" && usage.interviewActions >= s.perInterviewDailyCap) refused = "interview_cap";
      else if (kind === "fix" && usage.interviewFixes >= s.fixPerInterviewDailyCap) refused = "fix_cap";
      if (refused) {
        this.db.exec("COMMIT");
        return { refused, retryAfterMs: untilMidnight };
      }
      const fix = kind === "fix" ? 1 : 0;
      if (kind !== "alternatives") this.db.prepare(
        `INSERT INTO pro_interview_usage (installation_id, interview_key, day, actions, fixes) VALUES (?, ?, ?, 1, ?)
         ON CONFLICT(installation_id, interview_key, day) DO UPDATE SET actions = actions + 1, fixes = fixes + ?`
      ).run(installationID, interviewKey, day, fix, fix);
      this.db.prepare(
        `INSERT INTO pro_daily_usage (installation_id, day, actions) VALUES (?, ?, 1)
         ON CONFLICT(installation_id, day) DO UPDATE SET actions = actions + 1`
      ).run(installationID, day);
      this.db.exec("COMMIT");
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
    recent.push(at);
    this.recent.set(installationID, recent);
    if (this.recent.size > 50_000) this.recent.clear();
    if (kind === "ask_next") this.askNextAt.set(gapKey, at);
    if (this.askNextAt.size > 50_000) this.askNextAt.clear();
    return { ticket: { installationID, interviewKey, day, kind } };
  }

  /**
   * A background lookup (2026-12-17, owner: "so it doesn't eat the 500/day ceiling"): its own per-minute
   * window and daily cap, separate from the Pro actions a user's tap takes. It never moves the burst gap,
   * so a Fix tapped right after a prefetch is not refused.
   */
  takeLookup(installationID, interviewKey, at) {
    const s = this.settings;
    const recent = (this.lookupRecent.get(installationID) ?? []).filter((t) => at - t < MINUTE);
    if (recent.length >= s.lookupsPerMinute) return { refused: "burst", retryAfterMs: MINUTE - (at - recent[0]) };
    const day = utcDay(at);
    const used = this.db.prepare("SELECT lookups FROM pro_lookup_usage WHERE installation_id = ? AND day = ?").get(installationID, day)?.lookups ?? 0;
    if (used >= s.lookupsPerDay) return { refused: "daily_ceiling", retryAfterMs: nextUtcMidnight(at) - at };
    this.db.prepare(
      `INSERT INTO pro_lookup_usage (installation_id, day, lookups) VALUES (?, ?, 1)
       ON CONFLICT(installation_id, day) DO UPDATE SET lookups = lookups + 1`
    ).run(installationID, day);
    recent.push(at);
    this.lookupRecent.set(installationID, recent);
    if (this.lookupRecent.size > 50_000) this.lookupRecent.clear();
    return { ticket: { installationID, interviewKey, day, kind: "alternatives" } };
  }

  /** Lookups used today (tests and diagnostics). */
  lookupsToday(installationID) {
    return this.db.prepare("SELECT lookups FROM pro_lookup_usage WHERE installation_id = ? AND day = ?").get(installationID, utcDay(this.now()))?.lookups ?? 0;
  }

  /** Gives back an action that produced nothing. The burst window keeps it: speed is still speed. */
  release(ticket) {
    if (!ticket) return;
    if (ticket.kind === "alternatives") {
      this.db.prepare("UPDATE pro_lookup_usage SET lookups = MAX(lookups - 1, 0) WHERE installation_id = ? AND day = ?").run(ticket.installationID, ticket.day);
      return;
    }
    const fix = ticket.kind === "fix" ? 1 : 0;
    if (ticket.kind !== "alternatives") this.db.prepare(
      "UPDATE pro_interview_usage SET actions = MAX(actions - 1, 0), fixes = MAX(fixes - ?, 0) WHERE installation_id = ? AND interview_key = ? AND day = ?"
    ).run(fix, ticket.installationID, ticket.interviewKey, ticket.day);
    this.db.prepare("UPDATE pro_daily_usage SET actions = MAX(actions - 1, 0) WHERE installation_id = ? AND day = ?")
      .run(ticket.installationID, ticket.day);
  }
}

/**
 * Spend: the global daily total (for the breaker) and a per-installation daily ledger (for the cost
 * log and alerts). USD and call counts only.
 */
export class SpendTracker {
  constructor(db, settings, { now = () => Date.now(), notify = null, log = console } = {}) {
    this.db = db;
    this.settings = settings;
    this.now = now;
    this.notify = notify;
    this.log = log;
    this.alerted = new Set();
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS spend_daily (
        day TEXT PRIMARY KEY,
        usd REAL NOT NULL DEFAULT 0,
        calls INTEGER NOT NULL DEFAULT 0
      );
      CREATE TABLE IF NOT EXISTS cost_ledger (
        installation_id TEXT NOT NULL,
        day TEXT NOT NULL,
        usd REAL NOT NULL DEFAULT 0,
        calls INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (installation_id, day)
      );
    `);
  }

  spentToday() {
    return this.db.prepare("SELECT usd FROM spend_daily WHERE day = ?").get(utcDay(this.now()))?.usd ?? 0;
  }

  /** "ok" | "soft" | "hard". No budget configured: always "ok". */
  state() {
    const { budgetHardUSD: hard, budgetSoftUSD: soft } = this.settings;
    if (hard === null) return "ok";
    const spent = this.spentToday();
    if (spent >= hard) return "hard";
    if (soft !== null && spent >= soft) return "soft";
    return "ok";
  }

  installationToday(installationID) {
    return this.db.prepare("SELECT usd, calls FROM cost_ledger WHERE installation_id = ? AND day = ?")
      .get(installationID, utcDay(this.now())) ?? { usd: 0, calls: 0 };
  }

  /** Records one model call's cost. `installationID` null for operator calls. */
  record(installationID, usd) {
    const cost = Number.isFinite(usd) && usd > 0 ? usd : 0;
    const day = utcDay(this.now());
    const before = this.state();
    this.db.prepare(
      `INSERT INTO spend_daily (day, usd, calls) VALUES (?, ?, 1)
       ON CONFLICT(day) DO UPDATE SET usd = usd + excluded.usd, calls = calls + 1`
    ).run(day, cost);
    if (installationID) {
      this.db.prepare(
        `INSERT INTO cost_ledger (installation_id, day, usd, calls) VALUES (?, ?, ?, 1)
         ON CONFLICT(installation_id, day) DO UPDATE SET usd = usd + excluded.usd, calls = calls + 1`
      ).run(installationID, day, cost);
      const mine = this.installationToday(installationID);
      if (mine.usd >= this.settings.alertInstallationUSD) {
        this.alert(`installation:${installationID}:${day}`, {
          alert: "installation_cost", day, installation: shortHash(installationID),
          spent_usd: round(mine.usd), calls: mine.calls, threshold_usd: this.settings.alertInstallationUSD,
        });
      }
    }
    const after = this.state();
    if (after !== before && after !== "ok") {
      const spent = this.spentToday();
      this.log.error(`[BUDGET] ${after.toUpperCase()} daily budget reached: $${round(spent)} spent on ${day} ` +
        `(soft $${this.settings.budgetSoftUSD}, hard $${this.settings.budgetHardUSD}). ` +
        (after === "hard" ? "Free drafts are paused until midnight UTC; Pro keeps working." : "Free Generate now uses the cheapest model."));
      this.alert(`budget:${after}:${day}`, { alert: `budget_${after}`, day, spent_usd: round(spent), soft_usd: this.settings.budgetSoftUSD, hard_usd: this.settings.budgetHardUSD });
    }
  }

  /** Once per key per process. Never throws, never blocks a response. */
  alert(key, payload) {
    if (this.alerted.has(key)) return;
    this.alerted.add(key);
    this.log.log(`[cost-alert] ${Object.entries(payload).map(([k, v]) => `${k}=${v}`).join(" ")}`);
    if (this.notify) Promise.resolve().then(() => this.notify(payload)).catch(() => {});
  }
}

const round = (usd) => Math.round(usd * 10_000) / 10_000;

/** Posts an alert to the configured webhook: JSON, 5 s timeout, failures ignored. */
export function makeWebhookNotifier(url, fetchImpl = fetch) {
  if (!url) return null;
  return async (payload) => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 5000);
    try {
      await fetchImpl(url, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ service: "neverblank-backend", ...payload, text: `Neverblank cost alert: ${payload.alert} (${payload.day})` }),
        signal: controller.signal,
      });
    } finally {
      clearTimeout(timer);
    }
  };
}
