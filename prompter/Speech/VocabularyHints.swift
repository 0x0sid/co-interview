import Foundation

/// Release 1.5 (Pro, "Hears it right"): the distinctive words of a session's CV, job description and
/// notes, handed to the on-device recognizer as contextual vocabulary.
///
/// **What the SDK supports (verified in the iOS 26.5 SDK's Speech.swiftinterface, 2026-12-11):**
/// `SpeechAnalyzer.setContext(_:) async throws` with `AnalysisContext.contextualStrings`, keyed by
/// `ContextualStringsTag.general` — a list of strings that biases recognition. There is no weighting,
/// no pronunciation field and **no speaker label or diarization API** on `SpeechTranscriber` or
/// `SpeechAnalyzer`; results carry text, alternatives, audio time ranges and confidence only. So the
/// interviewer's latest question is found from the text and timing (`QuestionLocator`), never from a
/// speaker label.
///
/// **Audio stays on the device.** These words go to the on-device recognizer only; nothing here is sent.
enum VocabularyHints {
    /// The recognizer's list is a bias, not a dictionary: a short, distinctive list works better than
    /// every word of a CV.
    static let maximumTerms = 100

    /// Proper nouns, acronyms, mixed-case and technical tokens ("Kubernetes", "AWS", "MongoDB",
    /// "Node.js", "C++", "GPT-4"), and short capitalised phrases ("Claude Code", "Lumen Pay"), in the
    /// order they first appear, without duplicates.
    static func terms(from text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        func add(_ term: String) {
            let trimmed = term.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]\"'“”‘’!?"))
            guard trimmed.count >= 2, trimmed.count <= 40 else { return }
            guard seen.insert(trimmed.lowercased()).inserted else { return }
            result.append(trimmed)
        }

        for line in text.components(separatedBy: .newlines) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" || $0 == "/" || $0 == "|" }).map(String.init)
            var phrase: [String] = []
            func flushPhrase() {
                if phrase.count >= 2 && phrase.count <= 3 { add(phrase.joined(separator: " ")) }
                phrase.removeAll()
            }
            for (index, raw) in words.enumerated() {
                let word = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()[]\"'“”‘’!?"))
                guard !word.isEmpty else { flushPhrase(); continue }
                let distinctive = isDistinctive(word, atSentenceStart: index == 0)
                if distinctive { add(word) }
                // Consecutive capitalised words form a phrase ("Claude Code"), whatever their position.
                if let first = word.first, first.isUppercase, word.count > 1, !stopwords.contains(word.lowercased()) {
                    phrase.append(word)
                } else {
                    flushPhrase()
                }
                if result.count >= maximumTerms { return Array(result.prefix(maximumTerms)) }
            }
            flushPhrase()
        }
        return Array(result.prefix(maximumTerms))
    }

    private static func isDistinctive(_ word: String, atSentenceStart: Bool) -> Bool {
        guard word.count >= 2, !stopwords.contains(word.lowercased()) else { return false }
        let letters = word.filter(\.isLetter)
        let uppers = letters.filter(\.isUppercase).count
        let hasDigit = word.contains(where: \.isNumber)
        let hasSymbol = word.contains(where: { "+#.-".contains($0) }) && word.contains(where: \.isLetter)
        if uppers >= 2 { return true }                                  // AWS, MongoDB, iOS-style
        if hasDigit && !letters.isEmpty { return true }                 // GPT-4, S3, ES2022
        if hasSymbol && !word.hasSuffix(".") { return true }            // Node.js, C++, C#
        if let first = word.first, first.isUppercase, !atSentenceStart, letters.count >= 3 { return true }  // Kubernetes, Lumen
        return false
    }

    /// Words that are capitalised for grammar, not because they name something.
    static let stopwords: Set<String> = [
        "i", "a", "an", "the", "and", "or", "but", "in", "on", "at", "to", "for", "of", "with", "by", "from",
        "my", "our", "we", "you", "your", "it", "is", "are", "was", "be", "as", "this", "that", "these",
        "senior", "junior", "lead", "built", "led", "managed", "worked", "responsible", "experience",
        "skills", "education", "summary", "profile", "projects", "notes", "job", "description",
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december", "present", "current",
    ]
}

/// Finds the interviewer's latest question in recent text, with no speaker labels to rely on: the
/// last utterance in the window that reads as a question, else the last utterance.
///
/// 2026-12-17 (owner, "…the difference in JavaScript? for making uh, a while?"): the recogniser split
/// one question into two results, and only the fragment "for making uh, a while?" was kept, so "for"
/// was lost. A line that reads as a continuation (it starts in lower case or with a joining word, or
/// is four words or fewer) is joined with the lines before it: `start...index` is what was asked.
enum QuestionLocator {
    static func latestQuestion(in lines: [String]) -> (start: Int, index: Int, text: String)? {
        guard !lines.isEmpty else { return nil }
        let clean = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let found = clean.indices.reversed().first { looksLikeQuestion(clean[$0]) } ?? clean.count - 1
        var start = found
        var words = clean[found].split(separator: " ").count
        while start > 0, found - start < 2, isContinuation(clean[start]) {
            let previous = clean[start - 1].split(separator: " ").count
            guard previous > 0, words + previous <= 45 else { break }
            start -= 1
            words += previous
        }
        return (start, found, clean[start...found].filter { !$0.isEmpty }.joined(separator: " "))
    }

    private static let joiningWords: Set<String> = ["for", "and", "or", "but", "with", "between", "of", "in", "to",
                                                    "versus", "vs", "than", "from", "about", "like"]

    /// A line that carries on the one before it rather than asking on its own.
    static func isContinuation(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if first.isLowercase { return true }
        let words = line.split(separator: " ")
        let head = words.first.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
        return joiningWords.contains(head) || words.count <= 4
    }

    static func looksLikeQuestion(_ line: String) -> Bool {
        if line.hasSuffix("?") { return true }
        let first = line.lowercased().split(separator: " ").first.map(String.init) ?? ""
        return ["what", "why", "how", "when", "where", "which", "who", "can", "could", "would", "do", "does",
                "did", "have", "has", "is", "are", "tell", "walk", "describe", "explain"].contains(first)
    }

    /// The tail of the conversation that fits roughly `seconds` of speech (about 2.5 words a second),
    /// for repair and "moved on" — what the backend sees is bounded by this, not the whole session.
    static func recentText(_ lines: [String], seconds: TimeInterval = Navigator.recentWindow) -> String {
        let budget = Int(seconds * 2.5)
        var words = 0
        var kept: [String] = []
        for line in lines.reversed() {
            let count = line.split(separator: " ").count
            if words + count > budget, !kept.isEmpty { break }
            kept.insert(line, at: 0)
            words += count
        }
        return kept.joined(separator: "\n")
    }
}
