# Web search: interface (release 1.5)

Written 2026-12-12. **Interface only.** No search provider is integrated and the app has no web-search
UI. What exists is the route, its request validation and its gate, so the contract is fixed before a
provider is chosen. `GET /v1/access › capabilities.web_search` is `false` in this build whatever
`FEATURE_WEB_SEARCH` says, because a capability is reported true only when it is usable.

## Route

`POST /v1/navigator/search`, with installation authentication like every navigator route.

| Situation | Response |
| --- | --- |
| No credential | 401 |
| Not Pro | 403 `{"error":"pro_required","reason":"pro_feature","feature":"web_search"}` |
| Pro, capability off (always, in 1.5) | 404 `{"error":"feature_off","feature":"web_search"}` |
| Bad request | 400; 413 when the query or keywords are too long |
| Cap reached (when live) | 429 `limit_reached`, same body as the other navigator routes |

## Request

```json
{
  "interview_id": "<session id>",
  "query": "What is an agent harness?",
  "keywords": ["agent harness", "Claude Code"]
}
```

- `query`: **the repaired question only**, at most 300 characters. Never the transcript.
- `keywords`: at most 8, each at most 60 characters: terms the question is about.

## Privacy rules

- **Only the repaired question and a few keywords leave the device** for a search. Never the CV, the
  job description, the user's notes, file text or the transcript; never the installation id or any
  personal identifier. The backend forwards only `query` and `keywords` to the provider.
- Keywords are chosen from the question's own words and well-known public terms; a word that appears
  only in the user's private notes (an employer, a colleague, a project codename) is never a keyword.
- Results are not stored beyond the response. The cost log records the call's cost only.
- It would need a new line in the privacy policy (the provider's name and what is sent), and the App
  Privacy label would stay as it is (*User Content*, app functionality) — to be confirmed with the
  provider's terms before enabling.

## Response (when live)

```json
{
  "query": "What is an agent harness?",
  "results": [
    { "title": "…", "url": "https://…", "snippet": "…", "published": "2026-11-02" }
  ],
  "sources": [
    { "n": 1, "title": "…", "url": "https://…" }
  ],
  "provider": "<name>",
  "took_ms": 840
}
```

- At most 5 results; snippets at most 300 characters; URLs https only.
- `sources` is the numbered list an answer may cite as `[1]`, `[2]`; the app shows them as tappable
  links under the answer, the same way file sources are shown today.

## Limits

- **Timeout ~3 s** end to end on the backend. Past it the route answers 504 and the app keeps the answer
  it has: search never blocks or delays Generate.
- Counted as a Pro action against `PRO_PER_INTERVIEW_DAILY_CAP` (100 per interview per day) and the
  hidden daily ceiling; a sub-limit `PRO_SEARCH_PER_INTERVIEW_DAILY_CAP` (suggested 10) and the burst
  limit apply.
- The provider's cost per call is recorded in the cost log and counts towards the daily budget.

## "Update with web results"

The intended behaviour, for when it is built:

1. Never automatic. After an answer, a Pro chip **"Update with web results"** (locked for free users,
   like the other Pro chips) asks for a search with the page's repaired question.
2. The results go to the answer model together with the page's existing answer; the instruction is to
   update only what the sources support, cite them as `[n]`, and say plainly when the sources do not
   answer the question.
3. The updated answer replaces the old one **in place**, as a new version, with Undo, exactly like Fix
   answer; the sources are listed under it.
4. If search fails, times out or returns nothing useful, the answer is unchanged and a quiet one-line
   message says so.

## To enable later

1. Choose a provider; add its key as a Fly secret (never in the repo).
2. Implement the provider call behind `handleSearch` in `backend/server.mjs`; set the capability true
   only when the key is present and `FEATURE_WEB_SEARCH=1`.
3. Add the app chip and the in-place update (reusing the Fix answer path), the paywall row, tests, and
   the privacy-policy line.
