import Foundation
import Speech

/// Words the recogniser itself was unsure of (2026-12-17).
///
/// iOS 26's `SpeechTranscriber` reports a confidence per run of text when asked for
/// `.transcriptionConfidence` (verified in the installed iOS 26.5 SDK's Speech.swiftinterface:
/// `SpeechTranscriber.ResultAttributeOption.transcriptionConfidence` and
/// `AttributeScopes.SpeechAttributes.ConfidenceAttribute`, a `Double`). A low-confidence word is only a
/// *suspect*: question repair asks the model about it, and the model changes it only when it is
/// implausible in the conversation. Nothing is replaced on confidence alone.
enum RecognitionConfidence {
    /// Below this the recogniser is guessing. To be tuned from device captures (the DEBUG log prints
    /// each final result's suspects).
    static let threshold = 0.5

    /// The lowercased words of every run below `threshold`, first occurrence only. A run with no
    /// confidence is never a suspect.
    static func lowWords(_ runs: [(text: String, confidence: Double?)], threshold: Double = threshold) -> [String] {
        var out: [String] = []
        for run in runs {
            guard let confidence = run.confidence, confidence < threshold else { continue }
            for word in Tokenizer.normalize(run.text) where !out.contains(word) { out.append(word) }
        }
        return out
    }

    /// The runs of a transcriber result, with their confidence.
    static func runs(of text: AttributedString) -> [(text: String, confidence: Double?)] {
        text.runs[\.transcriptionConfidence].map { confidence, range in (String(text[range].characters), confidence) }
    }

    /// Spoken fillers: never a misheard word, whatever the recogniser's score (owner, 2026-12-17:
    /// "uh," and "a" were marked as likely mistakes).
    static let fillers: Set<String> = ["uh", "um", "er", "ah", "eh", "hmm", "mm", "erm", "like", "so", "well", "yeah", "okay", "ok"]

    /// A word that can be a misheard term: more than two letters, not a filler, not a common word.
    static func isContentWord(_ word: String) -> Bool {
        let plain = word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return plain.count > 2 && !fillers.contains(plain) && !MatcherConfig.default.commonWords.contains(plain)
    }

    /// Words of `question` worth asking the model about: low-confidence, not a common word, and not a
    /// term the user's own CV and notes already contain (those are the matcher's job).
    static func suspects(in question: String, lowConfidence: Set<String>, vocabulary: Set<String>) -> [String] {
        var out: [String] = []
        for word in Tokenizer.normalize(question)
        where lowConfidence.contains(word) && isContentWord(word) && !vocabulary.contains(word) && !out.contains(word) {
            out.append(word)
            if out.count == 5 { break }
        }
        return out
    }
}
