# Development

## Requirements

- macOS with **Xcode 26**, iOS 26 SDK; the project targets **iOS 26.0** with **Swift 6.0** strict concurrency.
- One package: RevenueCat (`purchases-ios-spm` **5.83.1**). After clearing DerivedData, Xcode can report
  "Missing package product RevenueCat": *File › Packages › Resolve Package Versions* and reopen.
- Testing is done on the owner's iPhone (iPhone 15, "Sid's iPhone"). The simulator is fine for UI work
  but not for billing.
- The Mac has two accounts; the checkout belongs to `sidousan`. Run git as
  `git -c safe.directory='*' …` from the other account.

## Schemes and billing modes

The billing mode comes from the **build configuration**, never from code:

| Configuration | RevenueCat key | `BILLING_STORE_MODE` | Purchases |
| --- | --- | --- | --- |
| Debug | Test Store `test_…` (from `Local-Debug.xcconfig`) | `test-store` | simulated by RevenueCat, never billed; the UI says "Test Store" |
| Release | App Store `appl_…` (from `Local-Release.xcconfig`) | `app-store` | Apple: Sandbox on development installs and TestFlight, real on the App Store |

| Scheme | Run | Archive | Use it for |
| --- | --- | --- | --- |
| **Neverblank (App Store billing)** | **Release** | Release | Everyday phone runs, archives, anything that touches billing |
| Co-Interview (shared, checked in) | Debug | Release | Unit and UI tests, Test Store work, Debug-only switches |

**Pressing Run on the shared Co-Interview scheme installs a Test Store build.** That is why the
App Store billing scheme exists and is listed first. It is a *user* scheme (`xcuserdata/`,
git-ignored), so a fresh clone does not have it: duplicate Co-Interview, set *Run › Build
Configuration* to **Release**, untick *Shared*, and move it to the top in *Manage Schemes*. Neither
scheme uses a `.storekit` file.

## Configuration files (`prompter/Config/`)

| File | Committed | Holds |
| --- | --- | --- |
| `Debug.xcconfig` | yes | `BILLING_STORE_MODE = test-store`; includes `Local-Debug.xcconfig` last |
| `Local-Debug.xcconfig` | **no** (template `Local-Debug.example.xcconfig`) | Test Store key, `COPILOT_DEV_BACKEND_HOST` (host only — `//` starts an xcconfig comment), `INFLUTO_API_KEY` |
| `Release.xcconfig` | yes | `BILLING_STORE_MODE = app-store`, `NEVERBLANK_BACKEND_HOST = backend--d7y3w.fly.dev`; includes `Local-Release.xcconfig` last |
| `Local-Release.xcconfig` | **no** (template `Local-Release.example.xcconfig`) | App Store key `appl_…`, `INFLUTO_API_KEY` (`it_…`; the placeholder keeps creator referrals off). Excluded from the app bundle by a target membership exception |

RevenueCat SDK keys are public, but they still stay out of the public repository. No backend token or
provider key is ever built into the app.

The app target has `GENERATE_INFOPLIST_FILE = NO` and uses `prompter/Resources/Info.plist`
(Release) and `prompter/Resources/Info-Debug.plist` (Debug). Xcode's Info editor has stripped keys
from `Info-Debug.plist` before (symptom: "invalid bundle", missing `CFBundleIdentifier`) — edit the
file as text.

### Release safety check

The app target's *Release safety check* build phase (`scripts/release-guard.sh`) fails a Release
build unless: the key is an `appl_` key, the mode is `app-store`, the backend URL is the https
production host, the bundle id is `io.neverblank.app` and the name Neverblank, the Terms and Privacy
URLs are https, no token-like build setting or Info.plist entry exists, and no `.xcconfig`,
`Info-Debug.plist` or `.storekit` file is in the bundle. It never prints a secret. A passing build
logs `Release safety check passed: App Store billing, production backend, no bundled credentials.`

## Build and install on the phone

```bash
cd /Users/sidousan/Desktop/co-interview-public
xcodebuild build -project co-interview.xcodeproj -scheme "Neverblank (App Store billing)" \
  -configuration Release -destination 'generic/platform=iOS' -allowProvisioningUpdates
APP=~/Library/Developer/Xcode/DerivedData/co-interview-*/Build/Products/Release-iphoneos/neverblank.app
xcrun devicectl list devices                                  # the phone's identifier
xcrun devicectl device install app --device <id> $APP        # in place: data and Keychain kept
xcrun devicectl device process launch --device <id> --terminate-existing io.neverblank.app
```

- The phone must be **unlocked** to launch or run tests (`devicectl device info lockState`).
- Stuck on "connecting": `killall CoreDeviceService`.
- App launch arguments go after `--`, or `devicectl` reads them as its own options.
- Console output: `OS_ACTIVITY_DT_MODE=enable xcrun devicectl device process launch --console …`.
- App preferences (including RevenueCat's cached CustomerInfo) can be read without changing anything:
  `devicectl device copy from --domain-type appDataContainer --domain-identifier io.neverblank.app --source Library/Preferences …`.

## Tests

Run the suites that cover the change, **on the phone**:

```bash
xcodebuild test -project co-interview.xcodeproj -scheme Co-Interview \
  -destination 'platform=iOS,id=<xcodebuild id from -showdestinations>' -allowProvisioningUpdates \
  -only-testing:prompterTests/SubscriptionDisplayTests -only-testing:prompterTests/SettingsPresentationTests
```

- Testing installs the **Debug** test host over the app. Reinstall the Release build afterwards.
- The unit-test host never configures RevenueCat; billing tests drive `EntitlementService` directly.
- Unit tests are `@testable` and Debug-only; they do not build in Release.
- The full `prompterTests` suite run in parallel makes the Copilot timing tests (3 s waits) time out
  under load. Run them on their own before treating a failure as real.
- Read counts from a result bundle (`-resultBundlePath`, then `xcrun xcresulttool get test-results
  summary`), not from the log.
- UI tests launch with `-UITestsQuietMotion`; without it XCUITest waits forever for the animated
  listening mark to go idle. `-UITestsSubscriptionState pro|pro-yearly|cancelled|grace|expired|free|…`
  fixes the Settings card for screenshots.
- Backend: `cd backend && npm test` (seven suites against local stubs; Node 22 or later).

### Test fixtures

No real person, organisation, interview recording or personal document may enter this public
repository. Fixtures (`SyntheticInterview`, `SyntheticProjectFixture`, `backend/eval/`) are written
for the purpose.

## Debug-only switches

| Switch | Effect |
| --- | --- |
| `-NeverblankResetAccess` | Deletes the installation credential and free-answer record from the Keychain: the next launch registers a new installation and a new RevenueCat id. The way to get a fresh billing identity — see [`BILLING.md`](BILLING.md) |
| `-CopilotInstallationAuth` | Switches a Debug build to installation access for good (remembered) |
| `-NeverblankDeveloperTools` | Shows the developer section (Demo and diagnostics) |
| `scripts/billing-test-phone.sh` | Debug build with installation access baked in; still the Test Store |

None of these exist in a Release build.

## Release

The app target is `neverblank` (built as `neverblank.app`, module `neverblank`, so tests use
`@testable import neverblank`); the test targets keep the names `prompterTests` and `prompterUITests`.

1. Bump `MARKETING_VERSION` (six entries in `project.pbxproj`: app and test targets);
   `CURRENT_PROJECT_VERSION` stays 1 for a new version.
2. Build with the App Store billing scheme and check the safety check passed.
3. *Product › Archive* with the same scheme; upload from the Organizer. Uploading and submitting are
   done by the owner.

App Review notes: [`APP_REVIEW.md`](APP_REVIEW.md).

## Troubleshooting

- **Simulator failures that look like test failures** (`Invalid device state`, `RequestDenied`,
  `launchd_sim … quit responding`): `xcrun simctl shutdown all`, then
  `killall -9 com.apple.CoreSimulator.CoreSimulatorService Simulator`.
- **Disk full** shows up as `mkstemp: No space left on device` inside a test failure. DerivedData and
  old archives are the safe things to delete.
- **`xcodebuild` sits at 0% CPU before compiling** (also `xcodebuild -list`): a stale file-coordination
  claim on the project directory, seen after a disk-full episode. Building a copy of the tree
  (`rsync -a --exclude .git … /tmp/buildcopy/`) works; a logout or reboot clears it.
- **Incremental builds have reported false passes.** For a load-bearing check, clean first.

## Release 1.5 additions (2026-12-12)

The sections above are unchanged; these notes come from the 1.5 (build 3) work.

**New files.** Backend: `backend/limits.mjs` (caps, burst, spend breaker, cost log), `backend/repair.mjs`
(question repair: offline matcher plus model check), `backend/navigator.mjs` (Fix answer, steer, Ask
Next, the search request shape), `backend/test/navigator-test.mjs`, `backend/tools/compare-models.mjs`.
App: `prompter/Interview/Navigator.swift` (types, availability, the JSON client),
`FixAnswerSheet.swift`, `AskNextView.swift`, `prompter/Speech/VocabularyHints.swift`, and
`prompterTests/Interview/NavigatorTests.swift`. `backend/followups.mjs` and the Follow-up drill's
`/v1/followups/suggest` were removed (superseded by Ask Next).

**Trying the Pro features locally.** Every feature flag is off by default. Against a local backend:

```bash
cd backend
COINTERVIEW_FAKE=1 FEATURE_QUESTION_REPAIR=1 FEATURE_FIX_ANSWER=1 FEATURE_STEER=1 FEATURE_ASK_NEXT=1 \
  MODEL_PRO=<a model in capabilities.mjs> node server.mjs
```

The fake answers stream as usual; `COINTERVIEW_FAKE_COST_USD` gives each fake call a cost (to trip the
budget breaker) and `COINTERVIEW_FAKE_REPAIR_DELAY_MS` makes repair's model step slow (to test its 1 s
limit). Settings and defaults: `backend/config.example.env`, section "Pro features, caps and spend
protection".

**Comparing Pro models.** `backend/tools/compare-models.mjs` sends the same five CV-and-question prompts
to each model and reports time to first token, total time and cost per call. It needs
`OPENROUTER_API_KEY` in its own environment; never put the key on the command line where it lands in
shell history, never commit its output with the key in it.

**Tests: the phone versus the simulator.** The full serial suite on the iPhone
(`-only-testing:prompterTests -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1`)
has, besides the three known stale tests, **15 failures that are not bugs**: `InfoPlistConfigurationTests`
and `EditorToolbarRemovalTests` read the project's own files (`Info.plist`, `project.pbxproj`, the
xcconfigs, an editor source file) from the Mac's disk, which a phone cannot reach. Run those two suites on
a simulator; they pass there. `twoFreeAnswersThenNoneAndNoAutomaticPaywall` waits at most 2 s for a
background event and can time out under full-suite load on the phone; it passes alone and with its suite.

**Simulator.** This Mac had no simulator device; one was created for tests:
`xcrun simctl create "Neverblank Tests" "iPhone 17" com.apple.CoreSimulator.SimRuntime.iOS-26-5`.

**Version.** 1.5 is the first version whose build number is not 1: it started at build 2 because the last
upload, 1.4, was build 1, and build 2 was archived but never uploaded, so this is **build 3**
(`CURRENT_PROJECT_VERSION = 3`, app target only). The rule in "Release" above — build 1 for a new
version — still holds for later versions.

**Disk.** A Release archive from a clean checkout needs several GB. Keep at least 15 GB free before
archiving; a full disk corrupted the Xcode build database once. Clearing this project's DerivedData and
`~/Library/Caches/com.apple.dt.Xcode` / `org.swift.swiftpm` is safe (they are rebuilt); keep
`iOS DeviceSupport` (needed to run on the phone) and the archives.

**Xcode's recommended settings.** Xcode offers to add `STRING_CATALOG_GENERATE_SYMBOLS = YES` to the
project. The app has no String Catalogs, so it changes nothing; it is not committed. Revert it if it
appears (`git checkout -- co-interview.xcodeproj/project.pbxproj`) so the tree is clean before archiving.
