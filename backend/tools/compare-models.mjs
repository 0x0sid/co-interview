// Compares models for the Pro "smarter model" decision: the same realistic requests sent to MODEL_FREE
// and to 2–3 candidate Pro models through OpenRouter. It does not choose a model: the owner does, from
// these numbers.
//
// Four tasks (2026-12-12; the first version, 2026-12-10, had only "answer"):
// - answer:   Generate — 5 interview questions with a CV, streamed.
// - repair:   question repair — the 5 golden fixtures, with the backend's own prompt and JSON schema
//             (repair.mjs). Quality: did it give the expected question, and were its words all known?
// - fix:      Fix answer / steer — 5 rewrites of a given answer with the backend's own fixed
//             instructions (navigator.mjs), streamed.
// - ask_next: Ask Next — 5 sales and interview transcripts with the backend's own prompt and schema.
//             Quality: how many suggested questions survive the grounding check (finalizeAskNext).
//
// Per model and task: time to first token, total time, output tokens, and cost per call — computed from
// the provider's own per-token prices (GET /api/v1/models) and cross-checked against the cost OpenRouter
// reports. Reasoning is switched off, as in production.
//
// The answer and fix prompts summarise the live answer rules (server.mjs builds the exact one); repair and
// Ask Next use the production builders.
//
// Usage:
//   OPENROUTER_API_KEY=... node tools/compare-models.mjs \
//     --models deepseek/deepseek-v4.1-flash,<candidate-1>,<candidate-2>[,<candidate-3>] \
//     [--tasks answer,repair,fix,ask_next] [--runs 1] [--reasoning off|minimal|low] [--out results.json]
//
// --reasoning: production switches reasoning off. Some models refuse that ("Reasoning is mandatory",
// e.g. anthropic/claude-sonnet-5.5 on 2026-12-12); measure them with the lowest effort they accept,
// and remember the backend would need the same change to use them.
//
// The first model is the baseline (MODEL_FREE). Costs real money: about 20 × runs calls per model.
// The key is read from the environment only and is never printed or written to --out.

import { writeFileSync } from "node:fs";
import { REPAIR_SCHEMA, acceptRepair, buildRepairMessages, matchRepairs } from "../repair.mjs";
import { ASK_NEXT_SCHEMA, FIX_DETAILS, FIX_MODES, STEER_DIRECTIONS, buildAskNextMessages, finalizeAskNext } from "../navigator.mjs";

const BASE = process.env.OPENROUTER_BASE ?? "https://openrouter.ai/api/v1";
const KEY = process.env.OPENROUTER_API_KEY ?? "";
const ALL_TASKS = ["answer", "repair", "fix", "ask_next"];

function parseArguments(argv) {
  const options = { models: "", tasks: ALL_TASKS.join(","), runs: 1, out: "", reasoning: "off" };
  for (let i = 2; i < argv.length; i += 2) {
    const key = argv[i].replace(/^--/, "");
    if (!(key in options)) throw new Error(`unknown option --${key}`);
    options[key] = key === "runs" ? Number(argv[i + 1]) : argv[i + 1];
  }
  options.models = options.models.split(",").map((m) => m.trim()).filter(Boolean);
  options.tasks = options.tasks.split(",").map((t) => t.trim()).filter(Boolean);
  for (const task of options.tasks) if (!ALL_TASKS.includes(task)) throw new Error(`unknown task ${task}`);
  return options;
}

const CV = `CV — Amira Haddad, Senior Backend Engineer
- 2021–now, Lumen Pay (fintech, 120 people): led the move of card payments from a monolith to 6 Go services on Kubernetes; p99 checkout latency 900 ms → 180 ms; on-call lead for a team of 5. Built an agent harness for Claude Code to automate migrations.
- 2018–2021, ShipFast (logistics): built the route-pricing API in Java/Spring; Kafka event pipeline processing 3M events/day; cut AWS cost 35% by moving batch jobs to spot instances.
- Incident: in March 2023 a bad database migration took checkout down for 47 minutes; ran the post-mortem, introduced expand/contract migrations and canary deploys.
- Skills: Go, Java, PostgreSQL, Kafka, Kubernetes, Terraform, Datadog, MongoDB (a NoSQL database). Mentored 4 engineers, 2 promoted.
- MSc Computer Science, TU Delft.
Job description: we want someone who can design skills and tools for our agents.`;

const ANSWER_SYSTEM = [
  "You are a live interview copilot. The candidate reads your answer aloud while the interviewer waits.",
  "Answer in the first person as the candidate, in 40–80 spoken words.",
  "Lead with the answer in one sentence, then 2–3 short supporting points.",
  "Use only facts from the candidate's CV for anything about their experience; never invent employers, numbers or projects.",
  "General technical knowledge is fine. No headings, no Markdown tables, no preamble, never repeat the question.",
].join("\n");

const QUESTIONS = [
  { id: "behavioural-failure", question: "Tell me about a time something you shipped broke production. What did you do?" },
  { id: "technical-depth", question: "How would you make a payment API idempotent?" },
  { id: "motivation", question: "Why do you want to leave Lumen Pay, and why us?" },
  { id: "numbers", question: "What's the biggest performance improvement you've delivered, and how did you measure it?" },
  { id: "tradeoff", question: "When would you not split a monolith into microservices?" },
];

const REPAIRS = [
  { id: "agent-harness", heard: "How did you build the Asian harness?", expected: "How did you build the agent harness?" },
  { id: "kubernetes", heard: "How long have you used Cubanity in production?", expected: "How long have you used Kubernetes in production?" },
  { id: "claude-code", heard: "Have you worked with Klotkod?", expected: "Have you worked with Claude Code?" },
  { id: "skills-tools", heard: "How do you design scale and the tool for an agent?", expected: "How do you design skills and tools for an agent?" },
  { id: "nosql", heard: "Why would you pick a no sequel database?", expected: "Why would you pick a NoSQL database?" },
];

const PREVIOUS_ANSWER = "I'd say I'm a backend engineer who cares about reliability. I've worked on payments and logistics systems and I like making things faster and safer.";
const FIXES = [
  { id: "too-generic", instruction: FIX_DETAILS.too_generic },
  { id: "wrong-fact", instruction: FIX_DETAILS.wrong_fact },
  { id: "wrong-tone", instruction: FIX_DETAILS.wrong_tone },
  { id: "moved-on", instruction: FIX_MODES.moved_on, recent: "Interviewer: OK, let's switch. How do you handle an on-call incident at 3am?" },
  { id: "where-going", instruction: STEER_DIRECTIONS.where_going, recent: "Interviewer: And specifically on the payments side, what did you change?" },
];

const TRANSCRIPTS = [
  { id: "budget", kind: "sales-call", transcript: "We like what we've seen in the demo. Honestly though, the budget for this quarter is already committed, so maybe next year." },
  { id: "objection", kind: "sales-call", transcript: "My concern is migration. We tried a similar tool last year and it took our team three months to move everything over." },
  { id: "vague", kind: "sales-call", transcript: "Yeah, it could be interesting, we'll see. I need to talk to a few people internally first." },
  { id: "new-topic", kind: "interview", transcript: "Great, thanks for that. Let's move on to how your team handles code review and testing." },
  { id: "meeting", kind: "meeting", transcript: "So we're agreed on shipping the beta in March, but nobody has taken ownership of the onboarding emails yet." },
];

function requestsFor(task) {
  switch (task) {
    case "answer":
      return QUESTIONS.map((q) => ({
        id: q.id, maxTokens: 400, stream: true,
        messages: [{ role: "system", content: ANSWER_SYSTEM }, { role: "user", content: `CANDIDATE CV:\n${CV}\n\nINTERVIEWER'S QUESTION: ${q.question}` }],
      }));
    case "repair":
      return REPAIRS.map((r) => {
        const input = { question: r.heard, transcript: `Interviewer: ${r.heard}`, context: CV, sessionKind: "interview" };
        const matched = matchRepairs(r.heard, CV);
        return {
          id: r.id, maxTokens: 200, schema: REPAIR_SCHEMA, schemaName: "question_repair",
          messages: buildRepairMessages({ ...input, matched }),
          judge: (result) => {
            const accepted = acceptRepair(result, { ...input, matched });
            return { expected: accepted.question === r.expected, invented: (accepted.rejected_words ?? []).length > 0, got: accepted.question };
          },
        };
      });
    case "fix":
      return FIXES.map((f) => ({
        id: f.id, maxTokens: 400, stream: true,
        messages: [
          { role: "system", content: ANSWER_SYSTEM },
          { role: "user", content: `CANDIDATE CV:\n${CV}\n\nCONVERSATION:\nInterviewer: Tell me about yourself.${f.recent ? `\n${f.recent}` : ""}\n\nTHE ANSWER ON SCREEN:\n${PREVIOUS_ANSWER}\n\nREQUESTED ACTION (tapped, not spoken): ${f.instruction}` },
        ],
      }));
    case "ask_next":
      return TRANSCRIPTS.map((t) => {
        const input = { transcript: t.transcript, context: "", sessionKind: t.kind };
        return {
          id: t.id, maxTokens: 400, schema: ASK_NEXT_SCHEMA, schemaName: "ask_next",
          messages: buildAskNextMessages(input),
          judge: (result) => {
            const final = finalizeAskNext(result, input);
            return { tag: final.tag, grounded: final.questions.length, offered: Array.isArray(result?.questions) ? result.questions.length : 0 };
          },
        };
      });
    default:
      throw new Error(task);
  }
}

async function prices(models) {
  const response = await fetch(`${BASE}/models`);
  if (!response.ok) throw new Error(`GET /models → ${response.status}`);
  const catalogue = new Map((await response.json()).data.map((m) => [m.id, m]));
  return Object.fromEntries(models.map((id) => {
    const entry = catalogue.get(id);
    if (!entry) return [id, null];
    return [id, { prompt: Number(entry.pricing?.prompt ?? NaN), completion: Number(entry.pricing?.completion ?? NaN), name: entry.name }];
  }));
}

/** One streamed call. Returns timings, usage, OpenRouter's reported cost, and the text. */
async function call(model, request, reasoning = "off") {
  const started = performance.now();
  const body = {
    model, messages: request.messages, stream: true, temperature: 0.2, usage: { include: true },
    // With reasoning on, its tokens count against max_tokens, so leave room for them.
    ...(reasoning === "off"
      ? { reasoning: { enabled: false }, max_tokens: request.maxTokens }
      : { reasoning: { effort: reasoning, exclude: true }, max_tokens: request.maxTokens + 4000 }),
  };
  if (request.schema) body.response_format = { type: "json_schema", json_schema: { name: request.schemaName, strict: true, schema: request.schema } };
  let response;
  try {
    response = await fetch(`${BASE}/chat/completions`, {
      method: "POST",
      headers: { authorization: `Bearer ${KEY}`, "content-type": "application/json", "x-title": "Neverblank model comparison" },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(60_000),
    });
  } catch (error) {
    return { ok: false, error: String(error.message ?? error).slice(0, 200) };
  }
  if (!response.ok) return { ok: false, error: `${response.status} ${(await response.text()).slice(0, 200)}` };
  let firstToken = null, text = "", usage = null, buffer = "", provider = null;
  const decoder = new TextDecoder();
  for await (const chunk of response.body) {
    buffer += decoder.decode(chunk, { stream: true });
    let newline;
    while ((newline = buffer.indexOf("\n")) >= 0) {
      const line = buffer.slice(0, newline).trim();
      buffer = buffer.slice(newline + 1);
      if (!line.startsWith("data:")) continue;
      const data = line.slice(5).trim();
      if (data === "[DONE]") continue;
      let event;
      try { event = JSON.parse(data); } catch { continue; }
      if (event.error) return { ok: false, error: JSON.stringify(event.error).slice(0, 200) };
      const delta = event.choices?.[0]?.delta?.content;
      if (delta) {
        if (firstToken === null) firstToken = performance.now() - started;
        text += delta;
      }
      if (event.provider) provider = event.provider;
      if (event.usage) usage = event.usage;
    }
  }
  const outcome = { ok: true, firstTokenMs: firstToken, totalMs: performance.now() - started, usage, provider, text };
  if (request.judge) {
    let parsed = null;
    try { parsed = JSON.parse(text); } catch {}
    outcome.quality = parsed ? request.judge(parsed) : { invalidJSON: true };
  }
  return outcome;
}

const median = (values) => {
  const sorted = values.filter((v) => Number.isFinite(v)).sort((a, b) => a - b);
  if (!sorted.length) return NaN;
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
};
const fmtMs = (v) => (Number.isFinite(v) ? `${Math.round(v)} ms` : "—");
const fmtUSD = (v) => (Number.isFinite(v) ? `$${v.toFixed(5)}` : "—");

function qualityOf(task, rows) {
  if (task === "repair") {
    const right = rows.filter((r) => r.quality?.expected).length;
    const bad = rows.filter((r) => r.quality?.invalidJSON).length;
    return `${right}/${rows.length} expected${bad ? `, ${bad} bad JSON` : ""}`;
  }
  if (task === "ask_next") {
    const grounded = rows.reduce((n, r) => n + (r.quality?.grounded ?? 0), 0);
    const offered = rows.reduce((n, r) => n + (r.quality?.offered ?? 0), 0);
    const bad = rows.filter((r) => r.quality?.invalidJSON).length;
    return `${grounded}/${offered} questions grounded${bad ? `, ${bad} bad JSON` : ""}`;
  }
  return "";
}

async function main() {
  const options = parseArguments(process.argv);
  if (!KEY) throw new Error("OPENROUTER_API_KEY is not set");
  if (options.models.length < 2) throw new Error("--models needs the free model and at least one candidate");
  const priceTable = await prices(options.models);
  for (const [id, price] of Object.entries(priceTable)) if (!price) throw new Error(`${id} is not in OpenRouter's catalogue`);

  const results = [];
  for (const model of options.models) {
    for (const task of options.tasks) {
      for (let run = 0; run < options.runs; run += 1) {
        for (const request of requestsFor(task)) {
          process.stderr.write(`  ${model} · ${task} · ${request.id}… `);
          const outcome = await call(model, request, options.reasoning);
          const price = priceTable[model];
          const computed = outcome.ok && outcome.usage
            ? outcome.usage.prompt_tokens * price.prompt + outcome.usage.completion_tokens * price.completion
            : NaN;
          results.push({ model, task, id: request.id, run: run + 1, ...outcome, computedCostUSD: computed, reportedCostUSD: outcome.usage?.cost ?? null });
          process.stderr.write(outcome.ok ? `${fmtMs(outcome.firstTokenMs)} / ${fmtMs(outcome.totalMs)}\n` : `FAILED ${outcome.error}\n`);
        }
      }
    }
  }

  for (const task of options.tasks) {
    console.log(`\n### ${task}\n`);
    console.log("| Model | Price in / out (per 1M) | OK | First token (median) | Total (median) | Output tokens (median) | Cost per call (median) | Reported (median) | Quality |");
    console.log("| --- | --- | --- | --- | --- | --- | --- | --- | --- |");
    for (const model of options.models) {
      const rows = results.filter((r) => r.model === model && r.task === task);
      const ok = rows.filter((r) => r.ok);
      const price = priceTable[model];
      console.log(`| ${model}${model === options.models[0] ? " (free)" : ""} | $${(price.prompt * 1e6).toFixed(2)} / $${(price.completion * 1e6).toFixed(2)} | ${ok.length}/${rows.length} | ` +
        `${fmtMs(median(ok.map((r) => r.firstTokenMs)))} | ${fmtMs(median(ok.map((r) => r.totalMs)))} | ` +
        `${median(ok.map((r) => r.usage?.completion_tokens))} | ${fmtUSD(median(ok.map((r) => r.computedCostUSD)))} | ${fmtUSD(median(ok.map((r) => r.reportedCostUSD)))} | ${qualityOf(task, ok)} |`);
    }
  }
  console.log("\nWorst case per Pro user per day (100 Pro actions, at the 'answer' cost):");
  for (const model of options.models) {
    const cost = median(results.filter((r) => r.model === model && r.task === "answer" && r.ok).map((r) => r.computedCostUSD));
    console.log(`  ${model}: ${fmtUSD(cost * 100)}`);
  }
  if (options.out) {
    writeFileSync(options.out, JSON.stringify({ at: new Date().toISOString(), tasks: options.tasks, reasoning: options.reasoning, prices: priceTable, results }, null, 2));
    console.log(`\nFull results, including every text: ${options.out}`);
  }
}

main().catch((error) => {
  console.error(`compare-models: ${error.message}`);
  process.exit(1);
});
