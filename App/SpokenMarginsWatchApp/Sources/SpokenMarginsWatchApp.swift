import SwiftUI
import WatchKit

/// The Watch app (#2487 slice 1b): it always says which of three states it is in, records a spoken Margin with one
/// big Record button, starts and ends sessions, and says "Filed in…" only when the phone has filed it.
@main
struct SpokenMarginsWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchAppDelegate
    @Environment(\.scenePhase) private var scenePhase
    /// One recorder for the app, so a watch-face tap reaches the same one Home draws (#5621).
    @StateObject private var recorder = WatchMarginRecorder()
    @State private var path: [WatchRoute] = []

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                WatchHomeView()
                    // The screens are named here, outside Home's once-a-second redraw, so a push is never rebuilt
                    // under the listener's finger (#2964).
                    .navigationDestination(for: WatchRoute.self) { route in
                        switch route {
                        case .waiting: WatchWaitingList()
                        case .end(let startedAt): WatchEndSessionView(startedAt: startedAt)
                        case .start: WatchStartSessionView()
                        case .microphoneTest: WatchMicrophoneTestView()
                        case .place: WatchPlaceView()
                        }
                    }
            }
            #if DEBUG
            // A debug launch opens straight on one screen with sample data, so it can be captured with no paired phone.
            .onAppear {
                guard let screen = WatchDebugScreen.requested else { return }
                screen.install(link: .shared, recorder: recorder)
                path = screen.route.map { [$0] } ?? []
            }
            #endif
            .environmentObject(WatchLink.shared)
            .environmentObject(recorder)
            // The watch-face complication (#5621). Only its own link starts a recording: the phone's Live Activity
            // taps open the app with other links, or none, and land on Home as before (#3249).
            .onOpenURL { url in
                if WatchOneTapRecord.matches(url) { oneTap() }
            }
            // watchOS may hand the tap over as the widget's user activity instead of its link.
            .onContinueUserActivity(WatchOneTapRecord.widgetKind) { _ in oneTap() }
            // A tap on "Margin cut short" (#6434) while the app runs; a tap that launched it is read at .active below.
            .onReceive(NotificationCenter.default.publisher(for: WatchCutShortNotice.recordAgainRequestedName)) { _ in
                recordAgainAfterCut()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                WatchDiagnostics.becameActive()
                WatchLink.shared.appBecameActive()
                WatchCutShortNotice.clearDelivered() // in front, the line under Record says it (#6434)
                recordAgainAfterCut()
            case .background:
                WatchDiagnostics.wentToBackground()
                WatchLink.shared.appWentToBackground()
                recorder.clearNotice() // read or missed: Home opens clean next time (#6707)
            default: break
            }
        }
    }
}

extension SpokenMarginsWatchApp {
    /// A tap on "Margin cut short" (#6434): like the complication, close a running microphone test, go back to Home,
    /// and record again where the cut Margin was aimed.
    private func recordAgainAfterCut() {
        guard let target = WatchCutShortNotice.takeRecordAgainTarget() else { return }
        Task { @MainActor in
            await WatchMicrophoneTest.cancelRunning()
            path = []
            recorder.recordAgainAfterCut(target: target)
        }
    }

    /// A tap on the complication: close a running microphone test (it holds the shared audio session), go back to Home,
    /// and start a Margin there, or only show the one already recording.
    private func oneTap() {
        Task { @MainActor in
            await WatchMicrophoneTest.cancelRunning()
            path = []
            recorder.startFromOneTap()
        }
    }
}

/// Sets up the connection to the phone when the app launches, in the front or for a background wake, not when its
/// screen first appears (DESIGN section 9, changes point 10).
final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchDiagnostics.installExceptionHandler()
        MainActor.assumeIsolated {
            WatchDiagnostics.launched() // before anything else can fail (#3506)
            WatchCutShortNotice.install() // before a notification tap that launched the app arrives (#6434)
            WatchLink.shared.activate()
        }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        MainActor.assumeIsolated {
            for task in backgroundTasks {
                if let connectivity = task as? WKWatchConnectivityRefreshBackgroundTask {
                    WatchLink.shared.keep(connectivity)
                } else {
                    task.setTaskCompletedWithSnapshot(false)
                }
            }
        }
    }
}

/// The screens Home opens.
enum WatchRoute: Hashable {
    case waiting
    case end(startedAt: Date)
    case start
    case microphoneTest
    /// "Your place", or "Meeting clock" (#6527 item 4).
    case place
}

/// Home: the state line and one big Record button. Below, reached with the crown: what's waiting, Start session or
/// End, Resume, and the microphone test.
///
/// While the phone has an item loaded (#3494) the first screen is "On this episode" (big, blue), "On the session"
/// (smaller, orange, only while a session runs) and a back, play or pause, forward row. With nothing loaded it is the
/// single Record it always was. While recording, the screen names the target in large words and offers Stop and Discard.
struct WatchHomeView: View {
    @EnvironmentObject private var link: WatchLink
    @EnvironmentObject private var recorder: WatchMarginRecorder
    @State private var asksToDiscard = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let home = link.home(now: now)
            let playing = recorder.isRecording ? nil : link.nowPlaying(now: now)
            // The screen the owner chose must fit a 41 mm Watch with no scrolling, so its lines stay short (#3494).
            let compact = playing != nil || (recorder.isRecording && recorder.choiceWasShown)
            ScrollView {
                VStack(spacing: compact ? CGFloat(WatchHomeLayout.spacing) : 8) {
                    stateLine(home, now: now, lines: compact ? 1 : 2)
                    if recorder.isRecording {
                        // The recording rises into place, or just appears under Reduce Motion (#5621).
                        Group {
                            recordingScreen(home, now: now)
                            statusLine(home, now: now)
                        }
                        .transition(.opacity.combined(with: .offset(y: 14)))
                    } else if let playing {
                        episodeHeader(playing, now: now)
                        episodeButtons(home)
                        transportRow(playing)
                        // Under the transport, so no control above it moves (#6854).
                        episodeMarkRow
                        // "Filed in…" stays within reach of the crown once it has left the top, in room that is always
                        // kept, so nothing below moves when it arrives (#6552, #6478).
                        filedSlot(now: now)
                    } else {
                        recordButton(.session)
                            .frame(height: 120)
                        statusLine(home, now: now)
                    }
                    below(home, now: now)
                }
                .padding(.horizontal, CGFloat(WatchHomeLayout.sidePadding))
                .motionAnimation(.easeOut(duration: 0.3), value: recorder.isRecording)
            }
        }
    }

    private func stateLine(_ home: WatchSessionModel.Home, now: Date, lines: Int) -> some View {
        Label(home.line(now: now), systemImage: home.symbol)
            .font(.footnote)
            .lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(home.line(now: now))
    }

    /// Blue for the episode, orange for the session, always with the words and a different symbol (the owner is
    /// red-green colour-blind). The colours and their label colours are `WatchPlatePalette`'s, which the contrast audit
    /// measures (#3731).
    private func plate(_ target: WatchRecordingTarget) -> WatchPlate {
        target == .episode ? .episode : .session
    }

    private func symbol(_ target: WatchRecordingTarget) -> String {
        target == .episode ? "headphones" : "list.bullet.rectangle"
    }

    /// The single Record, with nothing loaded: it records for the session, as it always did.
    private func recordButton(_ target: WatchRecordingTarget) -> some View {
        Button {
            recorder.toggle(target: target)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 40, weight: .semibold))
                Text("Record")
                    .font(.headline)
            }
        }
        .buttonStyle(WatchPlateButtonStyle(plate: .record))
        .handGestureShortcut(.primaryAction) // double-tap records, as a tap would (#5621)
        // A full Watch: dimmed, still tappable, and a tap says why (#6527 item 1).
        .opacity(watchIsFull ? 0.45 : 1)
        .accessibilityLabel("Record a spoken Margin")
        .accessibilityHint(watchIsFull ? "The Watch is full." : "")
    }

    /// Under `WatchStorage.refuseBelowBytes`: Record and the episode buttons draw dimmed (#6527 item 1).
    private var watchIsFull: Bool { WatchStorage.refusesRecording(freeBytes: link.freeBytes) }

    /// A start failure's symbol: a full Watch's is an octagon, a different shape from the warning's triangle.
    private func failureSymbol(_ message: String) -> String {
        message == WatchStorage.fullWords ? WatchStorage.fullSymbol : "exclamationmark.triangle"
    }

    /// The Margin the line above the buttons and the status room speak of: the last recorded, else, after a restart,
    /// the newest refused one (#6551).
    private var shownMarginId: String? { link.ledger.shownMarginId(lastMarginId: link.lastMarginId) }

    private func lastMarginIsNews(now: Date) -> Bool {
        guard let id = shownMarginId else { return false }
        return link.ledger.isNews(id, now: now)
    }

    /// The line above the buttons: why the recording failed, else where the last Margin went while that is news, else the
    /// item's title. "Filed in…" is how the listener knows the target was right, so it never waits below the fold (#3494).
    @ViewBuilder
    private func episodeHeader(_ playing: WatchNowPlaying, now: Date) -> some View {
        if case .failed(let message) = recorder.state {
            Label(message, systemImage: failureSymbol(message))
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if case .notice(let message) = recorder.state {
            // Where the title stood. It arrives with the screen (a tap, or the end of a recording) and leaves only on a
            // tap or when the app leaves the front, never on a timer, so two lines may move the buttons (#6707, #6478).
            Label(message, systemImage: "info.circle")
                .font(.footnote)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if lastMarginIsNews(now: now), let id = shownMarginId, let headline = link.ledger.headline(id, now: now) {
            // One line, never two: it arrives on its own, so it must not move the buttons (#6552, #6478). The words echo
            // the button the Margin landed on; the time is pinned right and never cut.
            HStack(spacing: 4) {
                Label {
                    Text(headline.words)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } icon: {
                    Image(systemName: headline.symbol)
                        .foregroundStyle(tint(headline.tint))
                }
                Spacer(minLength: 2)
                if let time = headline.time {
                    Text(time)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(headline.spoken)
        } else {
            Text(playing.title)
                .font(.footnote)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The tick takes the colour of the button's plate; the words carry the meaning (the owner is red-green colour-blind).
    private func tint(_ tint: WatchMarginLedger.Headline.Tint) -> Color {
        switch tint {
        case .episode: Color(WatchPlatePalette.headerText(.episode))
        case .session: Color(WatchPlatePalette.headerText(.session))
        case .plain: .primary
        }
    }

    /// Under the player: two lines of room, always kept. Empty while the line above says where the last Margin went; then
    /// the full sentence ("Filed in this episode, about 12:30"). It used to appear only once the news left the top, which
    /// made it pop in on a timer (#6552).
    @ViewBuilder
    private func filedSlot(now: Date) -> some View {
        let idle = if case .idle = recorder.state { true } else { false }
        let shown = shownMarginId.flatMap { link.ledger.display($0, now: now) }
        // A notice stands in the line above; a refusal still shows here beside it, never hidden by it (#6551).
        let refusedUnderNotice = if case .notice = recorder.state, case .couldNotFile = shown { true } else { false }
        let display = idle || refusedUnderNotice ? shown : nil
        // A refusal's reason has no room on the one line above, so it stands here at once; the room is already kept,
        // so nothing moves. Otherwise the sentence waits until the line above has gone back to the title, and the
        // storage warning stands before it (#6527).
        let warning = idle ? WatchStorage.warning(freeBytes: link.freeBytes) : nil
        switch WatchStatusSlot.pick(display: display, news: lastMarginIsNews(now: now), storageLow: warning != nil) {
        case .problem, .lastFiled:
            reservedLines(display?.words, symbol: display?.symbol ?? "")
        case .storage:
            storageLines(warning)
        case .news, .nothing:
            reservedLines(nil, symbol: "") // the line above says it; the room stays
        }
    }

    /// "Watch almost full: about 3 h left." in the kept room (#6527 item 1).
    private func storageLines(_ warning: (bold: String, rest: String)?) -> some View {
        reservedLines(text: warning.map { Text($0.bold).bold() + Text($0.rest) }, symbol: WatchStorage.warningSymbol)
    }

    /// Two lines of room, always kept, so a line that arrives on its own moves nothing (#6552, #6478). A longer line
    /// (a long session name, a refusal's reason) grows downwards, away from every button above it, and is never cut.
    private func reservedLines(_ words: String?, symbol: String) -> some View {
        reservedLines(text: words.map { Text($0) }, symbol: symbol)
    }

    private func reservedLines(text: Text?, symbol: String) -> some View {
        ZStack(alignment: .topLeading) {
            Text(" ")
                .lineLimit(2, reservesSpace: true)
                .accessibilityHidden(true)
            if let text {
                // The words themselves wrap, so the line is never cut to "…" at large text sizes (#6404).
                Label {
                    text.fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: symbol)
                }
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "On this episode" is the big one; "On the session" is smaller and only there while a session runs.
    @ViewBuilder
    private func episodeButtons(_ home: WatchSessionModel.Home) -> some View {
        let layout = WatchHomeLayout(sessionRuns: home.session != nil)
        targetButton(.episode, size: layout.height(of: .episodeButton))
            .handGestureShortcut(.primaryAction) // double-tap is the big button, the owner's pick (#5621)
        if home.session != nil {
            targetButton(.session, size: layout.height(of: .sessionButton))
        }
    }

    private func targetButton(_ target: WatchRecordingTarget, size: Double) -> some View {
        Button {
            recorder.toggle(target: target)
        } label: {
            Label(target.words, systemImage: "mic.fill")
                .font(size >= 56 ? .headline : .footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        // The plate fills this frame and no more, so it cannot draw over the transport row (#3674).
        .buttonStyle(WatchPlateButtonStyle(plate: plate(target)))
        .frame(height: CGFloat(size))
        .opacity(watchIsFull ? 0.45 : 1) // a full Watch (#6527 item 1)
        .accessibilityLabel("Record a spoken Margin \(target.words.lowercased())")
    }

    private func transportRow(_ playing: WatchNowPlaying) -> some View {
        HStack(spacing: CGFloat(WatchHomeLayout.transportSpacing)) {
            transportButton(.skipBack, symbol: "gobackward", label: "Back")
            transportButton(
                playing.isPlaying ? .pause : .play, symbol: playing.isPlaying ? "pause.fill" : "play.fill",
                label: playing.isPlaying ? "Pause" : "Play"
            )
            transportButton(.skipForward, symbol: "goforward", label: "Forward")
        }
        .frame(height: CGFloat(WatchHomeLayout(sessionRuns: false).height(of: .transport)))
        .disabled(!link.isReachable)
        .opacity(link.isReachable ? 1 : 0.4)
    }

    private func transportButton(_ transport: WatchTransport, symbol: String, label: String) -> some View {
        Button {
            link.sendTransport(transport)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(WatchPlateButtonStyle(plate: .transport))
        .accessibilityLabel(label)
    }

    /// While recording: the target in large words, how long, and Stop beside Discard (#3494).
    @ViewBuilder
    private func recordingScreen(_ home: WatchSessionModel.Home, now: Date) -> some View {
        let target = recorder.plan?.target ?? .session
        // Named whenever the listener had a choice to make when it began, so "which one did I click" is always answered.
        let withTarget = recorder.choiceWasShown
        if withTarget {
            Label(target.words, systemImage: symbol(target))
                .font(.title3.weight(.bold))
                .foregroundStyle(Color(WatchPlatePalette.headerText(plate(target))))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Recording \(target.words.lowercased())")
        }
        Group {
            if typeSize.isAccessibilitySize {
                // At the largest text sizes Stop and Discard stack, each full width; the rest scrolls with the crown (#5621).
                VStack(spacing: 6) {
                    stopButton(target: target, withTarget: withTarget)
                        .frame(height: 100)
                    Button(role: .destructive) {
                        discardTapped(now: now)
                    } label: {
                        Label("Discard", systemImage: "trash")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(WatchPlateButtonStyle(plate: .discard))
                    .accessibilityLabel("Discard this recording")
                    .frame(height: 56)
                }
            } else {
                // Stop and Discard side by side: Stop is the wide one, Discard one tap away from it (#3494).
                HStack(spacing: 6) {
                    stopButton(target: target, withTarget: withTarget)
                    Button(role: .destructive) {
                        discardTapped(now: now)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.system(size: 20, weight: .semibold))
                            Text("Discard")
                                .font(.footnote)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(WatchPlateButtonStyle(plate: .discard))
                    .accessibilityLabel("Discard this recording")
                }
                .frame(height: withTarget ? 84 : 100)
            }
        }
        .confirmationDialog("Discard this Margin?", isPresented: $asksToDiscard) {
            Button("Discard", role: .destructive) { recorder.discardRecording() }
            Button("Keep recording", role: .cancel) {}
        }
    }

    /// Stop. Double-tap presses it while recording (#5621).
    private func stopButton(target: WatchRecordingTarget, withTarget: Bool) -> some View {
        Button {
            recorder.toggle(target: target)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 30, weight: .semibold))
                Text("Stop")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(WatchPlateButtonStyle(plate: WatchPlatePalette.stopPlate(for: withTarget ? plate(target) : nil)))
        .handGestureShortcut(.primaryAction)
        .accessibilityLabel("Stop recording the spoken Margin")
    }

    /// A short clip is thrown away at once; a longer one asks first (#3494).
    private func discardTapped(now: Date) {
        guard case .recording(let since) = recorder.state else { return }
        let plan = recorder.plan ?? WatchRecordingPlan(target: .session)
        if plan.discardAsks(afterRecording: now.timeIntervalSince(since)) {
            asksToDiscard = true
        } else {
            recorder.discardRecording()
        }
    }

    @ViewBuilder
    private func statusLine(_ home: WatchSessionModel.Home, now: Date) -> some View {
        switch recorder.state {
        case .recording(let since):
            let elapsed = WatchContract.milliseconds(seconds: now.timeIntervalSince(since)) / 1_000
            VStack(spacing: 2) {
                // The mark's four bars follow the microphone's level beside the clock (#5621).
                Label {
                    Text(String(format: "Recording %d:%02d", elapsed / 60, elapsed % 60))
                } icon: {
                    WatchLevelBars(level: recorder.level)
                }
                .font(.footnote.monospacedDigit())
                if recorder.plan?.target != .episode {
                    hint((home.session?.kind ?? .other).hintLines(firstMeetingMargin: recorder.showsVoicesNote))
                }
            }
        case .failed(let message):
            Label(message, systemImage: failureSymbol(message))
                .font(.footnote)
        case .notice(let message):
            // Below Record, where "Filed in…" stands, so Record itself never moves for it (#6707, #6478). The cut-short
            // note gives the room to a refusal (#6551).
            let refusal = shownMarginId.flatMap { link.ledger.display($0, now: now) }
            if let refusal, WatchStatusSlot.noticeGivesWay(message, to: refusal) {
                reservedLines(refusal.words, symbol: refusal.symbol)
            } else {
                reservedLines(message, symbol: "info.circle")
            }
        case .idle:
            // Two lines of room kept whether or not there is a line to show, so an answer arriving from the phone moves
            // nothing under Record (#6552, #6478). News first, then the storage warning, then the last filed sentence (#6527).
            let id = shownMarginId
            let display = id.flatMap { link.ledger.display($0, now: now) }
            let warning = WatchStorage.warning(freeBytes: link.freeBytes)
            // The same call as under the player: a refusal outranks the storage warning here too (#6551's Design).
            switch WatchStatusSlot.pick(
                display: display, news: id.map { link.ledger.isNews($0, now: now) } ?? false, storageLow: warning != nil
            ) {
            case .storage:
                storageLines(warning)
            case .problem, .news, .lastFiled, .nothing:
                reservedLines(display?.words, symbol: display?.symbol ?? "")
            }
        }
    }

    /// The hint under the recording clock (#6527 items 5 and 6). A meeting's is two fixed lines in the room the one hint
    /// had: "Muted in the call?" then "Who, or what about?", or once, the note about other voices. The other kinds keep
    /// their one hint. At accessibility sizes the lines wrap and the screen scrolls, as before.
    @ViewBuilder
    private func hint(_ lines: (first: String, second: String?)) -> some View {
        if let second = lines.second {
            VStack(spacing: 0) {
                Group {
                    if lines.first == WatchSessionKind.mutedQuestion {
                        Label(lines.first, systemImage: "mic.slash")
                    } else {
                        Text(lines.first)
                    }
                }
                .fontWeight(.semibold)
                Text(second)
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .combine)
        } else {
            Text(lines.first)
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private func below(_ home: WatchSessionModel.Home, now: Date) -> some View {
        if let session = home.session {
            // The first rows under the fold while a session runs (#6527 items 3 and 4). They come and go only when a
            // session starts or ends, as End and Start session swap; no answer or status adds or removes a row (#6478).
            markRow(now: now)
            if session.kind.hasWatchPlaceField {
                placeRow(session)
            }
            // A meeting ends in one tap; the kinds that ask where you stopped also ask when (#2709).
            if session.kind == .meeting {
                Button {
                    link.endSession()
                } label: {
                    Label("End", systemImage: "stop.circle")
                }
            } else {
                NavigationLink(value: WatchRoute.end(startedAt: session.startedAt)) {
                    Label("End", systemImage: "stop.circle")
                }
            }
        } else {
            if let note = home.endNote {
                Text(note).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let resumable = home.resumable, let ended = resumable.endedAt {
                Button {
                    link.resumeSession()
                } label: {
                    Label("Ended \(WatchContractFormat.timeOfDay(resumable.shownEnd ?? ended)) · Resume", systemImage: "arrow.uturn.backward.circle")
                }
            }
            NavigationLink(value: WatchRoute.start) {
                Label("Start session", systemImage: "play.circle")
            }
        }
        NavigationLink(value: WatchRoute.microphoneTest) {
            Label("Microphone test", systemImage: "waveform")
        }
        // Last, so its arrival or leaving pushes nothing above it (#6552, #6478).
        if let waiting = link.ledger.waitingLink {
            NavigationLink(value: WatchRoute.waiting) {
                Label(waiting.words, systemImage: waiting.symbol)
            }
            .accessibilityLabel(waiting.spoken)
        }
    }
}

extension WatchHomeView {
    /// A silent mark on what the phone is playing (#6854). A wrist click; needs the phone in reach, like the transport.
    fileprivate var episodeMarkRow: some View {
        Button {
            WKInterfaceDevice.current().play(.click)
            link.sendTransport(.markPlace)
        } label: {
            Label("Mark", systemImage: "bookmark.fill")
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: CGFloat(WatchHomeLayout.minimumTapHeight))
        }
        .disabled(!link.isReachable)
        .accessibilityLabel("Mark this place in the episode")
    }

    /// Mark: this moment, with no words (#6527 item 3). A wrist tap on the tap; while the last Mark is news, its state
    /// trails the row on one line, so the row's height never changes.
    fileprivate func markRow(now: Date) -> some View {
        let state = link.lastMarkId.flatMap { link.ledger.markState($0, now: now) }
        return Button {
            WKInterfaceDevice.current().play(.click)
            link.mark()
        } label: {
            HStack(spacing: 4) {
                Label("Mark", systemImage: "bookmark.fill")
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let state {
                    HStack(spacing: 2) {
                        Image(systemName: state.symbol)
                        if let words = state.words {
                            Text(words).monospacedDigit()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                    .lineLimit(1)
                    .fixedSize()
                }
            }
            .frame(minHeight: CGFloat(WatchHomeLayout.minimumTapHeight))
        }
        .accessibilityLabel("Mark this moment")
        .accessibilityValue(state?.spoken ?? "")
    }

    /// "Your place", or "Meeting clock" (#6527 item 4), with the last value set this session trailing it. The label is
    /// never cut; at accessibility sizes the value goes under it.
    fileprivate func placeRow(_ session: WatchSessionInfo) -> some View {
        let value = link.lastPlaceValue(sessionId: session.id)
        // An icon and a plain Text with no line limit: a system Label's title can still end in "…" at AX5 (#6404).
        let label = HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: session.kind == .meeting ? "clock" : "book")
            Text(session.kind.placeFieldTitle)
                .fixedSize(horizontal: false, vertical: true)
        }
        return NavigationLink(value: WatchRoute.place) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        label
                        if let value { Text(value.short).font(.footnote).foregroundStyle(Color(WatchPlatePalette.secondaryText)) }
                    }
                } else {
                    HStack(spacing: 4) {
                        label
                        Spacer(minLength: 2)
                        if let value {
                            Text(value.short)
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(minHeight: CGFloat(WatchHomeLayout.minimumTapHeight))
        }
        .accessibilityValue(value?.spoken ?? "")
    }
}

/// "Your place" (#6527 item 4): hours and minutes in the source, turned with the crown, then Set. The moment the value
/// describes is the first crown turn, or when the screen opened with no turn (DESIGN principle 4). It sets the session's
/// clock as the phone's Session pane does.
struct WatchPlaceView: View {
    private enum Field: Hashable { case hours, minutes }

    @EnvironmentObject private var link: WatchLink
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var hours = 0.0
    @State private var minutes = 0.0
    @State private var openedAt = Date()
    @State private var firstTurnAt: Date?
    /// The value the screen opened on: a change from it is the first turn.
    @State private var initial: WatchPlaceValue?

    var body: some View {
        let session = link.home(now: openedAt).session
        let kind = session?.kind ?? .audiobook
        ScrollView {
            VStack(spacing: 6) {
                Text(kind == .meeting ? "Meeting clock" : "Time in the book")
                    .font(.footnote)
                    .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    field(.hours, value: $hours, through: Double(WatchPlaceValue.maxHours), unit: "h")
                    field(.minutes, value: $minutes, through: 59, unit: "m")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(kind.placeFieldTitle)
                .accessibilityValue(value.spoken)
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 1.0 : -1.0
                    noteTurn()
                    minutes += step
                    if minutes > 59 { minutes = 0; hours = min(Double(WatchPlaceValue.maxHours), hours + 1) }
                    if minutes < 0 { minutes = hours > 0 ? 59 : 0; hours = max(0, hours - 1) }
                }
                Text("Turn the crown")
                    .font(.footnote)
                    .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                Button {
                    link.setClock(clockMs: value.ms, at: firstTurnAt ?? openedAt)
                    dismiss()
                } label: {
                    Text("Set")
                        .font(.headline)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(WatchPlateButtonStyle(plate: .record))
                .frame(height: CGFloat(WatchHomeLayout.minimumTapHeight) + 6)
                .disabled(session == nil)
            }
            .padding(.horizontal, CGFloat(WatchHomeLayout.sidePadding))
        }
        .navigationTitle(kind.placeFieldTitle)
        .onAppear {
            guard initial == nil else { return }
            openedAt = Date()
            let start = WatchPlaceValue.starting(session: link.home(now: openedAt).session, now: openedAt)
            initial = start
            hours = Double(start.hours)
            minutes = Double(start.minutes)
            focus = .hours
        }
    }

    private var value: WatchPlaceValue {
        WatchPlaceValue(hours: Int(hours.rounded()), minutes: Int(minutes.rounded()))
    }

    private func noteTurn() {
        if firstTurnAt == nil { firstTurnAt = Date() }
    }

    /// One number: the crown turns the one in focus (a white ring), and a tap moves the focus.
    private func field(_ field: Field, value: Binding<Double>, through: Double, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(String(Int(value.wrappedValue.rounded())))
                .font(.system(size: 44, weight: .semibold).monospacedDigit())
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(unit)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(WatchPlatePalette.secondaryText))
        }
        .padding(.horizontal, 4)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color(WatchPlatePalette.focusRing), lineWidth: focus == field ? 2 : 0)
        )
        .focusable()
        .focused($focus, equals: field)
        .digitalCrownRotation(value, from: 0, through: through, by: 1, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: value.wrappedValue) { _, _ in
            if let initial, self.value != initial { noteTurn() }
        }
        .onTapGesture { focus = field }
    }
}

/// End session: when did it stop? Now, 5, 15 or 30 minutes or an hour ago; only the choices that fall inside the session
/// are offered (#2709). Tapping one ends the session at that time.
struct WatchEndSessionView: View {
    @EnvironmentObject private var link: WatchLink
    @Environment(\.dismiss) private var dismiss
    let startedAt: Date
    /// Fixed when the screen opens, so the choices don't shift under the crown.
    @State private var openedAt = Date()

    var body: some View {
        List(Array(WatchEndChoice.choices(startedAt: startedAt, tappedAt: openedAt).enumerated()), id: \.offset) { _, choice in
            Button(choice.label) {
                link.endSession(stoppedAt: choice.date(tappedAt: Date()))
                dismiss()
            }
        }
        .navigationTitle("When did it end?")
    }
}

/// Start session: four kinds, one tap starts it (WATCH.md 2.2 point 3).
struct WatchStartSessionView: View {
    @EnvironmentObject private var link: WatchLink
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(WatchSessionKind.shownOrder, id: \.self) { kind in
            Button(kind.label) {
                link.startSession(kind: kind)
                dismiss()
            }
        }
        .navigationTitle("Start session")
    }
}

/// The Margins the Watch still holds, each with its state, Retry and Delete (DESIGN section 3). Only each row's words
/// tick; the list itself is not redrawn every second, and the buttons are borderless so a tap on a row presses one
/// button, not both Retry and Delete (#2964).
struct WatchWaitingList: View {
    @EnvironmentObject private var link: WatchLink
    /// The id of the row whose Delete was tapped, and that row as it was then: the question asks first (#6525).
    @State private var asking: String?
    @State private var askedItem: WatchMarginLedger.Held?

    var body: some View {
        List {
            if link.ledger.held.isEmpty {
                Text("Nothing waiting")
                    .font(.footnote)
            }
            ForEach(link.ledger.held) { item in
                WatchWaitingRow(item: item) {
                    askedItem = item
                    asking = item.id
                }
            }
        }
        .navigationTitle("Waiting")
        // The question opens over the list as its own page; its back button keeps, like the close button would. A
        // pushed page, not a raw sheet: the scan keeps every sheet on the app's tracked wrapper, which the Watch lacks (#4337).
        .navigationDestination(item: $asking) { id in
            // The row as it was when Delete was tapped; else as the ledger holds it now.
            if let item = askedItem?.id == id ? askedItem : link.ledger.held(id) {
                WatchDeleteSheet(item: item)
            }
        }
        #if DEBUG
        .onAppear {
            if WatchDebugScreen.requested == .deleteSheet, asking == nil, let first = link.ledger.held.first {
                askedItem = first
                asking = first.id
            }
        }
        #endif
    }
}

/// One held Margin (#6525): the time with Retry and Delete as icon buttons on the same line, and its state words under
/// it in three lines of room that are always kept, so a reason arriving from the phone moves no button in this row or
/// the rows below (#6478). Delete never deletes at once: it opens `WatchDeleteSheet`, because a Margin the phone has not
/// confirmed may exist nowhere else. The buttons stay borderless, so a tap on the row presses one, not both (#2964).
struct WatchWaitingRow: View {
    @EnvironmentObject private var link: WatchLink
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: WatchMarginLedger.Held
    /// Asks the list to open the Delete sheet for this row.
    let asksToDelete: () -> Void

    var body: some View {
        let ask = WatchDeleteAsk(item)
        VStack(alignment: .leading, spacing: 4) {
            if typeSize.isAccessibilitySize {
                time
                HStack(spacing: 8) { buttons(ask) }
            } else {
                HStack(spacing: 6) {
                    time
                    Spacer(minLength: 2)
                    buttons(ask)
                }
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ZStack(alignment: .topLeading) {
                    Text(" ")
                        .lineLimit(typeSize.isAccessibilitySize ? 1 : 3, reservesSpace: true)
                        .accessibilityHidden(true)
                    if let display = link.ledger.display(item.id, now: context.date) {
                        Label {
                            Text(display.words)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                                .fixedSize(horizontal: false, vertical: typeSize.isAccessibilitySize)
                        } icon: {
                            Image(systemName: display.symbol)
                        }
                    }
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var time: some View {
        Text(WatchContractFormat.timeOfDay(item.transfer.wallStart))
            .font(.headline.monospacedDigit())
            .lineLimit(1)
    }

    @ViewBuilder
    private func buttons(_ ask: WatchDeleteAsk) -> some View {
        Button {
            link.retry(item.id)
        } label: {
            circle("arrow.clockwise", tint: Color(WatchPlatePalette.focusRing))
        }
        .buttonStyle(.borderless) // a tap on the row presses one button, not both (#2964)
        .accessibilityLabel(ask.retryLabel)
        Button(action: asksToDelete) {
            circle("trash", tint: Color(WatchPlatePalette.danger))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ask.deleteLabel)
    }

    /// The icon in a 30 pt circle drawn inside the label, in a tap area of at least 38 x 38.
    private func circle(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color(WatchPlatePalette.iconCircle).opacity(WatchPlatePalette.iconCircleAlpha)))
            .frame(minWidth: CGFloat(WatchHomeLayout.minimumTapHeight), minHeight: CGFloat(WatchHomeLayout.minimumTapHeight))
            .contentShape(Rectangle())
    }
}

/// "Delete this Margin?" (#6525): a picture of the Margin on the Watch and not yet on the iPhone, the question, how long
/// it is, then Delete and Keep. The back button keeps too. If the phone files the Margin while the sheet is open
/// it leaves the ledger, and the sheet closes itself with nothing deleted (`WatchDeleteAsk.stillAsks`).
struct WatchDeleteSheet: View {
    @EnvironmentObject private var link: WatchLink
    @Environment(\.dismiss) private var dismiss
    let item: WatchMarginLedger.Held

    var body: some View {
        let ask = WatchDeleteAsk(item)
        ScrollView {
            VStack(spacing: 6) {
                WatchNotOnPhonePicture()
                    .frame(height: 44)
                    .accessibilityHidden(true)
                Text(ask.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(ask.detail)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                    .multilineTextAlignment(.center)
                Button(role: .destructive) {
                    // Deleted only if it is still held: the phone may have filed it a moment ago.
                    if WatchDeleteAsk.stillAsks(item.id, in: link.ledger) { link.delete(item.id) }
                    dismiss()
                } label: {
                    Text("Delete").frame(maxWidth: .infinity)
                }
                Button {
                    dismiss()
                } label: {
                    Text("Keep").frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: link.ledger) { _, ledger in
            if !WatchDeleteAsk.stillAsks(item.id, in: ledger) { dismiss() }
        }
    }
}

/// The Delete sheet's picture (#6525): a Watch outline with the mark's four coral bars inside, a short dashed line, and a
/// faded iPhone outline. The bars rise and fall about once a second, and stand still under Reduce Motion.
struct WatchNotOnPhonePicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.125)) { context in
            let phase = reduceMotion ? 0.75 : 0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2 * .pi)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color(WatchPlatePalette.focusRing), lineWidth: 2)
                    .frame(width: 32, height: 40)
                    .overlay(
                        HStack(alignment: .center, spacing: 1.5) {
                            ForEach(0..<WatchLevelMeter.barProportions.count, id: \.self) { index in
                                Capsule()
                                    .fill(Color(WatchPlatePalette.markCoral))
                                    .frame(width: 2.6, height: 18 * CGFloat(WatchLevelMeter.height(bar: index, fraction: phase)))
                            }
                        }
                    )
                Line()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    .frame(width: 20, height: 1)
                    .foregroundStyle(Color(WatchPlatePalette.secondaryText))
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color(WatchPlatePalette.focusRing), lineWidth: 2)
                    .frame(width: 22, height: 40)
                    .opacity(0.35)
            }
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}

/// A button whose coloured plate is exactly the frame it is given, and whose tap area is that plate (#3674). The
/// system button style sizes its chrome from the label, so a button given a fixed height could draw past it onto the
/// button below, and take taps meant for it.
///
/// Its fill and label colour come from `WatchPlatePalette`, the same numbers the contrast audit measures, so the label is
/// dark on the orange plate and white on the others (#3731).
struct WatchPlateButtonStyle: ButtonStyle {
    let plate: WatchPlate

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fill = WatchPlatePalette.fill(plate)
        let alpha = fill.alpha * (configuration.isPressed ? WatchPlatePalette.pressedMultiplier : 1)
        configuration.label
            .foregroundStyle(Color(WatchPlatePalette.label(plate)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(Color(fill.color).opacity(alpha)))
            .clipShape(shape)
            .contentShape(shape)
    }
}

/// The app mark's four bars, in coral, standing as tall as the microphone is loud (#5621). They read the level on their
/// own timeline, about eight times a second, so Home's once-a-second redraw is untouched. Under Reduce Motion they still
/// follow the level, since it is information, but step without easing. VoiceOver skips them: the line still reads
/// "Recording 0:04".
struct WatchLevelBars: View {
    let level: WatchRecordingLevel
    private let side: CGFloat = 18

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.125)) { _ in
            let fraction = level.fraction
            HStack(alignment: .center, spacing: 1.5) {
                ForEach(0..<WatchLevelMeter.barProportions.count, id: \.self) { index in
                    Capsule()
                        .fill(Color(WatchPlatePalette.markCoral))
                        .frame(width: 2.6, height: side * CGFloat(WatchLevelMeter.height(bar: index, fraction: fraction)))
                }
            }
            .frame(width: side, height: side)
            .motionAnimation(.linear(duration: 0.12), value: fraction)
        }
        .accessibilityHidden(true)
    }
}
