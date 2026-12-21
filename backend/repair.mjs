// Question repair (Pro, release 1.5): fixes likely speech-recognition errors in the interviewer's last
// question before an answer is written — "Cubanity" → "Kubernetes" when the CV says Kubernetes.
//
// Two layers:
// 1. **A deterministic matcher** (this file). It compares every short span of the heard question with
//    terms and phrases from the session's own context (CV, job description, notes, recent transcript)
//    by how they *sound*, and proposes a replacement only when the match is close, starts with the
//    same sound, and the heard words are not ordinary words already. It never proposes a word that is
//    not in the context — so it cannot invent a fact. Close-but-not-sure matches are reported as
//    "unsure" and are not applied.
// 2. **The model** reads the question, the last 60–90 s of transcript, the context and the matcher's
//    candidates, and returns the repaired question. Its output is accepted only if every word it adds
//    appears in the context or transcript (`acceptRepair`); otherwise the matcher's result stands.
//
// Fix only likely mishearings. Never change what the question asks.

import { TOPIC_RULE } from "./sessions.mjs";

export const REPAIR_VERSION = "repair-2026-12-11.1";

const STOPWORDS = new Set((
  "a an the of to in on at for and or but is are was were be been am do does did with you your yours me my mine i it its " +
  "that this these those as by from about into over than then so if not no yes we our us they their them he she his her " +
  "what how why who when where which can could would should will shall may might must have has had tell"
).split(" "));
// Stopwords that may begin a heard span ("no sequel" → "NoSQL").
const LEADING_OK = new Set(["no"]);

/** Ordinary English words: a single one of these is never "repaired" on its own. */
const COMMON = new Set((
  "about above across act action add after again against age ago agree all allow almost alone along already also always among amount " +
  "another answer any anyone anything appear apply approach area argue around arrive ask asian back bad bank base basic bear beat " +
  "because become before begin behind believe best better between big bill bit black blood blue board body book both box boy break " +
  "bring brother budget build building business buy call camera campaign capital car care career carry case catch cause center " +
  "certain chance change character charge check child choice choose church citizen city civil claim class clear close coach code cold " +
  "collection college color come commercial common community company compare computer concern condition conference consider " +
  "consumer contain continue control cost country couple course court cover create crime cultural culture cup current customer cut " +
  "dark data database daughter day dead deal death debate decade decide decision deep defense degree describe design detail determine " +
  "develop developer development die difference different difficult dinner direction director discover discuss disease doctor dog door " +
  "down draw dream drive drop drug during each early east easy eat economic economy edge effect effort eight either election else " +
  "employee end energy enjoy enough enter entire environment environmental especially establish even evening event ever every " +
  "everybody everyone everything evidence exactly example executive exist expect experience expert explain eye face fact factor fail " +
  "fall family far fast father fear federal feel feeling few field fight figure fill film final finally financial find fine finger " +
  "finish fire firm first fish five floor fly focus follow food foot force foreign forget form former forward four free friend front " +
  "full fund future game garden gas general generation get girl give glass go goal good government great green ground group grow " +
  "growth guess gun guy hair half hand hang happen happy hard hardness harness head health hear heart heat heavy help here herself high " +
  "him himself history hit hold home hope hospital hot hotel hour house huge human hundred husband idea identify image imagine impact " +
  "important improve include including increase indeed indicate individual industry information inside instead institution interest " +
  "interesting international interview investment involve issue item itself job join just keep key kid kill kind kitchen know knowledge " +
  "land language large last late later laugh law lawyer lay lead leader learn least leave left leg legal less let letter level lie life " +
  "light like likely line list listen little live local long look lose loss lot love low machine magazine main maintain major majority " +
  "make man manage management manager many market marriage material matter maybe mean measure media medical meet meeting member memory " +
  "mention message method middle military million mind minute miss mission model modern moment money month more morning most mother " +
  "mouth move movement movie much music myself name nation national natural nature near nearly necessary need network never new news " +
  "newspaper next nice night none nor north note nothing notice now number occur off offer office officer official often oil ok old once " +
  "one only onto open operation opportunity option order organization other others out outside own owner page pain painting paper " +
  "parent part participant particular particularly partner party pass past patient pattern pay peace people per perform performance " +
  "perhaps period person personal phone physical pick picture piece place plan plant play player point police policy political " +
  "politics poor popular population position positive possible power practice prepare present president pressure pretty prevent price " +
  "private probably problem process produce product production professional professor program project property protect prove provide " +
  "public pull purpose push put quality question quickly quite race radio raise range rate rather reach read ready real reality realize " +
  "really reason receive recent recently recognize record red reduce reflect region relate relationship religious remain remember " +
  "remove report represent require research resource respond response responsibility rest result return reveal rich right rise risk " +
  "road rock role room rule run safe same save say scale scene school science scientist score sea season seat second section security " +
  "see seek seem sell send senior sense series serious serve service set seven several shake share shoot short shot shoulder show side " +
  "sign significant similar simple simply since sing single sister sit site situation six size skill skills small smile social society " +
  "soldier some somebody someone something sometimes son song soon sort sound source south southern space speak special specific speech " +
  "spend sport spring staff stage stand standard star start state statement station stay step still stock stop store story strategy " +
  "street strong structure student study stuff style subject success successful such suddenly suffer suggest summer support sure " +
  "surface system table take talk task tax teach teacher team technology television tell ten tend term test thank themselves theory " +
  "there therefore thing think third thought thousand threat three through throughout throw thus time today together tonight too tool " +
  "tools top total tough toward town trade traditional training travel treat treatment tree trial trip trouble true truth try turn tv " +
  "two type under understand unit until up upon use usually value various very victim view violence visit voice vote wait walk wall " +
  "want war watch water way weapon wear week weight well west western whatever while white whole whom whose wide wife win wind window " +
  "wish within without woman wonder word work worker world worry write writer wrong yard yeah year yet young yourself sequel"
).split(" "));

// ---------------------------------------------------------------------------------------------
// Phonetic key
// ---------------------------------------------------------------------------------------------

const VOWELS = new Set(["a", "e", "i", "o", "u", "y"]);

/** A rough sound key for one word: consonant skeleton, voicing merged, a leading vowel kept as "A". */
export function soundKey(word) {
  let w = word.toLowerCase().replace(/[^a-z0-9]/g, "");
  if (!w) return "";
  // An all-consonant acronym (SQL, AWS) is also said as a word; keep its letters.
  w = w
    .replace(/^kn/, "n").replace(/^wr/, "r").replace(/^ps/, "s")
    .replace(/ph/g, "f").replace(/ck/g, "k").replace(/sch/g, "sk").replace(/sh/g, "x").replace(/ch/g, "x")
    .replace(/th/g, "0").replace(/wh/g, "w").replace(/dg(?=[eiy])/g, "j").replace(/qu/g, "kw")
    .replace(/c(?=[eiy])/g, "s").replace(/c/g, "k").replace(/q/g, "k").replace(/x/g, (m, i, s) => (s[i] === "x" ? "x" : "ks"))
    .replace(/g(?=[eiy])/g, "j").replace(/z/g, "s").replace(/v/g, "f").replace(/w(?![aeiou])/g, "").replace(/gh/g, "")
    .replace(/(?<=[^aeiouy])h/g, "");
  let key = "";
  for (let i = 0; i < w.length; i += 1) {
    const ch = w[i];
    if (VOWELS.has(ch)) { if (i === 0) key += "A"; continue; }
    let mapped = ch;
    if (ch === "d") mapped = "t";
    else if (ch === "b") mapped = "p";
    else if (ch === "g") mapped = "k";
    else if (/[0-9]/.test(ch)) mapped = ch;
    mapped = mapped.toUpperCase();
    if (key.at(-1) !== mapped) key += mapped;
  }
  return key;
}

const CLASSES = [new Set(["S", "J", "X", "0"]), new Set(["T", "0"]), new Set(["K", "J"]), new Set(["F", "P"]), new Set(["M", "N"])];
const near = (a, b) => CLASSES.some((c) => c.has(a) && c.has(b));

const gapCost = (ch) => (ch === "T" || ch === "S" ? 0.5 : 1);

/** Edit distance with half-cost substitutions between similar sounds. */
function soundDistance(a, b) {
  const m = a.length, n = b.length;
  let prev = Array.from({ length: n + 1 }, (_, j) => j);
  for (let i = 1; i <= m; i += 1) {
    const cur = [i];
    for (let j = 1; j <= n; j += 1) {
      const sub = a[i - 1] === b[j - 1] ? 0 : near(a[i - 1], b[j - 1]) ? 0.5 : 1;
      // A swallowed "t" ("agent" → "asian") or a plural "s" costs half.
      cur[j] = Math.min(prev[j] + gapCost(a[i - 1]), cur[j - 1] + gapCost(b[j - 1]), prev[j - 1] + sub);
    }
    prev = cur;
  }
  return prev[n];
}

const phraseKey = (words) => words.map(soundKey).join("");

/** 0..1: how alike two word sequences sound. */
export function soundSimilarity(heardWords, termWords) {
  const a = phraseKey(heardWords), b = phraseKey(termWords);
  if (!a || !b) return 0;
  return 1 - soundDistance(a, b) / Math.max(a.length, b.length);
}

// ---------------------------------------------------------------------------------------------
// Vocabulary
// ---------------------------------------------------------------------------------------------

const tokenize = (text) => (String(text ?? "").match(/[\p{L}\p{N}][\p{L}\p{N}.+#'-]*/gu) ?? []).map((t) => t.replace(/[.'-]+$/, ""));
const norm = (s) => s.toLowerCase().replace(/[^\p{L}\p{N}+#]+/gu, " ").trim();

const distinctive = (word) =>
  /[A-Z].*[A-Z]/.test(word) || /\d/.test(word) || /[+#]/.test(word) || (/^[A-Z]/.test(word) && word.length > 1) || !COMMON.has(word.toLowerCase());

/**
 * Terms worth recognising, from context text: proper nouns, acronyms, technical tokens, and short
 * phrases (2–3 words) that do not begin or end on a stopword. Ordered by first appearance.
 * Exported for the app's vocabulary hints too (the app has its own copy of the single-term rule).
 */
export function extractTerms(text, { maxWords = 4000 } = {}) {
  const tokens = tokenize(text).slice(0, maxWords);
  const terms = new Map();
  const add = (words) => {
    const display = words.join(" ");
    const key = norm(display);
    if (key && !terms.has(key)) terms.set(key, words);
  };
  for (let i = 0; i < tokens.length; i += 1) {
    const word = tokens[i];
    if (!STOPWORDS.has(word.toLowerCase()) && word.length > 1 && distinctive(word)) add([word]);
    for (const size of [2, 3]) {
      const span = tokens.slice(i, i + size);
      if (span.length < size) continue;
      const first = span[0].toLowerCase(), last = span.at(-1).toLowerCase();
      if (STOPWORDS.has(first) || STOPWORDS.has(last)) continue;
      add(span);
    }
  }
  return [...terms.values()];
}

// ---------------------------------------------------------------------------------------------
// Matcher
// ---------------------------------------------------------------------------------------------

export const SURE = 0.7;
export const UNSURE = 0.6;

/**
 * Proposes repairs for a heard question against context text. Returns
 * `{ question, changes: [{ heard, fixed, score }], unsure: [{ heard, maybe, score }] }`.
 * Only `changes` are applied to `question`.
 */
export function matchRepairs(question, contextText) {
  const words = tokenize(question);
  const lowerQuestion = norm(question);
  const terms = extractTerms(contextText).filter((t) => !lowerQuestion.includes(norm(t.join(" "))));
  const contextNorm = ` ${norm(contextText)} `;
  const candidates = [];
  for (let i = 0; i < words.length; i += 1) {
    for (let size = 1; size <= 4 && i + size <= words.length; size += 1) {
      const span = words.slice(i, i + size);
      const first = span[0].toLowerCase(), last = span.at(-1).toLowerCase();
      if ((STOPWORDS.has(first) && !LEADING_OK.has(first)) || STOPWORDS.has(last)) continue;
      // Words already said correctly are not mishearings.
      if (contextNorm.includes(` ${norm(span.join(" "))} `)) continue;
      const allCommon = span.every((w) => COMMON.has(w.toLowerCase()) || STOPWORDS.has(w.toLowerCase()));
      const heardKey = phraseKey(span);
      if (heardKey.length < 3 || (size === 1 && heardKey.length < 4)) continue;
      for (const term of terms) {
        const termKey = phraseKey(term);
        if (termKey.length < 3 || heardKey[0] !== termKey[0] && !near(heardKey[0], termKey[0])) continue;
        // A single ordinary word ("scale") is never turned into something else on its own.
        if (size === 1 && allCommon) continue;
        // Ordinary words become a context phrase only when the phrase is a phrase too.
        if (allCommon && term.length < 2 && !/[A-Z]{2}/.test(term.join(""))) continue;
        // An ordinary word at the edge of a longer span is never swallowed into a one-word term:
        // "used Cubanity" must not become "expand" when "Cubanity" alone is "Kubernetes" (2026-12-12,
        // found by the model comparison with a CV containing "expand/contract").
        if (size > 1 && term.length === 1 && (COMMON.has(first) || COMMON.has(last) || STOPWORDS.has(first) || STOPWORDS.has(last))) continue;
        const score = soundSimilarity(span, term);
        if (score >= UNSURE) candidates.push({ start: i, end: i + size, span, term, score, allCommon });
      }
    }
  }
  // Sure matches first. Among them a longer heard span wins only when its term is a phrase too ("scale
  // and the tool" → "skills and tools" over "scale" alone); otherwise the better score wins.
  const isSure = (c) => c.score >= (c.allCommon ? SURE + 0.04 : SURE);
  const phraseLength = (c) => (c.term.length >= 2 ? c.end - c.start : 0);
  candidates.sort((a, b) => Number(isSure(b)) - Number(isSure(a)) || (isSure(a) && isSure(b) ? phraseLength(b) - phraseLength(a) : 0) || b.score - a.score);
  const taken = new Array(words.length).fill(false);
  const changes = [], unsure = [];
  for (const c of candidates) {
    if (taken.slice(c.start, c.end).some(Boolean)) continue;
    // Ordinary words need a closer match than unusual ones before they are replaced.
    const sure = isSure(c);
    for (let k = c.start; k < c.end; k += 1) taken[k] = true;
    (sure ? changes : unsure).push(c);
  }
  // Rebuild the question with the sure replacements, keeping everything else exactly as heard.
  let repaired = question;
  for (const c of [...changes].sort((a, b) => b.start - a.start)) {
    const pattern = new RegExp(c.span.map(escape).join("[^\\p{L}\\p{N}]+"), "iu");
    repaired = repaired.replace(pattern, c.term.join(" "));
  }
  return {
    question: repaired,
    changes: changes.map((c) => ({ heard: c.span.join(" "), fixed: c.term.join(" "), score: round(c.score) })),
    unsure: unsure.map((c) => ({ heard: c.span.join(" "), maybe: c.term.join(" "), score: round(c.score) })),
  };
}

const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const round = (n) => Math.round(n * 100) / 100;

// ---------------------------------------------------------------------------------------------
// The model layer
// ---------------------------------------------------------------------------------------------

export const MAX_QUESTION_CHARS = 1_000;
export const MAX_TRANSCRIPT_CHARS = 12_000;
export const MAX_CONTEXT_CHARS = 20_000;

export const REPAIR_SCHEMA = {
  type: "object",
  properties: {
    question: { type: "string" },
    changed: { type: "boolean" },
    unsure: { type: "boolean" },
  },
  required: ["question", "changed", "unsure"],
  additionalProperties: false,
};

export const SESSION_KINDS = { "sales-call": "a sales call", interview: "a job interview", meeting: "a work meeting" };

export function buildRepairMessages({ question, transcript, context, sessionKind, matched, suspects = [] }) {
  const hints = matched.changes.length || matched.unsure.length
    ? [...matched.changes.map((c) => `- "${c.heard}" probably is "${c.fixed}"`), ...matched.unsure.map((c) => `- "${c.heard}" might be "${c.maybe}" (unsure)`)].join("\n")
    : "(none)";
  const system = [
    `You correct speech-recognition errors in the last question asked in ${SESSION_KINDS[sessionKind] ?? "a conversation"}.`,
    TOPIC_RULE,
    "Fix only words that were likely misheard: names, products, technologies and phrases that sound like something in the CONTEXT or TRANSCRIPT.",
    "Never change what the question asks. Never add facts, names or numbers that are not in the CONTEXT or TRANSCRIPT.",
    "If nothing looks misheard, return the question exactly as heard with changed=false.",
    "If you suspect a mishearing but cannot tell what was meant, keep the heard words and set unsure=true.",
    "SUSPECT WORDS are words the speech recogniser itself was unsure of. Replace one only when it is implausible in this",
    "conversation's topic, with the term it most likely was (in a Java interview \"where is the price system saved?\" is",
    "\"where is the file system saved?\"; in a sales call about AI products \"an agent or a cellpot\" is \"an agent or a chatbot\"). A suspect word that makes sense stays. Change nothing else in the question.",
    "Return only the repaired question, in the language it was asked.",
  ].join("\n");
  const user = [
    `HEARD QUESTION: ${question}`,
    `SOUND-ALIKE CANDIDATES (from an automatic matcher; use them only if they make sense):\n${hints}`,
    `SUSPECT WORDS (low recognition confidence): ${suspects.length ? suspects.join(", ") : "(none)"}`,
    `TRANSCRIPT (last 60–90 seconds, oldest first):\n${transcript || "(none)"}`,
    `CONTEXT (the candidate's CV, the job description and notes):\n${context || "(none)"}`,
  ].join("\n\n");
  return [{ role: "system", content: system }, { role: "user", content: user }];
}

/**
 * Accepts the model's repair only if every word it added is already in the context, the transcript or
 * the heard question — the guarantee against invented facts. Otherwise the matcher's result stands.
 */
export function acceptRepair(modelResult, { question, transcript, context, matched, suspects = [] }) {
  const fallback = { question: matched.question, changed: matched.changes.length > 0, unsure: matched.unsure.length > 0, source: "matcher" };
  const proposed = typeof modelResult?.question === "string" ? modelResult.question.replace(/\s+/g, " ").trim().slice(0, MAX_QUESTION_CHARS) : "";
  if (!proposed) return fallback;
  const known = new Set(tokenize(`${question} ${transcript} ${context}`).map((w) => w.toLowerCase()));
  const added = tokenize(proposed).filter((w) => !known.has(w.toLowerCase()));
  // A word nobody said is allowed only in place of a suspect word (2026-12-17: "price" → "file"):
  // at most two per suspect, and every heard word the repair removed must be a suspect.
  const suspectSet = new Set(suspects.map((w) => w.toLowerCase()));
  const kept = new Set(tokenize(proposed).map((w) => w.toLowerCase()));
  const removed = tokenize(question).map((w) => w.toLowerCase()).filter((w) => !kept.has(w));
  const replacesSuspects = suspectSet.size > 0 && removed.length > 0 && removed.every((w) => suspectSet.has(w)) && added.length <= 2 * removed.length;
  if (added.length && !replacesSuspects) return { ...fallback, rejected_words: added.slice(0, 5) };
  // The model may refine what the matcher was unsure about, never undo what it was sure of: a model
  // repair that drops a sure fix ("Kubernetes") is refused and the matcher's question stands.
  const proposedNorm = ` ${norm(proposed)} `;
  const dropped = matched.changes.filter((c) => !proposedNorm.includes(` ${norm(c.fixed)} `));
  if (dropped.length) return { ...fallback, dropped_fixes: dropped.map((c) => c.fixed).slice(0, 5) };
  const changed = norm(proposed) !== norm(question);
  return { question: changed ? proposed : question, changed, unsure: Boolean(modelResult.unsure) || (!changed && matched.unsure.length > 0), source: "model" };
}

/** Validates and bounds a repair request. Throws 400 / 413. */
export function repairInput(body) {
  const fail = (status, message) => { throw Object.assign(new Error(message), { statusCode: status }); };
  const question = typeof body?.question === "string" ? body.question.trim() : "";
  if (!question) fail(400, "question is required");
  const transcript = typeof body?.transcript === "string" ? body.transcript : "";
  const context = typeof body?.context === "string" ? body.context : "";
  if (question.length > MAX_QUESTION_CHARS) fail(413, `question is longer than ${MAX_QUESTION_CHARS} characters`);
  if (transcript.length > MAX_TRANSCRIPT_CHARS) fail(413, `transcript is longer than ${MAX_TRANSCRIPT_CHARS} characters`);
  if (context.length > MAX_CONTEXT_CHARS) fail(413, `context is longer than ${MAX_CONTEXT_CHARS} characters`);
  // Words the recogniser was unsure of (2026-12-17); bounded, and only words of the question.
  const heard = new Set(tokenize(question).map((w) => w.toLowerCase()));
  const suspects = (Array.isArray(body?.suspects) ? body.suspects : [])
    .filter((w) => typeof w === "string").map((w) => w.trim().toLowerCase()).filter((w) => w && w.length <= 40 && heard.has(w)).slice(0, 5);
  return { question, transcript, context, suspects, sessionKind: Object.hasOwn(SESSION_KINDS, body?.session_kind) ? body.session_kind : "interview" };
}
