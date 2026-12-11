# App Review notes

Pasted into App Store Connect › App Review Information › Notes. Fill the bracketed items there; never
commit the Sandbox password. Last submitted with **1.2 (1)**, 2026-10-01.

---

Neverblank is a real-time interview assistant. While Live is on, it transcribes the conversation on the
device and, when the user taps Generate, suggests an answer they can read.

**How to review the paid features**

- Every new install includes **20 free drafts** (AI answers) in total (not a subscription trial, nothing is
  charged, they do not renew).
- After the third answered question, 10 more free drafts are added automatically, once per install.
  Nothing is asked of the user for them.
- Tap **Start interview**, accept the one-time AI-processing consent, and allow the microphone and speech
  recognition. Ask a question aloud (for example "How would you design a rate limiter?") and tap the
  **Generate** button (the sparkle at the bottom). Repeat with new questions.
- When the free drafts are used, each new question opens the subscription screen (an inline "Upgrade"
  is shown too). Use the Sandbox account below to subscribe to **Neverblank Pro Monthly**
  or **Yearly**; answers then continue in the same interview, including the one that was waiting.
- While subscribed, the subscription screen marks the current plan, offers Monthly → Yearly as an
  upgrade, and otherwise links to Apple's subscription management.
- Restore Purchases, Terms of Use, Privacy Policy and Support are on the subscription screen and under
  Settings › Subscription.

**Sandbox account:** [email] / [password]

**Data and AI processing**

- Audio is not recorded or uploaded; speech recognition runs on the device.
- When the user taps Generate, the transcript text, their note and excerpts of files they attached are
  sent to Neverblank's backend, which uses a third-party AI model provider to write the answer. The app
  asks for consent before the first Live interview (Guideline 5.1.2(i)).
- No advertising, no tracking.

**Contact:** [name, email, phone]

---

## Release 1.5 (3): additions to the notes (2026-12-12)

The notes above are unchanged for everything that was already there. Add the following for 1.5; it
describes features that are **on only when the backend's flags are on**. Before submitting, check
`GET /v1/access` on the production backend and leave out any item whose capability is `false`: the app
hides those rows on the paywall and shows nothing for them, so a reviewer would not find them.

**Start button.** The button on Home follows the session type picked above it: **Start interview**,
**Start sales call** or **Start meeting**. All three open the same Live session.

**Neverblank Pro features (1.5).** With the Sandbox subscription active:

- **Fix answer**: the first chip under a finished answer. It offers three fixes: *Wrong question* (edit
  the heard question, then answer it), *Discussion moved on*, and *Wrong detail* (too generic / wrong
  fact about me / wrong tone). The answer is replaced in place, and **Undo** appears for about five
  seconds.
- **Where it's going**: a chip after the existing ones; it adapts the answer to the last minute or so of
  conversation.
- **Ask Next**: a slim pill above the Generate button, after a pause in the conversation, with up to
  three questions the user could ask; each shows the words it is based on. Tap to open, pin, or swipe it
  away.
- **Hears it right**: before Generate, a misheard technical term in the question is corrected from the
  user's own notes (for example "Cubanity" → "Kubernetes"). Silent; the answer shows the corrected
  question as its title.
- **Smarter answers**: Pro answers use a larger model.

Without Pro these controls are shown with a lock, and a tap opens the subscription screen. Nothing new
uses a free draft, and the free drafts and existing chips are unchanged.

**Data and AI processing (1.5).** These features send the same kind of text Generate already sends
(transcript text, the user's note and attached-file text) to the same backend and AI provider, only
during a Live session, which cannot be started before the one-time AI-processing consent. Audio is still
not recorded or uploaded; the new vocabulary hints are applied to the on-device recognizer only.
