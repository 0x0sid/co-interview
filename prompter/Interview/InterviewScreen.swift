import SwiftUI

/// The v2.5 interview screen.
///
/// **This build is UI and demo data.** There is no provider, no backend and no microphone behind it:
/// `DemoInterviewFeed` plays a scripted interview so the screen can be built and judged as a screen.
/// Live mode is reachable but says plainly that it needs a service this build has no connection to —
/// it never quietly falls back to the demo script.
///
/// The demo is also never allowed to look like listening: the header mark shows "Demo playback", not
/// a live recording waveform, and the badge above the toolbar says so in words.
struct InterviewScreen: View {
    @State private var model: InterviewScreenModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ultraContrast) private var ultraContrast
    @Environment(\.scenePhase) private var scenePhase
    /// True from `model.start()` until the session ends; with the scene phase, decides whether the
    /// screen is kept awake (`ScreenAwake`).
    @State private var isSessionActive = false
    private let screenAwake = ScreenAwake()
    /// The session's files, and — for a saved (live) session — what records it.
    private let files: SessionFiles?
    private let recorder: SessionRecorder?
    @State private var isShowingFiles = false
    @State private var isShowingSettings = false
    /// "End meeting?" — from the ••• menu or the back chevron.
    @State private var isConfirmingEndMeeting = false
    @State private var provenanceToShow: ProvenanceSelection?
    /// Moves on when an Undo offer expires, so the chip disappears on time without a timer per frame.
    @State private var undoClock = Date()
    let title: String
    /// What Live can do this session.
    ///
    /// **Held in state, not fixed at presentation.** It used to be a snapshot taken once on the
    /// start screen, so a single slow probe disabled Generate for the whole session while listening
    /// and detection carried on working — which read as "the backend is unreachable" even though the
    /// phone was talking to it successfully.
    @State private var readiness: LiveReadiness
    /// Re-runs the readiness check. Nil in Demo, which has nothing to check.
    private let recheckReadiness: (() async -> LiveReadiness)?
    @State private var isRechecking = false
    /// True when this Live session authenticates as the installation, so the free answers and Pro
    /// apply (always in Release). False in Demo and for a developer's own backend token.
    private let enforcesAccess: Bool
    @Environment(AccessController.self) private var access: AccessController?
    @Environment(EntitlementService.self) private var entitlements: EntitlementService?
    /// The Context note has the keyboard (`TranscriptStripView`).
    @State private var isEditingContext = false
    /// The milestone thank-you was on screen this session; recorded as seen when the session ends.
    @State private var showedMilestoneBonus = false
    #if DEBUG
    @State private var isMarkingProblem = false
    @State private var problemNote = ""
    #endif

    init(
        mode: InterviewMode,
        title: String = "Technical interview",
        feed: (any InterviewFeed)? = nil,
        readiness: LiveReadiness = LiveReadiness(),
        recheckReadiness: (() async -> LiveReadiness)? = nil,
        files: SessionFiles? = nil,
        recorder: SessionRecorder? = nil,
        restored: RestoredInterview? = nil,
        enforcesAccess: Bool = false
    ) {
        self.title = title
        self.enforcesAccess = enforcesAccess && mode == .live
        self.files = files
        self.recorder = recorder
        _readiness = State(wrappedValue: readiness)
        self.recheckReadiness = recheckReadiness
        _model = State(wrappedValue: InterviewScreenModel(mode: mode, feed: feed ?? DemoInterviewFeed(), restored: restored))
    }

    /// Checks again, on demand. Used by Retry and after a generation fails, because the most common
    /// cause of a stale blocker is a backend that was simply slow to wake up.
    private func recheck() async {
        guard let recheckReadiness, !isRechecking else { return }
        isRechecking = true
        readiness = await recheckReadiness()
        isRechecking = false
    }

    /// Stops the session and hands the idle timer back to the system at once — not on the next
    /// render, which may never come once the screen is gone.
    /// "End meeting": the one way a meeting finishes — the canonical teardown (`endSession`: capture,
    /// transcription, detection, ticker and audio session stop; the recorder saves the meeting), then
    /// back to Home, where it is listed.
    /// Resigns whichever field has the keyboard (the context note); its draft is kept.
    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

        private func finishMeeting() {
        endSession()
        dismiss()
    }

    private func endSession() {
        #if DEBUG
        LiveLifecycle.event("screen.endSession")
        #endif
        if showedMilestoneBonus { access?.markMilestoneBonusSeen() }
        model.stop()
        recorder?.end()
        isSessionActive = false
        screenAwake.apply(sessionActive: false, sceneActive: scenePhase == .active)
    }

    private var paywallBinding: Binding<AccessController.PaywallRequest?> {
        Binding(
            get: { enforcesAccess ? access?.paywall : nil },
            set: { if $0 == nil { access?.paywall = nil } }
        )
    }

    /// For a free user: how many free answers are left ("3 free answers left") — or that they are
    /// used — beside one mint Upgrade. Shown in the empty answer area before the first question, and
    /// above the question card after, so the transcript stays at the top. After the paywall has opened
    /// by itself once, a blocked new question reads "Upgrade to continue" here instead of another
    /// modal. Tapping Upgrade is explicit intent and opens the paywall every time.
    @ViewBuilder
    private var accessStatus: some View {
        if enforcesAccess, let access, !access.isPro {
            VStack(alignment: .leading, spacing: 6) {
                // The one-time bonus, said once: shown for the rest of this session, then never again.
                if let bonus = access.milestoneBonusToAnnounce {
                    Text(AccessCopy.milestoneBonus(bonus))
                        .font(InterviewTheme.Font.ui(13, weight: .semibold, relativeTo: .footnote))
                        .foregroundStyle(InterviewTheme.Color.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("milestone-bonus")
                        .onAppear { showedMilestoneBonus = true }
                }
                HStack(spacing: 10) {
                    Text(AccessCopy.freeAnswersLeft(remaining: access.areFreeAnswersUsed ? 0 : access.freeAnswersRemaining,
                                                    limit: access.freeAnswerLimit))
                        .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                        .foregroundStyle(InterviewTheme.Color.muted)
                        .lineLimit(1)
                        .accessibilityIdentifier("free-answers-status")
                    Button { access.requestPaywall(.freeAnswersExhausted) } label: {
                        Text(model.freeAllowanceBlockedAt != nil ? "Upgrade to continue" : "Upgrade")
                            .font(InterviewTheme.Font.ui(12.5, weight: .semibold, relativeTo: .caption1))
                            .foregroundStyle(InterviewTheme.Color.onPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(InterviewTheme.Color.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityIdentifier("upgrade-inline")
                }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            InterviewTheme.Color.background.ignoresSafeArea()
                // A tap on any empty part of the screen puts the context keyboard away, like a web
                // form; controls on top keep their own taps.
                .contentShape(Rectangle())
                .onTapGesture { if isEditingContext { dismissKeyboard() } }

            VStack(spacing: 14) {
                InterviewHeaderView(
                    title: title,
                    recording: model.recording,
                    isSimulatedSource: model.mode == .demo,
                    listeningLabel: model.mode == .live ? model.listeningState?.label : nil,
                    canGoToPrevious: model.canGoToPrevious,
                    canGoToNext: model.canGoToNext,
                    // Leaving a live interview ends it: the same confirmation as "End meeting".
                    onBack: { model.mode == .live ? (isConfirmingEndMeeting = true) : finishMeeting() },
                    onPrevious: { model.goToPrevious() },
                    onNext: { model.goToNext() },
                    onSettings: { isShowingSettings = true }
                )

                VStack(spacing: 12) {
                    TranscriptStripView(
                        lines: model.transcript,
                        isExpanded: $model.isTranscriptExpanded,
                        context: model.context,
                        onNoteChanged: { model.context.note = $0; model.syncSessionNote() },
                        filesLabel: files?.countLabel,
                        onOpenFiles: { isShowingFiles = true },
                        noteFocusRequest: model.noteFocusRequest,
                        onEditingNoteChanged: { isEditingContext = $0 }
                    )
                    // Before the first question the status sits in the empty answer area instead.
                    if !model.questions.isEmpty {
                        accessStatus
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    pager
                        // Like a web form: a tap on the answer — or on its empty space while it is
                        // still listening — or a scroll puts the context keyboard away.
                        // Simultaneous, so answer swipes and buttons still work.
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { if isEditingContext { dismissKeyboard() } })
                        .scrollDismissesKeyboard(.immediately)
                }
                .padding(.horizontal, 18)
            }

            bottomFade
            floatingControls
        }
        .background(InterviewTheme.Color.background)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if enforcesAccess, let access { model.attachAccess(access) }
            // Counted only; the rating request itself waits for the home screen (`ReviewPrompt`).
            if model.mode == .live { model.onSuccessfulGenerate = { ReviewPrompt().noteSuccessfulGenerate() } }
            model.files = files
            recorder?.attach(to: model)
            recorder?.setRunning(scenePhase == .active)
            model.start()
            isSessionActive = true
            // A reopened session was not checked on the start screen; check it here so Retry and
            // Generate say truthfully whether they can work.
            if model.isAwaitingResume { await recheck() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Backgrounding is the last reliable moment before a possible termination: save now.
            recorder?.setRunning(phase == .active)
            if phase != .active { recorder?.flush() }
        }
        .sheet(isPresented: $isShowingFiles) {
            if let files { AttachmentsSheet(files: files) }
        }
        .sheet(isPresented: $isShowingSettings) {
            // The app's settings, over the interview: nothing here stops or restarts the session.
            NeverblankSettingsView(
                interview: model.mode == .live
                    ? .init(current: model.liveLanguage ?? .english)
                    : nil,
                previewApplies: enforcesAccess
            )
        }
        .sheet(item: $provenanceToShow) { selection in
            AnswerProvenanceSheet(provenance: selection.provenance,
                                  currentFileIDs: Set((files?.items ?? []).map(\.id.uuidString)))
        }
        .onDisappear { endSession() }
        .alert("End meeting?", isPresented: $isConfirmingEndMeeting) {
            Button("Cancel", role: .cancel) {}
            Button("End meeting", role: .destructive) { finishMeeting() }
                .accessibilityIdentifier("end-meeting-confirm")
        } message: {
            Text("Your transcript and generated answers from this interview will be saved.")
        }
        .sheet(item: paywallBinding) { request in
            if let access, let entitlements {
                NeverblankPaywallView(trigger: request.trigger, entitlements: entitlements, access: access) { unlocked in
                    access.paywall = nil
                    // Verified access: the request that opened the paywall goes out once, with the
                    // snapshot taken at its tap. Closed: it stays on its page, marked, for Retry.
                    if unlocked { model.releaseHeldRequests() } else { model.abandonHeldRequests() }
                }
            }
        }
        .onChange(of: ScreenAwake.shouldKeepAwake(sessionActive: isSessionActive, sceneActive: scenePhase == .active), initial: true) { _, _ in
            screenAwake.apply(sessionActive: isSessionActive, sceneActive: scenePhase == .active)
        }
        // A failed generation is the strongest signal that readiness is stale — re-check once so the
        // next attempt reports the real cause instead of repeating a snapshot taken minutes ago.
        .onChange(of: model.generationFailure) { _, failure in
            guard failure != nil else { return }
            Task { await recheck() }
        }
        .sheet(isPresented: $model.isFollowUpsSheetPresented) {
            if let question = model.currentQuestion {
                FollowUpsSheet(question: question)
            }
        }
        // Release 1.5 (Pro): Fix answer. The sheet only collects which fix; the answer is replaced
        // in place on the page, with Undo.
        .sheet(isPresented: $model.isFixSheetPresented) {
            if let question = model.currentQuestion {
                let heard = model.heardQuestion(for: question)
                FixAnswerSheet(heardQuestion: heard,
                               lowConfidenceWords: model.lowConfidenceWords,
                               initialMisheard: model.prefetchedMisheard[question.id],
                               misheard: { model.prefetchedMisheard[question.id] ?? [] },
                               onFixWord: { range, meant in model.fixMisheardWord(in: question, heard: heard, words: range, replacement: meant) },
                               initialAlternatives: model.prefetchedAlternatives[question.id],
                               loadAlternatives: { await model.questionAlternatives(for: question) }) { edit in
                    model.applyEdit(edit, to: question)
                }
                .presentationDetents([.medium, .large])
            }
        }
        .task(id: model.undoOffer?.replacementAnswerID) {
            undoClock = Date()
            guard let offer = model.undoOffer else { return }
            let wait = offer.expiresAt.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait + 0.05)) }
            undoClock = Date()
        }
        #if DEBUG
        .alert("Mark a problem", isPresented: $isMarkingProblem) {
            TextField("What looked wrong? (optional)", text: $problemNote)
            Button("Mark") {
                model.diagnostics.markProblem(
                    requestID: model.diagnostics.lastTrace?.requestID,
                    note: problemNote
                )
                problemNote = ""
            }
            Button("Cancel", role: .cancel) { problemNote = "" }
        } message: {
            Text("Flags the answer on screen in the diagnostics report. Nothing is sent anywhere.")
        }
        #endif
    }

    // MARK: Pages

    /// Swipe left and right between questions. The pages are the model's, so the header chevrons and
    /// the swipe are two ways to move the same index and cannot disagree.
    @ViewBuilder
    private var pager: some View {
        if model.questions.isEmpty {
            waitingState
        } else {
            TabView(selection: Binding(
                get: { model.currentIndex },
                set: { model.select(index: $0) }
            )) {
                ForEach(Array(model.questions.enumerated()), id: \.element.id) { index, question in
                    AnswerPageView(
                        question: question,
                        counterText: model.counterText(forPage: index),
                        alignment: model.alignment(for: question),
                        isAutoScrolling: model.isAutoScrolling(question),
                        isGenerating: model.isGenerating(questionID: question.id),
                        isQueued: model.isQueued(questionID: question.id),
                        isWaitingForAccess: model.isWaitingForAccess(questionID: question.id),
                        canRetry: model.canRetry(questionID: question.id),
                        onRetry: { model.retry(questionID: question.id) },
                        failureMessage: index == model.currentIndex ? model.generationFailure : nil,
                        onGenerate: { model.generate(for: question) },
                        onFollowUps: { model.isFollowUpsSheetPresented = true },
                        // Only the page being looked at offers actions: a chip on a page off-screen
                        // is a control nobody can see being offered for an answer nobody is reading.
                        followUpActions: index == model.currentIndex ? model.followUpActions : [],
                        onFollowUpAction: { model.generate(action: $0, for: question) },
                        navigator: index == model.currentIndex ? model.navigator : .none,
                        onFixAnswer: { model.openFixAnswer() },
                        onSteer: { model.applyEdit(.steer($0), to: question) },
                        canUndo: index == model.currentIndex && model.activeUndo(now: undoClock)?.questionID == question.id,
                        onUndo: { model.undoEdit() },
                        onShowPreviousVersion: { model.showPreviousVersion(of: question.id) },
                        extraBottomClearance: model.isAwaitingResume ? 64 : 0,
                        onBeginManualScroll: { model.beginManualScroll(on: question) },
                        onEndManualScroll: { model.endManualScroll(on: question, visibleTokens: $0) },
                        onResumeFollowing: { model.resumeFollowing(on: question) },
                        onShowProvenance: {
                            if let provenance = question.selectedAnswer?.provenance {
                                provenanceToShow = ProvenanceSelection(provenance: provenance)
                            }
                        }
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    /// Before the first question there is nothing to show, and pretending otherwise would be worse
    /// than an honest line of text.
    private var waitingState: some View {
        VStack(spacing: 8) {
            Text(model.mode == .demo ? "Playing the demo interview…" : "Listening…")
                .font(InterviewTheme.Font.ui(15, weight: .medium, relativeTo: .subheadline))
                .foregroundStyle(InterviewTheme.Color.muted)
            if enforcesAccess, let access, !access.isPro {
                accessStatus
                    .padding(.top, 4)
            } else {
                Text("Questions appear here as they are detected. Answers are written only when you tap Generate.")
                    .font(InterviewTheme.Font.ui(13, relativeTo: .footnote))
                    .foregroundStyle(InterviewTheme.Color.muted.opacity(ultraContrast ? 1 : 0.8))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
    }

    // MARK: Bottom

    private var bottomFade: some View {
        LinearGradient(
            colors: [InterviewTheme.Color.background.opacity(0), InterviewTheme.Color.background],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: InterviewTheme.Metric.bottomFade)
        .frame(maxWidth: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    private var floatingControls: some View {
        VStack(spacing: 10) {
            if let number = model.readyQuestionNumber {
                ReadyChipView(questionNumber: number) { model.followReadyChip() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.isAwaitingResume {
                resumeButton
            }
            if let notice = model.filesNotice {
                Text(notice)
                    .font(InterviewTheme.Font.ui(12, weight: .semibold, relativeTo: .caption1))
                    .foregroundStyle(InterviewTheme.Color.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(InterviewTheme.Color.surface, in: Capsule())
                    .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("files-processing-notice")
            }
            // Release 1.5 (Pro): a quiet line when a Pro action could not run — a cap, too long,
            // offline. Tap to dismiss. Never a modal.
            if let notice = model.navigatorNotice {
                Button { model.dismissNavigatorNotice() } label: {
                    Text(notice)
                        .font(InterviewTheme.Font.ui(12, weight: .medium, relativeTo: .caption1))
                        .foregroundStyle(InterviewTheme.Color.ink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(InterviewTheme.Color.surface, in: Capsule())
                        .overlay(Capsule().stroke(InterviewTheme.Color.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .accessibilityHint("Dismisses this message")
                .accessibilityIdentifier("navigator-notice")
            }
            // Ask Next: one slim line above the control bar, right-aligned, never over the answer.
            if model.showsAskNextPill {
                AskNextView(
                    suggestion: model.askNext,
                    isLocked: model.navigator.isLocked,
                    isNew: model.askNextIsNew,
                    onTapPill: { model.tapAskNextPill() },
                    onDismiss: { model.dismissAskNext() }
                )
            }
            if model.mode == .demo {
                demoBadge
            } else if !readiness.canGenerate {
                listenOnlyBadge
            }
            ActionPillView(
                recording: model.recording,
                isGenerating: model.isGeneratingForTarget,
                canGenerate: model.mode == .demo || readiness.canGenerate,
                onToggleRecording: { model.toggleRecordingPause() },
                onGenerate: { model.generate() },
                menu: { moreMenu }
            )
        }
        // Always visible, still centred. While context is typed the keyboard lifts it; it then sits
        // closer to the keyboard so the note field and its Add button stay clear above it.
        .padding(.bottom, isEditingContext ? 6 : 26)
        .animation(.easeInOut(duration: 0.2), value: model.readyQuestionNumber)
        .animation(.easeInOut(duration: 0.2), value: isEditingContext)
    }

    /// A reopened session is on screen with the microphone off. Listening starts only here.
    private var resumeButton: some View {
        Button {
            model.resumeInterview()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(model.wasInterrupted ? "Resume interrupted interview" : "Resume interview")
                    .font(InterviewTheme.Font.ui(14, weight: .semibold, relativeTo: .subheadline))
            }
            .foregroundStyle(InterviewTheme.Color.onPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(InterviewTheme.Color.primary, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!readiness.canListen)
        .accessibilityHint("Starts listening again. Earlier answers are not sent again.")
    }

    /// Says what this is, always, while the demo is running — including whether the fading text is a
    /// simulation rather than someone actually reading. The microphone is never open in demo mode
    /// and the badge is what keeps that from being ambiguous.
    private var demoBadge: some View {
        Text(badgeText)
            .font(InterviewTheme.Font.ui(11, weight: .semibold, relativeTo: .caption2))
            .foregroundStyle(InterviewTheme.Color.demoBadge)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(InterviewTheme.Color.surface, in: Capsule())
            .overlay(Capsule().stroke(InterviewTheme.Color.demoBadge.opacity(0.35), lineWidth: 1))
    }

    private var badgeText: String {
        if model.isSimulatedReadingRunning { return "Demo · simulated reading" }
        if model.recording == .live { return "Demo · scripted playback, microphone off" }
        return "Demo · paused"
    }

    /// The honest half-working state: speech is being transcribed and questions detected, but no
    /// answer can be generated. Saying which half works is more useful than refusing to start.
    private var listenOnlyBadge: some View {
        Button {
            Task { await recheck() }
        } label: {
            HStack(spacing: 6) {
                Text(isRechecking ? "Checking…" : (readiness.blockers.first?.message ?? "Answers unavailable"))
                    .font(InterviewTheme.Font.ui(11, weight: .semibold, relativeTo: .caption2))
                    .multilineTextAlignment(.center)
                // Retry lives on the badge that states the problem, which is where someone looks
                // for it — no new control and no change to the layout.
                if readiness.isRetryable, !isRechecking {
                    Text("Retry")
                        .font(InterviewTheme.Font.ui(11, weight: .bold, relativeTo: .caption2))
                        .underline()
                }
            }
            .foregroundStyle(InterviewTheme.Color.demoBadge)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(InterviewTheme.Color.surface, in: Capsule())
            .overlay(Capsule().stroke(InterviewTheme.Color.demoBadge.opacity(0.35), lineWidth: 1))
            .padding(.horizontal, 24)
        }
        .buttonStyle(.plain)
        .disabled(recheckReadiness == nil)
        .accessibilityLabel(readiness.blockers.first?.message ?? "Answers unavailable")
        .accessibilityHint(readiness.isRetryable ? "Double tap to check the connection again" : "")
    }

    @ViewBuilder
    private var moreMenu: some View {
        if model.mode == .live {
            Button(role: .destructive) {
                isConfirmingEndMeeting = true
            } label: {
                Label("End meeting", systemImage: "stop.circle")
            }
            .accessibilityIdentifier("end-meeting")
            Divider()
        }

        Button {
            model.regenerate()
        } label: {
            Label("Regenerate answer", systemImage: "arrow.clockwise")
        }
        .disabled(model.currentQuestion?.selectedAnswer == nil)

        if model.mode == .demo {
            Toggle(isOn: Binding(
                get: { model.isSimulatedReadingEnabled },
                set: { model.isSimulatedReadingEnabled = $0 }
            )) {
                Label("Simulated reading", systemImage: "text.book.closed")
            }
        }

        Button {
            model.isTranscriptExpanded.toggle()
        } label: {
            Label(model.isTranscriptExpanded ? "Collapse transcript" : "Expand transcript", systemImage: "text.alignleft")
        }

        #if DEBUG
        // Debug-only, and deliberately last: the approved interview actions come first, and nothing
        // about this changes what a Generate tap does.
        Divider()
        Button {
            isMarkingProblem = true
        } label: {
            Label("Mark a problem", systemImage: "flag")
        }
        .disabled(model.diagnostics.lastTrace == nil)
        #endif
    }
}

/// What Live shows in this build. It is a state, not a placeholder screen: the copilot is not
/// connected to any service here, and saying so is the honest thing to put on screen.
struct InterviewLiveUnavailableView: View {
    var readiness = LiveReadiness()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            WaveformShape(levels: [0.25, 0.4, 0.55, 0.4, 0.25])
                .fill(InterviewTheme.Color.muted)
                .frame(width: 40, height: 28)
            Text("Live can't start")
                .font(InterviewTheme.Font.ui(18, weight: .semibold, relativeTo: .title3))
                .foregroundStyle(InterviewTheme.Color.ink)
            // Every blocker, in the words that say what to fix. Listening blockers come first
            // because they are the ones that stop the session existing at all.
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(readiness.blockers.enumerated()), id: \.offset) { _, blocker in
                    Text("• \(blocker.message)")
                        .font(InterviewTheme.Font.ui(14, relativeTo: .subheadline))
                        .foregroundStyle(InterviewTheme.Color.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if readiness.blockers.isEmpty {
                    Text("Live needs microphone and speech-recognition access.")
                        .font(InterviewTheme.Font.ui(14, relativeTo: .subheadline))
                        .foregroundStyle(InterviewTheme.Color.muted)
                }
            }
            Button("Close") { dismiss() }
                .font(InterviewTheme.Font.ui(15, weight: .semibold, relativeTo: .subheadline))
                .foregroundStyle(InterviewTheme.Color.primary)
                .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(InterviewTheme.Color.background.ignoresSafeArea())
    }
}

/// Wraps a provenance for `.sheet(item:)`.
struct ProvenanceSelection: Identifiable {
    let id = UUID()
    let provenance: AnswerProvenance
}

