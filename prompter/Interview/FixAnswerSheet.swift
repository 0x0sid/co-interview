import SwiftUI
import UIKit

/// Fix answer (release 1.5, Pro): what was wrong with the answer on screen, in one or two taps.
///
/// Three paths, each replacing the answer in place on the page with Undo for a few seconds:
/// 1. **Wrong question**: what was heard, editable; the corrected question is answered instead. The only
///    typing anywhere in this sheet, and it is optional.
/// 2. **Discussion moved on**: answered again from the last minute or so of conversation only.
/// 3. **Wrong detail**: too generic / wrong fact about me / wrong tone — rewritten from the CV and notes
///    only. Nothing is invented: the backend chooses the instruction, and it forbids new facts.
struct FixAnswerSheet: View {
    let heardQuestion: String
    let onFix: (NavigatorEdit) -> Void

    @State private var question: String
    @FocusState private var editingQuestion: Bool
    @Environment(\.dismiss) private var dismiss

    init(heardQuestion: String, onFix: @escaping (NavigatorEdit) -> Void) {
        self.heardQuestion = heardQuestion
        self.onFix = onFix
        _question = State(initialValue: heardQuestion)
    }

    private var trimmedQuestion: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("Wrong question", footnote: "This is what was heard. Correct it if you need to, then answer it.") {
                        TextField("The question", text: $question, axis: .vertical)
                            .font(InterviewTheme.Font.ui(16, relativeTo: .body))
                            .lineLimit(1...4)
                            .focused($editingQuestion)
                            .padding(12)
                            .background(InterviewTheme.Color.questionPill, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityIdentifier("fix-question-field")
                        option("Answer this question", systemImage: "text.badge.checkmark", identifier: "fix-wrong-question",
                               disabled: trimmedQuestion.isEmpty) {
                            .fix(.wrongQuestion, question: trimmedQuestion)
                        }
                    }

                    section("Discussion moved on", footnote: "Answers what's being discussed now, from the last minute or so.") {
                        option("Catch up", systemImage: "arrow.forward.circle", identifier: "fix-moved-on") { .fix(.movedOn) }
                    }

                    section("Wrong detail", footnote: "Rewritten from your CV and notes only. Nothing is made up.") {
                        option("Too generic", systemImage: "scope", identifier: "fix-too-generic") { .fix(.wrongDetail, detail: .tooGeneric) }
                        option("Wrong fact about me", systemImage: "person.crop.circle.badge.exclamationmark", identifier: "fix-wrong-fact") { .fix(.wrongDetail, detail: .wrongFact) }
                        option("Wrong tone", systemImage: "waveform", identifier: "fix-wrong-tone") { .fix(.wrongDetail, detail: .wrongTone) }
                    }
                }
                .padding(20)
            }
            .navigationTitle("Fix answer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, footnote: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(InterviewTheme.Font.ui(15, weight: .semibold, relativeTo: .headline))
                .foregroundStyle(InterviewTheme.Color.ink)
                .accessibilityAddTraits(.isHeader)
            content()
            Text(footnote)
                .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
                .foregroundStyle(InterviewTheme.Color.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option(_ title: String, systemImage: String, identifier: String, disabled: Bool = false,
                        edit: @escaping () -> NavigatorEdit) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onFix(edit())
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 22)
                Text(title)
                    .font(InterviewTheme.Font.ui(15, weight: .medium, relativeTo: .body))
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
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityIdentifier(identifier)
    }
}
