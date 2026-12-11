// Which answer model a request uses: the free model, or — for Pro — the smarter model, within a daily cap.
//
// Owner decision (2026-12-10, release 1.5):
// - **Model names come only from the environment.** `MODEL_FREE` is the model every free answer uses;
//   unset, it is the configured profile's answer model (today `deepseek/deepseek-v4.1-flash` on the
//   "smart" profile), so deploying this changes nothing for free users. `MODEL_PRO` is the smarter
//   model for Pro. No model name is invented here.
// - **No claim without the feature.** With `MODEL_PRO` unset — or set to something the verified
//   registry (capabilities.mjs) does not know — Pro uses the free model and the `smarter_model`
//   capability is false, so the app's paywall does not advertise "Smarter answers".
// - **A daily cap, per installation.** A Pro installation gets at most `PRO_SMART_DAILY_CAP` (100)
//   smarter-model calls per UTC day. Beyond it, Pro is still served — on the free model — and never
//   refused. An installation is the server's unit of "user": it is what the RevenueCat id is derived
//   from (access.mjs).
// - **Counted only when it was worth it.** A call is reserved before it is sent and given back if the
//   stream ended with no text, so a provider failure does not use the day's allowance.
// - **The Follow-up drill** (`FOLLOWUP_DRILL`, on unless "0") is a Pro feature with its own endpoint;
//   its suggestions use the smarter model under the same cap.

import { ConfigurationError, resolveConfig } from "./config.mjs";

/** Reads the tier settings. Pure: no validation of model names happens here. */
export function tierSettingsFromEnv(env = process.env) {
  const cap = Number(env.PRO_SMART_DAILY_CAP);
  return {
    modelFree: (env.MODEL_FREE ?? "").trim() || null,
    modelPro: (env.MODEL_PRO ?? "").trim() || null,
    // Routes for the Pro model, in preference order (OpenRouter slugs). Empty = any route.
    modelProOrder: String(env.MODEL_PRO_PROVIDER_ORDER ?? "").split(",").map((s) => s.trim()).filter(Boolean),
    proSmartDailyCap: env.PRO_SMART_DAILY_CAP !== undefined && env.PRO_SMART_DAILY_CAP !== "" && Number.isFinite(cap) && cap >= 0
      ? Math.floor(cap)
      : 100,
    followupDrill: env.FOLLOWUP_DRILL !== "0",
  };
}

/**
 * Resolves the two answer configurations from the operator's base configuration.
 *
 * Returns `{ free, pro, smarterModel, proProblem }`: `pro` is null (and `smarterModel` false) when no
 * usable Pro model is configured, with `proProblem` saying why — an operator error is reported, not
 * thrown, so a mistyped `MODEL_PRO` can never take the free service down with it.
 * A `MODEL_FREE` the registry does not know **is** thrown: every answer depends on it.
 */
export function resolveTiers({ operator = {}, settings }) {
  const base = resolveConfig({ operator });
  let free = base;
  if (settings.modelFree && settings.modelFree !== base.answer_model_id) {
    // A different model has different routes; the profile's route list does not carry over.
    free = resolveConfig({
      operator: { ...operator, answer_model_id: settings.modelFree, answer_provider_order: operator.answer_provider_order ?? [] },
    });
  }

  if (!settings.modelPro) return { free, pro: null, smarterModel: false, proProblem: "MODEL_PRO is not set" };
  if (settings.modelPro === free.answer_model_id) {
    return { free, pro: null, smarterModel: false, proProblem: "MODEL_PRO is the same model as MODEL_FREE" };
  }
  try {
    const pro = resolveConfig({
      operator: {
        ...operator,
        text_provider: free.text_provider,
        answer_model_id: settings.modelPro,
        answer_provider_order: settings.modelProOrder,
        // If the smarter model fails before any text, the answer still arrives — from the free model.
        fallback_model_id: free.answer_model_id,
        fallback_provider_order: free.answer_provider_order,
      },
    });
    return { free, pro, smarterModel: true, proProblem: null };
  } catch (error) {
    if (!(error instanceof ConfigurationError)) throw error;
    return { free, pro: null, smarterModel: false, proProblem: error.message };
  }
}

/** The UTC calendar day, as the cap's key: "2026-12-10". */
export function utcDay(ms) {
  return new Date(ms).toISOString().slice(0, 10);
}

/**
 * The per-installation daily counter for smarter-model calls. Lives in the access database, beside
 * the free-answer ledger. Stores a count per installation per day — no content.
 */
export class SmartUsage {
  constructor(db, { now = () => Date.now() } = {}) {
    this.db = db;
    this.now = now;
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS smart_usage (
        installation_id TEXT NOT NULL,
        day TEXT NOT NULL,
        used INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (installation_id, day)
      );
    `);
  }

  used(installationID) {
    return this.db.prepare("SELECT used FROM smart_usage WHERE installation_id = ? AND day = ?")
      .get(installationID, utcDay(this.now()))?.used ?? 0;
  }

  /**
   * Takes one smarter-model call if today's count is below `cap`, atomically. Returns the day it was
   * taken on (to give it back), or null when the cap is reached.
   */
  take(installationID, cap) {
    if (!(cap > 0)) return null;
    const day = utcDay(this.now());
    this.db.prepare("INSERT OR IGNORE INTO smart_usage (installation_id, day, used) VALUES (?, ?, 0)").run(installationID, day);
    const taken = this.db.prepare("UPDATE smart_usage SET used = used + 1 WHERE installation_id = ? AND day = ? AND used < ?")
      .run(installationID, day, cap).changes === 1;
    return taken ? day : null;
  }

  /** Gives back a call that produced nothing. Never below zero. */
  release(installationID, day) {
    this.db.prepare("UPDATE smart_usage SET used = used - 1 WHERE installation_id = ? AND day = ? AND used > 0").run(installationID, day);
  }
}
