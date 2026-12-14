import SwiftUI
import UIKit

/// Fix answer (release 1.5, Pro): what was wrong with the answer on screen.
///
/// Reworked 2026-12-14 (owner: "too complicated"). Every path replaces the answer in place on the
/// page, with Undo for a few seconds:
/// 1. **Did they ask…?** Up to three other questions the speaker may have meant, read from the recent
///    transcript by the backend. One tap answers that question instead. No typing.
/// 2. **Misheard word**: the word the transcript got wrong, typed; the question is reworked with it.
/// 3. **Wrong detail**: what is wrong, in the user's words (a short text area), or one of three quick
///    reasons. Rewritten from the CV and notes only; the backend quotes the user's text inside its own
///    instruction and forbids new facts.
/// 4. **Search online**: only while the backend's web search is live (it is not in 1.5).
///
/// "Discussion moved on" and the editable heard question with "Answer this question" were removed.
struct FixAnswerSheet: View {
    let heardQuestion: String
    /// Candidates already fetched in the background when the answer finished; nil while not ready.
    var initialAlternatives: [String]? = nil
    /// Other questions the speaker may have meant. Called when the sheet opens without them.
    let loadAlternatives: () async -> [String]
    /// Nil hides the row (web search is not live).
    var onSearchOnline: (() -> Void)? = nil
    let onFix: (NavigatorEdit) -> Void

    @State private var alternatives: [String]?
    @State private var started = false
    @State private var word = ""
    @State private var note = ""
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field { case word, note }

    static let maxWordLength = 80
    static let maxNoteLength = 400

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("Did they ask…?") { candidates }
                    section("Misheard word") { misheardWord }
                    section("Wrong detail") { wrongDetail }
                    if let onSearchOnline {
                        row("Search online for an up-to-date answer", systemImage: "globe", identifier: "fix-search-online") {
                            onSearchOnline()
                            dismiss()
                        }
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
        }
        .task {
            guard !started, alternatives == nil else { return }
            started = true
            alternatives = await loadAlternatives()
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var candidates: some View {
        if let alternatives {
            if alternatives.isEmpty {
                Text("No other question was heard. Type the misheard word below, or say what is wrong.")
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

    private var misheardWord: some View {
        HStack(spacing: 8) {
            TextField("The word they said, e.g. Kubernetes", text: $word)
                .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($focus, equals: .word)
                .onSubmit(sendWord)
                .onChange(of: word) { _, value in if value.count > Self.maxWordLength { word = String(value.prefix(Self.maxWordLength)) } }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                .accessibilityLabel("Misheard word")
                .accessibilityIdentifier("fix-misheard-field")
            sendButton(enabled: !trimmed(word).isEmpty, identifier: "fix-misheard-send", action: sendWord)
        }
    }

    private var wrongDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("What's wrong? e.g. I led a team of 6, not 4", text: $note, axis: .vertical)
                .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                .lineLimit(3...6)
                .focused($focus, equals: .note)
                .onChange(of: note) { _, value in if value.count > Self.maxNoteLength { note = String(value.prefix(Self.maxNoteLength)) } }
                .padding(12)
                .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                .accessibilityLabel("What is wrong with the answer")
                .accessibilityIdentifier("fix-note-field")
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        quick("Too generic", identifier: "fix-too-generic") { .fix(.wrongDetail, detail: .tooGeneric) }
                        quick("Wrong fact", identifier: "fix-wrong-fact") { .fix(.wrongDetail, detail: .wrongFact) }
                        quick("Wrong tone", identifier: "fix-wrong-tone") { .fix(.wrongDetail, detail: .wrongTone) }
                    }
                }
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

    // MARK: Pieces

    private func sendWord() {
        let value = trimmed(word)
        guard !value.isEmpty else { return }
        send(.fix(.misheardWord, text: value))
    }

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

    private func quick(_ title: String, identifier: String, edit: @escaping () -> NavigatorEdit) -> some View {
        Button { send(edit()) } label: {
            Text(title)
                .font(InterviewTheme.Font.ui(13, weight: .medium, relativeTo: .footnote))
                .foregroundStyle(InterviewTheme.Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(InterviewTheme.Color.questionPill, in: Capsule())
                .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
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
