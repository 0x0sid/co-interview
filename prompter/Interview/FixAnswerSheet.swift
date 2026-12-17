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
    @State private var note = ""
    @State private var misheardWords: [MisheardWord] = []
    @State private var selection: Range<Int>?
    @State private var replacement = ""
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field { case note, replacement }

    static let maxWordLength = 80
    static let maxNoteLength = 400

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("Did they ask…?") { candidates }
                    section("Misheard word?") { misheardWord }
                    section("Something else wrong?") { correction }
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
            if let initialMisheard { useMisheard(initialMisheard) }
        }
        .task {
            guard !started, alternatives == nil else { return }
            started = true
            alternatives = await loadAlternatives()
            useMisheard(misheard())
        }
    }

    // MARK: Sections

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

    private var correction: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("e.g. I led 6 people, not 4", text: $note, axis: .vertical)
                    .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                    .lineLimit(2...6)
                    .focused($focus, equals: .note)
                    .onChange(of: note) { _, value in if value.count > Self.maxNoteLength { note = String(value.prefix(Self.maxNoteLength)) } }
                    .padding(12)
                    .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    .accessibilityLabel("What is wrong with the answer")
                    .accessibilityIdentifier("fix-note-field")
                sendButton(enabled: !trimmed(note).isEmpty, identifier: "fix-note-send") {
                    send(.fix(.wrongDetail, text: trimmed(note)))
                }
            }
            Text("Rewritten from your CV, notes and what you write here. Nothing is made up.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Misheard word

    private var tokens: [String] { InterviewScreenModel.words(of: heardQuestion) }

    private static func plain(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// Token ranges of the backend's misheard words, found in the heard question.
    private func range(of phrase: String) -> Range<Int>? {
        let words = phrase.split(separator: " ").map { Self.plain(String($0)) }
        guard !words.isEmpty, words.count <= tokens.count else { return nil }
        let plainTokens = tokens.map(Self.plain)
        for start in 0...(plainTokens.count - words.count) where Array(plainTokens[start..<start + words.count]) == words {
            return start..<start + words.count
        }
        return nil
    }

    private var suspectIndices: Set<Int> {
        var out = Set<Int>()
        for (index, token) in tokens.enumerated() where lowConfidenceWords.contains(Self.plain(token)) { out.insert(index) }
        for word in misheardWords { if let r = range(of: word.heard) { out.formUnion(r) } }
        return out
    }

    /// Suggestions for the selected words: the backend's, when it named exactly these words.
    private var suggestions: [String] {
        guard let selection else { return [] }
        return misheardWords.first { range(of: $0.heard) == selection }?.maybe.prefix(3).map { $0 } ?? []
    }

    private func useMisheard(_ found: [MisheardWord]) {
        misheardWords = found
        // The first word the backend doubts is selected, so its suggestions show at once.
        if selection == nil, let first = found.lazy.compactMap({ range(of: $0.heard) }).first { selection = first }
    }

    /// Tap a word to select it; a neighbour extends the selection (up to three words); the selected
    /// word at either end shrinks it; anything else starts again there.
    private func tap(_ index: Int) {
        replacement = ""
        guard let current = selection else { selection = index..<index + 1; return }
        if current.count == 1, current.lowerBound == index { selection = nil }
        else if index == current.upperBound, current.count < 3 { selection = current.lowerBound..<index + 1 }
        else if index == current.lowerBound - 1, current.count < 3 { selection = index..<current.upperBound }
        else if index == current.upperBound - 1, current.count > 1 { selection = current.lowerBound..<index }
        else if index == current.lowerBound, current.count > 1 { selection = index + 1..<current.upperBound }
        else { selection = index..<index + 1 }
    }

    private var misheardWord: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tap the word that was misheard. Marked words are the likely ones.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
            WordFlow(spacing: 6, lineSpacing: 6) {
                ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                    let selected = selection?.contains(index) == true
                    let suspect = suspectIndices.contains(index)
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
            if let selection {
                let heard = tokens[selection].joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
                Text("“\(heard)” was really:")
                    .font(InterviewTheme.Font.ui(13, weight: .medium, relativeTo: .footnote))
                    .foregroundStyle(InterviewTheme.Color.muted)
                if !suggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
                                Button { fixWord(selection, suggestion) } label: {
                                    Text(suggestion)
                                        .font(InterviewTheme.Font.ui(14, weight: .medium, relativeTo: .subheadline))
                                        .foregroundStyle(InterviewTheme.Color.primary)
                                        .padding(.horizontal, 12)
                                        .frame(height: InterviewTheme.Metric.chipHeight)
                                        .background(InterviewTheme.Color.questionPill, in: Capsule())
                                        .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("fix-word-suggestion-\(index)")
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Type the right word", text: $replacement)
                        .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .focused($focus, equals: .replacement)
                        .onSubmit { fixWord(selection, replacement) }
                        .onChange(of: replacement) { _, value in if value.count > Self.maxWordLength { replacement = String(value.prefix(Self.maxWordLength)) } }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                        .accessibilityIdentifier("fix-word-field")
                    sendButton(enabled: !trimmed(replacement).isEmpty, identifier: "fix-word-send") { fixWord(selection, replacement) }
                }
            }
        }
    }

    private func fixWord(_ range: Range<Int>, _ value: String) {
        let meant = trimmed(value)
        guard !meant.isEmpty else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onFixWord(range, meant)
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
