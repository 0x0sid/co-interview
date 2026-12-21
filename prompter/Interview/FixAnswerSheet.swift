import SwiftUI
import UIKit

/// Fix answer (release 1.5, Pro): what was wrong with the answer on screen.
///
/// Reworked 2026-12-14 (owner: "too complicated"). Every path replaces the answer in place on the
/// page, with Undo for a few seconds:
/// 1. **Did they ask…?** Up to three other questions the speaker may have meant, read from the recent
///    transcript by the backend. One tap answers that question instead. No typing.
/// 2. (until 2026-12-15) **Misheard word** and 3. **Wrong detail**, now one field: see below.
///    Wrong detail: what is wrong, in the user's words. Rewritten from the CV and notes only; the backend quotes the user's text inside its own
///    instruction and forbids new facts.
/// 4. **Search online**: only while the backend's web search is live (it is not in 1.5).
///
/// "Discussion moved on" and the editable heard question with "Answer this question" were removed.
///
/// 2026-12-15 (owner): "Misheard word" and "Wrong detail" are one field, **Misheard or wrong?** A
/// misheard word written there ("engineering, not injury") also corrects every question of the session
/// and every later answer. The quick reasons (too generic, wrong fact, wrong tone) are gone: getting
/// facts and tone right is what every answer already does. **Check my documents again** answers from the
/// CV, notes and files once more. Search online waits for a later release.
///
/// 2026-12-17 (owner, "file system vs file system and file system"): a typed word no longer replaces
/// every sound-alike. **Misheard word?** shows the question as it was heard, each word tappable; words
/// the recogniser was unsure of, or that the backend thinks do not fit, are marked. Tap a word (tap a
/// neighbour to take two or three), pick one of up to three suggestions or type it, and only those
/// words change. **Something else wrong?** is the written note. Each choice sends one request.
///
/// 2026-12-17, round 3 (owner), then frozen for 1.5: **one text area.** Tap words of the heard question
/// and what you type replaces only them; with nothing tapped, what you type is a note on what is wrong.
/// Proposals from the conversation sit above the field as chips: one tap fills it. Only content words are
/// marked (never "uh" or "a"), the least plausible in the conversation's topic first, at most three.
///
/// 2026-12-17, approved (owner) and **frozen for 1.5** (crash and data bugs only): the tappable word row
/// is gone. The arrow chips ("making → for loop") fill the one field; "X not Y", "X -> Y" and "Y instead
/// of X" replace exactly that word of the heard question; anything else is a note.
struct FixAnswerSheet: View {
    let heardQuestion: String
    /// Lowercased words the recogniser was unsure of.
    var lowConfidenceWords: Set<String> = []
    /// Misheard words already fetched with the candidates; nil while not ready.
    var initialMisheard: [MisheardWord]? = nil
    /// Read after the candidates load, for the misheard words that came with them.
    var misheard: () -> [MisheardWord] = { [] }
    /// The words at the range (in `InterviewScreenModel.words(of: heardQuestion)`) were misheard as typed.
    var onFixWord: (Range<Int>, String) -> Void = { _, _ in }
    /// Candidates already fetched in the background when the answer finished; nil while not ready.
    var initialAlternatives: [String]? = nil
    /// Other questions the speaker may have meant. Called when the sheet opens without them.
    let loadAlternatives: () async -> [String]
    let onFix: (NavigatorEdit) -> Void

    @State private var alternatives: [String]?
    @State private var started = false
    @State private var text = ""
    @State private var misheardWords: [MisheardWord] = []
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    static let maxWordLength = 80
    static let maxNoteLength = 400
    /// At most this many words are marked as likely misheard.
    static let maxMarked = 3

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("Did they ask…?") { candidates }
                    section("What was wrong?") { fixArea }
                    row("Check my documents again", systemImage: "doc.text.magnifyingglass", identifier: "fix-check-documents") {
                        send(.fix(.wrongDetail, text: InterviewScreenModel.checkDocumentsNote))
                    }
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Fix answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onAppear {
            if alternatives == nil { alternatives = initialAlternatives }
            if let initialMisheard { misheardWords = initialMisheard }
        }
        .task {
            guard !started, alternatives == nil else { return }
            started = true
            alternatives = await loadAlternatives()
            misheardWords = misheard()
        }
    }

    // MARK: Did they ask…?

    @ViewBuilder
    private var candidates: some View {
        if let alternatives {
            if alternatives.isEmpty {
                Text("No other question was heard. Tap a misheard word below, or say what is wrong.")
                    .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                    .foregroundStyle(InterviewTheme.Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("fix-no-alternatives")
            } else {
                ForEach(Array(alternatives.enumerated()), id: \.offset) { index, candidate in
                    row(candidate, systemImage: "questionmark.bubble", identifier: "fix-alternative-\(index)") {
                        send(.fix(.wrongQuestion, question: candidate))
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView()
                Text("Looking at what was said…")
                    .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                    .foregroundStyle(InterviewTheme.Color.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityIdentifier("fix-alternatives-loading")
        }
    }

    // MARK: What was wrong? (one text area)

    private var tokens: [String] { InterviewScreenModel.words(of: heardQuestion) }

    /// Where `phrase` sits in the heard question's words, if it does.
    private func range(of phrase: String) -> Range<Int>? {
        Self.range(of: phrase, in: tokens)
    }

    static func range(of phrase: String, in tokens: [String]) -> Range<Int>? {
        let words = phrase.split(separator: " ").map { plain(String($0)) }
        guard !words.isEmpty, words.count <= tokens.count else { return nil }
        let plainTokens = tokens.map(plain)
        for start in 0...(plainTokens.count - words.count) where Array(plainTokens[start..<start + words.count]) == words {
            return start..<start + words.count
        }
        return nil
    }

    static func plain(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// The marked words, most likely misheard first: the backend's (ranked by how implausible they are
    /// in the conversation's topic), then the recogniser's low-confidence content words. Never a filler
    /// or a small common word, at most `maxMarked`.
    static func markedRanges(tokens: [String], misheard: [MisheardWord], lowConfidence: Set<String>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        func add(_ r: Range<Int>) {
            guard out.count < maxMarked, !out.contains(where: { $0.overlaps(r) }),
                  tokens[r].contains(where: { RecognitionConfidence.isContentWord($0) }) else { return }
            out.append(r)
        }
        for word in misheard { if let r = range(of: word.heard, in: tokens) { add(r) } }
        for (index, token) in tokens.enumerated() where lowConfidence.contains(plain(token)) { add(index..<index + 1) }
        return out
    }


    /// A proposal chip: what it fills the field with, and the words it replaces (nil: a note).
    struct Proposal: Equatable { let label: String; let fill: String; let words: Range<Int>? }

    /// Proposals from the conversation (the backend read the transcript and the user's context): for the
    /// tapped words, what they most likely were; with nothing tapped, the best guess for each marked word.
    static func proposals(tokens: [String], misheard: [MisheardWord], selection: Range<Int>?) -> [Proposal] {
        if let selection {
            let exact = misheard.first { range(of: $0.heard, in: tokens) == selection }
            let near = misheard.first { range(of: $0.heard, in: tokens)?.overlaps(selection) == true }
            return ((exact ?? near)?.maybe ?? []).prefix(3).map { Proposal(label: $0, fill: $0, words: selection) }
        }
        return misheard.compactMap { word -> Proposal? in
            guard let r = range(of: word.heard, in: tokens), let first = word.maybe.first,
                  tokens[r].contains(where: { RecognitionConfidence.isContentWord($0) }) else { return nil }
            return Proposal(label: "\(word.heard) → \(first)", fill: first, words: r)
        }.prefix(3).map { $0 }
    }


    /// Approved 2026-12-17 (owner), then frozen: no tappable word row. One field, with the arrow
    /// chips above it. "X not Y", "X -> Y" and "Y instead of X" replace exactly that word of the heard
    /// question (no model guess); anything else is a note.
    private var fixArea: some View {
        let chips = Self.proposals(tokens: tokens, misheard: misheardWords, selection: nil)
        return VStack(alignment: .leading, spacing: 10) {
            Text(hint)
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(chips.enumerated()), id: \.offset) { index, proposal in
                            Button {
                                text = proposal.label
                                focused = true
                            } label: {
                                Text(proposal.label)
                                    .font(InterviewTheme.Font.ui(14, weight: .medium, relativeTo: .subheadline))
                                    .foregroundStyle(InterviewTheme.Color.primary)
                                    .padding(.horizontal, 12)
                                    .frame(height: InterviewTheme.Metric.chipHeight)
                                    .background(InterviewTheme.Color.questionPill, in: Capsule())
                                    .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("fix-proposal-\(index)")
                        }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(flaggedText.map { "What “\($0)” really was, or what is wrong" } ?? "e.g. chatbot not cellpot", text: $text, axis: .vertical)
                    .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                    .lineLimit(1...6)
                    .focused($focused)
                    .onChange(of: text) { _, value in if value.count > Self.maxNoteLength { text = String(value.prefix(Self.maxNoteLength)) } }
                    .padding(12)
                    .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    .accessibilityLabel("What is wrong with the answer")
                    .accessibilityIdentifier("fix-field")
                sendButton(enabled: !trimmed(text).isEmpty, identifier: "fix-send") { submit() }
            }
            Text("Rewritten from your CV, notes and what you write here. Nothing is made up.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The word most likely misheard (the first marked one), which a word typed on its own replaces.
    private var flaggedWords: Range<Int>? {
        Self.markedRanges(tokens: tokens, misheard: misheardWords, lowConfidence: lowConfidenceWords).first
    }

    private var flaggedText: String? {
        flaggedWords.map { tokens[$0].joined(separator: " ").trimmingCharacters(in: .punctuationCharacters) }
    }

    private var hint: String {
        if let flaggedText {
            return "Type the right word to replace “\(flaggedText)”, or “right word not heard word”, or tap a suggestion. Anything else is a note."
        }
        return "Misheard word? Write “right word not heard word”, or tap a suggestion. Anything else is a note."
    }

    /// What the field means: an exact word replacement in the heard question, or a note.
    enum FieldIntent: Equatable {
        case replace(words: Range<Int>, with: String)
        case note(String)
    }

    /// Words that make a short text a note, never a replacement ("too long", "more detail").
    static let noteWords: Set<String> = ["too", "more", "less", "shorter", "longer", "wrong", "not", "no", "yes", "please",
                                         "again", "better", "simpler", "example", "detail", "details", "answer", "question",
                                         "it", "this", "that", "my", "i", "me", "use", "add", "remove", "fix"]

    /// "X not Y" / "X, not Y" (X is right), "X -> Y" / "X → Y" / "X => Y" (X was heard), "Y instead of X"
    /// (Y is right). Only when the heard part is found, as whole words, in the heard question.
    ///
    /// 2026-12-21 (owner: typed "chatbox" and nothing changed; "chatbot not cellpot" worked): a word or
    /// short term on its own (up to three words, no note words) replaces `flagged`, the word marked as
    /// most likely misheard. Anything else is a note. No guessing.
    static func intent(of input: String, heardQuestion: String, flagged: Range<Int>? = nil) -> FieldIntent {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        func clean(_ part: Substring) -> String {
            part.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”‘’.,!?;:")))
        }
        func match(_ pattern: String) -> (String, String)? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)), m.numberOfRanges == 3,
                  let a = Range(m.range(at: 1), in: value), let b = Range(m.range(at: 2), in: value) else { return nil }
            return (clean(value[a]), clean(value[b]))
        }
        var pair: (heard: String, meant: String)?
        if let (heard, meant) = match(#"^(.+?)\s*(?:->|→|=>)\s*(.+)$"#) { pair = (heard, meant) }
        else if let (meant, heard) = match(#"^(.+?)\s+instead\s+of\s+(.+)$"#) { pair = (heard, meant) }
        else if let (meant, heard) = match(#"^(.+?),?\s+not\s+(.+)$"#) { pair = (heard, meant) }
        let tokens = InterviewScreenModel.words(of: heardQuestion)
        if pair == nil, let flagged, flagged.upperBound <= tokens.count {
            let words = value.split(separator: " ").map { plain(String($0)) }
            let heard = tokens[flagged].map(plain).joined(separator: " ")
            let term = clean(Substring(value))
            if (1...3).contains(words.count), !words.contains(where: noteWords.contains),
               !term.isEmpty, term.count <= maxWordLength, term.lowercased() != heard {
                return .replace(words: flagged, with: term)
            }
        }
        guard let pair, !pair.heard.isEmpty, !pair.meant.isEmpty,
              pair.heard.split(separator: " ").count <= 4, pair.meant.count <= maxWordLength,
              pair.heard.caseInsensitiveCompare(pair.meant) != .orderedSame,
              let words = range(of: pair.heard, in: tokens) else { return .note(value) }
        return .replace(words: words, with: pair.meant)
    }

    private func submit() {
        let value = trimmed(text)
        guard !value.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        switch Self.intent(of: value, heardQuestion: heardQuestion, flagged: flaggedWords) {
        case .replace(let words, let meant): onFixWord(words, meant)
        case .note(let note): onFix(.fix(.wrongDetail, text: note))
        }
        dismiss()
    }

    // MARK: Pieces

    private func send(_ edit: NavigatorEdit) {
        UISelectionFeedbackGenerator().selectionChanged()
        onFix(edit)
        dismiss()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(InterviewTheme.Font.ui(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(InterviewTheme.Color.ink)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(_ title: String, systemImage: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                Text(title)
                    .font(InterviewTheme.Font.ui(15, weight: .medium, relativeTo: .body))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(InterviewTheme.Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    private func sendButton(enabled: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(InterviewTheme.Color.onPrimary)
                .frame(width: 38, height: 38)
                .background(InterviewTheme.Color.primary.opacity(enabled ? 1 : 0.35), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Fix")
        .accessibilityIdentifier(identifier)
    }
}

/// Words that wrap like text, each its own button.
struct WordFlow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let extra = rows[rows.count - 1].indices.isEmpty ? size.width : size.width + spacing
            if rows[rows.count - 1].width + extra > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            let isFirst = rows[rows.count - 1].indices.isEmpty
            rows[rows.count - 1].indices.append(index)
            rows[rows.count - 1].width += isFirst ? size.width : size.width + spacing
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
