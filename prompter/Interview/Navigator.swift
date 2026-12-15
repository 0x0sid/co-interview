import Foundation

/// Release 1.5 Pro features beside the answer: Fix answer, the steer chip, question repair, Ask Next.
///
/// **Every one is Pro-only and server-checked.** The app shows the controls to everyone — locked, with a
/// lock icon, for free users, whose tap opens the paywall — and the backend refuses non-Pro with 403
/// whatever the app thinks. None of them uses a free draft. Each is shown only while the backend's
/// `/v1/access` says its capability is live, so switching one off on Fly removes it without a release.
///
/// **What leaves the phone** is what Generate already sends (CV, notes, the conversation as text), so
/// all of it sits behind the same AI consent screen. Audio never leaves the phone.

/// What a Fix answer or steer tap asks the backend to do to the answer on screen. The backend — not
/// the app — chooses the instruction for each; only "Wrong question" carries user-edited text, and
/// that text is the question itself.
struct NavigatorEdit: Codable, Equatable, Sendable {
    /// `misheardWord` (2026-12-14): the user types the word that was misheard and the question is
    /// reworked with it. `movedOn` left the sheet that day; the backend still accepts it.
    enum FixMode: String, Codable, Sendable { case wrongQuestion = "wrong_question", misheardWord = "misheard_word", movedOn = "moved_on", wrongDetail = "wrong_detail" }
    enum Detail: String, Codable, Sendable, CaseIterable { case tooGeneric = "too_generic", wrongFact = "wrong_fact", wrongTone = "wrong_tone" }
    enum Direction: String, Codable, Sendable { case whereGoing = "where_going", shorter }

    enum Kind: Codable, Equatable, Sendable {
        /// `text`: the misheard word (`misheardWord`) or what is wrong, in the user's words (`wrongDetail`).
        case fix(FixMode, detail: Detail? = nil, question: String? = nil, text: String? = nil)
        case steer(Direction)
    }
    let kind: Kind

    static func fix(_ mode: FixMode, detail: Detail? = nil, question: String? = nil, text: String? = nil) -> NavigatorEdit {
        NavigatorEdit(kind: .fix(mode, detail: detail, question: question, text: text))
    }
    static func steer(_ direction: Direction) -> NavigatorEdit { NavigatorEdit(kind: .steer(direction)) }

    /// The endpoint, and the field the backend reads.
    var path: String {
        switch kind {
        case .fix: "v1/navigator/fix"
        case .steer: "v1/navigator/steer"
        }
    }
    var fixPayload: FixPayload? {
        guard case let .fix(mode, detail, question, text) = kind else { return nil }
        return FixPayload(mode: mode.rawValue, detail: detail?.rawValue, question: question,
                          word: mode == .misheardWord ? text : nil,
                          note: mode == .wrongDetail ? text : nil)
    }
    var steerPayload: SteerPayload? {
        guard case let .steer(direction) = kind else { return nil }
        return SteerPayload(direction: direction.rawValue)
    }

    /// Shown while it writes, and in the request label. Never sent.
    var label: String {
        switch kind {
        case .fix(.wrongQuestion, _, _, _): "Fixing: wrong question"
        case .fix(.misheardWord, _, _, _): "Fixing: misheard word"
        case .fix(.movedOn, _, _, _): "Fixing: catching up"
        case .fix(.wrongDetail, .tooGeneric?, _, _): "Fixing: more specific"
        case .fix(.wrongDetail, .wrongFact?, _, _): "Fixing: facts from your CV"
        case .fix(.wrongDetail, .wrongTone?, _, _): "Fixing: tone"
        case .fix(.wrongDetail, _, _, _): "Fixing: your correction"
        case .steer(.whereGoing): "Where it's going"
        case .steer(.shorter): "Shorter"
        }
    }

    /// Whether this edit counts against Fix answer's own sub-limit (the server decides; this is for
    /// tests and labels only).
    var isFix: Bool { if case .fix = kind { true } else { false } }
}

struct FixPayload: Encodable, Equatable, Sendable {
    let mode: String
    let detail: String?
    let question: String?
    /// The word that was misheard, as the user typed it (`misheard_word`). Omitted when nil.
    var word: String? = nil
    /// What is wrong with the answer, in the user's words (`wrong_detail`). Omitted when nil.
    var note: String? = nil
}

struct SteerPayload: Encodable, Equatable, Sendable {
    let direction: String
}

/// What the screen can offer, from Pro and the backend's capabilities. One place decides, so the
/// chips, the sheet and the pill can never disagree about what is locked.
struct NavigatorAvailability: Equatable, Sendable {
    /// The control is shown (its capability is live).
    var showsFix = false
    var showsSteer = false
    var showsAskNext = false
    /// Repair runs silently before a Pro Generate.
    var repairsQuestions = false
    /// Shown but locked: a tap opens the paywall.
    var isLocked = true

    static let none = NavigatorAvailability()

    init(showsFix: Bool = false, showsSteer: Bool = false, showsAskNext: Bool = false, repairsQuestions: Bool = false, isLocked: Bool = true) {
        self.showsFix = showsFix
        self.showsSteer = showsSteer
        self.showsAskNext = showsAskNext
        self.repairsQuestions = repairsQuestions
        self.isLocked = isLocked
    }

    init(isPro: Bool, capabilities caps: AccessSnapshot.Capabilities) {
        showsFix = caps.fix_answer
        showsSteer = caps.steer
        // Ask Next ("new topic detected") was removed from the live screen on 2026-12-15 (owner:
        // "useless"): never shown and never requested, whatever the server's capability says.
        showsAskNext = false
        repairsQuestions = isPro && caps.question_repair
        isLocked = !isPro
    }
}

// MARK: - Repair and Ask Next (JSON, not streamed)

/// The question as repaired by the backend (`POST /v1/navigator/repair`).
struct QuestionRepair: Decodable, Equatable, Sendable {
    let heard: String
    let question: String
    let changed: Bool
    let unsure: Bool
}

/// One Ask Next suggestion: a question the user could ask, and the exact transcript words behind it.
struct AskNextSuggestion: Decodable, Equatable, Sendable {
    struct Question: Decodable, Equatable, Sendable, Identifiable {
        let text: String
        let based_on: String
        var id: String { text }
    }
    enum Tag: String, Decodable, Sendable {
        case vague, objection, budget, new_topic

        var title: String {
            switch self {
            case .vague: "Vague"
            case .objection: "Objection"
            case .budget: "Budget"
            case .new_topic: "New topic"
            }
        }
    }
    let tag: Tag?
    let cue: String?
    let questions: [Question]
}

/// Errors the navigator calls show, quietly and in words, never as a crash or a modal.
enum NavigatorError: Error, Equatable, Sendable {
    /// 429: a cap or the burst limit. The backend's own friendly message.
    case limitReached(String)
    /// 413: the transcript or notes were too long to send.
    case tooLarge
    /// 403: not Pro (the app should already have shown the lock).
    case proRequired
    /// 404 feature_off: switched off on the server since the app last asked.
    case featureOff
    case timedOut
    case unavailable

    var userMessage: String {
        switch self {
        case .limitReached(let message): message
        case .tooLarge: "This conversation is too long to send in one go. Try again in a moment."
        case .proRequired: "This is part of Pro."
        case .featureOff: "This isn't available right now."
        case .timedOut: "That took too long. Try again."
        case .unavailable: "Couldn't reach Neverblank. Try again."
        }
    }

    /// Maps an HTTP status and body to an error. Nil for success.
    static func from(status: Int, body: Data?) -> NavigatorError? {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        switch status {
        case 200..<300: return nil
        case 403: return .proRequired
        case 404: return .featureOff
        case 408, 504: return .timedOut
        case 413: return .tooLarge
        case 429: return .limitReached((json?["message"] as? String) ?? "You've reached today's limit for this. Plain Generate still works.")
        default: return .unavailable
        }
    }
}

/// The JSON navigator endpoints. Streaming ones (Fix, Steer) go through the answer stream instead.
protocol NavigatorClient: Sendable {
    func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair
    func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion
    /// Fix answer's "Did they ask…?": up to three other questions the speaker may have meant.
    func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String]
    /// Fix answer's "Misheard or wrong?" note → the misheard word pairs to apply to the whole session.
    func corrections(note: String, question: String, questions: [String], transcript: String, interviewID: String) async throws -> [SpeechCorrection]
}

extension NavigatorClient {
    func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String] { [] }
    func corrections(note: String, question: String, questions: [String], transcript: String, interviewID: String) async throws -> [SpeechCorrection] { [] }
}

/// A word speech recognition got wrong in this session, and what was really said (2026-12-15).
/// Applied to every question and told to every later answer.
struct SpeechCorrection: Codable, Equatable, Sendable {
    let heard: String
    let meant: String

    /// Replaces every whole-word, case-insensitive occurrence of each heard form.
    static func apply(_ corrections: [SpeechCorrection], to text: String) -> String {
        var result = text
        for correction in corrections where !correction.heard.isEmpty {
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: correction.heard) + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                    withTemplate: NSRegularExpression.escapedTemplate(for: correction.meant))
        }
        return result
    }

    /// The device's own reading of a note, used when the backend cannot be asked: "X, not Y",
    /// "X instead of Y", "not Y but X", "Y → X", "Y should be X". Kept only if Y was really heard.
    static func fromNote(_ note: String, heardIn said: String) -> [SpeechCorrection] {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
        let patterns: [(String, meant: Int, heard: Int)] = [
            ("^(?:they said |it was |i said |he said |she said )?(.+?),?\\s+not\\s+(.+)$", 1, 2),
            ("^(.+?)\\s+instead of\\s+(.+)$", 1, 2),
            ("^not\\s+(.+?),?\\s+but\\s+(.+)$", 2, 1),
            ("^(.+?)\\s*(?:->|→|=>)\\s*(.+)$", 2, 1),
            ("^(.+?)\\s+(?:should be|means|meant|is actually|was actually)\\s+(.+)$", 2, 1),
        ]
        let strip: (String) -> String = { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'«»“” ")) }
        for (pattern, meantAt, heardAt) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let heardRange = Range(match.range(at: heardAt), in: text),
                  let meantRange = Range(match.range(at: meantAt), in: text) else { continue }
            let heard = strip(String(text[heardRange])), meant = strip(String(text[meantRange]))
            guard !heard.isEmpty, !meant.isEmpty, heard.split(separator: " ").count <= 4, meant.split(separator: " ").count <= 4,
                  heard.lowercased() != meant.lowercased(),
                  apply([SpeechCorrection(heard: heard, meant: "\u{1}")], to: said).contains("\u{1}") else { return [] }
            return [SpeechCorrection(heard: heard, meant: meant)]
        }
        return []
    }
}

/// `POST /v1/navigator/corrections`.
struct SpeechCorrections: Decodable, Sendable {
    let corrections: [SpeechCorrection]
}

/// `POST /v1/navigator/alternatives`.
struct QuestionAlternatives: Decodable, Equatable, Sendable {
    let questions: [String]
}

struct BackendNavigatorClient: NavigatorClient {
    let baseURL: URL
    let authorization: String
    var session: URLSession = .shared

    func repair(question: String, transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> QuestionRepair {
        try await post("v1/navigator/repair", [
            "question": question, "transcript": transcript, "context": context,
            "session_kind": sessionKind, "interview_id": interviewID,
        ], timeout: Navigator.repairTimeout)
    }

    func askNext(transcript: String, context: String, sessionKind: String, interviewID: String) async throws -> AskNextSuggestion {
        try await post("v1/navigator/suggest", [
            "transcript": transcript, "context": context, "session_kind": sessionKind, "interview_id": interviewID,
        ], timeout: 10)
    }

    func alternatives(question: String, transcript: String, context: String, interviewID: String) async throws -> [String] {
        let reply: QuestionAlternatives = try await post("v1/navigator/alternatives", [
            "question": question, "transcript": transcript, "context": context, "interview_id": interviewID,
        ], timeout: 8)
        return reply.questions
    }

    func corrections(note: String, question: String, questions: [String], transcript: String, interviewID: String) async throws -> [SpeechCorrection] {
        let reply: SpeechCorrections = try await post("v1/navigator/corrections", [
            "note": note, "question": question, "questions": questions, "transcript": transcript, "interview_id": interviewID,
        ], timeout: 8)
        return reply.corrections
    }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], timeout: TimeInterval) async throws -> T {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw NavigatorError.timedOut
        } catch {
            throw NavigatorError.unavailable
        }
        if let error = NavigatorError.from(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data) { throw error }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw NavigatorError.unavailable }
        return value
    }
}

enum Navigator {
    /// Repair must never hold Generate up for long: past this the question is sent as heard. The
    /// backend answers at once when its matcher is sure and gives its model 1 s when unsure; this is
    /// that second plus the network.
    static let repairTimeout: TimeInterval = 1.2
    /// How much recent speech repair and "moved on" look at.
    static let recentWindow: TimeInterval = 90
    /// How long Undo stays offered after a Fix or steer replaced an answer.
    static let undoWindow: TimeInterval = 5
    /// Ask Next: a pause this long after the other side spoke is a natural moment.
    static let askNextPause: TimeInterval = 2.5
    /// Ask Next: never two suggestions closer than this (the server also enforces its own gap).
    static let askNextMinimumGap: TimeInterval = 25
}
