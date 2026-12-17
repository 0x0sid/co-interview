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
    @State private var selection: Range<Int>?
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

    private var marked: [Range<Int>] {
        Self.markedRanges(tokens: tokens, misheard: misheardWords, lowConfidence: lowConfidenceWords)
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

    /// Tap a word to select it; a neighbour extends the selection (up to three words); the selected
    /// word at either end shrinks it; anything else starts again there.
    private func tap(_ index: Int) {
        guard let current = selection else { selection = index..<index + 1; return }
        if current.count == 1, current.lowerBound == index { selection = nil }
        else if index == current.upperBound, current.count < 3 { selection = current.lowerBound..<index + 1 }
        else if index == current.lowerBound - 1, current.count < 3 { selection = index..<current.upperBound }
        else if index == current.upperBound - 1, current.count > 1 { selection = current.lowerBound..<index }
        else if index == current.lowerBound, current.count > 1 { selection = index + 1..<current.upperBound }
        else { selection = index..<index + 1 }
    }

    private var fixArea: some View {
        let marked = self.marked
        let proposals = Self.proposals(tokens: tokens, misheard: misheardWords, selection: selection)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Tap a misheard word, then type what was said. Or just say what is wrong.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            WordFlow(spacing: 6, lineSpacing: 6) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                    let selected = selection?.contains(index) == true
                    let suspect = marked.contains { $0.contains(index) }
                    Button { tap(index) } label: {
                        Text(token)
                            .font(InterviewTheme.Font.ui(15, weight: selected || suspect ? .semibold : .regular, relativeTo: .body))
                            .foregroundStyle(selected ? InterviewTheme.Color.onPrimary : InterviewTheme.Color.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(selected ? InterviewTheme.Color.primary : suspect ? InterviewTheme.Color.questionPill : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .overlay(alignment: .bottom) {
                                if suspect, !selected {
                                    Rectangle().fill(InterviewTheme.Color.primary).frame(height: 1.5).padding(.horizontal, 6).offset(y: -2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(suspect ? "\(token), maybe misheard" : token)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("fix-word-\(index)")
                }
            }
            if !proposals.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(proposals.enumerated()), id: \.offset) { index, proposal in
                            Button {
                                selection = proposal.words
                                text = proposal.fill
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
                TextField(placeholder, text: $text, axis: .vertical)
                    .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                    .lineLimit(1...6)
                    .focused($focused)
                    .onChange(of: text) { _, value in
                        let limit = selection == nil ? Self.maxNoteLength : Self.maxWordLength
                        if value.count > limit { text = String(value.prefix(limit)) }
                    }
                    .padding(12)
                    .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    .accessibilityLabel(selection == nil ? "What is wrong with the answer" : "What was really said")
                    .accessibilityIdentifier("fix-field")
                sendButton(enabled: !trimmed(text).isEmpty, identifier: "fix-send") { submit() }
            }
            Text(selection == nil
                 ? "Rewritten from your CV, notes and what you write here. Nothing is made up."
                 : "Only the tapped words change.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var placeholder: String {
        guard let selection else { return "e.g. I led 6 people, not 4" }
        let heard = tokens[selection].joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
        return "What “\(heard)” really was"
    }

    /// Tapped words: only they are replaced. Nothing tapped: the text is a note.
    private func submit() {
        let value = trimmed(text)
        guard !value.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if let selection { onFixWord(selection, value) } else { onFix(.fix(.wrongDetail, text: value)) }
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
