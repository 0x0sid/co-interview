import SwiftUI
import UIKit

/// One question page: the question bar with its inline `n/N`, the answer, and the Follow-ups link.
///
/// **The answer is rendered by the inherited reader, not by a new one.** `ScriptStyling.sentenceBlocks`
/// greys exactly the words the reader is known to have pronounced, driven by this page's
/// `ReadingAlignment` — the same path the teleprompter uses.
///
/// **Blocks keep their original order.** A code card that the answer put between two paragraphs is
/// rendered between those paragraphs, not collected at the end. The aligned text is the prose only,
/// so the code is visible but never greyed out as if it had been spoken: `proseText` joins the prose
/// blocks in order, and paragraph *i* of that text is prose block *i* here.
struct AnswerPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ultraContrast) private var ultraContrast
    /// Settings › Answers › Highlight.
    @AppStorage(AnswerHighlightStyle.storageKey) private var highlightStyle = AnswerHighlightStyle.default.rawValue
    let question: InterviewQuestion
    /// Settings › Answer text size, on top of Dynamic Type.
    @Environment(\.answerTextScale) private var answerTextScale
    let counterText: String
    let alignment: ReadingAlignment?
    let isAutoScrolling: Bool
    let isGenerating: Bool
    /// Accepted but waiting behind another request.
    var isQueued: Bool = false
    /// Queued and held until Neverblank Pro is confirmed: its request is kept, not sent.
    var isWaitingForAccess: Bool = false
    /// This entry failed and still has the snapshot needed to try again.
    var canRetry: Bool = false
    var onRetry: () -> Void = {}
    let failureMessage: String?
    let onGenerate: () -> Void
    let onFollowUps: () -> Void
    /// What to offer next on this page. Empty while the answer is still being written.
    var followUpActions: [FollowUpActions.Action] = []
    var onFollowUpAction: (FollowUpActions.Action) -> Void = { _ in }
    /// Release 1.5 (Pro): what the backend has live, and whether this user is locked out of it.
    /// `.none` (the default) adds nothing, so every existing caller renders exactly as before.
    var navigator: NavigatorAvailability = .none
    var onFixAnswer: () -> Void = {}
    var onSteer: (NavigatorEdit.Direction) -> Void = { _ in }
    /// Undo after an in-place Fix or steer, while it lasts.
    var canUndo: Bool = false
    var onUndo: () -> Void = {}
    /// The footer's Undo (2026-12-15): back one version, shown whenever there is one.
    var onShowPreviousVersion: () -> Void = {}
    /// Extra room at the bottom while another floating control sits above the toolbar ("Resume
    /// interview"), so the footer and chips can always be scrolled clear of it.
    var extraBottomClearance: CGFloat = 0
    let onBeginManualScroll: () -> Void
    let onEndManualScroll: (Range<Int>?) -> Void
    let onResumeFollowing: () -> Void
    /// Opens what the request carried from the session's files.
    var onShowProvenance: () -> Void = {}

    private var answer: InterviewAnswer? { question.selectedAnswer }

    /// Answers whose details are shown. **Short by default (owner, 2026-12-14):** an answer opens as
    /// its first paragraph (and any code); "Make it longer" reveals the rest in place, on the same
    /// tab, and "Make it shorter" hides it again. Nothing is sent and no new version is made.
    @State private var expandedAnswers: Set<UUID> = []
    /// The page's visible size, so the short form can fill the screen and still leave the chips in view.
    @State private var pageSize: CGSize = .zero

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                questionBar

                if let answer, !answer.blocks.isEmpty {
                    answerBlocks(answer)
                        // A stable hook for "this page now holds a finished answer". The UI tests
                        // used to wait on the Follow-ups link for this, which stopped being true
                        // when Generate began opening its own tab: that entry is the discussion,
                        // not a detected question, so it has no scripted follow-ups to link to.
                        // Waiting on a piece of answer content instead would only hold while the
                        // demo keeps that content.
                        .accessibilityIdentifier(answer.isComplete ? "answer-complete" : "answer-streaming")
                    if answer.isComplete, answer.version > 1 || answer.tier != nil {
                        answerFooter(answer)
                    }
                } else if isGenerating {
                    generatingState
                } else {
                    emptyState
                }

                if let answer, answer.isInterrupted {
                    interruptedNotice
                } else if failureMessage == nil, let answer, answer.isIncomplete, let stored = answer.failureMessage {
                    Text(stored)
                        .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                        .foregroundStyle(InterviewTheme.Color.muted)
                }

                if let answer, answer.isComplete, let provenance = answer.provenance, !provenance.isEmpty {
                    provenanceLink(provenance)
                }

                if let failureMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failureMessage)
                            .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                            .foregroundStyle(InterviewTheme.Color.muted)
                        // Retry re-sends this entry's own snapshot; nothing retries on its own.
                        if canRetry {
                            Button(action: onRetry) {
                                Text("Retry")
                                    .font(InterviewTheme.Font.ui(13, weight: .semibold, relativeTo: .footnote))
                                    .foregroundStyle(InterviewTheme.Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if hasChips, answer?.isComplete == true {
                    followUpActionRow
                }

                if !question.followUps.isEmpty, answer?.isComplete == true {
                    followUpsLink
                }

                // No "Resume following" button (owner, 2026-12-14): after a manual scroll, following
                // resumes on its own once the reading catches up with where the reader scrolled to.
            }
            // The floating toolbar sits over the bottom of the page, so the content gets its full
            // height back as padding: the last line of an answer and the Follow-ups link can always
            // be scrolled clear of the pill rather than hiding under it.
            .padding(.bottom, InterviewTheme.Metric.pillClearance + extraBottomClearance)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        // The scroll view's own phase says when the reader takes over — a vertical scroll only. A
        // drag gesture here also fired on sideways swipes and competed with the pager's horizontal
        // pan, so swiping between answers was unreliable.
        .onScrollPhaseChange { _, phase in
            switch phase {
            case .interacting:
                onBeginManualScroll()
            case .idle:
                // The reader keeps the scroll until the view settles; only then is the region they
                // chose meaningful (see `ScrollOwnership.endManualInteraction`).
                onEndManualScroll(visibleTokenRange)
            default:
                break
            }
        }
    }

    /// Without per-block geometry the visible range cannot be measured honestly, and
    /// `ScrollOwnership` deliberately treats "unmeasured" as "stay detached". Passing the whole text
    /// would make its in-region check vacuous, so this answers only when there is nothing to be
    /// wrong about — a short answer that fits on one screen.
    private var visibleTokenRange: Range<Int>? {
        guard let alignment, alignment.scriptIndex.tokens.count <= 60 else { return nil }
        return 0..<alignment.scriptIndex.tokens.count
    }

    // MARK: Question bar

    /// The question and its position, in one bar. There is no separate "Question 2/3" row anywhere
    /// on the screen — the counter lives here.
    private var questionBar: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(question.text)
                .font(InterviewTheme.Font.ui(15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(InterviewTheme.Color.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(counterText)
                .font(InterviewTheme.Font.ui(12, weight: .medium, relativeTo: .caption1))
                .monospacedDigit()
                .foregroundStyle(InterviewTheme.Color.muted)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .background(InterviewTheme.Color.questionPill, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(InterviewTheme.Color.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Question \(counterText). \(question.text)")
    }

    // MARK: Answer

    /// One block, paired with which paragraph of the aligned text it is (prose only). Computed once,
    /// outside the view builder, so the pairing cannot depend on how often SwiftUI re-evaluates a body.
    ///
    /// The paragraphs come from `AnswerStructure.prose(of:)`, the same list `proseText` is built
    /// from, so paragraph *i* here is paragraph *i* of the aligned text even when a block has
    /// nothing to show yet (a lone "-" that has not got its words).
    private struct PositionedBlock: Identifiable {
        let id: Int
        let block: AnswerBlock
        let prose: AnswerStructure.Prose?
        let proseIndex: Int?
        /// Space above this block.
        let spacing: CGFloat
    }

    /// Whether this answer has anything beyond its short form, and whether that is shown.
    /// "✦ Advanced model · v2 · Generated just now": which model answered, then the version.
    private func answerFooter(_ answer: InterviewAnswer) -> some View {
        HStack(spacing: 5) {
            if let tier = answer.tier {
                if tier == .advanced {
                    Image(systemName: "sparkle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(InterviewTheme.Color.primary)
                }
                Text(tier.label)
                    .foregroundStyle(tier == .advanced ? InterviewTheme.Color.primary : InterviewTheme.Color.muted)
                    .accessibilityIdentifier(tier == .advanced ? "answer-tier-advanced" : "answer-tier-standard")
            }
            if answer.version > 1 {
                Text((answer.tier == nil ? "" : "· ") + "v\(answer.version) · Generated just now")
                    .foregroundStyle(InterviewTheme.Color.muted)
                Spacer(minLength: 8)
                Button(action: onShowPreviousVersion) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Undo")
                    }
                    .font(InterviewTheme.Font.ui(13, weight: .semibold, relativeTo: .footnote))
                    .foregroundStyle(InterviewTheme.Color.primary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(InterviewTheme.Color.questionPill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Undo, back to version \(answer.version - 1)")
                .accessibilityIdentifier("answer-undo")
            }
        }
        .font(InterviewTheme.Font.ui(12, relativeTo: .caption1))
    }

    private func hasDetails(_ answer: InterviewAnswer) -> Bool { !shortFormHidden(answer).isEmpty }

    /// What the short form leaves out on this screen (owner, 2026-12-15: "a bit longer, just to fit on
    /// the screen with the buttons"): the first paragraph always shows, then later paragraphs and points
    /// while they fit above the chip row and the floating controls. The first one that does not fit,
    /// and every one after it, waits behind "Make it longer". Code always shows.
    private func shortFormHidden(_ answer: InterviewAnswer) -> Set<Int> {
        guard pageSize.height > 0, pageSize.width > 0 else { return Self.detailBlockIndices(answer.blocks) }
        let fontSize = answerFontSize
        let lineHeight = fontSize * InterviewTheme.Metric.answerLineHeight
        // The question bar, the version line, the chip row and the spacing between them, plus the
        // room kept clear for the floating controls.
        let reserved: CGFloat = 72 + 22 + InterviewTheme.Metric.chipHeight + 12 * 4 + InterviewTheme.Metric.pillClearance + extraBottomClearance
        let lineBudget = max(0, (pageSize.height - reserved) / lineHeight)
        let charsPerLine = max(12, pageSize.width / (fontSize * 0.5))
        return Self.hiddenBlockIndices(answer.blocks, lineBudget: lineBudget, charsPerLine: charsPerLine)
    }

    /// The fitting rule, separate from layout so it can be tested: estimated lines per block, in order;
    /// the first paragraph is always kept; past the budget, the rest of the prose is hidden.
    static func hiddenBlockIndices(_ blocks: [AnswerBlock], lineBudget: CGFloat, charsPerLine: CGFloat) -> Set<Int> {
        let proses = AnswerStructure.prose(of: blocks)
        guard let first = proses.first else { return [] }
        let byBlock = Dictionary(uniqueKeysWithValues: proses.map { ($0.blockIndex, $0) })
        var used: CGFloat = 0
        var hidden: Set<Int> = []
        var overflowed = false
        for (index, block) in blocks.enumerated() {
            switch block {
            case .code(let code, _):
                used += CGFloat(code.split(separator: "\n", omittingEmptySubsequences: false).count) * 0.8 + 2
            case .prose:
                guard let prose = byBlock[index] else { continue }
                let width = prose.role == .bullet ? charsPerLine * 0.9 : charsPerLine
                let lines = (CGFloat(prose.text.count) / width).rounded(.up) + (index == first.blockIndex ? 0 : 0.6)
                if index == first.blockIndex { used += lines; continue }
                if overflowed || used + lines > lineBudget { overflowed = true; hidden.insert(index); continue }
                used += lines
            }
        }
        return hidden
    }
    private func showsDetails(_ answer: InterviewAnswer) -> Bool { expandedAnswers.contains(answer.id) }

    /// The blocks the short form leaves out: every paragraph or point after the first. Code is always
    /// shown — it is the answer when there is code.
    static func detailBlockIndices(_ blocks: [AnswerBlock]) -> Set<Int> {
        let proses = AnswerStructure.prose(of: blocks)
        guard proses.count > 1 else { return [] }
        return Set(proses.dropFirst().map(\.blockIndex))
    }

    private func positionedBlocks(_ answer: InterviewAnswer) -> [PositionedBlock] {
        let proses = AnswerStructure.prose(of: answer.blocks)
        let hidden = showsDetails(answer) ? [] : shortFormHidden(answer)
        let byBlock = Dictionary(uniqueKeysWithValues: proses.enumerated().map { ($1.blockIndex, $0) })
        var result: [PositionedBlock] = []
        var previousWasPoint = false
        for (offset, block) in answer.blocks.enumerated() where !hidden.contains(offset) {
            let spacing: CGFloat
            switch block {
            case .prose:
                guard let index = byBlock[offset] else { continue }
                let isPoint = proses[index].role == .bullet
                spacing = result.isEmpty ? 0
                    : (isPoint && previousWasPoint ? InterviewTheme.Metric.answerPointSpacing : InterviewTheme.Metric.answerParagraphSpacing)
                result.append(PositionedBlock(id: offset, block: block, prose: proses[index], proseIndex: index, spacing: spacing))
                previousWasPoint = isPoint
            case .code:
                spacing = result.isEmpty ? 0 : InterviewTheme.Metric.answerParagraphSpacing
                result.append(PositionedBlock(id: offset, block: block, prose: nil, proseIndex: nil, spacing: spacing))
                previousWasPoint = false
            }
        }
        return result
    }

    private var answerFontSize: CGFloat { InterviewTheme.Metric.answerSize * answerTextScale }

    /// The chosen highlighter colour; Ultra Contrast keeps its white outline whatever the colour, and
    /// Off draws nothing in either.
    private var highlightColor: Color? {
        let style = AnswerHighlightStyle(stored: highlightStyle)
        guard style != .off else { return nil }
        return ultraContrast ? .white : style.fill
    }

    @ViewBuilder
    private func answerBlocks(_ answer: InterviewAnswer) -> some View {
        let structured = answer.usesStructuredPresentation
        let paragraphs = alignment.map { styledParagraphs(for: $0, answer: answer, structured: structured) }

        VStack(alignment: .leading, spacing: 0) {
            ForEach(positionedBlocks(answer)) { positioned in
                Group {
                    switch positioned.block {
                    case .prose(let raw):
                        let text: Text = if let paragraphs, let index = positioned.proseIndex, index < paragraphs.count {
                            // Read mode: the whole paragraph as one Text, so it flows as a paragraph
                            // while individual spoken words still fade.
                            paragraphs[index]
                        } else {
                            // Streaming, or no alignment yet: same emphasis, no reading state to
                            // compose with. The colour is the view's, so nothing here can be mistaken
                            // for "read".
                            streamingText(raw: raw, prose: positioned.prose, structured: structured)
                        }
                        prose(text, role: structured ? positioned.prose?.role ?? .body : .body)
                    case .code(let code, let language):
                        CodeCardView(code: code, language: language)
                    }
                }
                .padding(.top, positioned.spacing)
            }
        }
    }

    /// One paragraph or point. A point hangs its wrapped lines just past a small dot; the lead is a
    /// touch heavier, never a title. Weight is fixed per role from the first word, so it does not
    /// change as the paragraph streams in.
    @ViewBuilder
    private func prose(_ text: Text, role: AnswerStructure.Prose.Role) -> some View {
        let styled = text
            .font(InterviewTheme.Font.answer(answerFontSize, weight: role == .lead ? .medium : .regular))
            .lineSpacing(InterviewTheme.Metric.answerLineSpacing)
            .foregroundStyle(InterviewTheme.Color.ink)
            .textRenderer(AnswerHighlightRenderer(color: highlightColor, outline: ultraContrast,
                                                  invertsHighlightedText: colorScheme == .dark))
            .frame(maxWidth: .infinity, alignment: .leading)
        if role == .bullet {
            HStack(alignment: .firstTextBaseline, spacing: InterviewTheme.Metric.answerBulletGap) {
                // The system face's bullet is round; the answer face draws a small square.
                Text("•")
                    .font(.system(size: answerFontSize, weight: .semibold))
                    .foregroundStyle(InterviewTheme.Color.primary)
                    .accessibilityHidden(true)
                styled
            }
        } else {
            styled
        }
    }

    private func streamingText(raw: String, prose: AnswerStructure.Prose?, structured: Bool) -> Text {
        guard structured, let prose else {
            // The old path, unchanged: heuristic keyword weight on the stored text.
            return Text(AnswerKeywords.emphasised(raw, font: InterviewTheme.Font.answer(answerFontSize, weight: .semibold)))
        }
        var attributed = AttributedString(prose.text)
        AnswerStructure.mark(&attributed, ranges: prose.emphasis, in: prose.text)
        AnswerKeywords.hideInlineCodeMarkers(&attributed)
        return AnswerStructure.text(attributed)
    }

    /// One styled `Text` per paragraph of the aligned answer.
    ///
    /// **A paragraph is one `Text`, not one view per sentence.** Laying each sentence out separately
    /// would break the paragraph: every sentence would start on a new line instead of flowing on from
    /// the previous one. So the paragraph is sliced out of the styled attributed string by its own
    /// character range, which keeps the original spacing exactly as written and still greys
    /// individual spoken words.
    ///
    /// Paragraph *i* corresponds to prose paragraph *i* of `AnswerStructure.prose(of:)`, because
    /// `proseText` joins exactly those with a blank line and nothing else.
    private func styledParagraphs(for alignment: ReadingAlignment, answer: InterviewAnswer, structured: Bool) -> [Text] {
        var attributed = ScriptStyling.styledAttributedString(
            rawText: alignment.text,
            scriptIndex: alignment.scriptIndex,
            cursor: alignment.cursor,
            spokenTokenIndices: alignment.spokenTokenIndices,
            palette: InterviewTheme.readingPalette,
            underlineSpoken: ultraContrast
        )
        if structured {
            // Anchors, at their offsets in the aligned text. They touch no font and no colour, so
            // the reading state and the highlight stack: a spoken anchor is grey on mint.
            var offset = 0
            var ranges: [NSRange] = []
            for prose in AnswerStructure.prose(of: answer.blocks) {
                ranges += prose.emphasis.map { NSRange(location: $0.location + offset, length: $0.length) }
                offset += (prose.text as NSString).length + 2
            }
            AnswerStructure.mark(&attributed, ranges: ranges, in: alignment.text)
        } else {
            // Emphasis goes on *after* the reading colours and touches only weight, so the two
            // systems stack: a keyword already spoken is grey and bold, an unspoken one is ink and bold.
            AnswerKeywords.emphasise(&attributed, source: alignment.text,
                                     font: InterviewTheme.Font.answer(answerFontSize, weight: .semibold))
        }

        // The character span of each paragraph, from the sentences that make it up.
        var spans: [(start: Int, end: Int)] = []
        for sentence in alignment.scriptIndex.sentences {
            if sentence.paragraphIndex == spans.count - 1, var last = spans.last {
                last.end = max(last.end, sentence.rangeEnd)
                spans[spans.count - 1] = last
            } else if sentence.paragraphIndex >= spans.count {
                spans.append((sentence.rangeStart, sentence.rangeEnd))
            }
        }

        return spans.compactMap { span in
            let start = String.Index(utf16Offset: span.start, in: alignment.text)
            let end = String.Index(utf16Offset: span.end, in: alignment.text)
            guard start <= end, end <= alignment.text.endIndex,
                  let range = Range(start..<end, in: attributed) else { return nil }
            // Sliced by the original offsets first, so the markers are hidden per paragraph and
            // nothing about the alignment's character positions changes.
            var paragraph = AttributedString(attributed[range])
            AnswerKeywords.hideInlineCodeMarkers(&paragraph)
            return AnswerStructure.text(paragraph)
        }
    }

    // MARK: States

    /// A detected question with no answer yet. It says what to do rather than pretending to think.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No answer yet.")
                .font(InterviewTheme.Font.answer(20 * answerTextScale))
                .foregroundStyle(InterviewTheme.Color.muted)
            Button(action: onGenerate) {
                HStack(spacing: 7) {
                    SparkleShape()
                        .fill(InterviewTheme.Color.onPrimary)
                        .frame(width: 15, height: 15)
                    Text("Generate an answer")
                        .font(InterviewTheme.Font.ui(14, weight: .semibold, relativeTo: .subheadline))
                        .foregroundStyle(InterviewTheme.Color.onPrimary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(InterviewTheme.Color.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Generate an answer for this question")
        }
    }

    private var generatingState: some View {
        HStack(spacing: 9) {
            if !InterviewTestingFlags.quietMotion, !isQueued {
                ProgressView().controlSize(.small)
            }
            Text(isWaitingForAccess ? "Waiting for Neverblank Pro — this answer is kept and sent once you unlock"
                 : isQueued ? "Queued" : "Writing an answer…")
                .font(InterviewTheme.Font.ui(14, relativeTo: .subheadline))
                .foregroundStyle(InterviewTheme.Color.muted)
        }
    }

    /// One tap for the thing a speaker usually wants next.
    ///
    /// Only under a finished answer: offering "make it shorter" against half an answer would be
    /// asking about text that does not exist yet. The row scrolls rather than wraps, so a long
    /// label never pushes the answer around.
    private var hasChips: Bool { !followUpActions.isEmpty || navigator.showsFix || answer.map(hasDetails) == true }

    private var followUpActionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Undo, while it lasts, comes before everything: it is the one control that is urgent.
                // Undo moved to the version line, where it is always available (2026-12-15).
                // Fix answer is always first among the chips (release 1.5). Locked for free users.
                if navigator.showsFix {
                    proChip(title: "Fix answer", systemImage: "wrench.adjustable", locked: navigator.isLocked, identifier: "fix-answer", action: onFixAnswer)
                }
                // Longer / shorter: shows or hides the details already written, on this tab.
                if let answer, hasDetails(answer) {
                    let expanded = showsDetails(answer)
                    lengthChip(expanded: expanded) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if expanded { expandedAnswers.remove(answer.id) } else { expandedAnswers.insert(answer.id) }
                        }
                    }
                }
                ForEach(followUpActions) { action in
                    Button { onFollowUpAction(action) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: action.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
                            Text(action.title)
                                .font(InterviewTheme.Font.ui(13, weight: .medium, relativeTo: .footnote))
                        }
                        .foregroundStyle(InterviewTheme.Color.primary)
                        .padding(.horizontal, 12)
                        // One fixed height for every chip (owner, 2026-12-14): icons of different heights no
                        // longer make Fix answer, Make it longer/shorter and Add context different sizes.
                        .frame(height: InterviewTheme.Metric.chipHeight)
                        .background(InterviewTheme.Color.questionPill, in: Capsule())
                        .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.title)
                }
                // "Where it's going" was removed on 2026-12-14 (owner: "completely useless").
            }
            .padding(.vertical, 2)
            // The identifier goes on the row's *content*, not on the ScrollView: a scroll container
            // does not reliably surface one to the accessibility tree, so a test querying it found
            // nothing even with the chips on screen.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("follow-up-actions")
        }
    }

    private func lengthChip(expanded: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
                Text(expanded ? "Make it shorter" : "Make it longer")
                    .font(InterviewTheme.Font.ui(13, weight: .medium, relativeTo: .footnote))
            }
            .foregroundStyle(InterviewTheme.Color.primary)
            .padding(.horizontal, 12)
            // One fixed height for every chip (owner, 2026-12-14): icons of different heights no
            // longer make Fix answer, Make it longer/shorter and Add context different sizes.
            .frame(height: InterviewTheme.Metric.chipHeight)
            .background(InterviewTheme.Color.questionPill, in: Capsule())
            .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Make it shorter" : "Make it longer")
        .accessibilityHint(expanded ? "Hides the details" : "Shows the details on this answer")
        .accessibilityIdentifier(expanded ? "answer-shorter" : "answer-longer")
    }

    /// A Pro chip. Locked: a lock icon instead of the feature's icon, and the tap opens the paywall
    /// (the model decides). The haptic is for the user's own tap only.
    private func proChip(title: String, systemImage: String, locked: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: locked ? "lock.fill" : systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
                Text(title)
                    .font(InterviewTheme.Font.ui(13, weight: .medium, relativeTo: .footnote))
            }
            .foregroundStyle(locked ? InterviewTheme.Color.muted : InterviewTheme.Color.primary)
            .padding(.horizontal, 12)
            // One fixed height for every chip (owner, 2026-12-14): icons of different heights no
            // longer make Fix answer, Make it longer/shorter and Add context different sizes.
            .frame(height: InterviewTheme.Metric.chipHeight)
            .background(InterviewTheme.Color.questionPill, in: Capsule())
            .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(locked ? "\(title), Pro" : title)
        .accessibilityHint(locked ? "Opens Neverblank Pro" : "")
        .accessibilityIdentifier(identifier)
    }

    private var followUpsLink: some View {
        Button(action: onFollowUps) {
            HStack(spacing: 5) {
                Text("Follow-ups")
                    .font(InterviewTheme.Font.ui(13, weight: .semibold, relativeTo: .footnote))
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(InterviewTheme.Color.primary)
        }
        .buttonStyle(.plain)
    }

    /// A restored answer that stopped when the app did. Nothing was re-sent; Retry is a choice.
    private var interruptedNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Interrupted — this answer stopped before it finished. Nothing was sent again.")
                .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                .foregroundStyle(InterviewTheme.Color.muted)
            if canRetry {
                Button(action: onRetry) {
                    Text("Retry")
                        .font(InterviewTheme.Font.ui(13, weight: .semibold, relativeTo: .footnote))
                        .foregroundStyle(InterviewTheme.Color.primary)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("answer-interrupted")
    }

    /// "2 file excerpts included · 1 cited". Counts only; the sheet has the detail.
    private func provenanceLink(_ provenance: AnswerProvenance) -> some View {
        let included = provenance.included.count
        let cited = provenance.included.filter(provenance.isCited).count
        let pending = provenance.filesStillProcessing?.count ?? 0
        let label = (included == 0 ? "No file excerpts included" : "\(included) file excerpt\(included == 1 ? "" : "s") included")
            + (cited > 0 ? " · \(cited) cited" : "")
            + (pending > 0 ? " · \(pending) still being read" : "")
        return Button(action: onShowProvenance) {
            HStack(spacing: 5) {
                Image(systemName: "paperclip")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
                Text(label)
                    .font(InterviewTheme.Font.ui(12.5, weight: .medium, relativeTo: .footnote))
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(InterviewTheme.Color.muted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label + ". Show which excerpts")
    }

}

/// The code card. Solid near-black on light, a bordered transparent panel on dark — the board's own
/// treatment, so code reads as code in both appearances.
///
/// It is **never** part of the text the reader follows: `InterviewAnswer.proseText` excludes it by
/// construction, so there is no way for a code sample to be greyed out as if it had been spoken.
struct CodeCardView: View {
    let code: String
    /// The fence's tag, for syntax colours; nil colours it as generic code.
    var language: String? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.ultraContrast) private var ultraContrast
    @State private var didCopy = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal, showsIndicators: false) {
                // Ultra Contrast stays pure white; otherwise coloured by language.
                Text(ultraContrast ? AttributedString(code) : CodeHighlighter.attributed(code, language: language))
                    .font(InterviewTheme.Font.code())
                    .foregroundStyle(InterviewTheme.Color.codeInk)
                    .lineSpacing(12.5 * 0.5)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    // The named Copy button is taller than the icon; the code starts below it.
                    .padding(.top, ultraContrast ? 30 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button {
                UIPasteboard.general.string = code
                didCopy = true
            } label: {
                if ultraContrast {
                    // Named, white and outlined, so it is found without relying on a faint icon.
                    Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(InterviewTheme.Font.ui(12, weight: .semibold, relativeTo: .caption1))
                        .foregroundStyle(SwiftUI.Color.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(SwiftUI.Color.black, in: Capsule())
                        .overlay(Capsule().strokeBorder(SwiftUI.Color.white, lineWidth: 1))
                        .padding(7)
                } else {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(InterviewTheme.Color.codeInk.opacity(0.7))
                        .padding(10)
                }
            }
            .accessibilityLabel("Copy code")
        }
        .background {
            if ultraContrast {
                RoundedRectangle(cornerRadius: 13).fill(SwiftUI.Color.black)
                RoundedRectangle(cornerRadius: 13).strokeBorder(SwiftUI.Color.white, lineWidth: 1.5)
            } else if colorScheme == .dark {
                RoundedRectangle(cornerRadius: 13).stroke(InterviewTheme.Color.hairline, lineWidth: 1)
            } else {
                RoundedRectangle(cornerRadius: 13).fill(InterviewTheme.Color.codeCardLight)
            }
        }
    }
}
