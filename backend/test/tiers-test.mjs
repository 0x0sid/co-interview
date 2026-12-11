// Model tiers, the smarter-model daily cap and the Follow-up drill (tiers.mjs, followups.mjs).
//
// Part 1 exercises the rules directly. Part 2 runs the real server (fake model, stubbed RevenueCat)
// in three configurations and checks the HTTP contract the app relies on: capabilities in /v1/access,
// 403 for non-Pro on the drill, free drafts untouched by it, and the cap.
//
// The Pro model in Part 2 is a registry model used as a stand-in, so the server accepts it. It says
// nothing about which model production uses: that is MODEL_PRO, chosen by the owner.
//
// Run:  node test/tiers-test.mjs

import { createServer } from "node:http";
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { DatabaseSync } from "node:sqlite";
import { SmartUsage, resolveTiers, tierSettingsFromEnv, utcDay } from "../tiers.mjs";
import { FOLLOWUP_COUNT, MAX_STORY_CHARS, buildFollowupsMessages, finalizeFollowups, followupsInput } from "../followups.mjs";

let failures = 0;
function check(label, condition, detail = "") {
  if (condition) console.log(`  ok   ${label}`);
  else { failures += 1; console.log(`  FAIL ${label} ${detail}`); }
}
const throwsStatus = (fn) => { try { fn(); return null; } catch (error) { return error.statusCode ?? "no-status"; } };

const OPERATOR = { text_provider: "openrouter", profile: "smart" };
const FREE_DEFAULT = "deepseek/deepseek-v4.1-flash";
const STAND_IN_PRO = "google/gemini-2.5-flash-lite";

// --- Part 1: rules -------------------------------------------------------------------------------

console.log("settings");
{
  const defaults = tierSettingsFromEnv({});
  check("default: no MODEL_FREE / MODEL_PRO, cap 100, drill on",
    defaults.modelFree === null && defaults.modelPro === null && defaults.proSmartDailyCap === 100 && defaults.followupDrill === true);
  check("PRO_SMART_DAILY_CAP is read", tierSettingsFromEnv({ PRO_SMART_DAILY_CAP: "7" }).proSmartDailyCap === 7);
  check("a nonsense cap falls back to 100", tierSettingsFromEnv({ PRO_SMART_DAILY_CAP: "lots" }).proSmartDailyCap === 100
    && tierSettingsFromEnv({ PRO_SMART_DAILY_CAP: "-3" }).proSmartDailyCap === 100);
  check("a cap of 0 is honoured (smarter model off for everyone)", tierSettingsFromEnv({ PRO_SMART_DAILY_CAP: "0" }).proSmartDailyCap === 0);
  check("FOLLOWUP_DRILL=0 switches the drill off", tierSettingsFromEnv({ FOLLOWUP_DRILL: "0" }).followupDrill === false);
  check("blank model names count as unset", tierSettingsFromEnv({ MODEL_PRO: "  ", MODEL_FREE: "" }).modelPro === null);
  check("MODEL_PRO_PROVIDER_ORDER is a list", tierSettingsFromEnv({ MODEL_PRO_PROVIDER_ORDER: "a, b" }).modelProOrder.join("|") === "a|b");
}

console.log("tiers");
{
  const unset = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({}) });
  check("MODEL_FREE unset: the profile's answer model, unchanged", unset.free.answer_model_id === FREE_DEFAULT);
  check("MODEL_PRO unset: no Pro tier, smarter_model false", unset.pro === null && unset.smarterModel === false && /not set/.test(unset.proProblem));

  const explicitFree = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_FREE: FREE_DEFAULT }) });
  check("MODEL_FREE set to today's model keeps its routes", explicitFree.free.answer_provider_order.join() === "together");

  const same = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_PRO: FREE_DEFAULT }) });
  check("MODEL_PRO equal to the free model is not a smarter model", same.smarterModel === false && /same model/.test(same.proProblem));

  const unknown = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_PRO: "vendor/not-a-real-model" }) });
  check("an unknown MODEL_PRO is reported, not thrown, and not advertised",
    unknown.smarterModel === false && unknown.pro === null && /not in the verified OpenRouter registry/.test(unknown.proProblem));
  check("…and the free tier still works", unknown.free.answer_model_id === FREE_DEFAULT);

  const badRoute = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_PRO: STAND_IN_PRO, MODEL_PRO_PROVIDER_ORDER: "together" }) });
  check("a MODEL_PRO route the model does not have is reported", badRoute.smarterModel === false && /not a route/.test(badRoute.proProblem));

  const pro = resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_PRO: STAND_IN_PRO }) });
  check("a registered MODEL_PRO is the Pro answer model", pro.smarterModel && pro.pro.answer_model_id === STAND_IN_PRO);
  check("Pro falls back to the free model before any text", pro.pro.fallback_model_id === FREE_DEFAULT && pro.pro.fallback_provider_order.join() === "together");
  check("Pro keeps reasoning off, like live answers", pro.pro.reasoning_enabled === false);
  check("the free tier is unchanged by MODEL_PRO", pro.free.answer_model_id === FREE_DEFAULT);

  let threw = false;
  try { resolveTiers({ operator: OPERATOR, settings: tierSettingsFromEnv({ MODEL_FREE: "vendor/not-a-real-model" }) }); } catch { threw = true; }
  check("an unknown MODEL_FREE stops the server (every answer depends on it)", threw);
}

console.log("daily cap");
{
  let clock = Date.parse("2026-12-10T23:59:00Z");
  const usage = new SmartUsage(new DatabaseSync(":memory:"), { now: () => clock });
  const a = "install-a", b = "install-b";
  const d1 = usage.take(a, 2), d2 = usage.take(a, 2), d3 = usage.take(a, 2);
  check("two calls within a cap of 2, the third refused", d1 && d2 && d3 === null && usage.used(a) === 2);
  check("the cap is per installation", usage.take(b, 2) !== null && usage.used(b) === 1);
  usage.release(a, d2);
  check("a call that produced nothing is given back", usage.used(a) === 1 && usage.take(a, 2) !== null);
  usage.release(b, d1); usage.release(b, d1);
  check("giving back never goes below zero", usage.used(b) === 0);
  clock = Date.parse("2026-12-11T00:00:01Z");
  check("a new UTC day starts at zero", usage.used(a) === 0 && usage.take(a, 2) === "2026-12-11");
  check("a cap of 0 takes nothing", usage.take(a, 0) === null);
  const yesterday = utcDay(Date.parse("2026-12-10T12:00:00Z"));
  usage.release(a, yesterday);
  check("giving back yesterday's call does not touch today", usage.used(a) === 1);
}

console.log("follow-up suggestions");
{
  check("a story is required", throwsStatus(() => followupsInput({ story: "   " })) === 400);
  check("an over-long story is refused, not cut", throwsStatus(() => followupsInput({ story: "x".repeat(MAX_STORY_CHARS + 1) })) === 413);
  const input = followupsInput({ kind: "sales", title: "Renewal", story: "We saved the account.", language: "fr" });
  check("kind, title, story and language are carried", input.kind === "sales" && input.title === "Renewal" && input.language === "fr");
  check("an unknown kind is treated as an interview", followupsInput({ kind: "podcast", story: "s" }).kind === "interview");
  const [system, user] = buildFollowupsMessages(input);
  check("the prompt asks for exactly two questions, questions only, in the script's language",
    system.content.includes(`${FOLLOWUP_COUNT} follow-up questions`) && /Questions only/.test(system.content) && system.content.includes('"fr"'));
  check("the prompt names the setting (sales call)", /sales call/.test(system.content));
  check("the story goes in the user message", user.content.includes("We saved the account."));

  const out = finalizeFollowups({ followups: ["1. What was the budget?", "what was the budget", "", "Renewal", "Who signed off?", "Third one?"] }, { title: "Renewal" });
  check("at most two, numbering stripped, duplicates and the title dropped",
    out.followups.length === 2 && out.followups[0] === "What was the budget?" && out.followups[1] === "Who signed off?");
  check("a long question is bounded", finalizeFollowups({ followups: ["Why ".repeat(200)] }, {}).followups[0].length <= 200);
  check("a malformed model result gives no questions, not a crash", finalizeFollowups(null, {}).followups.length === 0
    && finalizeFollowups({ followups: "nope" }, {}).followups.length === 0);
}

// --- Part 2: the server ------------------------------------------------------------------------------

const proUsers = new Set();
const revenueCat = createServer((request, response) => {
  const id = decodeURIComponent(request.url.split("/").pop());
  response.writeHead(200, { "content-type": "application/json" });
  response.end(JSON.stringify({ subscriber: { entitlements: proUsers.has(id) ? { neverblank_pro: { expires_date: new Date(Date.now() + 86_400_000).toISOString() } } : {} } }));
});
await new Promise((resolve) => revenueCat.listen(9941, "127.0.0.1", resolve));

const PORT = 9942;
const base = `http://127.0.0.1:${PORT}`;
const dir = mkdtempSync(join(tmpdir(), "neverblank-tiers-"));
let server = null;

function startServer(extraEnv) {
  const child = spawn(process.execPath, ["server.mjs"], {
    cwd: new URL("..", import.meta.url).pathname,
    env: {
      ...process.env,
      COINTERVIEW_NO_ENV_FILE: "1",
      PORT: String(PORT),
      COINTERVIEW_TOKENS: "operator-token",
      COINTERVIEW_FAKE: "1",
      COPILOT_TEXT_PROVIDER: "openrouter",
      COPILOT_PROFILE: "smart",
      ACCESS_DB_PATH: join(dir, `access-${Math.random().toString(36).slice(2)}.sqlite`),
      REVENUECAT_SECRET_KEY: "sk_stub",
      REVENUECAT_API_BASE: "http://127.0.0.1:9941",
      FREE_ANSWERS: "20",
      PRO_CACHE_MS: "0",
      PRO_NEGATIVE_CACHE_MS: "0",
      MODEL_FREE: "", MODEL_PRO: "", MODEL_PRO_PROVIDER_ORDER: "", PRO_SMART_DAILY_CAP: "", FOLLOWUP_DRILL: "",
      ...extraEnv,
    },
    stdio: ["ignore", "pipe", "pipe"],
  });
  child.output = "";
  child.stdout.on("data", (d) => { child.output += d; });
  child.stderr.on("data", (d) => { child.output += d; });
  return child;
}
async function waitForHealth() {
  for (let i = 0; i < 50; i += 1) {
    try { if ((await fetch(`${base}/health`)).ok) return; } catch {}
    await delay(100);
  }
  throw new Error(`server did not start\n${server?.output ?? ""}`);
}
async function stop(child) {
  if (!child || child.exitCode !== null) return;
  child.kill("SIGTERM");
  await new Promise((resolve) => child.once("exit", resolve));
}
async function logged(pattern, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pattern.test(server.output)) return true;
    await delay(25);
  }
  return false;
}
const count = (pattern) => (server.output.match(pattern) ?? []).length;
const auth = (c) => ({ authorization: `Installation ${c.installation_id}.${c.secret}`, "content-type": "application/json" });
const post = (path, headers, body) => fetch(`${base}${path}`, { method: "POST", headers, body: JSON.stringify(body) });
const accessOf = async (c) => (await fetch(`${base}/v1/access`, { headers: auth(c) })).json();
const install = async () => (await post("/v1/installations", {}, {})).json();
const story = { kind: "interview", title: "The outage", story: "Our payments service went down for an hour and I led the fix.", language: "en" };
const drain = async (response) => { await response.text(); return response; };

try {
  // 1. MODEL_PRO set to a registered model, cap 2.
  console.log("server: smarter model on, cap 2");
  server = startServer({ MODEL_PRO: STAND_IN_PRO, PRO_SMART_DAILY_CAP: "2" });
  await waitForHealth();
  const health = await (await fetch(`${base}/health`)).json();
  check("/health reports the tiers: free, Pro, cap and capabilities",
    health.tiers?.model_free === FREE_DEFAULT && health.tiers.model_pro === STAND_IN_PRO && health.tiers.pro_smart_daily_cap === 2
      && health.tiers.capabilities.smarter_model === true && health.tiers.capabilities.followup_drill === true);

  const free = await install();
  const freeAccess = await accessOf(free);
  check("/v1/access carries capabilities { smarter_model: true, followup_drill: true }",
    freeAccess.capabilities?.smarter_model === true && freeAccess.capabilities?.followup_drill === true);
  check("/v1/access still reports the free allowance (limit 20)", freeAccess.free_answers.limit === 20 && freeAccess.free_answers.used === 0);

  check("the drill without a credential → 401", (await post("/v1/followups/suggest", { "content-type": "application/json" }, story)).status === 401);
  const refused = await post("/v1/followups/suggest", auth(free), story);
  const refusedBody = await refused.json();
  check("the drill for a non-Pro installation → 403 pro_required", refused.status === 403 && refusedBody.error === "pro_required" && refusedBody.reason === "pro_feature");
  check("request log: the refusal is logged as refused", await logged(/POST \/v1\/followups\/suggest -> 403 \d+ms auth=installation basis=refused/));
  const afterRefusal = await accessOf(free);
  check("a refused drill call uses no free draft", afterRefusal.free_answers.used === 0 && afterRefusal.free_answers.remaining === 20);
  check("a malformed drill request → 400 before the entitlement is checked", (await post("/v1/followups/suggest", auth(free), { story: "" })).status === 400);

  // A free answer uses the free model and a free draft, as before.
  check("a free answer is served", (await drain(await post("/v1/copilot/answer", auth(free), { question: "Tell me about yourself.", generationKey: "f1" }))).status === 200);
  check("request log: a free answer has no smart-model tier", await logged(/answer -> 200 \d+ms auth=installation basis=free outcome=done free_credit=consumed\n/));

  // Pro.
  const pro = await install();
  proUsers.add(pro.app_user_id);
  const proAccess = await (await fetch(`${base}/v1/access?refresh=1`, { headers: auth(pro) })).json();
  check("Pro /v1/access shows today's smarter answers (2 left of 2)",
    proAccess.pro.active && proAccess.smarter_answers?.daily_limit === 2 && proAccess.smarter_answers.remaining_today === 2);

  const suggested = await post("/v1/followups/suggest", auth(pro), story);
  const suggestedBody = await suggested.json();
  check("the drill for Pro → 200 with two questions", suggested.status === 200 && suggestedBody.followups?.length === 2);
  check("request log: the drill used the smarter model", await logged(/followups\/suggest -> 200 \d+ms auth=installation basis=pro outcome=done model=smart/));
  check("the drill used no free draft for Pro either", (await accessOf(pro)).free_answers.used === 0);
  check("…and counted one smarter call", (await accessOf(pro)).smarter_answers.used_today === 1);

  const before = count(/model=smart\b/g);
  check("a Pro answer is served", (await drain(await post("/v1/copilot/answer", auth(pro), { question: "Q", generationKey: "p1" }))).status === 200);
  check("request log: the Pro answer used the smarter model", await logged(/answer -> 200 \d+ms auth=installation basis=pro outcome=done model=smart/) && count(/model=smart\b/g) === before + 1);
  check("the cap is reached (2 of 2)", (await accessOf(pro)).smarter_answers.remaining_today === 0);

  check("a Pro answer is still served once the cap is reached", (await drain(await post("/v1/copilot/answer", auth(pro), { question: "Q", generationKey: "p2" }))).status === 200);
  check("request log: beyond the cap, Pro is served by the free model, not refused", await logged(/basis=pro outcome=done model=pro_capped/));
  check("beyond the cap the drill still works (free model)", (await post("/v1/followups/suggest", auth(pro), story)).status === 200);

  // Give-back: a Pro answer that produced nothing does not use the day's allowance.
  const pro2 = await install();
  proUsers.add(pro2.app_user_id);
  await drain(await post("/v1/copilot/answer", auth(pro2), { question: "Q", generationKey: "e1", fakeOutcome: "empty" }));
  await drain(await post("/v1/copilot/answer", auth(pro2), { question: "Q", generationKey: "e2", fakeOutcome: "error" }));
  await logged(/outcome=error model=smart/);
  await delay(50);
  check("an empty or failed smarter answer is given back", (await accessOf(pro2)).smarter_answers.used_today === 0);

  // The operator token is not an installation: no cap, the free model.
  check("the operator token can call the drill (development)", (await post("/v1/followups/suggest", { authorization: "Bearer operator-token", "content-type": "application/json" }, story)).status === 200);
  check("…and output never carries ids or story text", !server.output.includes(pro.installation_id) && !server.output.includes("payments service"));

  proUsers.delete(pro.app_user_id);
  check("when Pro lapses the drill is refused again (403)", (await post("/v1/followups/suggest", auth(pro), story)).status === 403);
  await stop(server);

  // 2. MODEL_PRO unset: no claim.
  console.log("server: MODEL_PRO unset");
  server = startServer({});
  await waitForHealth();
  const plain = await install();
  const plainAccess = await accessOf(plain);
  check("/v1/access: smarter_model false, followup_drill true", plainAccess.capabilities?.smarter_model === false && plainAccess.capabilities?.followup_drill === true);
  check("/v1/access: no smarter-answers counter without a smarter model", plainAccess.smarter_answers === undefined);
  proUsers.add(plain.app_user_id);
  check("Pro answers are served on the free model", (await drain(await post("/v1/copilot/answer", auth(plain), { question: "Q", generationKey: "u1" }))).status === 200);
  check("request log: no smart tier when MODEL_PRO is unset", await logged(/answer -> 200 \d+ms auth=installation basis=pro outcome=done\n/));
  check("the drill still works for Pro (free model)", (await post("/v1/followups/suggest", auth(plain), story)).status === 200);
  await stop(server);

  // 3. A MODEL_PRO the registry does not know, and the drill switched off.
  console.log("server: unknown MODEL_PRO, drill off");
  server = startServer({ MODEL_PRO: "vendor/not-a-real-model", FOLLOWUP_DRILL: "0" });
  await waitForHealth();
  const h3 = await (await fetch(`${base}/health`)).json();
  check("the server still starts, and /health says why MODEL_PRO is unused", h3.tiers.model_pro === null && /registry/.test(h3.tiers.pro_problem));
  check("startup log says Pro uses the free model", /MODEL_PRO not used: .*smarter_model=false/.test(server.output));
  const off = await install();
  const offAccess = await accessOf(off);
  check("/v1/access: both capabilities false", offAccess.capabilities.smarter_model === false && offAccess.capabilities.followup_drill === false);
  proUsers.add(off.app_user_id);
  check("the drill switched off → 404 feature_off, even for Pro", (await post("/v1/followups/suggest", auth(off), story)).status === 404);
} catch (error) {
  failures += 1;
  console.log(`  FAIL ${error.stack}\n${server?.output ?? ""}`);
} finally {
  await stop(server);
  revenueCat.close();
  rmSync(dir, { recursive: true, force: true });
}

if (process.env.SHOW_SERVER_LOG) console.log(server?.output);
console.log(failures ? `\n${failures} failure(s)` : "\nall tier checks passed");
process.exit(failures ? 1 : 0);
