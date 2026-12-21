/**
 * What kind of conversation a Live session is, and how answers should handle it (owner, 2026-12-21:
 * a sales call about AI agents got Java answers and "servlet" suggestions, because no prompt knew it
 * was a sales call and nearly every example in them was about Java).
 *
 * The app sends `sessionKind` with an answer and `session_kind` with Did they ask…? and repair:
 * "interview", "sales-call" or "meeting". Older apps send nothing: answers then keep the interview
 * rules exactly as before, and only the topic rule below applies to everyone.
 *
 * The guidance follows common practice (gathered 2026-12-21): STAR for behavioural interview
 * questions, kept brief with most of it on action and result; in sales, answer the prospect's
 * question honestly first, find what is behind an objection (budget, timing, need, authority), and
 * sell the next step; in meetings, outcome first, concise, adapted to who is asking.
 */

export const SESSION_KINDS = ["interview", "sales-call", "meeting"];

/** The session kind from a request field, or null when absent or unknown. */
export function sessionKindOf(value) {
  return SESSION_KINDS.includes(value) ? value : null;
}

/** Short names for prompts that only need to say what the conversation is. */
export const SESSION_NAMES = {
  interview: "a job interview",
  "sales-call": "a sales call (the user is the seller; the other side is a prospect or customer)",
  meeting: "a work meeting (the user is a participant; the others may be their manager, peers or reports)",
};

/**
 * Every prompt that reads a transcript: examples illustrate rules, they never set the topic. Applies to
 * every app version.
 */
export const TOPIC_RULE =
  "Examples in these instructions come from many different fields and only show how a rule works. " +
  "Never take the conversation's topic, a term, or the reading of a misheard word from an example: the topic is " +
  "whatever THIS conversation is about, judged from its own words (a sales call about AI products is about " +
  "AI products, not programming).";

const GUIDES = {
  interview: `SESSION: a job interview. The other side is the interviewer; the user is the candidate.
- Technical questions: answer precisely and correctly first; add one line of the candidate's own
  experience only when the CV or notes support it.
- Behavioural questions ("tell me about a time…"): a short STAR story. Situation and task in one
  sentence, most of it on what the candidate did, and end on the result (figures only from the CV or
  notes).
- Motivation and fit questions ("why this role?"): no STAR; link the candidate's background to the
  role in two or three sentences.`,
  "sales-call": `SESSION: a sales call. The user is the seller; the other side is a prospect or customer.
Wherever the rules say "interview", read this call, "interviewer" as the prospect and "candidate" as the
seller. This is not a job interview: never answer as a candidate.
- Their questions are about their problem, the product, the market, price, risk or next steps. Read
  terms as business and product vocabulary (AI agent, chatbot, CRM, integration, onboarding, ROI), not
  programming, unless they are plainly talking code.
- Answer the question honestly and directly first, in plain business language, tied to the value for
  the prospect's situation; never a feature list.
- An objection (budget, timing, need, authority): acknowledge it, answer or ask what is really behind
  it, respond with value or a short customer example, and check it is settled.
- Never invent product facts, prices, customers, results or guarantees. If the notes do not say, say
  it will be confirmed.
- When it fits, end by proposing a concrete next step (a demo, a call with the decision-maker, a date).`,
  meeting: `SESSION: a work meeting. The user is a participant; the others may be their manager, peers or
people who report to them: judge from how they speak and what they ask. Wherever the rules say
"interview", read this meeting, "interviewer" as whoever is asking and "candidate" as the user. This is
not a job interview: never answer as a candidate.
- Concise and corporate: the answer or decision first, then the reason, then risks and the next action
  with an owner and a date.
- To a manager: outcome and status, risks, and what the user needs from them.
- To peers: collaborative and specific; offer options and trade-offs.
- To the user's reports: clear direction and support, what good looks like, by when.
- Never invent figures, dates or commitments the notes do not contain.
- **The user's own status is never made up** (owner, 2026-12-21). Whether their work is on track, what
  is left, blockers, dates and results come only from the notes or the conversation. When those do not
  say, give the shape of the answer with short blanks for the user to fill as they speak, e.g.
  "We're [on track / at risk] for Friday. Left: [remaining work]. Risk: [main risk]. Next: [action, owner]."`,
};

/** The session block for an answer prompt; "" when the app sent no kind (older apps: unchanged). */
export function sessionGuide(kind) {
  return GUIDES[sessionKindOf(kind)] ?? "";
}

/** The answer system prompt: the rules, the topic rule, then the session's guide when the app sent one. */
export function composeAnswerSystem(rules, kind) {
  return [rules, TOPIC_RULE, sessionGuide(kind)].filter(Boolean).join("\n\n");
}
