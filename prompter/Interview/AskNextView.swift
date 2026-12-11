import SwiftUI
import UIKit

/// Ask Next (release 1.5, Pro): one slim, right-aligned pill above the control bar with a single cue
/// and its tag; tapping it opens a small panel upward with up to three short questions the user could
/// ask, each with the exact words it is based on.
///
/// **It never covers the answer.** It lives in the floating controls, above the Generate pill and
/// below the answer's own bottom fade, takes one line when closed, and does not use the "…" slot.
/// New suggestions arrive visually only (a small dot); no sound, and haptics only on the user's taps.
struct AskNextView: View {
    let suggestion: AskNextSuggestion?
    let isLocked: Bool
    let isOpen: Bool
    let isPinned: Bool
    let isNew: Bool
    let onTapPill: () -> Void
    let onTogglePin: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if isOpen, let suggestion, !isLocked {
                panel(suggestion)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            }
            pill
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 20)
        .offset(x: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in if !isLocked, value.translation.width > 0 { dragOffset = value.translation.width } }
                .onEnded { value in
                    if !isLocked, value.translation.width > 80 {
                        UISelectionFeedbackGenerator().selectionChanged()
                        onDismiss()
                    }
                    dragOffset = 0
                }
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isOpen)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: suggestion?.cue)
    }

    private var pill: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onTapPill()
        } label: {
            HStack(spacing: 6) {
                if isLocked {
                    Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
                    Text("Ask Next")
                        .font(InterviewTheme.Font.ui(12, weight: .semibold, relativeTo: .caption1))
                } else if let suggestion {
                    if let tag = suggestion.tag {
                        Text(tag.title.uppercased())
                            .font(InterviewTheme.Font.ui(10, weight: .bold, relativeTo: .caption2))
                            .foregroundStyle(InterviewTheme.Color.primary)
                    }
                    Text(suggestion.cue ?? "Ask Next")
                        .font(InterviewTheme.Font.ui(12, weight: .medium, relativeTo: .caption1))
                        .lineLimit(1)
                    if isNew {
                        Circle().fill(InterviewTheme.Color.primary).frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                }
            }
            .foregroundStyle(isLocked ? InterviewTheme.Color.muted : InterviewTheme.Color.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(background(Capsule()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pillLabel)
        .accessibilityHint(isLocked ? "Opens Neverblank Pro" : (isOpen ? "Closes the suggestions" : "Shows questions you could ask"))
        .accessibilityIdentifier("ask-next-pill")
    }

    private var pillLabel: String {
        if isLocked { return "Ask Next, Pro" }
        guard let suggestion else { return "Ask Next" }
        let tag = suggestion.tag.map { "\($0.title): " } ?? ""
        return "Ask Next. \(tag)\(suggestion.cue ?? "")\(isNew ? ", new" : "")"
    }

    private func panel(_ suggestion: AskNextSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("You could ask")
                    .font(InterviewTheme.Font.ui(11, weight: .semibold, relativeTo: .caption2))
                    .foregroundStyle(InterviewTheme.Color.muted)
                Spacer()
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    onTogglePin()
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .foregroundStyle(InterviewTheme.Color.primary)
                .accessibilityLabel(isPinned ? "Unpin" : "Pin")
                .accessibilityIdentifier("ask-next-pin")
            }
            ForEach(suggestion.questions.prefix(3)) { question in
                VStack(alignment: .leading, spacing: 2) {
                    Text(question.text)
                        .font(InterviewTheme.Font.ui(15, weight: .medium, relativeTo: .body))
                        .foregroundStyle(InterviewTheme.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Based on: “\(question.based_on)”")
                        .font(InterviewTheme.Font.ui(11, relativeTo: .caption2))
                        .foregroundStyle(InterviewTheme.Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .frame(maxWidth: 340, alignment: .leading)
        .background(background(RoundedRectangle(cornerRadius: 16, style: .continuous)))
        .accessibilityIdentifier("ask-next-panel")
    }

    /// iOS 26 glass; an opaque, high-contrast surface with Reduce Transparency.
    @ViewBuilder
    private func background<S: Shape>(_ shape: S) -> some View {
        if reduceTransparency {
            shape.fill(InterviewTheme.Color.surface)
                .overlay(shape.stroke(InterviewTheme.Color.ink.opacity(0.6), lineWidth: 1))
        } else {
            shape.fill(Color.clear)
                .glassEffect(.regular, in: shape)
                .overlay(shape.stroke(InterviewTheme.Color.hairline, lineWidth: 1))
        }
    }
}
