// Follow-up drill: two likely follow-up questions for a prepared story. Pro only (release 1.5).
//
// The app sends the script the user wrote (its type, title and story) and gets back two short
// follow-up questions a listener would plausibly ask next. The user edits them, adds notes in their
// own words, and rehearses them on the teleprompter after the story. Nothing here is stored.
//
// Principles, enforced here rather than trusted to the model:
// - **Questions only.** No answers, no advice, no notes are generated: the notes are the user's own
//   ("Use details only you know").
// - **Exactly two**, each a single question, bounded in length, de-duplicated, never a copy of the
//   story's title.
// - **The story's language.** The questions are written in the language the app says the script is in.

export const FOLLOWUPS_VERSION = "followups-2026-12-10.1";
export const FOLLOWUP_COUNT = 2;
export const MAX_STORY_CHARS = 12_000;
const MAX_QUESTION_CHARS = 200;

export const SCRIPT_KINDS = {
  interview: "a job interview — the listener is the interviewer",
  sales: "a sales call — the listener is the prospect",
  meeting: "a work meeting — the listeners are colleagues or stakeholders",
};

export const FOLLOWUPS_SCHEMA = {
  type: "object",
  properties: {
    followups: {
      type: "array",
      items: { type: "string" },
    },
  },
  required: ["followups"],
  additionalProperties: false,
};

const clip = (value, max) => (typeof value === "string" ? value.slice(0, max) : "");

/** Validates and bounds the app's request. Returns `{ kind, title, story, language }` or throws a 400. */
export function followupsInput(body) {
  const story = clip(body?.story, MAX_STORY_CHARS + 1).trim();
  if (!story) throw Object.assign(new Error("story is required"), { statusCode: 400 });
  if (story.length > MAX_STORY_CHARS) throw Object.assign(new Error(`story is longer than ${MAX_STORY_CHARS} characters`), { statusCode: 413 });
  const kind = Object.hasOwn(SCRIPT_KINDS, body?.kind) ? body.kind : "interview";
  return {
    kind,
    title: clip(body?.title, 160).trim(),
    story,
    language: clip(body?.language, 35).trim() || "en",
  };
}

export function buildFollowupsMessages({ kind, title, story, language }) {
  const system = [
    `You help someone rehearse a prepared story for ${SCRIPT_KINDS[kind]}.`,
    `Return the ${FOLLOWUP_COUNT} follow-up questions the listener is most likely to ask right after hearing the story.`,
    "Each one is a single, natural, spoken question of at most 20 words, addressed to the speaker.",
    "Prefer questions that probe what the story leaves open: specific numbers, who did what, what went wrong, what the speaker would do differently, the result.",
    "The two questions must ask about different things. Do not repeat the story's own title as a question.",
    "Questions only: no answers, no advice, no commentary.",
    `Write the questions in the language with code "${language}".`,
  ].join("\n");
  const user = `TITLE: ${title || "(untitled)"}\nSTORY:\n${story}`;
  return [
    { role: "system", content: system },
    { role: "user", content: user },
  ];
}

const normalize = (text) => text.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();

/** Enforces the rules on the model's output: at most two distinct, bounded, single-line questions. */
export function finalizeFollowups(result, { title }) {
  const seen = new Set(title ? [normalize(title)] : []);
  const questions = [];
  for (const raw of Array.isArray(result?.followups) ? result.followups : []) {
    let question = clip(raw, 1_000).replace(/\s+/g, " ").replace(/^\s*(?:[-*•]|\d+[.)])\s*/, "").trim();
    if (!question) continue;
    if (question.length > MAX_QUESTION_CHARS) question = `${question.slice(0, MAX_QUESTION_CHARS - 1).trimEnd()}…`;
    const key = normalize(question);
    if (!key || seen.has(key)) continue;
    seen.add(key);
    questions.push(question);
    if (questions.length === FOLLOWUP_COUNT) break;
  }
  return { version: FOLLOWUPS_VERSION, followups: questions };
}

/** Development fake (COINTERVIEW_FAKE=1): deterministic, and visibly not a model's work. */
export function fakeFollowups({ title }) {
  return finalizeFollowups({
    followups: [
      `[fake] What was the measurable result of ${title || "this"}?`,
      "[fake] What would you do differently next time?",
    ],
  }, { title });
}
