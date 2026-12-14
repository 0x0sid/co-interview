import SwiftUI
import UIKit

/// Ask Next (release 1.5, Pro): one slim, right-aligned pill above the control bar with a single cue
/// and its tag — "NEW TOPIC · Moved to Apple investment".
///
/// **One tap answers it** (owner, 2026-12-14): the pill no longer opens a "You could ask" panel; the
/// model turns its suggested question into a new answer at once (`tapAskNextPill`). So the pill looks
/// like what it is — a charged button: a sparkle, an energy line sweeping around its border and a soft
/// glow that breathes while the suggestion is new. With Reduce Motion the highlight is static.
///
/// **It never covers the answer.** It lives in the floating controls, above the Generate pill, takes
/// one line, and does not use the "…" slot. New suggestions arrive visually only: no sound, and
/// haptics only on the user's own taps. Swipe right to dismiss.
struct AskNextView: View {
    let suggestion: AskNextSuggestion?
    let isLocked: Bool
    let isNew: Bool
    let onTapPill: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var dragOffset: CGFloat = 0

    /// One turn of the energy line around the border.
    static let sweepPeriod: TimeInterval = 2.4
    /// One breath of the glow while the suggestion is new.
    static let breathPeriod: TimeInterval = 1.6

    var body: some View {
        pill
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
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: suggestion?.cue)
    }

    @ViewBuilder
    private var pill: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onTapPill()
        } label: {
            if isLocked {
                lockedLabel
            } else {
                chargedLabel
            }
        }
        .buttonStyle(PressScaleStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(pillLabel)
        .accessibilityHint(isLocked ? "Opens Neverblank Pro" : "Answers the suggested question now")
        .accessibilityIdentifier("ask-next-pill")
    }

    private var lockedLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
            Text("Ask Next")
                .font(InterviewTheme.Font.ui(12, weight: .semibold, relativeTo: .caption1))
        }
        .foregroundStyle(InterviewTheme.Color.muted)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(plainBackground(Capsule()))
    }

    /// The charged pill: tinted fill, a sweeping gradient border and, while new, a breathing glow.
    private var chargedLabel: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let sweep = reduceMotion ? 0 : (t.truncatingRemainder(dividingBy: Self.sweepPeriod) / Self.sweepPeriod) * 360
            let breath = reduceMotion || !isNew ? 0.5 : (sin(t / Self.breathPeriod * 2 * .pi) + 1) / 2

            HStack(spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(InterviewTheme.Color.primary)
                    .symbolEffect(.pulse, options: .repeating, isActive: isNew && !reduceMotion)
                if let tag = suggestion?.tag {
                    Text(tag.title.uppercased())
                        .font(InterviewTheme.Font.ui(10, weight: .bold, relativeTo: .caption2))
                        .foregroundStyle(InterviewTheme.Color.primary)
                }
                Text(suggestion?.cue ?? "Ask Next")
                    .font(InterviewTheme.Font.ui(12.5, weight: .semibold, relativeTo: .caption1))
                    .foregroundStyle(InterviewTheme.Color.ink)
                    .lineLimit(1)
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(InterviewTheme.Color.primary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background {
                ZStack {
                    plainBackground(Capsule())
                    Capsule().fill(InterviewTheme.Color.primary.opacity(0.10 + 0.06 * breath))
                }
            }
            .overlay {
                // The energy line: a bright arc travelling round a faint ring.
                Capsule()
                    .strokeBorder(
                        AngularGradient(
                            stops: [
                                .init(color: InterviewTheme.Color.primary.opacity(0.18), location: 0.00),
                                .init(color: InterviewTheme.Color.primary.opacity(0.18), location: 0.55),
                                .init(color: InterviewTheme.Color.primary.opacity(0.95), location: 0.80),
                                .init(color: Color.white.opacity(0.9), location: 0.86),
                                .init(color: InterviewTheme.Color.primary.opacity(0.18), location: 1.00),
                            ],
                            center: .center,
                            angle: .degrees(sweep)
                        ),
                        lineWidth: 1.6
                    )
            }
            .shadow(color: InterviewTheme.Color.primary.opacity(0.18 + 0.30 * breath), radius: 6 + 8 * breath)
        }
        .accessibilityIdentifier("ask-next-charged")
    }

    private var pillLabel: String {
        if isLocked { return "Ask Next, Pro" }
        guard let suggestion else { return "Ask Next" }
        let tag = suggestion.tag.map { "\($0.title): " } ?? ""
        let question = suggestion.questions.first.map { ". Answers: \($0.text)" } ?? ""
        return "Ask Next. \(tag)\(suggestion.cue ?? "")\(question)\(isNew ? ", new" : "")"
    }

    /// iOS 26 glass; an opaque, high-contrast surface with Reduce Transparency.
    @ViewBuilder
    private func plainBackground<S: Shape>(_ shape: S) -> some View {
        if reduceTransparency {
            shape.fill(InterviewTheme.Color.surface)
                .overlay(shape.stroke(InterviewTheme.Color.ink.opacity(0.6), lineWidth: 1))
        } else {
            shape.fill(Color.clear)
                .glassEffect(.regular, in: shape)
        }
    }
}

/// A small press-down on touch, so the charged pill feels like a button.
private struct PressScaleStyle: ButtonStyle {
    let reduceMotion: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
