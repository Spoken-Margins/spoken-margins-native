import SessionKit
import SwiftUI

/// What the recording screen shows, as plain values. Playback's recording and a live session's recording both build
/// one, so the two present the same screen and neither knows about the other's model (#3491).
struct MarginRecordingScreenState: Equatable {
    enum Phase: Equatable {
        /// Waiting for microphone access.
        case preparing
        /// The line before iOS's first microphone prompt is on screen, waiting for Continue (#783).
        case primer
        /// The recorder accepted the start and has not yet reported audio.
        case starting
        /// No audio is arriving, or the recorder stopped.
        case notCapturing
        case recording
    }

    var phase: Phase
    /// Saving after Save & resume was tapped. Shown over whichever phase the recording was in.
    var isFinishing = false
    /// What was recorded so far is kept if the listener taps Save.
    var hasKeepableAudio = false
    var startedAt: Date
    /// The small label above the anchor card, like "Saved listening position".
    var anchorCaption: String
    /// Locked shows a lock; otherwise a headphones icon.
    var anchorIsLocked: Bool
    var anchorTitle: String
    var anchorSubtitle: String
    /// What VoiceOver adds after the title, like "Chapter 3, 40 percent".
    var anchorSpokenDetail: String
    var justHeard: String?
    var reply: MarginReplyChoice?
    var error: String?
    var canRetry = false
    /// What the hint under the timer says about ending by voice (#3940). `.none` leaves the screen as it was.
    var endPhraseHint: MarginEndPhraseHint = .none
    /// Whether the screen offers Write instead. A recording with nowhere to write the Margin instead (Record a Margin
    /// with nothing running, #4927) hides it, so no button leads to a screen that doesn't exist.
    var offersWriteInstead = true

    var isPreparing: Bool { phase == .preparing || phase == .primer }
    var showsMicrophonePrimer: Bool { phase == .primer }
    var isStarting: Bool { phase == .starting }
    var isNotCapturing: Bool { phase == .notCapturing }
    /// Anything past preparing: the recorder has been started, so a discard has something to lose.
    var isRecording: Bool { !isPreparing }
}

/// What the recording screen's buttons do. The screen owns the confirmations (discard, write instead); an action runs
/// after the listener has confirmed.
struct MarginRecordingScreenActions {
    var finish: () -> Void
    /// Cancel, after the listener confirmed a discard when there was a recording to lose.
    var cancel: () -> Void
    /// Write instead; `confirmedDiscard` is true when the listener confirmed throwing away a recording that held sound.
    var writeInstead: (_ confirmedDiscard: Bool) -> Void
    var continuePrimer: () -> Void
    var retry: () -> Void
    var toggleReply: () -> Void
    var disappeared: () -> Void
}

struct MarginRecordingScreen: View {
    let state: MarginRecordingScreenState
    let actions: MarginRecordingScreenActions
    /// What only one caller has, shown under the status line: a live session's photo and its hint (#2708).
    var lead: AnyView?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.feedbackDeliveryEffects) private var feedbackEffects
    @State private var hasAnnouncedEndPhraseHint = false
    @State private var isDiscardConfirmationPresented = false
    /// #1669: Write instead on a recording that holds something worth keeping asks first.
    @State private var isWriteInsteadConfirmationPresented = false
    /// Ignores a stray second tap of a double tap on Add a Margin (#148).
    @State private var saveTapGuard = RecordingSaveTapGuard(appearedAt: Date())

    private var isPreparing: Bool { state.isPreparing }
    private var isStartingCapture: Bool { state.isStarting }
    private var isNotCapturing: Bool { state.isNotCapturing }
    private var showsMicrophonePrimer: Bool { state.showsMicrophonePrimer }

    var body: some View {
        ZStack {
            AppColors.listeningBackground.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    status
                    if let lead, !showsMicrophonePrimer { lead }
                    replyCaption
                    recordingTime
                    if !showsMicrophonePrimer { anchor }
                    if !showsMicrophonePrimer { justHeard }
                    feedback
                }
                .padding(24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { actionDock }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recording.screen")
        .announcesScreenChange()
        // The screen opens on "Preparing microphone"; a listener who can't see it needs to hear when the microphone is live.
        .onChange(of: statusTitle) { _, title in feedbackEffects.announce(title) }
        // Listening for the phrase starts after the microphone is live: say so once, so a listener who can't see the screen knows.
        .onChange(of: state.endPhraseHint) { _, hint in
            if hint == .listening, !hasAnnouncedEndPhraseHint {
                hasAnnouncedEndPhraseHint = true // once per recording, not each time "stop margin notes" bounces the hint
                feedbackEffects.announce("Say stop margin to finish")
            }
        }
        .onAppear { saveTapGuard = RecordingSaveTapGuard(appearedAt: Date()) }
        .onDisappear(perform: actions.disappeared) // the screen behind it is drawn now (#148)
        .alert("Discard this recording?", isPresented: $isDiscardConfirmationPresented) {
            Button("Keep recording", role: .cancel) {}
            Button("Discard recording", role: .destructive, action: actions.cancel)
        } message: {
            Text("This Margin has not been saved. Discarding returns to the locked listening position.")
        }
        .accessibilityAction(.escape) {
            requestDiscard()
        }
    }

    /// The shared Margin this recording answers (#473).
    @ViewBuilder
    private var replyCaption: some View {
        if let reply = state.reply {
            ExperienceReplyChoiceRow(
                choice: reply, captionColor: .white, controlColor: AppColors.listeningAccent,
                identifierPrefix: "recording",
                switchReply: actions.toggleReply
            )
        }
    }

    /// The words and the icon carry the state together, never colour alone (#937).
    private struct Status {
        var title: String
        var icon: String

        init(phase: MarginRecordingScreenState.Phase, isFinishing: Bool) {
            switch phase {
            case .preparing, .primer: (title, icon) = ("Preparing microphone", "mic.badge.plus")
            case .starting: (title, icon) = ("Starting microphone", "mic.badge.plus")
            case .notCapturing: (title, icon) = ("Microphone isn't recording", "exclamationmark.triangle.fill")
            case .recording: (title, icon) = ("Recording Margin", "record.circle.fill")
            }
            if isFinishing { title = "Saving Margin…" }
        }

        /// Every status a recording moves through, for the room kept under the words (`status`).
        static let all = [
            Status(phase: .preparing, isFinishing: false), Status(phase: .starting, isFinishing: false),
            Status(phase: .recording, isFinishing: false), Status(phase: .notCapturing, isFinishing: false),
            Status(phase: .recording, isFinishing: true), Status(phase: .notCapturing, isFinishing: true),
        ]
    }

    private var currentStatus: Status { Status(phase: state.phase, isFinishing: state.isFinishing) }

    private var statusTitle: String { currentStatus.title }

    private var statusIcon: String { currentStatus.icon }

    /// Whether a control sits under the status words: a live session's photo or Paste, or the reply choice. Playback
    /// passes a choice to every recording, and its row is drawn only when there is something to answer.
    private var hasControlUnderStatus: Bool { (lead != nil && !showsMicrophonePrimer) || state.reply?.canToggle == true }

    /// At large text the statuses wrap to different numbers of lines. With a control under the words, the tallest
    /// status's room is kept from the first frame, so the control doesn't move when recording starts (#7309, #6478).
    private var status: some View {
        ZStack(alignment: .topLeading) {
            if hasControlUnderStatus {
                ForEach(Status.all.indices, id: \.self) { statusLabel(Status.all[$0]).hidden() }
            }
            statusLabel(currentStatus)
                .accessibilityIdentifier("recording.status.label")
        }
    }

    private func statusLabel(_ status: Status) -> some View {
        Label(status.title, systemImage: status.icon)
            .font(.headline)
            .foregroundStyle(AppColors.listeningAccent)
    }

    @ViewBuilder
    private var recordingTime: some View {
        if showsMicrophonePrimer {
            Text(MicrophonePrimer.message)
                .font(.title3)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("recording.microphonePrimer.text")
        } else if isPreparing {
            HStack(spacing: 12) {
                ProgressView().tint(AppColors.listeningAccent)
                Text("Waiting for microphone access")
                    .font(.body)
                    .foregroundStyle(.white)
            }
        } else if isStartingCapture {
            HStack(spacing: 12) {
                ProgressView().tint(AppColors.listeningAccent)
                Text("Waiting for sound from the microphone")
                    .font(.body)
                    .foregroundStyle(.white)
            }
            .accessibilityIdentifier("recording.starting.label")
        } else if isNotCapturing {
            Text(state.hasKeepableAudio
                ? "The microphone stopped. What you said so far is kept if you tap Save."
                : "Nothing is being recorded right now.")
                .font(.title3)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("recording.notCapturing.label")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                TimelineView(.periodic(from: state.startedAt, by: 1)) { timeline in
                    Text(elapsedDescription(at: timeline.date))
                        .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.white)
                        .accessibilityLabel("Recording duration \(elapsedDescription(at: timeline.date))")
                        .accessibilityIdentifier("recording.duration.label")
                }
            }
        }
    }

    /// The spoken way to finish, as a small chip just above Save & resume, so the tap and the words that end a Margin
    /// are in one place (#5729; it was a footnote under the timer, #3940). Outside the button, so the button keeps one
    /// line at every text size and the chip is never mistaken for a second control. Its room in the dock is always kept;
    /// it is visible only while listening for the phrase is on, so its absence still says the phrase won't work now. The waveform turns into a
    /// checkmark while the phrase is confirmed: a shape, never colour alone. It holds still while listening, because
    /// nothing here follows the microphone's level.
    private var endPhraseChip: some View {
        HStack(spacing: 6) {
            Image(systemName: state.endPhraseHint == .finishing ? "checkmark" : "waveform")
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text("\u{201C}stop margin\u{201D}")
                .fontWeight(.semibold)
        }
        .font(.subheadline)
        .foregroundStyle(AppColors.listeningAccent)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(Capsule().strokeBorder(AppColors.listeningAccent, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(endPhraseChipSpokenWords)
        .accessibilityIdentifier("recording.endPhrase.hint")
    }

    /// Whether the chip is drawn in its slot. The slot itself is always laid out (see `actionDock`).
    private var showsEndPhraseChip: Bool { state.endPhraseHint != .none && !state.isFinishing }

    private var endPhraseChipSpokenWords: String {
        state.endPhraseHint == .finishing ? "Heard stop margin. Finishing" : "Say stop margin to finish"
    }

    private var anchor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(state.anchorCaption, systemImage: state.anchorIsLocked ? "lock.fill" : "headphones")
                .font(.caption.weight(.bold))
                .foregroundStyle(AppColors.listeningBackground)
            Text(state.anchorTitle)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppColors.listeningBackground)
                .fixedSize(horizontal: false, vertical: true)
            Text(state.anchorSubtitle)
                .font(.subheadline)
                .foregroundStyle(AppColors.listeningBackground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording anchor. \(state.anchorTitle), \(state.anchorSpokenDetail)")
        .accessibilityIdentifier("recording.anchor")
    }

    /// What was said just before recording began, so the listener can pick up the thought (#1491).
    @ViewBuilder
    private var justHeard: some View {
        if let cue = state.justHeard {
            VStack(alignment: .leading, spacing: 6) {
                Label("Just heard", systemImage: "quote.opening")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppColors.listeningAccent)
                Text(cue)
                    .font(.body)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Just heard. \(cue)")
            .accessibilityIdentifier("recording.justHeard")
        }
    }

    @ViewBuilder
    private var feedback: some View {
        if let error = state.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(AppColors.captureBackground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Save & resume takes the bottom-row spot Add a Margin has on the playback screen, so starting and
    /// stopping a Margin happens under the same thumb (#148). The guard window in `requestFinish` keeps a stray
    /// second tap of a double tap on Add a Margin from saving an empty Margin.
    private var finishControl: some View {
        Button(action: requestFinish) {
            Label(state.isFinishing ? "Saving Margin…" : "Save & resume", systemImage: "checkmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(RecordingSaveButtonStyle())
        .disabled(isPreparing || isStartingCapture || state.isFinishing)
        .accessibilityHidden(showsMicrophonePrimer)
        // VoiceOver meets Save before the destructive Cancel, as when Save was at the top.
        .accessibilitySortPriority(1)
        .accessibilityIdentifier("recording.finish.button")
    }

    /// Cancel is rare, so it is the small button on the far left of the bottom row.
    private var cancelControl: some View {
        Button(role: .destructive, action: requestDiscard) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "xmark").accessibilityLabel("Cancel")
                } else {
                    Label("Cancel", systemImage: "xmark")
                }
            }
            .font(.subheadline)
            .frame(minWidth: 44, minHeight: 52)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
        .disabled(state.isFinishing)
        .accessibilityIdentifier("recording.cancel.button")
    }

    private var actionDock: some View {
        VStack(spacing: 8) {
            if showsMicrophonePrimer {
                Button {
                    // The second tap of a double tap on Add a Margin must not skip the line (#148).
                    guard saveTapGuard.accepts(tapAt: Date()) else { return }
                    actions.continuePrimer()
                } label: {
                    Text("Continue")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.captureBackground)
                .foregroundStyle(AppColors.listeningBackground)
                .accessibilityIdentifier("recording.microphonePrimer.continue")
            }
            if isNotCapturing, state.canRetry {
                Button(action: actions.retry) {
                    Label("Try again", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppColors.captureBackground)
                .foregroundStyle(AppColors.listeningBackground)
                .disabled(state.isFinishing)
                .accessibilityIdentifier("recording.retryMicrophone.button")
            }
            if state.offersWriteInstead, isPreparing || state.isRecording {
                Button(action: writeInstead) {
                    Label("Write instead", systemImage: "square.and.pencil").frame(minHeight: 44).contentShape(Rectangle())
                }
                    .foregroundStyle(.white)
                    .disabled(state.isFinishing)
                    .accessibilityIdentifier("recording.writeInstead.button")
                    // Attached to the button, so on iPad the dialog points at it.
                    .confirmationDialog("Write this Margin instead?", isPresented: $isWriteInsteadConfirmationPresented, titleVisibility: .visible) {
                        Button("Discard recording and write", role: .destructive) { actions.writeInstead(true) }
                        Button("Keep recording", role: .cancel) {}
                    } message: {
                        Text("The recording has not been saved. Writing starts at the same listening position, without it.")
                    }
            }
            // Just above Save & resume, over its trailing end: the spoken way to finish beside the tap that finishes.
            // Its room is kept from the first frame, listening or not, and the chip only fades in and out inside it, so
            // Write instead, Cancel and Save never move under a finger when listening starts or stops (Cole, 2026-12-18:
            // a button moves only when the listener caused it). The microphone primer leaves it out: the listener's
            // Continue tap ends the primer, so the room appearing then is a move they caused.
            if !showsMicrophonePrimer {
                endPhraseChip
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 12)
                    .opacity(showsEndPhraseChip ? 1 : 0)
                    .accessibilityHidden(!showsEndPhraseChip)
                    .allowsHitTesting(false)
            }
            HStack(spacing: 12) {
                cancelControl
                finishControl
            }
            .accessibilityElement(children: .contain)
        }
        .motionAnimation(.easeOut(duration: 0.3), value: state.endPhraseHint)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(AppColors.listeningBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(.white.opacity(0.18)).frame(height: 1)
        }
    }

    private func requestFinish() {
        guard saveTapGuard.accepts(tapAt: Date()) else { return }
        actions.finish()
    }

    /// Before the recording starts nothing is lost. Once it holds sound, the listener confirms the discard, as for Cancel.
    private func writeInstead() {
        guard !state.isFinishing else { return }
        if isPreparing {
            actions.writeInstead(false)
        } else if state.hasKeepableAudio {
            isWriteInsteadConfirmationPresented = true
        } else {
            actions.writeInstead(false)
        }
    }

    private func requestDiscard() {
        guard !state.isFinishing else { return }
        if state.isRecording {
            isDiscardConfirmationPresented = true
        } else {
            actions.cancel()
        }
    }

    private func elapsedDescription(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(state.startedAt)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// Save & resume looks like Add a Margin and dims the moment it is touched, so one tap clearly registers (#148).
private struct RecordingSaveButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(minHeight: 52)
            .foregroundStyle(AppColors.interjectText)
            .background(AppColors.captureBackground.opacity(configuration.isPressed ? 0.78 : 1))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(isEnabled ? 1 : 0.5)
    }
}
