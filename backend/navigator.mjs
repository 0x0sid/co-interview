// Navigator (Pro, release 1.5): the requests behind Fix answer, Steer, Ask Next and the web-search
// interface. Question repair lives in repair.mjs.
//
// - **Fix answer** and **Steer** rewrite an answer the user is looking at. The app sends the same
//   request it sends for Generate (CV, notes, conversation) plus a `mode`; the server — not the client —
//   chooses the instruction, from a fixed list, so no free text from the app reaches the prompt as an
//   instruction. Only "Wrong question" carries user-edited text: the question itself.
// - **Ask Next** (`/v1/navigator/suggest`, which replaced `/v1/followups/suggest`) reads the recent
//   transcript and returns at most one cue — Vague, Objection, Budget or New topic — and up to three
//   short questions the *user* could ask, each with the exact transcript words it is based on. A
//   "based on" quote not found in the transcript is dropped, and so is its question.
// - **Web search** is an interface only in this release (docs/WEB_SEARCH.md).

export const NAVIGATOR_VERSION = "navigator-2026-12-11.1";

export const MAX_TRANSCRIPT_CHARS = 12_000;
export const MAX_CONTEXT_CHARS = 20_000;
export const MAX_ANSWER_CHARS = 6_000;
export const MAX_QUESTION_CHARS = 1_000;

const fail = (status, message) => { throw Object.assign(new Error(message), { statusCode: status }); };
const str = (value) => (typeof value === "string" ? value : "");

// ---------------------------------------------------------------------------------------------
// Fix answer and Steer: fixed instructions, chosen by the server
// ---------------------------------------------------------------------------------------------

const RECENT = "Use only what was said in the last 60–90 seconds of CONVERSATION to decide what is being discussed now.";

export const FIX_MODES = {
  // The user corrected the heard question; it is answered as a new question (see `applyFix`).
  wrong_question: null,
  moved_on: `The discussion has moved on since this answer was written. Write a new answer to what is being discussed now. ${RECENT} Ignore older topics.`,
};

export const FIX_DETAILS = {
  too_generic: "The answer is too generic. Rewrite it with concrete specifics taken only from the candidate's CV, SESSION NOTE and PASSAGES. If they contain nothing specific for this, keep it general rather than invent anything.",
  wrong_fact: "The answer states something about the candidate that is wrong. Rewrite it using only facts that appear in the candidate's CV, SESSION NOTE and PASSAGES; remove any claim about the candidate that they do not support. Never invent employers, numbers, dates or projects.",
  wrong_tone: "The tone is wrong for this conversation. Keep the same facts and rewrite it in a natural, confident, spoken tone that suits the setting. Add no new facts.",
};

export const STEER_DIRECTIONS = {
  where_going: `Adapt this answer to where the conversation is going. ${RECENT} Keep what still fits; drop what no longer does. Add no facts about the candidate that are not in the CV, SESSION NOTE or PASSAGES.`,
  shorter: "Make this answer shorter: about half the length, the same point first, nothing new added.",
};

/**
 * Validates a Fix answer request and turns it into an answer request: returns the body to stream.
 * `body` is the app's ordinary answer request plus `fix: { mode, detail?, question? }` and the answer
 * being fixed (`actionParentQuestion`, `actionParentAnswer`).
 */
export function applyFix(body) {
  const fix = body?.fix ?? {};
  if (!Object.hasOwn(FIX_MODES, fix.mode) && fix.mode !== "wrong_detail") fail(400, "fix.mode must be wrong_question, moved_on or wrong_detail");
  checkAnswerSizes(body);
  const out = { ...body };
  delete out.fix;
  if (fix.mode === "wrong_question") {
    const question = str(fix.question).trim();
    if (!question) fail(400, "fix.question is required for wrong_question");
    if (question.length > MAX_QUESTION_CHARS) fail(413, `fix.question is longer than ${MAX_QUESTION_CHARS} characters`);
    // Answered as if this had been heard: the corrected question is the thing to answer now.
    out.question = question;
    out.newInput = [question];
    out.lastNewInputIsProvisional = false;
    delete out.requestedAction;
    return out;
  }
  requireParent(body);
  out.requestedAction = fix.mode === "moved_on"
    ? FIX_MODES.moved_on
    : FIX_DETAILS[fix.detail] ?? fail(400, "fix.detail must be too_generic, wrong_fact or wrong_tone");
  return out;
}

/** Validates a Steer request and turns it into an answer request with the server's instruction. */
export function applySteer(body) {
  const direction = body?.steer?.direction;
  if (!Object.hasOwn(STEER_DIRECTIONS, direction)) fail(400, "steer.direction must be where_going or shorter");
  checkAnswerSizes(body);
  requireParent(body);
  const out = { ...body, requestedAction: STEER_DIRECTIONS[direction] };
  delete out.steer;
  if (direction === "shorter") out.targetWordRange = [15, 40];
  return out;
}

function requireParent(body) {
  if (!str(body?.actionParentAnswer).trim()) fail(400, "actionParentAnswer (the answer being changed) is required");
}

/** Size limits on the transcript and context fields of an answer-shaped request: 413 beyond them. */
export function checkAnswerSizes(body) {
  const total = (list) => (Array.isArray(list) ? list.reduce((n, line) => n + str(line).length, 0) : 0);
  if (str(body?.question).length > MAX_QUESTION_CHARS * 4) fail(413, "question is too long");
  if (str(body?.actionParentAnswer).length > MAX_ANSWER_CHARS) fail(413, `the answer is longer than ${MAX_ANSWER_CHARS} characters`);
  if (total(body?.newInput) > MAX_TRANSCRIPT_CHARS) fail(413, `new speech is longer than ${MAX_TRANSCRIPT_CHARS} characters`);
  if (str(body?.projectInstructions).length + str(body?.extraContext).length > MAX_CONTEXT_CHARS) fail(413, `context is longer than ${MAX_CONTEXT_CHARS} characters`);
}

// ---------------------------------------------------------------------------------------------
// Ask Next
// ---------------------------------------------------------------------------------------------

export const ASK_NEXT_TAGS = ["vague", "objection", "budget", "new_topic"];
const MAX_QUESTION_WORDS = 12;

export const ASK_NEXT_SCHEMA = {
  type: "object",
  properties: {
    tag: { type: "string", enum: ["none", ...ASK_NEXT_TAGS] },
    cue: { type: "string" },
    questions: {
      type: "array",
      items: {
        type: "object",
        properties: { text: { type: "string" }, based_on: { type: "string" } },
        required: ["text", "based_on"],
        additionalProperties: false,
      },
    },
  },
  required: ["tag", "cue", "questions"],
  additionalProperties: false,
};

const SESSION_SETTINGS = {
  "sales-call": "a sales call; the user is the seller, the other side is the prospect",
  interview: "a job interview; the user is the candidate, the other side is the interviewer",
  meeting: "a work meeting; the user is one of the participants",
};

/** Validates an Ask Next request: `{ transcript, context?, session_kind?, interview_id? }`. */
export function askNextInput(body) {
  const transcript = str(body?.transcript).trim();
  if (!transcript) fail(400, "transcript is required");
  if (transcript.length > MAX_TRANSCRIPT_CHARS) fail(413, `transcript is longer than ${MAX_TRANSCRIPT_CHARS} characters`);
  const context = str(body?.context);
  if (context.length > MAX_CONTEXT_CHARS) fail(413, `context is longer than ${MAX_CONTEXT_CHARS} characters`);
  const sessionKind = Object.hasOwn(SESSION_SETTINGS, body?.session_kind) ? body.session_kind : "interview";
  return { transcript, context, sessionKind };
}

export function buildAskNextMessages({ transcript, context, sessionKind }) {
  const system = [
    `You help someone in ${SESSION_SETTINGS[sessionKind]}. You suggest what THEY could ask the other side next.`,
    "Look at the latest part of the TRANSCRIPT. Set tag to: vague (the other side was vague or non-committal), objection (they raised a concern or pushback), budget (money, price or budget came up), new_topic (they moved to a new subject), or none (nothing worth a prompt).",
    "cue: one short phrase (at most 6 words) naming what happened, e.g. \"They were vague on timing\". Empty when tag is none.",
    `questions: up to 3 short, natural questions the user could ask next, each at most ${MAX_QUESTION_WORDS} words, empty when tag is none.`,
    "based_on: for each question, copy the exact words from the TRANSCRIPT (3–12 words) that it responds to. Copy them exactly; do not paraphrase.",
    "Never invent facts about either side. Use the CONTEXT only to make the questions relevant.",
  ].join("\n");
  const user = `TRANSCRIPT (recent, oldest first):\n${transcript}\n\nCONTEXT (the user's CV, job description or notes):\n${context || "(none)"}`;
  return [{ role: "system", content: system }, { role: "user", content: user }];
}

const normalize = (text) => text.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();

/** Enforces the rules on the model's output. */
export function finalizeAskNext(result, { transcript }) {
  const tag = ASK_NEXT_TAGS.includes(result?.tag) ? result.tag : null;
  if (!tag) return { version: NAVIGATOR_VERSION, tag: null, cue: null, questions: [] };
  const haystack = ` ${normalize(transcript)} `;
  const seen = new Set();
  const questions = [];
  for (const item of Array.isArray(result?.questions) ? result.questions : []) {
    const text = str(item?.text).replace(/\s+/g, " ").trim();
    const basedOn = str(item?.based_on).replace(/\s+/g, " ").trim().replace(/^["“]|["”]$/g, "");
    if (!text || !basedOn) continue;
    if (text.split(" ").length > MAX_QUESTION_WORDS) continue;
    if (!haystack.includes(` ${normalize(basedOn)} `)) continue;      // not the exact words: dropped
    const key = normalize(text);
    if (seen.has(key)) continue;
    seen.add(key);
    questions.push({ text, based_on: basedOn });
    if (questions.length === 3) break;
  }
  const cue = str(result?.cue).replace(/\s+/g, " ").trim().split(" ").slice(0, 6).join(" ");
  if (!questions.length) return { version: NAVIGATOR_VERSION, tag: null, cue: null, questions: [] };
  return { version: NAVIGATOR_VERSION, tag, cue: cue || null, questions };
}

/** Development fake: deterministic, visibly not a model, and quoting the transcript's last words. */
export function fakeAskNext({ transcript }) {
  const words = transcript.replace(/\s+/g, " ").trim().split(" ");
  const quote = words.slice(-4).join(" ").replace(/[.?!,]+$/, "");
  return finalizeAskNext({ tag: "vague", cue: "[fake] They were vague", questions: [{ text: "[fake] Could you say more about that?", based_on: quote }] }, { transcript });
}

// ---------------------------------------------------------------------------------------------
// Web search (interface only)
// ---------------------------------------------------------------------------------------------

export const SEARCH_MAX_QUERY_CHARS = 300;
export const SEARCH_MAX_KEYWORDS = 8;

/** Validates the search request shape documented in docs/WEB_SEARCH.md. Only the question and keywords. */
export function searchInput(body) {
  const query = str(body?.query).trim();
  if (!query) fail(400, "query is required");
  if (query.length > SEARCH_MAX_QUERY_CHARS) fail(413, `query is longer than ${SEARCH_MAX_QUERY_CHARS} characters`);
  const keywords = Array.isArray(body?.keywords) ? body.keywords.map(str).map((k) => k.trim()).filter(Boolean) : [];
  if (keywords.length > SEARCH_MAX_KEYWORDS || keywords.some((k) => k.length > 60)) fail(413, "too many or too long keywords");
  return { query, keywords };
}
