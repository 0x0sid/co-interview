// Compares answer models for the Pro "smarter model" decision: the same 5 realistic interview prompts
// (a CV plus a question) sent to MODEL_FREE and to 2–3 candidate Pro models through OpenRouter.
//
// Reports, per model: time to first token, total time, tokens, and cost per call — computed from the
// provider's own per-token prices (GET /api/v1/models) and cross-checked against the cost OpenRouter
// reports for the call. It does not choose a model: the owner does, from these numbers.
//
// The prompt is a faithful summary of the live answer rules (short, spoken, first person, lead with
// the answer, no invented facts), not the exact production prompt, which lives inside server.mjs.
// Reasoning is switched off, as for live answers.
//
// Usage:
//   OPENROUTER_API_KEY=... node tools/compare-models.mjs \
//     --models deepseek/deepseek-v4.1-flash,<candidate-1>,<candidate-2>[,<candidate-3>] \
//     [--runs 1] [--out results.json]
//
// The first model is the baseline (MODEL_FREE). Costs real money: about 5 × runs calls per model.

import { writeFileSync } from "node:fs";

const BASE = process.env.OPENROUTER_BASE ?? "https://openrouter.ai/api/v1";
const KEY = process.env.OPENROUTER_API_KEY ?? "";

function parseArguments(argv) {
  const options = { models: "", runs: 1, out: "", maxTokens: 400 };
  for (let i = 2; i < argv.length; i += 2) {
    const key = argv[i].replace(/^--/, "");
    if (!(key in options)) throw new Error(`unknown option --${key}`);
    options[key] = ["runs", "maxTokens"].includes(key) ? Number(argv[i + 1]) : argv[i + 1];
  }
  options.models = options.models.split(",").map((m) => m.trim()).filter(Boolean);
  return options;
}

const CV = `CV — Amira Haddad, Senior Backend Engineer
- 2021–now, Lumen Pay (fintech, 120 people): led the move of card payments from a monolith to 6 Go services on Kubernetes; p99 checkout latency 900 ms → 180 ms; on-call lead for a team of 5.
- 2018–2021, ShipFast (logistics): built the route-pricing API in Java/Spring; Kafka event pipeline processing 3M events/day; cut AWS cost 35% by moving batch jobs to spot instances.
- Incident: in March 2023 a bad database migration took checkout down for 47 minutes; ran the post-mortem, introduced expand/contract migrations and canary deploys.
- Skills: Go, Java, PostgreSQL, Kafka, Kubernetes, Terraform, Datadog. Mentored 4 engineers, 2 promoted.
- MSc Computer Science, TU Delft.`;

export const PROMPTS = [
  { id: "behavioural-failure", question: "Tell me about a time something you shipped broke production. What did you do?" },
  { id: "technical-depth", question: "How would you make a payment API idempotent?" },
  { id: "motivation", question: "Why do you want to leave Lumen Pay, and why us?" },
  { id: "numbers", question: "What's the biggest performance improvement you've delivered, and how did you measure it?" },
  { id: "tradeoff", question: "When would you not split a monolith into microservices?" },
];

const SYSTEM = [
  "You are a live interview copilot. The candidate reads your answer aloud while the interviewer waits.",
  "Answer in the first person as the candidate, in 40–80 spoken words.",
  "Lead with the answer in one sentence, then 2–3 short supporting points.",
  "Use only facts from the candidate's CV for anything about their experience; never invent employers, numbers or projects.",
  "General technical knowledge is fine. No headings, no Markdown tables, no preamble, never repeat the question.",
].join("\n");

const messagesFor = (prompt) => [
  { role: "system", content: SYSTEM },
  { role: "user", content: `CANDIDATE CV:\n${CV}\n\nINTERVIEWER'S QUESTION: ${prompt.question}` },
];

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

/** One streamed call. Returns timings, usage, OpenRouter's reported cost, and the answer text. */
async function call(model, prompt, maxTokens) {
  const started = performance.now();
  const response = await fetch(`${BASE}/chat/completions`, {
    method: "POST",
    headers: { authorization: `Bearer ${KEY}`, "content-type": "application/json", "x-title": "Neverblank model comparison" },
    body: JSON.stringify({
      model, messages: messagesFor(prompt), stream: true, max_tokens: maxTokens, temperature: 0.4,
      reasoning: { enabled: false }, usage: { include: true },
    }),
  });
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
  return { ok: true, firstTokenMs: firstToken, totalMs: performance.now() - started, usage, provider, text };
}

const median = (values) => {
  const sorted = values.filter((v) => Number.isFinite(v)).sort((a, b) => a - b);
  if (!sorted.length) return NaN;
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
};
const fmtMs = (v) => (Number.isFinite(v) ? `${Math.round(v)} ms` : "—");
const fmtUSD = (v) => (Number.isFinite(v) ? `$${v.toFixed(5)}` : "—");

async function main() {
  const options = parseArguments(process.argv);
  if (!KEY) throw new Error("OPENROUTER_API_KEY is not set");
  if (options.models.length < 2) throw new Error("--models needs the free model and at least one candidate");
  const priceTable = await prices(options.models);
  for (const [id, price] of Object.entries(priceTable)) if (!price) throw new Error(`${id} is not in OpenRouter's catalogue`);

  const results = [];
  for (const model of options.models) {
    for (let run = 0; run < options.runs; run += 1) {
      for (const prompt of PROMPTS) {
        process.stderr.write(`  ${model} · ${prompt.id} · run ${run + 1}… `);
        const outcome = await call(model, prompt, options.maxTokens);
        const price = priceTable[model];
        const computed = outcome.ok && outcome.usage
          ? outcome.usage.prompt_tokens * price.prompt + outcome.usage.completion_tokens * price.completion
          : NaN;
        results.push({ model, prompt: prompt.id, run: run + 1, ...outcome, computedCostUSD: computed, reportedCostUSD: outcome.usage?.cost ?? null });
        process.stderr.write(outcome.ok ? `${fmtMs(outcome.firstTokenMs)} / ${fmtMs(outcome.totalMs)}\n` : `FAILED ${outcome.error}\n`);
      }
    }
  }

  console.log("\n| Model | Price in / out (per 1M tokens) | Calls ok | First token (median) | Total (median) | Output tokens (median) | Cost per call (median, from prices) | Reported by OpenRouter (median) |");
  console.log("| --- | --- | --- | --- | --- | --- | --- | --- |");
  for (const model of options.models) {
    const rows = results.filter((r) => r.model === model);
    const ok = rows.filter((r) => r.ok);
    const price = priceTable[model];
    console.log(`| ${model}${model === options.models[0] ? " (free)" : ""} | $${(price.prompt * 1e6).toFixed(2)} / $${(price.completion * 1e6).toFixed(2)} | ${ok.length}/${rows.length} | ` +
      `${fmtMs(median(ok.map((r) => r.firstTokenMs)))} | ${fmtMs(median(ok.map((r) => r.totalMs)))} | ` +
      `${median(ok.map((r) => r.usage?.completion_tokens))} | ${fmtUSD(median(ok.map((r) => r.computedCostUSD)))} | ${fmtUSD(median(ok.map((r) => r.reportedCostUSD)))} |`);
  }
  console.log("\nPer 100 Pro calls a day (the default cap), per Pro user, worst case:");
  for (const model of options.models.slice(1)) {
    const cost = median(results.filter((r) => r.model === model && r.ok).map((r) => r.computedCostUSD));
    console.log(`  ${model}: ${fmtUSD(cost * 100)} per day`);
  }
  if (options.out) {
    writeFileSync(options.out, JSON.stringify({ at: new Date().toISOString(), prompts: PROMPTS, system: SYSTEM, prices: priceTable, results }, null, 2));
    console.log(`\nFull results, including every answer's text: ${options.out}`);
  }
}

main().catch((error) => {
  console.error(`compare-models: ${error.message}`);
  process.exit(1);
});
