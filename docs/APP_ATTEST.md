# App Attest: what it would add (not built)

Written 2026-12-12. Release 1.5 does **not** use App Attest. This note records what it would protect,
what would change, and what testing it needs, so the decision can be made later with the facts.

## What it protects against

Today the backend trusts any client holding an installation credential (`Installation <id>.<secret>`),
which `POST /v1/installations` issues to anyone who asks, limited per address (10 an hour, 30 a day).
That leaves:

- **Scripted installations.** A script can register installations from many addresses and use each one's
  20 free drafts (plus the +10 bonus) against our model bill. The per-address limits and the spend
  breaker bound the damage; they do not stop it.
- **A stolen credential replayed from another device.** The secret lives in the Keychain; on a
  jailbroken device it can be copied and used elsewhere.
- **A modified client** calling Pro routes with a real subscriber's credential.

App Attest (DeviceCheck framework, `DCAppAttestService`) lets the backend check that a request comes from
**our unmodified app on a genuine Apple device**, using a key held in the Secure Enclave.

It does **not** prove a person is honest, stop a real subscriber's reasonable use, or replace the
server-side Pro check (RevenueCat stays the authority for entitlement).

## Changes needed

**App**

1. At first launch, `DCAppAttestService.shared.generateKey()`, then `attestKey(_:clientDataHash:)` with a
   challenge fetched from the backend; send the attestation with registration.
2. Keep the key id in the Keychain beside the installation credential.
3. For protected requests (registration, every paid route), `generateAssertion(_:clientDataHash:)` over a
   hash of the request body plus a server nonce or counter; send it in a header.
4. Handle `isSupported == false` (simulators, some older devices) and attestation failures without
   locking users out: fall back to the current credential, with tighter limits.

**Backend**

1. `GET /v1/attest/challenge`: a single-use random challenge, short-lived.
2. On registration, verify the attestation object: Apple's certificate chain to the App Attest root,
   the app id (`<team id>.io.neverblank.app`), the challenge, and the environment (development /
   production). Store the public key and a counter with the installation.
3. On each protected request, verify the assertion's signature and that its counter increased.
4. Optionally, use Apple's fraud metric (risk metric) to spot many attestations from one device.
5. A switch to run in **report-only** mode first (log failures, refuse nothing), then enforce.

**Configuration**

- The App Attest capability (entitlement `com.apple.developer.devicecheck.appattest-environment`) in the
  app target, `development` for Debug and `production` for Release.

## Testing needs

- **A real device**: App Attest does not work in the simulator.
- Both environments: a Debug build attests against `development`, a TestFlight / App Store build against
  `production`; the backend must accept the right one for each.
- Failure paths: unsupported device, attestation rejected, assertion counter replayed, clock skew,
  reinstall (new key), restore from backup to a new phone (the key does not move; re-attest).
- Report-only on production for a week, watching the failure rate, before enforcing.
- Backend unit tests with recorded attestation fixtures (Apple's sample objects) and a fake root.

## Cost and risk

- Engineering: roughly 2–3 days for app and backend plus a week of report-only observation.
- Risk: locking out legitimate users if verification is wrong, which report-only mode is there to catch.
- Worth doing when abuse of free drafts shows up in the cost log (per-installation cost alerts), or
  before raising the free allowance further.
