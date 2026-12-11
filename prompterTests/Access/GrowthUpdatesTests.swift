import Foundation
import Testing
@testable import neverblank

/// The 2026-12-07 updates: 20 free drafts, the review request's rules, the paywall's discount tag,
/// the creator-referral key and the session label.
@MainActor
struct GrowthUpdatesTests {
    private static func defaults() -> UserDefaults {
        let name = "growth-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test
    func aNewInstallIsToldAboutTwentyFreeDrafts() {
        #expect(FreeAnswersRecord.limit == 20)
        #expect(AccessCopy.freeDraftsHeadline == "20 free drafts")
        #expect(AccessCopy.freeAnswersDisclosure.contains("20 free drafts"))
        #expect(AccessCopy.freeAnswersLeft(remaining: 20) == "20 free drafts left")
        #expect(AccessCopy.freeAnswersLeft(remaining: 19) == "19 free drafts left")
        #expect(AccessCopy.freeAnswersLeft(remaining: 0) == "20 free drafts used")
    }

    @Test
    func theReviewIsRequestedOnlyAfterAFewSuccessfulGeneratesAndOncePerVersion() {
        let store = Self.defaults()
        let prompt = ReviewPrompt(defaults: store, appVersion: "1.4")
        #expect(!prompt.shouldRequest)
        for _ in 0..<(ReviewPrompt.threshold - 1) { prompt.noteSuccessfulGenerate() }
        #expect(!prompt.shouldRequest, "one short of the threshold")
        prompt.noteSuccessfulGenerate()
        #expect(prompt.shouldRequest)
        prompt.markRequested()
        prompt.noteSuccessfulGenerate()
        #expect(!prompt.shouldRequest, "this version has asked")
        #expect(ReviewPrompt(defaults: store, appVersion: "1.5").shouldRequest, "a new version may ask once more")
        #expect(!ReviewPrompt(defaults: store, appVersion: "").shouldRequest)
    }

    @Test
    func theDiscountTagComesOnlyFromTheStoresOwnPrices() throws {
        let monthly = PlanSavings.Price(kind: .monthly, amount: Decimal(string: "9.99")!, currency: "USD")
        let yearly = PlanSavings.Price(kind: .yearly, amount: Decimal(string: "79.99")!, currency: "USD")
        let reference = try #require(PlanSavings.reference(for: yearly, among: [monthly, yearly]))
        #expect(reference.amount == Decimal(string: "119.88")!, "twelve monthly payments")
        #expect(reference.percent == 33)
        #expect(PlanSavings.reference(for: monthly, among: [monthly, yearly]) == nil, "the dearest plan has no tag")
        #expect(PlanSavings.reference(for: yearly, among: [yearly]) == nil, "nothing to compare with")
        let euros = PlanSavings.Price(kind: .monthly, amount: 9, currency: "EUR")
        #expect(PlanSavings.reference(for: yearly, among: [euros, yearly]) == nil, "different currencies are not compared")
        let dearYear = PlanSavings.Price(kind: .yearly, amount: 130, currency: "USD")
        #expect(PlanSavings.reference(for: dearYear, among: [monthly, dearYear]) == nil, "no saving, no tag")
    }

    @Test
    func aPlaceholderOrMissingCreatorKeySwitchesReferralsOff() {
        #expect(CreatorReferral.resolveKey(nil) == nil)
        #expect(CreatorReferral.resolveKey("") == nil)
        #expect(CreatorReferral.resolveKey("it_REPLACE_ME") == nil)
        #expect(CreatorReferral.resolveKey("$(INFLUTO_API_KEY)") == nil)
        #expect(CreatorReferral.resolveKey("appl_abc") == nil)
        #expect(CreatorReferral.resolveKey(" it_live_123 ") == "it_live_123")
    }

    @Test
    func theMilestoneBonusIsAnnouncedOnceAndNeverNextToAReviewRequest() async {
        let backend = FakeAccessBackend()
        let ledger = FreeAnswersLedger.inMemory()
        let h = AccessControllerTests.make(backend: backend, ledger: ledger)
        var snapshot = AccessSnapshot.make(freeUsed: 1)
        backend.snapshots = [.success(snapshot)]
        await h.controller.bootstrap(backendURL: URL(string: "https://example.invalid")!)
        #expect(h.controller.milestoneBonusToAnnounce == nil, "no bonus granted yet")

        snapshot.free_answers = .init(limit: 30, used: 3, remaining: 27, bonus: 10)
        backend.snapshots = [.success(snapshot)]
        await h.controller.refresh()
        #expect(h.controller.milestoneBonusToAnnounce == 10)
        #expect(h.controller.freeAnswerLimit == 30 && h.controller.freeAnswersRemaining == 27, "the bonus is the backend's, inside its limit")

        h.controller.markMilestoneBonusSeen()
        #expect(h.controller.milestoneBonusToAnnounce == nil)
        #expect(ledger.load().milestoneBonusSeen, "remembered across launches")
        #expect(h.controller.freeAnswersRemaining == 27, "saying so changes nothing about the allowance")

        let copy = AccessCopy.milestoneBonus(10).lowercased()
        #expect(copy.contains("10 more drafts"))
        for word in ["review", "rate", "rating", "star", "app store"] { #expect(!copy.contains(word), "the bonus line mentions \(word)") }

        // A record saved before the flag existed still reads, with its usage intact.
        let old = try? JSONDecoder().decode(FreeAnswersRecord.self, from: Data(#"{"used":5,"exhaustionLogged":false,"automaticPaywallSeen":true}"#.utf8))
        #expect(old?.used == 5 && old?.milestoneBonusSeen == false && old?.automaticPaywallSeen == true)
    }

    @Test
    func theSessionLabelDefaultsToInterview() {
        #expect(SessionKind.from(stored: nil) == .interview)
        #expect(SessionKind.from(stored: "nonsense") == .interview)
        #expect(SessionKind.interview.liveTitle == "Live interview", "the default header is unchanged")
        // The start button follows the picker (2026-12-11); the default stays "Start interview".
        #expect(SessionKind.salesCall.startTitle == "Start sales call")
        #expect(SessionKind.interview.startTitle == "Start interview")
        #expect(SessionKind.meeting.startTitle == "Start meeting")
        #expect(SessionKind.meeting.startTitleListeningOnly == "Start meeting (listening only)")
        #expect(SessionKind.from(stored: "sales-call").liveTitle == "Live sales call")
        #expect(SessionKind.allCases.map(\.label) == ["Sales call", "Interview", "Meeting"])
    }
}
