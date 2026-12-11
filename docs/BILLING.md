# Billing and access

## The rule

A paid request (question detection, a focused decision, an answer, an interview review) is served when:

**authenticated installation AND (active `neverblank_pro` entitlement OR free answers left)**

The backend (`backend/access.mjs`) enforces it on every paid route. The app (`prompter/Access/`,
`prompter/Billing/EntitlementService.swift`) applies the same rule to decide what to offer, and never
unlocks anything on its own say-so.

## RevenueCat and App Store Connect

| | |
| --- | --- |
| RevenueCat project | *Neverblank*, with an App Store app (`io.neverblank.app`) and a Test Store app |
| Entitlement | **`neverblank_pro`** (app and backend) |
| Products | **`io.neverblank.pro.monthly`**, **`io.neverblank.pro.yearly`** — one auto-renewable subscription group |
| Offering | `default`, packages `$rc_monthly` and `$rc_annual` |
| Keys | App Store `appl_…` → Release; Test Store `test_…` → Debug (see [`DEVELOPMENT.md`](DEVELOPMENT.md)); backend verification on Fly → see [`HOSTING.md`](HOSTING.md) (currently the public key, `REVENUECAT_VERIFY_KEY`) |

Plans are recognised from the store product itself (its billing period, or one-time for Lifetime),
never from the package slot. The code also handles Weekly and Lifetime; the offering does not sell them.

## Identity

- `POST /v1/installations` issues an installation id, a random secret (stored hashed) and the RevenueCat
  App User ID **`nb_<installation id>`**. The app never chooses its own identity.
- The credential lives in the **Keychain** (service `io.neverblank.access`, account `installation`,
  after-first-unlock, not synchronised). **It survives deleting and reinstalling the app**, so a
  reinstall comes back as the same `nb_…` customer with the same purchases. iOS does not promise this;
  if the credential is lost, the app registers again and Restore Purchases brings Pro back.
- Every request carries `Authorization: Installation <id>.<secret>`. The backend checks entitlement
  for the id **it** bound to that installation, so a client cannot point the check at another customer.
- RevenueCat is configured with that id (`configure(appUserID:)`, or `logIn` on the very first launch).
- The id is random and server-issued; nobody can guess or pick one. The only way to inherit someone
  else's active subscription is to be on their un-erased iPhone (or a restore of its backup) with a
  different Apple Account — until that subscription expires.

## Free answers

- A new installation gets **20 free drafts (AI answers) in total**, granted once (`FREE_ANSWERS`, app
  `FreeAnswersRecord.limit`; 3 until 2026-12-07) — not per day, not an App Store trial, nothing charged.
  The app's wording is "free drafts" everywhere, to match the App Store text and the website FAQ.
- The count lives **on the backend**, keyed to the installation credential in the Keychain, so deleting
  and reinstalling the app does not reset it (see Identity). Stored usage was kept when the limit was
  raised: an installation that had used 3 has 17 left.
- **Milestone bonus — once.** When an installation's 3rd free draft has been used, the backend adds
  **10 more** (`FREE_MILESTONE_BONUS`, `FREE_MILESTONE_AT`; 0 switches it off), so a free user can
  reach 30. One grant per installation, recorded with its time; reinstalling does not repeat it and
  changing the setting later never grants a second. The app shows one quiet line on the interview
  screen for the rest of that session ("Thanks for using Neverblank. 10 more drafts on us."), then
  never again. **It depends on the count and nothing else** — not on a rating or a review — and that
  line never mentions either. The App Store review request is a separate thing with its own rules
  (below); it is asked on Home, not beside the bonus.
- **Weekly refill — off.** `FREE_WEEKLY_REFILL` (backend, default 0). Set to 3, an installation that has
  used its allowance is topped back up to 3 once per 7 days; the week starts when the server first
  sees the allowance used up, and unused refills do not accumulate.
- One credit per answered question: Retry, Regenerate and follow-ups on the same answer page reuse its
  generation key and are not charged again. Failed, empty and clarification-only answers cost nothing;
  an answer whose text reached the client counts even if it then disconnected.
- Capacity is reserved atomically before the model is called, so simultaneous taps cannot exceed the
  limit. Abuse bounds: `FREE_MAX_UNCOUNTED`, `FREE_MAX_DETECTIONS`, `FREE_REDELIVERIES`,
  `FREE_RESERVATION_TTL_MS`.
- When they are used up, **every Generate on a new question opens the paywall**, before any request is
  sent (since 2026-10-13; it used to open by itself only once per installation). "20 free drafts used ·
  Upgrade" stays on the interview screen; before that it reads "N free drafts left", and Settings ›
  Subscription says the same. History, files and on-device transcription keep working.

## Purchase continuity

A Generate without access keeps its entry and snapshot, opens the paywall, and is sent **once** after
the **backend** confirms Pro (`verifyProAfterPurchase`). Closing the paywall leaves the entry with
Retry. The session is never reset by the paywall.

## Paywall states

`NeverblankPaywallView`, from RevenueCat CustomerInfo through `EntitlementService.planAvailability`
and `EntitlementService.paywallAction`:

| State | Plans | Main button |
| --- | --- | --- |
| Never subscribed, or expired (entitlement inactive) | all selectable | **Become Pro** |
| Monthly active | Monthly "Current plan"; Yearly "Upgrade", preselected | **Upgrade to Yearly**, plus Manage subscription |
| Yearly active | Yearly "Current plan"; Monthly dimmed ("Change in Apple subscriptions") | **Manage subscription** |
| Active on a product the offering does not contain | none selectable | **Manage subscription** |

- The current plan is the offered product whose id **equals** the entitlement's `productIdentifier`.
  There is no fallback.
- A purchase is never started for the product the active entitlement already comes from.
- "Renew" is never shown; an inactive user is a new customer.
- The page always shows Restore Purchases, Terms of Use, Privacy Policy, Support and the auto-renewal
  terms. Prices are the store's localized prices; no urgency. When nothing is current, the plan the
  prices make cheapest per week is preselected.
- **Discount tag (2026-12-07):** a plan that is genuinely cheaper per week than the dearest plan in the
  offering shows a crossed-out price and "Save N%" (`PlanSavings.reference`). The crossed-out figure is
  what the same period costs on the dearest plan — for Yearly, twelve Monthly payments ($119.88 against
  $79.99, "Save 33%") — computed from the store's own prices in the customer's currency and rounded
  down. No figure is ever typed into the app: a "was" price the store never charged is not shown.
- **Creator code:** "Have a creator code?" sits under the main button for a customer with no active
  plan (and on the first-run consent screen), in builds that have an InfluTo key — see Creator referrals.
- Settings › Subscription shows Become Pro (free or expired) or the plan, its renewal or end date and
  Manage subscription (active).

## Refresh rules

RevenueCat's cached CustomerInfo judges "active" against the time it was fetched, so a cached plan
stays "active" after it changed or ended until the app fetches again. **Every refresh therefore fetches
from the server** (`invalidateCustomerInfoCache()` then `customerInfo(fetchPolicy: .fetchCurrent)`):

- at launch, when the paywall opens, and when the app returns to the foreground;
- before and after every purchase attempt, whatever the outcome;
- when Apple's subscription sheet closes, and again 5 seconds later;
- at the active entitlement's expiry while the paywall is open.

A failed fetch keeps the known state; it never downgrades on a network error.

## Sandbox testing

- Use a **Release** build (App Store billing scheme). Debug is the Test Store.
- Sandbox periods are short: a month is about 5 minutes and a year about an hour at the default rate.
- A Monthly → Yearly change made in Apple's subscription settings took effect **at the next renewal**
  (observed 2026-09-30), so Monthly stays current until then.
- Deleting the app does **not** give a fresh customer (the Keychain keeps the `nb_…` id), and neither
  does a new Sandbox tester. For a genuinely fresh state: run the Debug build once with
  `-NeverblankResetAccess`, then install and launch the Release build — it registers a new `nb_…` id
  with no entitlement. Release builds cannot reset.
- To see what the app believes, read RevenueCat's cache from the app container
  (`com.revenuecat.user_defaults.plist`); to see the truth, `GET /v1/subscribers/<nb_…>` with the
  public key returns the same CustomerInfo the SDK fetches.

## Failure behaviour

- RevenueCat unreachable from the backend: only a previously **verified, unexpired** expiry is honoured.
  Cancelling auto-renew keeps the expiry, so access lasts to the end of the paid period.
- Backend refuses (402 `pro_required`, reason `exhausted` or `too_many_unsuccessful`): the answer
  fails with the Pro message, Retry is kept, and the paywall is offered.

## Creator referrals (InfluTo)

`prompter/Access/CreatorReferral.swift`, Swift package `github.com/influto/influto-ios` (≥ 1.2.0).

- **Key:** `INFLUTO_API_KEY = it_…` in the git-ignored `Local-Debug.xcconfig` / `Local-Release.xcconfig`,
  expanded into the `InfluToKey` Info.plist entry. Empty or the `it_REPLACE_ME` placeholder switches
  the whole feature off: the SDK is never started and the code field is not shown.
- **At launch**, after RevenueCat is configured and on the installation's `nb_…` id: `initialize`,
  `checkAttribution`, `identifyUser(nb_…)`. When RevenueCat moves to the issued id on a first launch,
  InfluTo is told the same id and the stored code is written to that customer again.
- **A code** typed in the field goes through `InfluTo.applyCode`; when accepted, the SDK sets the
  RevenueCat attributes `influto_code` and `influto_referral`. Only real values are ever written.
- The SDK's own StoreKit purchase capture is off (`autoCapture: false`); purchases are RevenueCat's.
  RevenueCat reports them to InfluTo by webhook (`https://influ.to/api/webhooks/revenuecat/{app_id}`),
  set in the RevenueCat dashboard once the InfluTo account exists.
- No App Tracking Transparency prompt: the SDK uses the vendor identifier, not the advertising one.

## App Store review request

`prompter/App/ReviewPrompt.swift`. A Live Generate that ends with a usable answer is counted; once 3
have succeeded, the system rating sheet is requested **on Home, after the interview screen closes** —
never over a live session — and at most once per app version (iOS itself caps it at three a year).
There is no screen before it and nothing is offered for a review.

## Analytics and privacy

`POST /v1/events` accepts names and values from fixed lists only (`PRODUCT_EVENTS`, `sanitizeEvent`):
trial_started, free_answers_exhausted, paywall_viewed, weekly_selected, monthly_selected,
purchase_started, purchase_completed, purchase_failed, purchase_restored, paywall_dismissed; optional
`plan`, `trigger`, `reason`. Each is one log line.

The access database stores per installation: id, secret hash, App User ID, created and last-seen
times, free-answer counters, cached entitlement expiry — **no interview content**. Client addresses are
held in memory for one hour for the install throttle. RevenueCat holds the purchase history under the
App User ID.

App Privacy declaration: *Product Interaction* and *Purchases* collected and linked to a pseudonymous
id, not used for tracking; *User Content* (transcript text, notes, file excerpts) collected for app
functionality and sent to the AI provider, not stored by the backend. With creator referrals on, add
*Identifiers › Device ID*: not linked to the user, not used for tracking, purpose App Functionality.

## Release 1.5 Pro features, caps and spend protection (2026-12-12)

Everything above still applies. Free keeps exactly what it had: Generate, the free drafts, the milestone
bonus, the review request, the paywall and the existing chips. Everything below is **Pro only**, checked
by the backend on every request (`neverblank_pro` from RevenueCat, for the installation's own `nb_` id),
and none of it reserves, reads or uses a free draft.

**What Pro adds.** Each has its own capability flag in `GET /v1/access › capabilities`, off by default,
switched on from Fly (`backend/config.example.env`):

| Capability | Flag | Endpoint | What it is |
| --- | --- | --- | --- |
| `smarter_model` | `MODEL_PRO` set to a registered model | `/v1/copilot/answer` | Pro Generate and Pro chip taps use `MODEL_PRO`, falling back to `MODEL_FREE` before any text |
| `question_repair` | `FEATURE_QUESTION_REPAIR` | `/v1/navigator/repair` | Fixes misheard terms from the user's own CV/JD/notes; also enables on-device vocabulary hints |
| `fix_answer` | `FEATURE_FIX_ANSWER` | `/v1/navigator/fix` | Wrong question / moved on / wrong detail |
| `steer` | `FEATURE_STEER` | `/v1/navigator/steer` | "Where it's going" |
| `ask_next` | `FEATURE_ASK_NEXT` | `/v1/navigator/suggest` | Up to 3 questions the user could ask, grounded in the transcript |
| `web_search` | `FEATURE_WEB_SEARCH` (+ a provider) | `/v1/navigator/search` | Interface only in 1.5: always `false`, the route answers 404 `feature_off` |

Every navigator route answers **401** without a credential, **403** `pro_required` for non-Pro, **404**
`feature_off` while its flag is off, **413** for oversized input and **429** `limit_reached` past a cap.

**The paywall advertises only what is live.** Rows are generated from the flags, after the existing
rows, in this order: "Unlimited interviews · up to N answers per interview each day" (N is
`limits.per_interview_daily` from the server, never a constant), "Smarter answers", "Hears it right:
fixes misheard questions", "Fix answer and Where it's going" (or only the one that is on), "Ask Next".
"Unlimited" never appears without the per-interview number.

**Caps** (`backend/limits.mjs`, per UTC day):

- `PRO_PER_INTERVIEW_DAILY_CAP` (100): Pro AI actions — smarter Generate, Fix answer, steer, Ask Next —
  per interview (the app sends the session id). Past it the navigator routes answer 429 with a friendly
  message, and **plain Generate keeps working on `MODEL_FREE`** with a quiet notice.
- `PRO_DAILY_CEILING` (500): per installation across interviews. Not shown in the app.
- Sub-limits: `PRO_FIX_PER_INTERVIEW_DAILY_CAP` (20); `ASK_NEXT_MIN_GAP_MS` (20 s per interview).
- Burst: `PRO_BURST_PER_MINUTE` (12) and `PRO_MIN_GAP_MS` (800 ms) per installation.
- An action that delivered nothing is given back.
- Question repair is not counted: it runs before Generate and answers from the offline matcher unless
  the match is unsure (then the model, 1 s at most).

**Spend breaker.** `DAILY_BUDGET_HARD` (USD, provider-reported cost; unset = off) and
`DAILY_BUDGET_SOFT` (default 80% of hard). Soft: free Generate moves to `MODEL_BUDGET` (default the
configured fallback model). Hard: free drafts stop with **503 `free_paused`** and a plain message, and
`/v1/access` reports `free_paused: true`; **Pro keeps working**. Both are logged loudly (`[BUDGET]`).

**Cost log and alerts.** Per installation per UTC day, USD and call count only — no content. A JSON
webhook (`COST_ALERT_WEBHOOK`) fires once per day per installation above `COST_ALERT_INSTALLATION_USD`
(1), and when the budget turns soft or hard; it carries a short hash, never the installation id.

**Install throttle.** `POST /v1/installations` per address: `INSTALLS_PER_HOUR_PER_IP` (10) and, new,
`INSTALLS_PER_DAY_PER_IP` (30); 429 beyond them.

**Events.** `trigger` accepts `pro_feature`: a locked Pro control opened the paywall.

**AI consent.** Repair, Fix answer, steer and Ask Next send transcript text, the user's note and CV/JD
text, exactly the kind of content Generate sends. They run only inside a Live session, and a Live
session can only be started after the AI-processing consent (`CopilotStartScreen`, `AIConsent`); a
saved session can be reopened only because it was started after consent. Audio never leaves the device;
vocabulary hints go to the on-device recognizer only.

**App Privacy and privacy policy.** No new data category: the 1.5 features send *User Content* already
declared (transcript text, notes, file excerpts) to the same AI provider, and the backend still does not
store it. The new cost log stores a daily dollar figure and call count per installation (no content),
covered by the existing pseudonymous-id declaration. Worth adding to the privacy policy: Pro features
process the same conversation text to correct misheard words and suggest questions. Separately, the
creator-referral note above says Device ID "not linked to the user"; because the app hands InfluTo the
`nb_` customer id, it should be declared **linked** to the (pseudonymous) user, still not used for
tracking (InfluTo audit, 2026-12-11).

**Pro model and data retention (2026-12-12).** `MODEL_PRO=deepseek/deepseek-v4-pro-0813`, served only
through OpenRouter routes listed as zero data retention, with `zdr: true` and `data_collection: deny`
on every Pro call (`MODEL_PRO_ZDR`, on by default; see DECISIONS). Free calls keep `data_collection:
deny` (no training) as before. Suggested privacy-policy sentence (draft, for the owner):

> Neverblank Pro features (answers, question correction, Fix answer, "Where it's going" and Ask Next)
> send the text of your conversation, your notes and the excerpts of files you attach to our AI
> provider only to produce the result you asked for. For Pro, requests are routed only to model hosts
> that commit to zero data retention and do not train on your content; audio never leaves your device.
