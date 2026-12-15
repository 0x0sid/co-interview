import Foundation
import SwiftUI

/// The content the interview screen shows. Plain value types with no provider, network or
/// persistence in sight: the screen is driven by an `InterviewFeed`, and this is what a feed emits.

/// One block of an answer.
///
/// **Why an answer is blocks and not one string:** the code card is excluded from speech-following,
/// and the cleanest way to guarantee that is for the aligned text never to contain it. `proseText`
/// is what the reader aligns against; `.code` blocks are rendered beside it and are not in the
/// token sequence at all.
enum AnswerBlock: Equatable, Sendable, Identifiable {
    case prose(String)
    /// `language` is the fence's tag (```java), for syntax colours; nil when there was none.
    case code(String, language: String? = nil)

    var id: String {
        switch self {
        case .prose(let text): "p:\(text)"
        case .code(let text, _): "c:\(text)"
        }
    }

    /// Splits generated text into prose and code **in the order it was written**.
    ///
    /// The model marks code with fenced blocks, which is the only structure the answer prompt asks
    /// for. A fence that never closes is treated as code to the end rather than dropped — text that
    /// arrived should stay visible — and everything else is prose.
    static func parsed(from text: String) -> [AnswerBlock] {
        guard text.contains("```") else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : paragraphs(of: trimmed)
        }
        var blocks: [AnswerBlock] = []
        var isCode = false
        var language: String?
        var current: [String] = []

        func flush() {
            let joined = current.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            current = []
            guard !joined.isEmpty else { return }
            blocks.append(contentsOf: isCode ? [.code(joined, language: language)] : paragraphs(of: joined))
        }

        for line in text.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix("```") {
                flush()
                isCode.toggle()
                let tag = trimmedLine.dropFirst(3).trimmingCharacters(in: .whitespaces)
                language = isCode && !tag.isEmpty ? tag : nil
                continue
            }
            current.append(line)
        }
        flush()
        return blocks
    }

    /// Blank lines separate paragraphs, and each paragraph is its own prose block so the reader
    /// aligns against one paragraph at a time. A line starting "- " (`AnswerStructure`) is a point
    /// of its own even without a blank line before it; the block keeps its prefix and any `==`
    /// markers, so the stored answer is the source and reopening it rebuilds the same points.
    private static func paragraphs(of text: String) -> [AnswerBlock] {
        var blocks: [String] = []
        for paragraph in text.components(separatedBy: "\n\n") {
            var current: String?
            for line in paragraph.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                if AnswerStructure.isBullet(trimmed) {
                    if let current { blocks.append(current) }
                    current = trimmed
                } else if let existing = current {
                    current = existing + " " + trimmed
                } else {
                    current = trimmed
                }
            }
            if let current { blocks.append(current) }
        }
        return blocks.map { .prose($0) }
    }
}

/// One generated answer. A question keeps every version it has had (§4: Regenerate keeps the
/// previous one), so these are appended, never replaced.
/// The two answer models, as the user sees them.
enum AnswerTier: Equatable, Sendable {
    case advanced, standard

    var label: String { self == .advanced ? "Advanced model" : "Standard model" }
}

struct InterviewAnswer: Identifiable, Equatable, Sendable {
    let id: UUID
    /// 1-based. Shown as "v2 · Generated just now" once there is more than one.
    let version: Int
    var blocks: [AnswerBlock]
    /// The word the design highlights in the primary colour.
    var highlight: String?
    var isComplete: Bool
    /// Finished, but not finished *well*: generation stopped early or failed after some text had
    /// already arrived. The text stays readable and the page says so, because silently presenting a
    /// truncated answer as complete is worse than showing less.
    var isIncomplete: Bool = false
    /// Set when the model reported that this answer asks for context or clarification instead of
    /// answering. It changes what is offered next, never the text.
    var need: AnswerNeed?
    /// Restored from a session the app stopped in the middle of: the text is as far as it got, and
    /// nothing was re-sent. Retry is offered; it never happens by itself.
    var isInterrupted: Bool = false
    /// Why it failed, kept with the answer so a restored session can still say it.
    var failureMessage: String?
    /// Which file excerpts the request carried, and which the model cited. Nil for a request with no
    /// files.
    var provenance: AnswerProvenance?
    /// Which model answered, for the small label under the answer (owner, 2026-12-15). Set when the
    /// answer starts, from Pro and the server's `smarter_model` capability — the same rule the server
    /// uses to pick the model. Nil in the demo and in restored sessions, which then show no label.
    var tier: AnswerTier?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        version: Int,
        blocks: [AnswerBlock] = [],
        highlight: String? = nil,
        isComplete: Bool = false,
        isIncomplete: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.version = version
        self.blocks = blocks
        self.highlight = highlight
        self.isComplete = isComplete
        self.isIncomplete = isIncomplete
        self.createdAt = createdAt
    }

    /// Whether this answer is shown with the structured presentation: lead, points and anchors.
    ///
    /// A saved plain answer (every answer before this format) is not, and renders exactly as it
    /// always did. An answer still streaming always is, so nothing about how it looks can flip when
    /// its first point or anchor arrives: no heuristic keyword weight appears and disappears.
    var usesStructuredPresentation: Bool {
        !isComplete || AnswerStructure.isStructured(blocks)
    }

    /// The text the reader follows: prose only, paragraphs separated by a blank line so
    /// `ScriptIndex` segments them as separate paragraphs.
    ///
    /// The shown text only (`AnswerStructure.spokenText`): no bullet prefix and no `==` markers ever
    /// reach tokenisation, alignment or speech. For an old plain answer it is the prose unchanged.
    var proseText: String {
        AnswerStructure.spokenText(of: blocks)
    }

    var codeBlocks: [String] {
        blocks.compactMap { block -> String? in
            if case .code(let code, _) = block { return code }
            return nil
        }
    }
}

struct FollowUp: Identifiable, Equatable, Sendable {
    enum Likelihood: String, Sendable {
        case likely, possible, lessLikely

        var label: String {
            switch self {
            case .likely: "Likely"
            case .possible: "Possible"
            case .lessLikely: "Less likely"
            }
        }

        /// Green, amber, grey. Red belongs to the recording mark and nothing else.
        var color: Color {
            switch self {
            case .likely: InterviewTheme.Color.likely
            case .possible: InterviewTheme.Color.possible
            case .lessLikely: InterviewTheme.Color.lessLikely
            }
        }
    }

    let id: UUID
    let likelihood: Likelihood
    let text: String

    init(id: UUID = UUID(), likelihood: Likelihood, text: String) {
        self.id = id
        self.likelihood = likelihood
        self.text = text
    }
}

/// A question the feed detected, with its answers.
struct InterviewQuestion: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    var answers: [InterviewAnswer]
    var followUps: [FollowUp]
    /// Which version is on screen. Switching between versions is out of scope for this pass, so it
    /// is always the newest — but the older ones are kept, not overwritten.
    var selectedAnswerID: UUID?

    init(
        id: UUID = UUID(),
        text: String,
        answers: [InterviewAnswer] = [],
        followUps: [FollowUp] = [],
        selectedAnswerID: UUID? = nil
    ) {
        self.id = id
        self.text = text
        self.answers = answers
        self.followUps = followUps
        self.selectedAnswerID = selectedAnswerID ?? answers.last?.id
    }

    var selectedAnswer: InterviewAnswer? {
        guard let selectedAnswerID else { return answers.last }
        return answers.first { $0.id == selectedAnswerID } ?? answers.last
    }

    var hasEarlierVersions: Bool { answers.count > 1 }
}

/// One line of the live transcript strip.
///
/// The `id` is the transcriber's own utterance identity, which is what makes a revision an **update
/// to a line** rather than a second copy of it: speech recognition rewrites what it heard several
/// times before settling, and the strip must show that happening in place.
struct TranscriptLine: Identifiable, Equatable, Sendable {
    let id: UUID
    var text: String
    /// Detected question lines are underlined in the primary colour and tap to select their page.
    var isDetectedQuestion: Bool
    /// Set once the question it announced has a page.
    var questionID: UUID?
    /// False while the transcriber may still revise this line. Finalized history is never rewritten.
    var isFinal: Bool
    /// How many times the recogniser has revised this utterance, from `ConversationLog`.
    ///
    /// Carried so a diagnostic can show that a partial and its finalized form are the *same* line at
    /// two revisions rather than two pieces of speech — the distinction that decides whether a
    /// sentence was sent once or twice.
    var revision: Int

    init(
        id: UUID = UUID(),
        text: String,
        isDetectedQuestion: Bool = false,
        questionID: UUID? = nil,
        isFinal: Bool = true,
        revision: Int = 0
    ) {
        self.id = id
        self.text = text
        self.isDetectedQuestion = isDetectedQuestion
        self.questionID = questionID
        self.isFinal = isFinal
        self.revision = revision
    }
}

/// What the user typed in the context panel. Kept when the panel collapses. Files live in
/// `SessionFiles`.
struct ContextState: Equatable, Sendable {
    var note: String = ""

    /// Additions are separated by a blank line, so one addition may itself span several lines.
    /// (A note saved before multi-line additions reads as a single addition.)
    static let separator = "\n\n"

    /// The note after adding a typed draft, or nil when there is nothing to add: a blank draft, or
    /// one already in the note (a second tap, or the same text again). Each addition is its own
    /// paragraph, so earlier context is kept and the answers see all of it.
    static func adding(_ draft: String, to note: String) -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let current = ContextState(note: note).entries
        // Also any single line, so a note saved before multi-line additions still catches repeats.
        let lines = note.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !current.contains(text), !lines.contains(text) else { return nil }
        return (current + [text]).joined(separator: separator)
    }

    /// Each addition, in the order it was added.
    var entries: [String] {
        note.components(separatedBy: Self.separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The note without one addition — its Clear in the transcript.
    func removing(_ entry: String) -> String {
        entries.filter { $0 != entry }.joined(separator: Self.separator)
    }

    /// Speech and added context in the order they happened, for the expanded transcript: each
    /// addition right after the speech line that was newest when it was added (`anchors`). One with
    /// no known place — added before anything was said, or kept from a reopened session — comes first.
    static func rows(lines: [TranscriptLine], entries: [String], anchors: [String: UUID]) -> [TranscriptRow] {
        let shown = Set(lines.map(\.id))
        var rows = entries.filter { anchors[$0].map { !shown.contains($0) } ?? true }.map(TranscriptRow.context)
        for line in lines {
            rows.append(.speech(line))
            rows += entries.filter { anchors[$0] == line.id }.map(TranscriptRow.context)
        }
        return rows
    }
}

/// One row of the expanded transcript: something said, or context the user added.
enum TranscriptRow: Identifiable, Equatable {
    case speech(TranscriptLine)
    case context(String)

    var id: String {
        switch self {
        case .speech(let line): line.id.uuidString
        case .context(let text): "context:" + text
        }
    }
}

/// What the recording mark in the header is saying.
enum RecordingState: Equatable, Sendable {
    /// Red, softly glowing, slowly pulsing (unless Reduce Motion is on).
    case live
    /// Hollow and grey. The session is open; new speech is not being processed.
    case paused
    /// Nothing is listening, and the mark is hidden entirely.
    case off

    var accessibilityLabel: String? {
        switch self {
        case .live: "Listening"
        case .paused: "Listening paused"
        case .off: nil
        }
    }
}

/// Where the screen's content comes from. Demo is scripted; live needs a service this build has no
/// connection to.
enum InterviewMode: Equatable, Sendable {
    case demo
    case live
}
