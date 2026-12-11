# Decisions

Dated record of what was decided and why. Newer entries supersede older ones where they disagree.

## Origins (2026-09-15 / 16)

- **Forked from Prompter** (a voice-following teleprompter, now paused) at Prompter commit `8fcff26`,
  as a separate clone with its own remote. This repository was published with **fresh history** and
  without Prompter's device transcripts, recordings or capture-derived fixtures, which stay in the
  private clone `/Users/sidousan/Desktop/co-interview` (never pushed).
- **Internal names stay** (the target was renamed `neverblank` on 2026-10-11, below): the `prompter` target and module, `co-interview.xcodeproj`, the shared
  `Co-Interview` scheme and the `CoInterview.store` file. Renaming rewrites every project reference for
  no user-visible benefit.
- **Direction confirmed 2026-09-16:** an interview copilot on the iPhone that listens, detects
  questions and shows answers in the reused reader (voice-following scrolling and spoken-word styling
  kept). Prompter's pricing, daily limit and milestones were not inherited as requirements.
- **Engineering rules carried over:** test counts from `xcresulttool`; a clean build for load-bearing
  checks; claims say whether they are implemented, automatically verified or verified on a device; no
  secret in the repository; evidence under `docs/evidence/`, linked rather than pasted.

## 2026-09-17 — v2.5 interview screen: manual generation, waveform listening mark

The design concept v2.5 is now a working screen in `prompter/Interview/`. **This increment is
interface and demo data only.** It adds no provider call, no backend request, no microphone use and
no new network code of any kind.

### Detection and generation are separate actions

The single most important rule on this screen: **listening detects questions; only a tap writes an
answer.** `DemoInterviewFeed` plays a script that produces transcript lines and detected questions
and stops there. An answer exists only after `InterviewScreenModel.generate()`, which asks the feed
through `requestAnswer(requestID:question:isRegeneration:)`.

- Generate targets the question the user explicitly selected; with nothing selected it takes the
  most recent detected question that has no answer. The button *on a page* bypasses that rule and
  answers its own question, because a button on a page cannot mean anything else.
- One question keeps one identity. Generating its first answer does not duplicate it, and a feed
  that re-announces a question adds nothing.
- A second tap while a generation is running is ignored: one question never has two requests.
- Every exchange carries a `requestID`. A chunk, completion or failure whose request the model no
  longer knows — cancelled, superseded, or arriving after the session ended — is dropped. That is
  what stops a late event writing into the page being read.
- An answer that finishes on a page the user is not looking at raises a "Qn ready →" chip. It never
  changes the page.

### Owner corrections applied in this pass

- **The listening mark is a waveform, in red** (`WaveformShape`), not a dot and not a sparkle. The
  sparkle now means Generate and nothing else. There is no REC label and no timer anywhere.
- **The demo never implies the microphone is open**: during scripted playback the waveform is drawn
  in the muted tone, its VoiceOver label is "Demo playback", and the badge reads
  "Demo · scripted playback, microphone off" — or "Demo · simulated reading" while words are fading.
- The transcript shows **exactly two lines collapsed**; expanding reveals more of it plus the
  Context controls. Note and up to five thumbnails survive collapsing.
- `n/N` lives **inside the question bar**. There is no separate "Question 2/3" row. The denominator
  counts questions actually detected — never a planned demo count, which would be a promise about a
  live interview that nothing can keep.
- No Quick Take, no chips, no Speak-mode button.
- The floating toolbar stays compact: pause/resume, centred Generate sparkle, more menu. Page
  content reserves the toolbar's full height, so the last line of an answer and the Follow-ups link
  can always be scrolled clear of it.

### Structure that was kept rather than replaced

- **Tokens live in `InterviewTheme`, not in `Theme`.** v2.5 asks for `#F8F5EF` / `#2F6B5E`; `Theme`
  carries Prompter's inherited `#F7F4EF` / `#216A60` and paints the library, editor and
  teleprompter. Editing `Theme` would have repainted every inherited screen.
- **Reading is the inherited engine.** `Matching/` is untouched. Each completed answer gets its own
  `ReadingAlignment`, each page its own `ScrollOwnership`, and the text is rendered by
  `ScriptStyling.sentenceBlocks` through a palette bridge.
- **Prose and code keep their original order.** A code card that belongs between two paragraphs is
  rendered there, not collected at the end: `AnswerPageView` walks the blocks in order and pairs
  prose block *i* with paragraph *i* of the aligned text.
- **Code is excluded from alignment by construction.** `InterviewAnswer.proseText` never contains a
  `.code` block, so a code sample cannot be greyed out as if it had been spoken.
- **Simulated reading is demo-only**, starts only after an answer has finished arriving, is labelled
  while it runs, and is switchable off from `•••`. It is bound to the answer it started on, so a
  step left over from another page is dropped rather than applied.
- **Regenerate appends.** `answers` is append-only, the newest is shown with a muted
  "v2 · Generated just now", and the previous version is kept.
- `CopilotScreen` is superseded as the interface but **not deleted**: it is still the only screen
  wired to a provider, it carries a deprecation comment, and the start screen keeps it reachable
  under "Pipeline prototype — previous screen" with its existing honest readiness list. The
  OpenRouter/OpenAI backend work is untouched.

### Content

Every question, answer, code sample and follow-up in `DemoInterviewFeed` is invented development
text about an invented service. The Context screenshot uses placeholder thumbnails the app draws
itself, behind a debug-only launch argument — never anyone's photos. No real interview, candidate,
employer or document is represented.

## Answer quality (2026-09-20)

Five failures reported from the device, all traced to two decisions this section supersedes. The
real-provider before/after runs are in `docs/evidence/answer-quality/`.

### General knowledge is allowed; personal facts need evidence

**Superseded:** "every answer must come only from the uploaded documents."

The old rule was applied to all answers, so the product refused to explain a HashMap, a Java lambda
and a `main` method because no document mentioned them — and, told to stub a missing detail, wrote
`<add a specific example>` into an answer meant to be read aloud in a live interview.

The line is now drawn by **what the answer claims**, not by what happens to be in the passages:

- General questions — concepts, technologies, methods, comparisons, code — are answered from the
  model's own knowledge. No documents is the ordinary case, not a refusal.
- Claims about the speaker — experience, employers, projects, figures, outcomes — come only from
  supplied evidence, and are never invented, in any language. "Tell me about a time you…" with
  nothing supplied gets the general substance plus a one-sentence request for the example to use.
  *(Superseded for requested examples on 2026-09-27 — see "Live answers give an example, not a
  request for one" below.)*
- Placeholders are banned outright. Nothing goes into a ready-to-read answer that the speaker would
  have to notice and not say.
- Genuine ambiguity is asked about, never resolved by picking a plausible reading and answering it.

Document-only answering still exists, as an explicit opt-in (`answerMode: "documents"`), so the
capability is kept without being the default.

### The sample project is Demo-only

**Superseded:** "both modes answer from this sample."

`makeLiveFeed()` passed `SyntheticProjectFixture` into live sessions, so every live request carried a
fictional candidate's instructions and five invented passages, and answers were personalised to a
person who does not exist. Live now uses `LiveSessionContext`: real identity, no instructions, no
passages. Demo and the pipeline prototype keep the fixture. This is not document import; it is the
honest empty state that import will later fill.

### A transcript line is not a question

**Superseded:** answering whatever the newest transcript lines happened to say.

Speech arrives in whatever pieces the recogniser finalizes. "In Java" and "Of France" are not
questions — they continue one. The snapshot a tap takes now keeps the answered/new boundary
(`DiscussionSnapshot`): already-answered lines travel as **background** so a fragment has something
to attach to, and only **new input** can contribute a question, so a tap never re-answers the
session. No hardcoded phrases and no minimum-word filter: a short input is attached to its context,
never discarded.

### A remaining failure, left visible

"What's the difference between an ash map and ash map?" — both sides mis-transcribed to the same
words — still fails on the default `balanced` profile: the model asks the right clarifying question
and then answers an invented comparison anyway. Two six-run blocks on the same code and prompt gave
6 failures out of 6 and then 5 out of 6, so it is unreliable rather than deterministic — it passed
once in twelve recorded runs. The same prompt passed 6 out of 6 on the `smart` profile
(`deepseek/deepseek-v4.1-flash`), also a single block.

**The default was deliberately not changed**, and remains `balanced`
(`google/gemini-2.5-flash-lite`). Swapping models to make a failing case pass would have hidden the
finding; the evidence for both profiles is in `docs/evidence/answer-quality/` so the choice can be
made deliberately.

## Conversation context (2026-09-20)

Generation was answering transcript fragments rather than the discussion they belonged to: "Could
you explain the difference between Java and Java 8?" / "And Java 9." / "And Java 7." produced an
answer about one version, under a tab titled "And Java 7.". Traced end to end — snapshot, request
body, upstream payload — and recorded in `docs/evidence/context-handling/`.

### The client does not decide what is being asked

**Superseded:** `questionFromDiscussion`, which built one question string on the device by joining
the lines that looked interrogative.

Ordinary continuations are not interrogative. "And Java 9." has no question mark and no interrogative
opener, so it was discarded, and a three-way comparison left the phone as a question about Java 8.
Once the opening question had been answered it was worse: the subject sat in the background half,
which the heuristic consulted for at most one preceding line, so the request became "And Java 9. And
Java 7." — naming nothing.

Working out what is being asked needs the whole conversation, which the model has and a local string
heuristic never did. The client now reports what is new, what is behind it, what it has already
suggested, and what the speaker added; the prompt keeps those apart; the model resolves the request.

### Conversation memory is not generation eligibility

**Superseded:** treating "already answered" as a reason to leave speech out of the request.

They are different questions. *Eligibility* stops a second tap re-requesting the same speech and is
what prevents duplicates. *Memory* is what makes a fragment interpretable. Background is now sent in
full and is simply never re-requested. Duplicate prevention is unchanged and still keyed on utterance
identity and revision, not wording.

The snapshot is also independent of the transcript strip: collapsing or expanding it cannot change a
request, and a test asserts the two paths produce identical payloads.

### Length is a budget, not a line count

**Superseded:** the last-12-lines cut on the device, and a second one in the backend.

Both were silent, and twelve lines is a couple of minutes of conversation. A fact stated before that
was absent from the request that asked about it, with nothing on screen to say so.

The whole transcript is now sent, and length is checked once against the configured input window,
with room reserved for the answer and attachments. Over budget is an explicit 413 `context_limit`
carrying the estimate, the budget and the reserve — never a quietly shortened conversation. Token
counts are estimated from text length and the refusal says so. No compaction exists yet; this
increment makes the limit visible rather than pretending it is not there.

### The tab title is the model's interpretation, not the transcript's last line

**Superseded:** naming the entry with the string the client guessed.

The model now opens its reply with a `TITLE:` line, stripped before the reader sees it and reported
as its own event, so the tab reads "Compare Java 7, 8, and 9". Until it arrives the entry says
"Preparing answer…". **The transcript is never rewritten** — the speaker's own wording is the record
of what was said; only the tab label is interpreted.

### A factual error left visible, and why it is not fixed in the prompt

The context evaluation scores five dimensions separately — context coverage, answering the current
request, factual accuracy, displayed title, latency — because a case can pass four and fail one, and
a single verdict hides exactly that. Context coverage, request handling and titles are 8/8. **Factual
accuracy is 6/8.**

J1 and J2 both credit Java 9 with local-variable type inference. `var` is Java 10: JEP 286 records
`Release: 10`, and Oracle's *What's New in Java SE 9* lists only the small JEP 213 items. The error
repeats across both recorded runs, so it is systematic for this model on this question; the French
equivalent of the same case never makes the claim.

**Not fixed, deliberately.** Writing "`var` is Java 10" into `ANSWER_RULES` would hardcode one fact,
in one language, for one measured case, and would do nothing about the next wrong date — while making
the evaluation self-confirming. It is a property of the configured model, so it belongs in the
answer-quality ledger, not in the context fix. The default profile is unchanged (`balanced` /
`google/gemini-2.5-flash-lite`) for this increment; changing it to make a failing case pass would
again hide the finding rather than address it.

This is also why the two ledgers are kept apart: **software correctness** (does the whole discussion
reach the provider, labelled, with the right title) is deterministic and model-independent; **answer
quality** is not. The first is fixed and tested here. The second is measured and recorded.

## Generate diagnostics (2026-09-21)

Device testing needs a report, not a recollection. Debug-only tracing of every Generate tap, with an
explicit opt-in for capturing the conversation itself. See `docs/evidence/diagnostics/`.

### Observation is not participation

Diagnostics never change what is sent, shown or timed. No diagnostic value is read back into a
request; the correlation ids the backend echoes are two UUIDs and nothing else. A test asserts that
identical speech produces an identical payload with capture on and off, because a tracing feature
that alters the thing it traces is worse than no tracing. Recording failures are swallowed and
reported in the export rather than interrupting an interview, which cannot be repeated on request.

### The actual provider is never inferred from the requested one

When the gateway does not say what served a request, the report says `unknown`. A plausible guess in
a diagnostic is indistinguishable from a fact, and that is exactly what a report must not contain.

### Content capture is opt-in, per session, and never persists

Off by default, explained where it is switched on, and **reset to off at the start of every
session** — a capture enabled to chase one problem must not still be running during an interview that
matters. Credentials and image bytes are excluded on both sides: redaction runs at every entry point
that takes free text and again on export, and the backend redacts before it stores.

### The backend keeps as little as possible, for as short as possible

Nothing is kept unless the operator sets `COPILOT_DIAGNOSTICS=1` **and** the individual request asks.
Then it is the assembled provider messages only, in memory, bounded, expiring, and readable only
behind the same bearer token as every other route. No global transcript logging, nothing on disk,
and ngrok inspection stays off.

### The interview interface is unchanged

One item at the bottom of the existing ••• menu — "Mark a problem" — because that is the only thing
needed mid-interview. Switching capture on, exporting and clearing live in the existing Debug
surface. Reports are shared through the iOS share sheet and are never uploaded.

## Identity, signing and Jev in shadow (2026-09-24)

### The app is called Neverblank; the codebase keeps its names

The user-facing display name is **Neverblank** (website **neverblank.io**), set in both `Info.plist`
files together with the app name in the three permission prompts. The repository, scheme
(`Co-Interview`), targets, bundle identifier (`talk.cointerview`), local store, backend endpoint and
internal identifiers are **deliberately unchanged**: a broad rename is its own increment, not a side
effect of this one.

*Superseded 2026-09-29: the bundle identifier is now `io.neverblank.app` (see "Release 1.0–1.2").*

### Team `P9Q6984LRS`; `HKRALWACQ8` is retired

Every target signs with team **`P9Q6984LRS`** (Apple Developer Program). The previous team's
configuration was a mess and was replaced on purpose — **do not restore `HKRALWACQ8`, and do not use
it as a temporary override** to install over an old build. `talk.cointerview` was checked, not
assumed: it signs and provisions under the new team through Xcode's managed wildcard profile.

A copy installed under the old team cannot be upgraded in place: iOS refuses a different team's
application identifier (`MismatchedApplicationIdentifierEntitlement`, MIInstallerErrorDomain 64). The
only way onto the phone is to remove that copy, which deletes its data. So: the data container is
copied off first, the app is **never** uninstalled automatically, and removal is the owner's call.

### Jev runs in shadow; the existing detector decides

Jev is reached through **OpenRouter's Decisions API with the existing OpenRouter key** (TypeSafe sign-up
was unavailable; no TypeSafe account is used), pinned to `typesafe/jev-1.13-20260917`. It is evaluated as a **decision** model only — role of the newest speech, which earlier
question it belongs to, what an answer needs. It never writes text and never shortens an answer
request. It runs in shadow by default when a key exists, off when none does, and "active" can hand it
only named decision types, above a confidence floor, inside a deadline, with the detector as
fallback. Nothing is active. See [`AI_PIPELINE.md`](AI_PIPELINE.md) §15.

## Live answers and interview languages (2026-09-27)

### Live answers give an example, not a request for one

**Owner decision; supersedes the earlier rule that a requested example with no supplied evidence gets
a request for context.** During a live interview the answer has to be usable immediately. When the
interviewer asks for an example — a project, a difficult problem, a challenge, a conflict, a failure,
leadership, a technical problem solved — the answer is a complete first-person example, chosen in
this order:

1. supplied evidence (files, session note, speaker instructions), used exactly — employer names,
   dates, technologies, responsibilities and figures are never altered or contradicted;
2. what the candidate already said about themselves earlier in the interview;
3. otherwise a modest, plausible example that fits the role and topic.

The answer does not say the example is hypothetical, and never answers with "Could you provide a
specific project…" or "I need more context". Invented examples stay believable: no named well-known
employers or clients, no degrees, certifications or awards, no dates, no dramatic figures. A single
hard biographical fact — current employer, job title, a date, a degree, a salary — is still never
invented; that alone still gets the one-sentence request and `[needs: context]`.

Enforced in `backend/server.mjs` (`ANSWER_RULES`, "EXAMPLES THE INTERVIEWER ASKS FOR") and pinned by
`backend/test/contract-test.mjs` ("answer policy").

### Speech locale reservations are owned, not accumulated

Apple allows an app `AssetInventory.maximumReservedLocales` speech locales, and
`assetInstallationRequest` reserves implicitly. The app never released one, so after five languages
had been tried on the phone the next failed with "Too many allocated locales, 5 maximum".
`SpeechLocaleAssets` is now the one owner: it reuses an existing reservation, and at the maximum
releases the least recently used **inactive** locale (English kept preferentially) before reserving
another. A locale held by a running session is never released. The start screen shows "<Language>
speech model required — Download once to use <Language> interviews on this iPhone" with a Download
button and progress when the model is supported but missing, and says plainly when a language is not
supported on the device. There is no fallback to English.

### The question generated for is the question sent

The bottom Generate answers the newest speech. Lines that asked an earlier detected question belong to
that question's page and are never sent again as new input; answering a page marks its lines as
answered. A page's own Generate always sends that page's question.

### Interview review is a score

The post-interview review is **Score interview**: four criteria (relevance, clarity, structure,
examples) from 0 to 4 and an overall score, each with short evidence, from the lines the candidate
marked as theirs only. The narrative summary, topics, key points, practice questions and coaching prose
are no longer generated. Reviews saved before this still open.

## Live screen and answer language (2026-09-28)

### Pages are what the user asked for; the transcript is plain text

Owner decision after a device test in which "Um, but this is not what I'm asking" was underlined as a
question and became page Q2. A live interview no longer classifies speech into questions
(`CopilotSessionCoordinator.detectsQuestions = false`, set by `LiveInterviewFeed`), so a classifier
guess can never create, select or navigate to a page, and no classification request is sent. The
transcript is plain text: no underline, colour or tap target. Pages come only from Generate, which
snapshots the newest uncovered discussion; the page count is generated answers only. A page's
Regenerate answers from that page's own snapshot. Classification stays available to the demo, the
pipeline screen and the coordinator's tests; nothing in the live screen needed it (turns come from
`ConversationLog`, scoring from marked lines).

### The selected interview language is the answer language

Answers followed the speech's language, so Spanish (es-CL) interviews got English answers whenever the
question held English technical terms. The request now carries `answerLanguage` (full BCP-47, e.g.
`es-CL`), and the answer prompt names it (`ANSWER LANGUAGE: Spanish (Chile) [es-CL]`) as
authoritative for the answer and its title, whatever language the speech is in; only an explicit
request in the speech or note overrides it. Code, identifiers, API, framework and product names stay as
they are. zh-TW/zh-HK/zh-Hant answers use Traditional characters. Older app builds that send only
`language` get the same treatment from that field.

### Home screen

No mark, name or tagline above the controls, and an active subscription is shown in Settings (plan,
renewal, Manage subscription) rather than on the home screen. A free or expired user keeps the compact
trial entry, and the Settings gear shows a red "1" once per subscription state until the Subscription
section has been seen (stored in UserDefaults; the SwiftData store is unchanged).

## Release 1.0–1.2 (2026-09-29 → 10-01)

### Identity and products

Bundle id **`io.neverblank.app`** (replacing `talk.cointerview`), entitlement **`neverblank_pro`**,
products **`io.neverblank.pro.monthly`** and **`io.neverblank.pro.yearly`** in one subscription group,
offering `default`. Free allowance raised from 2 to **3 answers** on 2026-09-28. Current state:
[`BILLING.md`](BILLING.md).

### Billing mode belongs to the build configuration

Debug is the RevenueCat Test Store, Release is the App Store, chosen by key (`test_` / `appl_`) and
`BILLING_STORE_MODE` in the xcconfig files — never by code. A Release safety check fails any Release
build carrying a Test Store key, a development backend, a credential or a bundled config file. Because
the shared scheme's Run is Debug, a local **Neverblank (App Store billing)** scheme (Run = Release) is
the everyday way to install on the phone; Debug and the Test Store stay for tests.

### The paywall never sells the active plan, and never says "Renew"

The current plan is the offered product whose id equals the active entitlement's product id. While
Monthly is active Yearly is offered as **Upgrade to Yearly**; while Yearly is active the action is
**Manage subscription**. Without an active entitlement — never subscribed or expired — every plan is
sold as new with **Become Pro**; "Renew Pro" is gone from the app.

### CustomerInfo is always fetched, never read from cache

RevenueCat's cached CustomerInfo judges "active" against its fetch time, so after a Monthly → Yearly
change the cache kept showing Monthly as current. Every refresh now invalidates the cache and fetches
(launch, paywall open, foreground, around every purchase, after Apple's subscription sheet, at expiry).

### The Keychain identity outlives a reinstall — accepted

The installation credential and its `nb_…` RevenueCat id survive deleting the app. That is intended
(a reinstall keeps its purchases and free-answer count), with one consequence for testing: a fresh
billing state needs the Debug `-NeverblankResetAccess` switch, not a reinstall or a new Sandbox tester.
Production risk is limited to someone using the same un-erased phone with another Apple Account while
the first subscription is still active.

## Answers lead with a highlighted answer (2026-10-04)

The highlight now carries the answer (one phrase in the first sentence, key terms in the points) so it
can be said without reading the rest, and an answer never repeats the question before answering.
Light mode highlights in pale yellow like a marker pen; dark mode in the brand's aqua-mint with dark
text on it. Production's Flash-Lite follows the new rules only part of the time; DeepSeek V4.1 Flash
(`smart`) followed them every time at the same speed — switching is open. Details and measurements:
[`AI_PIPELINE.md`](AI_PIPELINE.md) §19.

## The app target is `neverblank` (2026-10-11)

The owner renamed the Xcode app target from `prompter` to `neverblank`, superseding "internal names
stay" above for the target: the app builds as `neverblank.app`, the Swift module is `neverblank`
(77 test files import it), and the test targets' host app follows. The `prompter/` source folders,
the `prompterTests` / `prompterUITests` targets, `co-interview.xcodeproj` and `CoInterview.store` keep
their names. Nothing persists the module name (no archived class names), so saved data is unaffected;
users see no change — the app is still Neverblank, `io.neverblank.app`.

## Highlight colour is a setting; blue by default (2026-10-11)

Settings › Answers › Highlight offers Blue (default), Yellow, Pink and Off, so readers who find a
marker distracting can turn it off and others can pick what reads best for them. Stored as a display
preference in UserDefaults; ships with the next app release (1.4 on `main`). Details: [`AI_PIPELINE.md`](AI_PIPELINE.md) §19.

## Launch screen: the logo on brand blue (2026-10-11)

Instead of a blank screen while the app starts, the launch screen shows the app icon's logo (120 pt,
cut to the icon's rounded shape) centred on the brand light blue `#BEEBDC`, in light and dark alike.
It is the Info.plist `UILaunchScreen` entry (both plists) pointing at the `LaunchLogo` image and
`LaunchBackground` colour assets; no storyboard. iOS caches launch screens, so a device may show the
old one until the app is reinstalled or the phone restarts.

## Interview screen: context and free-answer status (2026-10-12)

- **Context field:** no "Context" heading; a 3-line field (grows to 6) shows with the expanded
  transcript, with the files button and Add context beneath. The keyboard's Return key is an ordinary
  new line (owner's choice: notes can span lines); Add context adds. A tap or scroll anywhere outside,
  or a tap on the transcript chevron, puts the keyboard away, keeping the draft.
- **Added context lives in the transcript:** each addition is a green row after the speech that was
  newest when it was added, with its own Clear. The note stores additions separated by a blank line
  (`ContextState.separator`), so a multi-line addition is one entry; a note saved earlier reads as one.
  Positions are not saved: a reopened session shows its context at the top.
- **Transcript at the top:** the free-answer bar above it is gone. A free user sees "3 free answers
  left" (or "… used") with Upgrade in the empty answer area before the first question, and above the
  question card after; Upgrade reads "Upgrade to continue" after a blocked question.

## Code samples coloured by language (2026-10-13)

A code block keeps its fence's language (```java → `AnswerBlock.code(_, language: "java")`, saved with
the answer; older saved code has none) and the code card colours it with `CodeHighlighter`: keywords
purple, types mint, strings amber, numbers coral, calls light blue, comments grey, per language (Java,
Kotlin, Python, JavaScript/TypeScript, Swift, C/C++, C#, Go, Rust, SQL, shell, Ruby, PHP; anything else
gets a generic set). A scanner, not a parser, so a half-streamed block never breaks it. Ultra Contrast
stays plain white.

## Growth updates: 20 free drafts, review request, creator referrals, discount tag, session label (2026-12-07)

From the owner's update list. Details are in [`BILLING.md`](BILLING.md).

- **20 free drafts, once.** `FREE_ANSWERS` 3 → 20 (backend default and the app's fallback); the wording
  is "free drafts". The backend stays the authority, so a reinstall does not reset the count. A weekly
  refill of 3 exists behind `FREE_WEEKLY_REFILL`, **off**. Live only after the backend is deployed.
- **Review request** after 3 successful Generates, once per version, asked on Home and never over a
  live session; no pre-prompt, no reward.
- **Creator referrals** through InfluTo and RevenueCat attributes, off until the key is set.
- **Discount tag on the paywall.** The owner asked for a crossed-out price ("instead of $15"). What was
  built is the tag the store's prices support: Yearly crossed out against twelve Monthly payments, with
  "Save N%". A typed-in $15 was **not** added: Monthly has never sold at that price, and a reference
  price nobody was charged is the "invented discount" this paywall excludes — App Review and consumer
  pricing rules treat it as misleading. If Monthly's real price becomes higher, or an introductory
  offer is set up in App Store Connect, the tag can show that.
- **Session label:** Sales call, Interview (default) or Meeting, picked on Home above Start; it names
  a new session's header ("Live sales call") and nothing else. Stored in UserDefaults, not per session.

## Milestone bonus: 10 more drafts after the 3rd (2026-12-08)

The owner asked for extra credits in return for a 5-star review. Not built: Apple's guidelines forbid
rewarding or steering ratings, and the app cannot know whether anyone reviewed. Built instead: a
one-time **+10 drafts when the 3rd free draft has been used**, granted by the backend to every
installation that gets there, with a single thank-you line. The review request stays what it was — the
system sheet, on Home, after the session — and the two are never shown together or worded as linked.
A new user can therefore use 30 drafts before the paywall; check the cost per Generate against that.


## Release 1.5 Pro: navigator features, caps and spend protection (2026-12-11, 2026-12-12)

The owner's consolidated 1.5 brief **replaced** the Follow-up drill begun on 2026-12-10 (script-editor
follow-ups, notes, teleprompter prompts, SwiftData `followUps`). That work was dropped before release:
`backend/followups.mjs` and `/v1/followups/suggest` were removed, and **no SwiftData model changed**, so
there is no migration. Details in [`BILLING.md`](BILLING.md), "Release 1.5 Pro features".

- **Free is unchanged; everything new is Pro and server-checked.** Each feature has its own capability
  flag, off by default, so any one can be withdrawn from Fly without a release. The paywall lists a
  feature only while its flag is on.
- **Locked, never hidden.** Free users see the new chips and the Ask Next pill with a lock; a tap opens
  the paywall (`pro_feature`) and sends nothing.
- **Model names only from the environment.** `MODEL_FREE`, `MODEL_PRO`, `MODEL_BUDGET`. With `MODEL_PRO`
  unset, unknown to the registry or equal to the free model, Pro uses the free model and
  `smarter_model` is false. The model is chosen by the owner from the comparison numbers, not by the
  code.
- **Per interview, not per day only.** 100 Pro actions per interview per UTC day, a hidden 500 per
  installation, sub-limits and a burst limit. Hitting a cap never blocks plain Generate: it falls back to
  the free model with a quiet notice.
- **A spend breaker that protects Pro.** Soft: free Generate moves to the cheapest model. Hard: free
  drafts pause with a clear message; Pro keeps working. Off until a budget is set.
- **Question repair must not slow Generate (owner, 2026-12-11).** The offline matcher, which checks
  spellings only against the user's own CV, JD and notes (a mishearing repeats in the transcript, so the
  transcript is never a reference), answers at once when it is sure. Only an unsure match goes to the
  model, for at most 1 s; the app waits at most 1.2 s, then sends the question as heard. A model repair
  that adds a word found in none of the user's text is refused.
- **"Shorter" is not a second chip (owner, 2026-12-11).** The free "Make it shorter" chip already exists
  (answers over 70 words). There is no Pro duplicate; a Pro tap on it uses the smarter model, like every
  Pro Generate. "Go deeper" (more depth on the same topic) and "Where it's going" (catch up with the new
  topic) do different things, so both stay.
- **Fix answer and steer replace in place.** The new answer is a new version on the same page, selected,
  with Undo for 5 s; nothing is deleted. A failed or refused edit puts the page back as it was. The
  backend chooses each instruction from a fixed list; only *Wrong question* carries user text, and that
  text is the question.
- **Ask Next is grounded.** Each suggested question carries the exact transcript words it responds to; a
  suggestion whose quote is not found in the transcript is dropped. It appears after a natural pause, or
  sooner after an event word, with a minimum gap; visually only, never covering the answer.
- **Vocabulary hints and speakers.** The iOS 26.5 SDK supports `AnalysisContext.contextualStrings`
  (verified in its interface) and has no speaker-label API. Pro with "Hears it right" adds the session's
  CV/JD/notes terms to the on-device recognizer; the latest question is found from the text.
- **Web search and App Attest are documents, not code.** [`WEB_SEARCH.md`](WEB_SEARCH.md) fixes the
  interface (the route exists and answers `feature_off`); [`APP_ATTEST.md`](APP_ATTEST.md) says what
  attestation would add.
- **The start button follows the session type** (owner, 2026-12-11): "Start sales call", "Start
  interview", "Start meeting".

### Pro model comparison (2026-12-12)

`backend/tools/compare-models.mjs`, 5 requests per task, OpenRouter, one run, from the Mac (latency includes
the trip from here). Medians. Model names confirmed in OpenRouter's catalogue the same day. **No model
was chosen and `MODEL_PRO` was not set**: the owner decides.

| Model (price in / out per 1M) | Repair: total · cost | Fix answer: first token · total · cost | Ask Next: total · cost · grounded | Answer: first token · cost |
| --- | --- | --- | --- | --- |
| `deepseek/deepseek-v4.1-flash` — free today ($0.05 / $0.48) | 598 ms · $0.00004 | 819 ms · 1311 ms · $0.00006 | 1233 ms · $0.00007 · 15/15 | 692 ms · $0.00005 |
| `anthropic/claude-haiku-5.5` ($0.10 / $0.50) | 1010 ms · $0.00011 | 565 ms · 1289 ms · $0.00016 | 1579 ms · $0.00015 · 11/13 | 635 ms · $0.00013 |
| `deepseek/deepseek-v4-pro-0813` ($0.55 / $2.00) | 1611 ms · $0.00031 | 875 ms · 1434 ms · $0.00042 | 2314 ms · $0.00042 · 15/15 | 886 ms · $0.00037 |
| `anthropic/claude-sonnet-5.5` ($2.00 / $10.00), reasoning *minimal* | 1388 ms · $0.00227 | 699 ms · 1463 ms · $0.00290 | 2158 ms · $0.00298 · 15/15 | 748 ms · $0.00276 |

- Repair: all four gave the expected question 5/5 (after the matcher fix below). Only the free model and
  Haiku answered within repair's 1 s limit at the median; in production the matcher answers these five
  without any model call.
- Worst case for one Pro user at the 100-action cap, per day: free model ≈ $0.005, Haiku ≈ $0.013,
  DeepSeek V4 Pro ≈ $0.037, Sonnet ≈ $0.28.
- **Sonnet 5.5 refuses reasoning off** ("Reasoning is mandatory for this endpoint"); production sends
  reasoning off, so using it needs a backend change (minimal effort for that model) as well.
- **None of the three is in the backend's model registry** (`capabilities.mjs`). An unregistered
  `MODEL_PRO` is ignored (Pro falls back to the free model, `smarter_model` false), so the chosen model
  needs a registry entry, its tests and a deploy before `MODEL_PRO` is set.
- The comparison found a matcher bug: with "expand/contract" in a CV, "used Cubanity" became "expand",
  and the models then copied the mistake. Fixed in `repair.mjs` (an ordinary word at a span's edge is no
  longer swallowed into a one-word term; a model repair that drops a sure fix is refused), with tests.

### The Pro model: DeepSeek V4 Pro 0813, zero data retention (2026-12-12)

- **Owner's decision:** `MODEL_PRO=deepseek/deepseek-v4-pro-0813`, from the comparison above. Cheaper
  than Sonnet by about 7×, works with reasoning off, grounded every Ask Next question.
- **Registered with zero-retention routes only.** OpenRouter lists 18 routes for it; the registry keeps
  the 5 that are on OpenRouter's zero-data-retention list (`GET /api/v1/endpoints/zdr`) **and** enforce
  structured output: `deepinfra/fp8`, `coreweave/fp8`, `parasail/fp8`, `nebius/fp8`, `digitalocean`.
  Order on Fly: `deepinfra/fp8,coreweave/fp8,parasail/fp8`.
- **`MODEL_PRO_ZDR`, on by default.** Every Pro call sends `zdr: true` with `data_collection: "deny"`, so
  even OpenRouter's own fallback between routes stays within routes that neither train on nor keep the
  text. A Pro provider order with any other route is refused at start (`/health › tiers.pro_problem`)
  and Pro falls back to the free model, without advertising "Smarter answers". Free calls are not
  changed (they already send `data_collection: "deny"`).
- **Fallback for Pro is the free DeepSeek on Together** (zero retention), never Gemini, whose route has
  no zero-retention option.
- **Images.** The Pro model reads text only. A Pro Generate, Fix or steer that carries images is answered
  by the free model, which reads them (logged `model=pro_free:images`; no Pro action used for Generate).
- Checked live on 2026-12-12 with the exact Pro configuration: a structured repair call (1.6 s) and a
  streamed answer (first token 0.7 s) both succeeded; `tools/verify-routes.mjs` shows no difference for
  this model. It still reports 6 older differences on other models' unused routes (e.g. `deepseek` and
  `novita/fp8` no longer offered for the free model), none in a configured route order.
