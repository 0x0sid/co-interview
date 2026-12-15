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
struct FixAnswerSheet: View {
    let heardQuestion: String
    /// Candidates already fetched in the background when the answer finished; nil while not ready.
    var initialAlternatives: [String]? = nil
    /// Other questions the speaker may have meant. Called when the sheet opens without them.
    let loadAlternatives: () async -> [String]
    let onFix: (NavigatorEdit) -> Void

    @State private var alternatives: [String]?
    @State private var started = false
    @State private var note = ""
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field { case note }

    static let maxWordLength = 80
    static let maxNoteLength = 400

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    section("Did they ask…?") { candidates }
                    section("Misheard or wrong?") { correction }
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
                Text("No other question was heard. Write what was misheard or wrong below.")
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
                TextField("e.g. engineering, not injury · I led 6 people, not 4", text: $note, axis: .vertical)
                    .font(InterviewTheme.Font.ui(15, relativeTo: .body))
                    .lineLimit(2...6)
                    .focused($focus, equals: .note)
                    .onChange(of: note) { _, value in if value.count > Self.maxNoteLength { note = String(value.prefix(Self.maxNoteLength)) } }
                    .padding(12)
                    .background(InterviewTheme.Color.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    .accessibilityLabel("What was misheard or wrong")
                    .accessibilityIdentifier("fix-note-field")
                sendButton(enabled: !trimmed(note).isEmpty, identifier: "fix-note-send") {
                    send(.fix(.wrongDetail, text: trimmed(note)))
                }
            }
            Text("A misheard word is corrected in every question and later answer too. Nothing is made up.")
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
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
