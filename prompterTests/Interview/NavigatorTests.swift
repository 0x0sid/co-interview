import Foundation
import Testing
@testable import neverblank

// Release 1.5 Pro features in the app (QA plan, "App"): free flows unchanged, locked controls open the
// paywall, paywall rows follow the capability flags, refusals become friendly messages, a Pro action
// replaces the answer in place and Undo restores it, repair never blocks Generate, and no SwiftData
// model changed.

// MARK: - Paywall rows follow the capability flags

struct PaywallCapabilityRowTests {
    private func caps(_ set: (inout AccessSnapshot.Capabilities) -> Void) -> AccessSnapshot.Capabilities {
        var c = AccessSnapshot.Capabilities()
        set(&c)
        return c
    }

    @Test
    func nothingIsAdvertisedWhileNothingIsLive() {
        #expect(NeverblankPaywallView.proFeatureLines(.none, perInterview: nil).isEmpty)
    }

    @Test
    func everyRowInTheOwnersOrderAndWordingWhenAllAreLive() {
        let all = caps { $0.smarter_model = true; $0.question_repair = true; $0.fix_answer = true; $0.steer = true; $0.ask_next = true; $0.web_search = true }
        #expect(NeverblankPaywallView.proFeatureLines(all, perInterview: 100) == [
            "Unlimited interviews · up to 100 answers per interview each day",
            "Smarter answers",
            "Hears it right: fixes misheard questions",
            "Fix answer",
        ])
    }

    @Test
    func eachRowFollowsItsOwnFlag() {
        #expect(NeverblankPaywallView.proFeatureLines(caps { $0.smarter_model = true }, perInterview: nil) == ["Smarter answers"])
        #expect(NeverblankPaywallView.proFeatureLines(caps { $0.fix_answer = true }, perInterview: nil) == ["Fix answer"])
        #expect(NeverblankPaywallView.proFeatureLines(caps { $0.steer = true }, perInterview: nil).isEmpty, "Where it's going left the page (2026-12-14)")
        #expect(NeverblankPaywallView.proFeatureLines(caps { $0.web_search = true }, perInterview: nil).isEmpty, "web search has no row")
    }

    @Test
    func unlimitedNeverAppearsWithoutTheServersPerInterviewNumber() {
        for line in NeverblankPaywallView.proFeatureLines(caps { $0.smarter_model = true }, perInterview: nil) {
            #expect(!line.lowercased().contains("unlimited"))
        }
        #expect(NeverblankPaywallView.proFeatureLines(.none, perInterview: 40).first == "Unlimited interviews · up to 40 answers per interview each day")
    }

    @Test
    func theExistingRowsAreUnchanged() {
        #expect(NeverblankPaywallView.benefitLines == [
            "A real-time interview copilot",
            "Answers built from the conversation",
            "Uses your CV and interview context",
            "Questions detected while they are asked",
            "Your interview history, kept on your iPhone",
            "Full Live sessions with Pro",
        ])
    }

    @Test
    func anOlderBackendDecodesWithEveryCapabilityOff() throws {
        let json = #"{"entitlement":"neverblank_pro","app_user_id":"nb_x","pro":{"active":false,"expires_at":null,"verified":true},"preview":{"state":"available","answers_left":2}}"#
        let snapshot = try JSONDecoder().decode(AccessSnapshot.self, from: Data(json.utf8))
        #expect((snapshot.capabilities ?? .none) == .none)
        #expect(snapshot.limits == nil)
    }

    @Test
    func a15BackendsCapabilitiesAndLimitDecode() throws {
        let json = #"{"entitlement":"neverblank_pro","app_user_id":"nb_x","pro":{"active":true,"expires_at":null,"verified":true},"preview":{"state":"available","answers_left":2},"capabilities":{"smarter_model":true,"question_repair":false,"fix_answer":true,"steer":true,"ask_next":false,"web_search":false},"limits":{"per_interview_daily":100},"free_paused":false}"#
        let snapshot = try JSONDecoder().decode(AccessSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.capabilities?.smarter_model == true && snapshot.capabilities?.fix_answer == true && snapshot.capabilities?.ask_next == false)
        #expect(snapshot.limits?.per_interview_daily == 100)
    }
}

// MARK: - Locked controls, in-place replacement, Undo, free flows unchanged

@MainActor
struct NavigatorInterviewTests {
    typealias Support = ManualGenerationTests

    private static let allLive: AccessSnapshot.Capabilities = {
        var c = AccessSnapshot.Capabilities()
        c.fix_answer = true; c.steer = true; c.ask_next = true; c.question_repair = true; c.smarter_model = true
        return c
    }()

    /// One answered page, with a gate.
    private func answeredPage(pro: Bool, capabilities: AccessSnapshot.Capabilities = allLive)
        -> (InterviewScreenModel, Support.RecordingFeed, FakeGate) {
        let (model, feed) = Support.make()
        let gate = FakeGate(allows: true, freeRemaining: pro ? nil : 5)
        gate.isPro = pro
        gate.capabilities = capabilities
        model.accessGate = gate
        Support.speak("How would you shard a payments table?", in: model)
        Support.tap(model, at: 0)
        Support.completeActiveRequest(model, feed)
        return (model, feed, gate)
    }

    @Test
    func withNothingLiveNoNewControlIsOffered() {
        let (model, feed, gate) = answeredPage(pro: true, capabilities: .none)
        #expect(model.navigator == NavigatorAvailability(isPro: true, capabilities: .none))
        #expect(!model.navigator.showsFix && !model.navigator.showsSteer && !model.navigator.showsAskNext)
        model.openFixAnswer()
        model.applyEdit(.steer(.whereGoing))
        #expect(feed.discussionRequests.count == 1 && !model.isFixSheetPresented && gate.paywalls.isEmpty)
    }

    @Test
    func aFreeUserSeesTheControlsLockedAndATapOpensThePaywallSendingNothing() {
        let (model, feed, gate) = answeredPage(pro: false)
        #expect(model.navigator.showsFix && model.navigator.showsSteer && model.navigator.isLocked, "shown, locked — never hidden")
        let completionsBefore = gate.completions
        model.openFixAnswer()
        #expect(gate.paywalls == [.proFeature] && !model.isFixSheetPresented)
        gate.dismissPaywall()
        model.applyEdit(.steer(.whereGoing))
        #expect(gate.paywalls == [.proFeature, .proFeature])
        gate.dismissPaywall()
        model.tapAskNextPill()
        #expect(gate.paywalls.count == 3)
        #expect(feed.discussionRequests.count == 1, "nothing is sent for a locked control")
        #expect(gate.completions == completionsBefore, "no free draft is touched")
        #expect(!model.showsAskNextPill, "Ask Next was removed from the live screen (2026-12-15)")
    }

    @Test
    func freeGenerateAndTheExistingChipsAreUnchanged() throws {
        let (model, feed, gate) = answeredPage(pro: false)
        #expect(gate.completions == [true], "the first answer uses one free draft, as before")
        let request = try #require(feed.discussionRequests.first?.discussion)
        #expect(request.navigatorEdit == nil && request.requestedAction == nil)
        let chips = model.followUpActions.map(\.id)
        #expect(chips.contains("example") && !chips.contains("deeper") && !chips.contains("shorter"),
                "the example chip is still offered; longer/shorter is the page's own in-place toggle since 2026-12-14")
        #expect(!chips.contains("fix-answer"), "the Pro chip is not a FollowUpActions action: the free list is unchanged")
    }

    @Test
    func aProFixReplacesTheAnswerInPlaceAndUndoRestoresIt() throws {
        let (model, feed, gate) = answeredPage(pro: true)
        let page = try #require(model.currentQuestion)
        let original = try #require(page.selectedAnswer)
        let pagesBefore = model.questions.count
        let completionsBefore = gate.completions

        model.applyEdit(.fix(.wrongDetail, detail: .tooGeneric), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        #expect(sent.questionID == page.id, "the same page, not a new one")
        #expect(sent.discussion.navigatorEdit == .fix(.wrongDetail, detail: .tooGeneric))
        #expect(sent.discussion.actionParentAnswer == original.proseText)
        #expect(sent.discussion.requestedAction == nil, "the backend chooses the instruction")

        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        model.handle(.answerCompleted(requestID: sent.requestID, blocks: [.prose("A more specific answer.")], highlight: nil))
        #expect(model.questions.count == pagesBefore, "replaced in place")
        #expect(model.currentQuestion?.selectedAnswer?.proseText == "A more specific answer.")
        #expect(gate.completions == completionsBefore, "a Pro edit never touches free-draft accounting")
        #expect(model.activeUndo() != nil)

        model.undoEdit()
        #expect(model.currentQuestion?.selectedAnswer?.id == original.id, "Undo restores the previous answer")
        #expect(model.currentQuestion?.answers.count == 2, "nothing is deleted: the replacement stays in the versions")
        #expect(model.activeUndo() == nil)
    }

    @Test
    func undoLastsAboutFiveSeconds() throws {
        let (model, feed, gate) = answeredPage(pro: true); _ = gate  // the model holds its gate weakly: keep it alive
        model.applyEdit(.steer(.whereGoing), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        model.handle(.answerCompleted(requestID: sent.requestID, blocks: [.prose("Adapted.")], highlight: nil))
        #expect(model.activeUndo(now: Date()) != nil)
        #expect(model.activeUndo(now: Date().addingTimeInterval(Navigator.undoWindow + 0.5)) == nil)
    }

    @Test
    func wrongQuestionCarriesTheEditedQuestion() throws {
        let (model, feed, gate) = answeredPage(pro: true); _ = gate  // the model holds its gate weakly: keep it alive
        model.applyEdit(.fix(.wrongQuestion, question: "How would you shard a Kubernetes cluster?"), now: Date().addingTimeInterval(60))
        let edit = try #require(feed.discussionRequests.last?.discussion.navigatorEdit)
        #expect(edit.fixPayload == FixPayload(mode: "wrong_question", detail: nil, question: "How would you shard a Kubernetes cluster?"))
        #expect(edit.path == "v1/navigator/fix")
    }

    @Test
    func aRefusedEditLeavesThePageAsItWasWithAQuietMessage() throws {
        let (model, feed, gate) = answeredPage(pro: true); _ = gate  // the model holds its gate weakly: keep it alive
        let original = try #require(model.currentQuestion?.selectedAnswer)
        model.applyEdit(.steer(.whereGoing), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        let capMessage = "You've used this interview's Pro actions for today. Plain Generate still works."
        model.handle(.answerFailed(requestID: sent.requestID, message: capMessage))
        #expect(model.currentQuestion?.selectedAnswer?.id == original.id, "the previous answer is back")
        #expect(model.currentQuestion?.answers.count == 1, "the empty replacement is removed")
        #expect(model.navigatorNotice == capMessage, "shown quietly, never as a crash or modal")
        #expect(model.generationFailure == nil)
    }

    @Test
    func aProRefusalOnAnEditOpensThePaywall() throws {
        let (model, feed, gate) = answeredPage(pro: true)
        model.applyEdit(.steer(.whereGoing), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerFailed(requestID: sent.requestID, message: CopilotProviderError.proRequiredMessage))
        #expect(gate.paywalls == [.proFeature])
    }
}

// MARK: - Refusals become friendly messages

struct NavigatorErrorTests {
    @Test
    func statusesMapToMessagesAUserCanRead() {
        let body = Data(#"{"error":"limit_reached","reason":"interview_cap","message":"You've used this interview's Pro actions for today."}"#.utf8)
        #expect(NavigatorError.from(status: 429, body: body) == .limitReached("You've used this interview's Pro actions for today."))
        #expect(NavigatorError.from(status: 429, body: nil)?.userMessage.isEmpty == false)
        #expect(NavigatorError.from(status: 413, body: nil) == .tooLarge)
        #expect(NavigatorError.from(status: 403, body: nil) == .proRequired)
        #expect(NavigatorError.from(status: 404, body: Data(#"{"error":"feature_off"}"#.utf8)) == .featureOff)
        #expect(NavigatorError.from(status: 504, body: nil) == .timedOut)
        #expect(NavigatorError.from(status: 500, body: nil) == .unavailable)
        #expect(NavigatorError.from(status: 200, body: nil) == nil)
    }

    @Test
    func providerRefusalsCarryTheBackendsMessage() {
        #expect(CopilotProviderError.limited("Free drafts are paused for today.").userMessage == "Free drafts are paused for today.")
    }
}

// MARK: - Ask Next answers in one tap; Fix answer opens ready (2026-12-14)

@MainActor
struct AskNextOneTapAndPrefetchTests {
    typealias Support = ManualGenerationTests

    struct AlternativesClient: NavigatorClient {
        var found: [String]
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair {
            throw NavigatorError.unavailable
        }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion {
            throw NavigatorError.unavailable
        }
        func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String] { found }
    }

    private func suggestion(_ questions: [String]) throws -> AskNextSuggestion {
        let items = questions.map { ["text": $0, "based_on": "which company invested actually in Apple"] }
        let json = try JSONSerialization.data(withJSONObject: ["tag": "new_topic", "cue": "Moved to Apple investment", "questions": items])
        return try JSONDecoder().decode(AskNextSuggestion.self, from: json)
    }

    @Test
    func aTappedPillAsksForAnAnswerToItsFirstQuestion() throws {
        let action = try #require(InterviewScreenModel.askNextRequest(from: suggestion(["Which company invested in Apple?", "Who founded Apple?"])))
        #expect(action.kind == .request && action.id == "ask-next")
        #expect(action.title == "Which company invested in Apple?")
        #expect(action.instruction.contains("\"Which company invested in Apple?\""))
        #expect(try InterviewScreenModel.askNextRequest(from: suggestion([])) == nil)
        #expect(InterviewScreenModel.askNextRequest(from: nil) == nil)
    }

    @Test
    func aProTapWithNoSuggestionSendsNothing() {
        let (model, feed) = Support.make()
        let gate = FakeGate(allows: true, freeRemaining: nil)
        gate.isPro = true
        var caps = AccessSnapshot.Capabilities(); caps.ask_next = true
        gate.capabilities = caps
        model.accessGate = gate
        model.tapAskNextPill()
        #expect(feed.discussionRequests.isEmpty && gate.paywalls.isEmpty)
    }

    @Test
    func fixAnswerCandidatesArePrefetchedAndServedWithoutAnotherFetch() async throws {
        let (model, feed) = Support.make()
        let gate = FakeGate(allows: true, freeRemaining: nil)
        gate.isPro = true
        var caps = AccessSnapshot.Capabilities(); caps.fix_answer = true
        gate.capabilities = caps
        model.accessGate = gate
        model.navigatorClientOverride = AlternativesClient(found: ["How to say hi in Italian?"])
        Support.speak("What's the size of earth?", in: model)
        Support.tap(model, at: 0)
        Support.completeActiveRequest(model, feed)
        let question = try #require(model.currentQuestion)
        #expect(await model.questionAlternatives(for: question) == ["How to say hi in Italian?"])
        #expect(model.prefetchedAlternatives[question.id] == ["How to say hi in Italian?"], "ready for the sheet")
        // Served from the prefetch even if the backend now has nothing.
        model.navigatorClientOverride = AlternativesClient(found: [])
        #expect(await model.questionAlternatives(for: question) == ["How to say hi in Italian?"])
    }

    @Test
    func eachAnswerIsLabelledWithTheModelThatAnswersIt() throws {
        let (model, feed) = Support.make()
        #expect(model.answerTier == nil, "no gate (demo): no label")
        let gate = FakeGate(allows: true, freeRemaining: 5)
        model.accessGate = gate
        #expect(model.answerTier == .standard)
        gate.isPro = true
        #expect(model.answerTier == .standard, "Pro without the server's smarter model still gets the standard one")
        var caps = AccessSnapshot.Capabilities(); caps.smarter_model = true
        gate.capabilities = caps
        #expect(model.answerTier == .advanced)
        Support.speak("What's the size of earth?", in: model)
        Support.tap(model, at: 0)
        Support.completeActiveRequest(model, feed)
        #expect(try #require(model.currentQuestion).answers.last?.tier == .advanced)
        #expect(AnswerTier.advanced.label == "Advanced model" && AnswerTier.standard.label == "Standard model")
    }

    @Test
    func aFreeUserIsNeverPrefetchedFor() async throws {
        let (model, feed) = Support.make()
        let gate = FakeGate(allows: true, freeRemaining: 5)
        var caps = AccessSnapshot.Capabilities(); caps.fix_answer = true
        gate.capabilities = caps
        model.accessGate = gate
        model.navigatorClientOverride = AlternativesClient(found: ["x?"])
        Support.speak("What's the size of earth?", in: model)
        Support.tap(model, at: 0)
        Support.completeActiveRequest(model, feed)
        #expect(model.prefetchedAlternatives.isEmpty)
    }
}

// MARK: - Misheard words: the phone run of 2026-12-17 ("price system" for "file system")

@MainActor
struct MisheardCorrectionTests {
    typealias Support = ManualGenerationTests
    nonisolated static let heard = "Uh, what's the difference between POS and POC and, um, in Java, where is the price system saved?"

    /// Counts every navigator call, so "one tap, one request" can be checked.
    final class CountingClient: NavigatorClient, @unchecked Sendable {
        var calls: [String] = []
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair {
            calls.append("repair"); throw NavigatorError.unavailable
        }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion {
            calls.append("askNext"); throw NavigatorError.unavailable
        }
        func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String] {
            calls.append("alternatives"); return []
        }
    }

    /// The gate is returned so it stays alive: the model holds it weakly.
    private func proPage() -> (InterviewScreenModel, ManualGenerationTests.RecordingFeed, CountingClient, FakeGate) {
        let (model, feed) = Support.make()
        let gate = FakeGate(allows: true, freeRemaining: nil)
        gate.isPro = true
        var caps = AccessSnapshot.Capabilities(); caps.fix_answer = true
        gate.capabilities = caps
        model.accessGate = gate
        let client = CountingClient()
        model.navigatorClientOverride = client
        Support.speak(Self.heard, in: model)
        Support.tap(model, at: 0)
        Support.completeActiveRequest(model, feed)
        return (model, feed, client, gate)
    }

    private func priceRange() throws -> Range<Int> {
        let index = try #require(InterviewScreenModel.words(of: Self.heard).firstIndex(of: "price"))
        return index..<index + 1
    }

    @Test
    func aCorrectionReplacesWholeWordsOnly() {
        let pair = [SpeechCorrection(heard: "injury", meant: "engineering")]
        #expect(SpeechCorrection.apply(pair, to: "Five years of Injury, injury-free? injuryX") == "Five years of engineering, engineering-free? injuryX")
    }

    @Test
    func onlyTheChosenWordIsReplacedNeverItsSoundAlikes() throws {
        let fixed = try #require(InterviewScreenModel.replacing(try priceRange(), of: Self.heard, with: "file"))
        #expect(fixed == "Uh, what's the difference between POS and POC and, um, in Java, where is the file system saved?")
        let words = InterviewScreenModel.words(of: Self.heard)
        let two = try #require(words.firstIndex(of: "price"))
        #expect(InterviewScreenModel.replacing(two..<two + 2, of: Self.heard, with: "file system")?.hasSuffix("where is the file system saved?") == true,
                "two words, and the question mark after them, kept")
        let pos = try #require(words.firstIndex(of: "POS"))
        #expect(InterviewScreenModel.replacing(pos..<pos + 1, of: Self.heard, with: "POJO")?.contains("between POJO and POC") == true)
    }

    @Test
    func theHeardQuestionIsWhatWasSaidNotTheTitle() throws {
        let (model, _, _, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        #expect(model.heardQuestion(for: page) == Self.heard)
    }

    @Test
    func oneTapSendsOneRequestAndTheTitleChangesWithTheAnswer() throws {
        let (model, feed, client, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        let titleBefore = page.text
        let requestsBefore = feed.discussionRequests.count
        let callsBefore = client.calls.count
        model.fixMisheardWord(in: page, heard: Self.heard, words: try priceRange(), replacement: "file", now: Date().addingTimeInterval(60))
        #expect(feed.discussionRequests.count == requestsBefore + 1, "one request")
        #expect(client.calls.count == callsBefore, "no second request beside the fix (2026-12-17: it tripped the 800 ms burst gap)")
        let sent = try #require(feed.discussionRequests.last)
        #expect(sent.discussion.navigatorEdit == .fix(.wrongQuestion, question: "Uh, what's the difference between POS and POC and, um, in Java, where is the file system saved?"))
        #expect(model.currentQuestion?.text == titleBefore, "the title waits for the answer")
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        #expect(model.currentQuestion?.text == titleBefore)
        model.handle(.answerTopicResolved(requestID: sent.requestID, topic: "POS vs POC and the Java file system"))
        model.handle(.answerCompleted(requestID: sent.requestID, blocks: [.prose("Files are saved by the file system.")], highlight: nil))
        #expect(model.currentQuestion?.text == "POS vs POC and the Java file system", "title and answer change together")
        #expect(model.speechCorrections == [SpeechCorrection(heard: "price", meant: "file")])
    }

    @Test
    func aRefusedFixChangesNeitherTheTitleNorTheAnswer() throws {
        let (model, feed, _, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        let original = try #require(page.selectedAnswer)
        model.fixMisheardWord(in: page, heard: Self.heard, words: try priceRange(), replacement: "file", now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        model.handle(.answerFailed(requestID: sent.requestID, message: "That was a lot at once. Try again in a few seconds."))
        let after = try #require(model.currentQuestion)
        #expect(after.text == page.text, "the title stays")
        #expect(after.selectedAnswer?.id == original.id, "the old answer stays selected")
        #expect(model.speechCorrections.isEmpty, "nothing learned from a fix that did not happen")
    }

    @Test
    func aLearnedWordFixesOnlyThatWordInLaterQuestions() {
        let (model, _, _, gate) = proPage(); _ = gate
        model.learn([SpeechCorrection(heard: "price system", meant: "file system")])
        Support.speak("Where is the price list kept?", in: model)
        Support.speak("And who owns the price system?", in: model)
        let texts = model.questions.map(\.text)
        #expect(!texts.contains { $0.contains("file list") }, "a sound-alike is never replaced")
        #expect(model.correctionsNote.contains("«price system» means «file system»"))
    }

    @Test
    func checkMyDocumentsIsOneRequestAndLearnsNothing() throws {
        let (model, feed, client, gate) = proPage(); _ = gate
        let before = feed.discussionRequests.count
        model.applyEdit(.fix(.wrongDetail, text: InterviewScreenModel.checkDocumentsNote), now: Date().addingTimeInterval(60))
        #expect(feed.discussionRequests.count == before + 1 && client.calls.filter { $0 != "alternatives" }.isEmpty)
        #expect(model.speechCorrections.isEmpty)
    }

    // MARK: Round 3 (2026-12-17): "…the difference in JavaScript? for making uh, a while?"

    nonisolated static let jsLines = ["Uh, could you tell me uh, the difference in JavaScript?", "for making uh, a while?"]
    nonisolated static let jsHeard = "Uh, could you tell me uh, the difference in JavaScript? for making uh, a while?"

    @Test
    func aQuestionSplitInTwoIsReadWhole() throws {
        let found = try #require(QuestionLocator.latestQuestion(in: ["We use React at work."] + Self.jsLines))
        #expect(found.text == Self.jsHeard, "\"for\" is no longer lost with the first half")
        #expect(found.start == 1 && found.index == 2)
        let alone = try #require(QuestionLocator.latestQuestion(in: ["Thanks for joining.", "So how did you build the agent harness?", "I mean at Lumen Pay"]))
        #expect(alone.text == "So how did you build the agent harness?" && alone.start == 1, "a whole question is not joined")
        #expect(QuestionLocator.latestQuestion(in: [Self.heard])?.text == Self.heard)
    }

    @Test
    func fillersAndSmallWordsAreNeverMarked() {
        let tokens = InterviewScreenModel.words(of: Self.jsHeard)
        let byConfidence = FixAnswerSheet.markedRanges(tokens: tokens, misheard: [], lowConfidence: ["uh", "a", "making"])
        #expect(byConfidence.map { tokens[$0].joined(separator: " ") } == ["making"], "not \"uh,\" nor \"a\"")
        let ranked = FixAnswerSheet.markedRanges(
            tokens: tokens,
            misheard: [MisheardWord(heard: "uh,", maybe: ["a"]), MisheardWord(heard: "while", maybe: ["while loop"]), MisheardWord(heard: "making", maybe: ["for loop"])],
            lowConfidence: ["making", "javascript"])
        #expect(ranked.map { tokens[$0].joined(separator: " ") } == ["while?", "making", "JavaScript?"],
                "the backend's ranking first, then the recogniser's, fillers never, at most three")
        #expect(!RecognitionConfidence.isContentWord("uh,") && !RecognitionConfidence.isContentWord("a") && RecognitionConfidence.isContentWord("making"))
        let price = InterviewScreenModel.words(of: Self.heard)
        #expect(FixAnswerSheet.markedRanges(tokens: price, misheard: [], lowConfidence: ["uh", "um", "price"]).map { price[$0].joined() } == ["price"])
    }

    @Test
    func proposalsFillTheFieldForTheTappedWordOrTheBestGuesses() throws {
        let tokens = InterviewScreenModel.words(of: Self.jsHeard)
        let misheard = [MisheardWord(heard: "making", maybe: ["for loop", "map"]), MisheardWord(heard: "uh,", maybe: ["a"])]
        let making = try #require(tokens.firstIndex(of: "making"))
        let none = FixAnswerSheet.proposals(tokens: tokens, misheard: misheard, selection: nil)
        #expect(none == [FixAnswerSheet.Proposal(label: "making → for loop", fill: "for loop", words: making..<making + 1)],
                "nothing tapped: one chip per likely word, never a filler")
        let tapped = FixAnswerSheet.proposals(tokens: tokens, misheard: misheard, selection: making..<making + 1)
        #expect(tapped.map(\.fill) == ["for loop", "map"] && tapped.allSatisfy { $0.words == making..<making + 1 })
        let price = InterviewScreenModel.words(of: Self.heard)
        let p = try #require(price.firstIndex(of: "price"))
        #expect(FixAnswerSheet.proposals(tokens: price, misheard: [MisheardWord(heard: "price system", maybe: ["file system"])], selection: p..<p + 1).map(\.fill) == ["file system"],
                "a tapped word inside a longer misheard phrase still gets its proposals")
    }

    @Test
    func theFieldReadsExactReplacementsAndEverythingElseIsANote() throws {
        let js = InterviewScreenModel.words(of: Self.jsHeard)
        let jsIndex = try #require(js.firstIndex(of: "JavaScript?"))
        #expect(FixAnswerSheet.intent(of: "Java scripts not JavaScript", heardQuestion: Self.jsHeard) == .replace(words: jsIndex..<jsIndex + 1, with: "Java scripts"))
        #expect(FixAnswerSheet.intent(of: "Java scripts, not JavaScript.", heardQuestion: Self.jsHeard) == .replace(words: jsIndex..<jsIndex + 1, with: "Java scripts"))
        let making = try #require(js.firstIndex(of: "making"))
        #expect(FixAnswerSheet.intent(of: "making -> for loop", heardQuestion: Self.jsHeard) == .replace(words: making..<making + 1, with: "for loop"))
        #expect(FixAnswerSheet.intent(of: "making → for loop", heardQuestion: Self.jsHeard) == .replace(words: making..<making + 1, with: "for loop"),
                "a suggestion chip's own text")
        let price = InterviewScreenModel.words(of: Self.heard)
        let p = try #require(price.firstIndex(of: "price"))
        #expect(FixAnswerSheet.intent(of: "file system instead of price system", heardQuestion: Self.heard) == .replace(words: p..<p + 2, with: "file system"))
        #expect(FixAnswerSheet.intent(of: "\"file\" not \"price\"", heardQuestion: Self.heard) == .replace(words: p..<p + 1, with: "file"))
        // Anything else is a note: no replacement is guessed.
        #expect(FixAnswerSheet.intent(of: "I led 6 people, not 4", heardQuestion: Self.heard) == .note("I led 6 people, not 4"), "4 was never heard")
        #expect(FixAnswerSheet.intent(of: "Too generic, use my Lumen Pay work", heardQuestion: Self.heard) == .note("Too generic, use my Lumen Pay work"))
        #expect(FixAnswerSheet.intent(of: "file system", heardQuestion: Self.heard) == .note("file system"), "a bare word replaces nothing")
        #expect(FixAnswerSheet.intent(of: "POS not POS", heardQuestion: Self.heard) == .note("POS not POS"))
    }

    // 2026-12-21, from the phone: a sales call; "chatbox" typed alone changed nothing.
    nonisolated static let salesHeard = "Could you tell me what's different between an agent and a cellpot?"

    @Test
    func aWordTypedAloneReplacesTheFlaggedWord() throws {
        let tokens = InterviewScreenModel.words(of: Self.salesHeard)
        let flagged = try #require(FixAnswerSheet.markedRanges(tokens: tokens, misheard: [MisheardWord(heard: "cellpot", maybe: ["chatbot"])], lowConfidence: []).first)
        #expect(tokens[flagged] == ["cellpot?"])
        #expect(FixAnswerSheet.intent(of: "chatbox", heardQuestion: Self.salesHeard, flagged: flagged) == .replace(words: flagged, with: "chatbox"))
        #expect(FixAnswerSheet.intent(of: "chat bot", heardQuestion: Self.salesHeard, flagged: flagged) == .replace(words: flagged, with: "chat bot"))
        #expect(InterviewScreenModel.replacing(flagged, of: Self.salesHeard, with: "chatbot") == "Could you tell me what's different between an agent and a chatbot?",
                "the question mark stays")
        // Still notes: a short note, a sentence, the same word, or nothing flagged.
        #expect(FixAnswerSheet.intent(of: "too long", heardQuestion: Self.salesHeard, flagged: flagged) == .note("too long"))
        #expect(FixAnswerSheet.intent(of: "Focus on pricing for small teams", heardQuestion: Self.salesHeard, flagged: flagged) == .note("Focus on pricing for small teams"))
        #expect(FixAnswerSheet.intent(of: "cellpot", heardQuestion: Self.salesHeard, flagged: flagged) == .note("cellpot"))
        #expect(FixAnswerSheet.intent(of: "chatbox", heardQuestion: Self.salesHeard, flagged: nil) == .note("chatbox"))
        // The explicit forms keep working.
        #expect(FixAnswerSheet.intent(of: "chatbot not cellpot", heardQuestion: Self.salesHeard, flagged: flagged) == .replace(words: flagged, with: "chatbot"))
    }

    final class KindClient: NavigatorClient, @unchecked Sendable {
        var kinds: [String] = []
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair { throw NavigatorError.unavailable }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion { throw NavigatorError.unavailable }
        func alternativesWithMisheard(question: String, transcript: String, context: String, interviewID: String, sessionKind: String) async throws -> QuestionAlternatives {
            kinds.append(sessionKind); return QuestionAlternatives(questions: ["Could you tell me what's different between an agent and a chatbot?"], misheard: nil)
        }
    }

    @Test
    func didTheyAskIsToldItIsASalesCall() async throws {
        let (model, _, _, gate) = proPage(); _ = gate
        let client = KindClient()
        model.navigatorClientOverride = client
        model.sessionKindForNavigator = "sales-call"
        let page = try #require(model.currentQuestion)
        _ = await model.questionAlternatives(for: page)
        #expect(client.kinds.last == "sales-call")
    }

    @Test
    func theSessionKindTravelsWithAnswersAndDidTheyAsk() throws {
        var request = AnswerRequest(question: "q", projectInstructions: "", recentConversation: [], newInput: [], passages: [],
                                    language: "en", targetWordRange: [40, 80], projectID: "p")
        let none = try #require(String(data: JSONEncoder().encode(request), encoding: .utf8))
        #expect(!none.contains("sessionKind"), "older behaviour when unset")
        request.sessionKind = "sales-call"
        let sales = try #require(String(data: JSONEncoder().encode(request), encoding: .utf8))
        #expect(sales.contains("\"sessionKind\":\"sales-call\""))
    }

    @Test
    func javaScriptsNotJavaScriptReplacesOnlyThatWordInOneRequest() throws {
        let (model, feed, client, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        guard case .replace(let words, let meant) = FixAnswerSheet.intent(of: "file not price", heardQuestion: Self.heard) else {
            Issue.record("not read as a replacement"); return
        }
        let before = (feed.discussionRequests.count, client.calls.count)
        model.fixMisheardWord(in: page, heard: Self.heard, words: words, replacement: meant, now: Date().addingTimeInterval(60))
        #expect(feed.discussionRequests.count == before.0 + 1 && client.calls.count == before.1)
        #expect(feed.discussionRequests.last?.discussion.navigatorEdit
                == .fix(.wrongQuestion, question: "Uh, what's the difference between POS and POC and, um, in Java, where is the file system saved?"))
    }

    @Test
    func anEssentiallyUnchangedFixAddsNoVersion() throws {
        let (model, feed, _, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        let original = try #require(page.selectedAnswer)
        let versions = page.answers.count
        model.applyEdit(.fix(.wrongDetail, text: "Java scripts not JavaScript"), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        model.handle(.answerCompleted(requestID: sent.requestID, blocks: original.blocks, highlight: nil))
        let after = try #require(model.currentQuestion)
        #expect(after.answers.count == versions, "no v4 with the same answer")
        #expect(after.selectedAnswer?.id == original.id && after.text == page.text)
        #expect(model.navigatorNotice == InterviewScreenModel.noChangeNotice)
    }

    @Test
    func aChangedFixIsKept() throws {
        let (model, feed, _, gate) = proPage(); _ = gate
        let page = try #require(model.currentQuestion)
        let versions = page.answers.count
        model.applyEdit(.fix(.wrongDetail, text: "Java scripts not JavaScript"), now: Date().addingTimeInterval(60))
        let sent = try #require(feed.discussionRequests.last)
        model.handle(.answerStarted(requestID: sent.requestID, questionID: sent.questionID))
        model.handle(.answerCompleted(requestID: sent.requestID, blocks: [.prose("Java scripts are run by the JVM; JavaScript runs in the browser.")], highlight: nil))
        #expect(model.currentQuestion?.answers.count == versions + 1)
        #expect(model.navigatorNotice != InterviewScreenModel.noChangeNotice)
    }

    @Test
    func sameAnswerDetection() {
        let a: [AnswerBlock] = [.prose("A while loop checks its condition before each iteration, so the body may never run if the condition starts false."),
                                .prose("The condition is evaluated first, then the body executes only when it's true.")]
        var b = a; b[0] = .prose("A while loop checks its condition before each iteration, so the body might never run if the condition starts false.")
        #expect(InterviewScreenModel.essentiallySame(a, a) && InterviewScreenModel.essentiallySame(a, b))
        #expect(!InterviewScreenModel.essentiallySame(a, [.prose("A for loop runs a set number of times; a while loop runs until its condition is false.")]))
    }

    /// A lookup that waits until cancelled.
    final class SlowClient: NavigatorClient, @unchecked Sendable {
        var started = 0
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair { throw NavigatorError.unavailable }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion { throw NavigatorError.unavailable }
        func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String] {
            started += 1
            try await Task.sleep(for: .seconds(30))
            return ["Never shown?"]
        }
    }

    @Test
    func newSpeechCancelsALookupStillUnderWay() async throws {
        let (model, _, _, gate) = proPage(); _ = gate
        let slow = SlowClient()
        model.navigatorClientOverride = slow
        let page = try #require(model.currentQuestion)
        model.prefetchAlternatives(for: page)
        try await Task.sleep(for: .milliseconds(50))
        #expect(slow.started >= 1, "the lookup is under way (the finished answer may have started one too)")
        model.cancelPrefetchOnNewSpeech(TranscriptDelta(text: "And what about streams?", tokens: [], kind: .final, timestamp: 1))
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.prefetchedAlternatives[page.id] == nil, "nothing stale is cached")
        model.cancelPrefetchOnNewSpeech(TranscriptDelta(text: "and wh", tokens: [], kind: .volatile, timestamp: 2))
    }

    @Test
    func lowConfidenceWordsComeFromTheRecognisersOwnScores() {
        let runs: [(text: String, confidence: Double?)] = [("where is the", 0.92), ("price", 0.31), ("system saved", 0.8), ("um", nil)]
        #expect(RecognitionConfidence.lowWords(runs) == ["price"])
        #expect(RecognitionConfidence.suspects(in: Self.heard, lowConfidence: ["price", "pos", "the"], vocabulary: ["pos"]) == ["price"],
                "a common word is never a suspect, nor a term the CV and notes explain")
    }

    @Test
    func theFooterUndoStepsBackOneVersion() throws {
        typealias M = InterviewScreenModelTests
        let (model, feed) = M.makeModel()
        let question = M.detectAndGenerate("First?", answer: "The first attempt.", in: model, feed: feed)
        model.regenerate()
        let request = try #require(feed.requests.last)
        M.completeGeneration(requestID: request.requestID, questionID: question.id, blocks: [.prose("A second attempt.")], in: model)
        #expect(model.currentQuestion?.selectedAnswer?.version == 2)
        model.showPreviousVersion(of: question.id)
        #expect(model.currentQuestion?.selectedAnswer?.version == 1)
        #expect(model.currentQuestion?.answers.count == 2, "nothing is deleted")
        model.showPreviousVersion(of: question.id)
        #expect(model.currentQuestion?.selectedAnswer?.version == 1, "v1 is the first: nothing earlier")
    }
}

// MARK: - Repair never blocks Generate

struct QuestionRepairClientTests {
    struct StubClient: NavigatorClient {
        var repairResult: QuestionRepair?
        var delay: Duration = .zero
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair {
            try await Task.sleep(for: delay)
            guard let repairResult else { throw NavigatorError.unavailable }
            return repairResult
        }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion {
            throw NavigatorError.unavailable
        }
    }

    private func request(_ newInput: [String], instructions: String = "Built an agent harness for Claude Code.") -> AnswerRequest {
        AnswerRequest(question: newInput.joined(separator: " "), projectInstructions: instructions, recentConversation: newInput,
                      newInput: newInput, passages: [], language: "en", targetWordRange: [40, 80], projectID: "p")
    }

    @Test
    func aConfidentRepairReplacesTheHeardQuestion() async {
        let client = StubClient(repairResult: QuestionRepair(heard: "Have you worked with Klotkod?", question: "Have you worked with Claude Code?", changed: true, unsure: false))
        let out = await CopilotSessionCoordinator.repaired(request(["Have you worked with Klotkod?"]), client: client, sessionKind: "interview")
        #expect(out.newInput == ["Have you worked with Claude Code?"])
        #expect(out.question == "Have you worked with Claude Code?")
        #expect(out.recentConversation == ["Have you worked with Claude Code?"])
    }

    @Test
    func unsureOrUnchangedLeavesTheRequestAsHeard() async {
        let unsure = StubClient(repairResult: QuestionRepair(heard: "q?", question: "other?", changed: true, unsure: true))
        let heard = request(["How did you scale the database?"])
        #expect(await CopilotSessionCoordinator.repaired(heard, client: unsure, sessionKind: "interview").newInput == heard.newInput)
        let failing = StubClient(repairResult: nil)
        #expect(await CopilotSessionCoordinator.repaired(heard, client: failing, sessionKind: "interview").newInput == heard.newInput)
    }

    @Test
    func aSlowRepairIsAbandonedAtTheTimeLimit() async {
        let slow = StubClient(repairResult: QuestionRepair(heard: "a", question: "b", changed: true, unsure: false), delay: .seconds(5))
        let started = ContinuousClock.now
        let out = await CopilotSessionCoordinator.repaired(request(["Have you worked with Klotkod?"]), client: slow, sessionKind: "interview")
        let elapsed = ContinuousClock.now - started
        #expect(out.newInput == ["Have you worked with Klotkod?"], "sent as heard")
        #expect(elapsed < .seconds(Navigator.repairTimeout + 0.8), "Generate waits at most about the limit")
    }

    final class SuspectClient: NavigatorClient, @unchecked Sendable {
        var sentSuspects: [[String]] = []
        let result: QuestionRepair
        init(result: QuestionRepair) { self.result = result }
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair { result }
        func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String, suspects: [String]) async throws -> QuestionRepair {
            sentSuspects.append(suspects); return result
        }
        func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion { throw NavigatorError.unavailable }
    }

    @Test
    func aLowConfidenceWordIsRepairedEvenWithNoCv() async {
        let heard = MisheardCorrectionTests.heard
        let fixed = heard.replacingOccurrences(of: "price system", with: "file system")
        let client = SuspectClient(result: QuestionRepair(heard: heard, question: fixed, changed: true, unsure: false))
        let out = await CopilotSessionCoordinator.repaired(request([heard], instructions: ""), client: client, sessionKind: "interview", lowConfidence: ["price"])
        #expect(client.sentSuspects == [["price"]], "the recogniser's suspect is sent")
        #expect(out.newInput == [fixed])
        let quiet = SuspectClient(result: QuestionRepair(heard: heard, question: fixed, changed: true, unsure: false))
        let untouched = await CopilotSessionCoordinator.repaired(request([heard], instructions: ""), client: quiet, sessionKind: "interview", lowConfidence: [])
        #expect(quiet.sentSuspects.isEmpty && untouched.newInput == [heard], "no suspect and no CV: nothing is sent")
    }

    @Test
    func aRepairedSplitQuestionReplacesBothHalves() async {
        let lines = MisheardCorrectionTests.jsLines
        let fixed = "Could you tell me the difference between a for loop and a while loop in JavaScript?"
        let client = SuspectClient(result: QuestionRepair(heard: MisheardCorrectionTests.jsHeard, question: fixed, changed: true, unsure: false))
        let out = await CopilotSessionCoordinator.repaired(request(lines, instructions: ""), client: client, sessionKind: "interview", lowConfidence: ["making"])
        #expect(client.sentSuspects == [["making"]], "the whole question is sent, its suspect with it")
        #expect(out.newInput == [fixed], "both halves become the one repaired question")
    }

    @Test
    func withNoCvOrNotesNothingIsSent() async {
        let client = StubClient(repairResult: QuestionRepair(heard: "a", question: "b", changed: true, unsure: false))
        let heard = request(["Have you worked with Klotkod?"], instructions: "")
        #expect(await CopilotSessionCoordinator.repaired(heard, client: client, sessionKind: "interview").newInput == heard.newInput)
    }
}

// MARK: - Vocabulary hints and the latest question

struct VocabularyHintTests {
    @Test
    func distinctiveTermsComeFromTheCvAndNotes() {
        let terms = VocabularyHints.terms(from: """
        Amira Haddad — Senior Backend Engineer at Lumen Pay.
        Built an agent harness for Claude Code; runs services on Kubernetes with Terraform and AWS.
        Uses Node.js, MongoDB, GPT-4 and C++.
        """)
        for expected in ["Kubernetes", "Terraform", "AWS", "Node.js", "MongoDB", "GPT-4", "C++", "Claude Code", "Lumen Pay"] {
            #expect(terms.contains(expected), "\(expected) in \(terms)")
        }
        for ordinary in ["Built", "with", "and", "runs", "Senior"] {
            #expect(!terms.contains(ordinary), "\(ordinary) is not a term")
        }
        #expect(terms.count <= VocabularyHints.maximumTerms)
    }

    @Test
    func theLatestQuestionIsFoundWithoutSpeakerLabels() {
        let lines = ["Thanks for joining.", "So how did you build the agent harness?", "I mean at Lumen Pay"]
        #expect(QuestionLocator.latestQuestion(in: lines)?.text == "So how did you build the agent harness?")
        #expect(QuestionLocator.latestQuestion(in: ["Tell me about Kubernetes"])?.index == 0)
        #expect(QuestionLocator.latestQuestion(in: []) == nil)
    }

    @Test
    func recentTextIsBoundedToAboutTheLastMinuteAndAHalf() {
        let lines = (0..<200).map { "line \($0) with five words" }
        let recent = QuestionLocator.recentText(lines)
        #expect(recent.split(separator: " ").count <= Int(Navigator.recentWindow * 2.5) + 5)
        #expect(recent.hasSuffix("line 199 with five words"))
    }
}

// MARK: - Creator discount (owner, 2026-12-21: 30% off with a creator's code)

@MainActor
struct CreatorDiscountTests {
    @Test
    func theDiscountComesFromTheBuildAndZeroMeansNone() {
        #expect(CreatorReferral.resolveDiscount("30") == 30)
        #expect(CreatorReferral.resolveDiscount(" 30 ") == 30)
        #expect(CreatorReferral.resolveDiscount("0") == nil && CreatorReferral.resolveDiscount("") == nil)
        #expect(CreatorReferral.resolveDiscount(nil) == nil && CreatorReferral.resolveDiscount("$(CREATOR_DISCOUNT_PERCENT)") == nil)
        #expect(CreatorReferral.resolveDiscount("95") == nil, "never more than 90%")
    }

    @Test
    func theOfferCodePageCarriesTheCreatorsCode() {
        #expect(CreatorReferral.offerCodeURL(for: "sarah30")?.absoluteString
                == "https://apps.apple.com/redeem?ctx=offercodes&id=6817500016&code=SARAH30")
        #expect(CreatorReferral.offerCodeURL(for: "a&b=c d")?.absoluteString.hasSuffix("&code=ABCD") == true, "only letters and digits are sent")
        #expect(CreatorReferral.offerCodeURL(for: "--") == nil)
    }
}
