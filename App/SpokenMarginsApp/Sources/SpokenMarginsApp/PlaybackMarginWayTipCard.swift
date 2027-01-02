import SessionKit
import SwiftUI
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// #6809: holds the one tip a saved Margin earned. The rules are SessionKit's `MarginWayTipHistory`; this stores them.
@MainActor
final class MarginWayTipController: ObservableObject {
    static let shared = MarginWayTipController()
    static let storageKey = "marginWayTipsV1"

    /// A save is waiting for a calm Now pane. Not stored: an unshown tip is forgotten at the next launch.
    var isArmed: Bool { wayIsArmed || pausesWaiting != nil }
    @Published private var wayIsArmed = false
    @Published private(set) var current: MarginWayTip?
    /// A saved Margin with pauses to take out, waiting for its card (#7152), then the one the card is about.
    @Published private var pausesWaiting: PauseComparisonMargin?
    private(set) var pausesMargin: PauseComparisonMargin?

    private let defaults: UserDefaults
    private let day: () -> String
    private var announced = false

    init(defaults: UserDefaults = .standard,
         day: @escaping () -> String = { MarginWayTipController.localDay(Date(), in: .current) }) {
        self.defaults = defaults
        self.day = day
    }

    /// The listener's own day, not UTC's.
    nonisolated static func localDay(_ date: Date, in timeZone: TimeZone) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }

    private var history: MarginWayTipHistory {
        get {
            defaults.data(forKey: Self.storageKey)
                .flatMap { try? JSONDecoder().decode(MarginWayTipHistory.self, from: $0) } ?? MarginWayTipHistory()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.storageKey) }
    }

    /// A Margin was saved. The first one never earns a tip: it has its own play-back and questions (#4713).
    func marginSaved(hadSavedBefore: Bool) {
        if hadSavedBefore { wayIsArmed = true }
    }

    var mayStillOfferPauses: Bool { !history.isRetired(.hearPauses) }

    /// The words of a just-saved Margin arrived, and a share would take pauses out of it (#7152). The first Margin may
    /// earn this one: the slot already waits for that Margin's own play-back and questions.
    func offerPauses(_ comparison: MarginPauseComparison, in margin: PauseComparisonMargin, hasAnsweredShareQuestion: Bool) {
        guard history.offersPauses(comparison, hasAnsweredShareQuestion: hasAnsweredShareQuestion) else { return }
        pausesWaiting = margin
    }

    /// The first-share question was answered, here or on the share screen: nothing is left to offer.
    func shareQuestionAnswered() {
        pausesWaiting = nil
        used(.hearPauses)
    }

    /// The Now pane is calm and on screen.
    func present(in context: MarginWayTipContext) {
        guard isArmed, current == nil else { return }
        wayIsArmed = false
        let today = day()
        pausesMargin = pausesWaiting
        pausesWaiting = nil
        guard let tip = pausesMargin == nil ? history.next(in: context, day: today) : .hearPauses else { return }
        history.shown(tip, day: today)
        current = tip
        announced = false
    }

    /// Once per tip: VoiceOver's focus doesn't move, and the card comes and goes as other things take its space.
    func shouldAnnounce() -> Bool {
        defer { announced = true }
        return !announced
    }

    /// Its ✕ or its link: never again.
    func dismiss() {
        if let current { history.retire(current) }
        current = nil
    }

    /// A recording or another item took over: the card leaves, and may come back another day.
    func leave() {
        pausesWaiting = nil // it was about the Margin just left
        current = nil
    }

    /// The listener made a Margin this way, so there is nothing left to teach.
    func used(_ tip: MarginWayTip?) {
        guard let tip else { return }
        history.retire(tip)
        if current == tip { current = nil }
    }
}

/// The floating card over the bottom of the Now pane. It is drawn over the pane and takes no room, so no control moves
/// when it arrives or leaves (#6478), and it can always be dismissed. It waits for everything else that wants that
/// space: the pinned cards, the Speech Recognition ask and Next Margin.
struct MarginWayTipSlot: View {
    /// The Now pane is showing its full dock and no Back to playing band.
    let allowed: Bool
    /// The item keeps the friend's card's room (`NowCardRoom`).
    let keepsRoom: Bool
    @ObservedObject var follow: ArrivalFollowOffer
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var controller = MarginWayTipController.shared
    @ObservedObject private var speechAsk = SpeechAskController.shared
    @State private var sheet: MarginWayTip?
    @State private var pauses: PauseComparisonRequest?
    @State private var playbackTick = 0

    private var isCalm: Bool {
        allowed
            && model.nowCardQueue(follow: follow, keepsRoom: keepsRoom).isFreeForWayTip
            && !NextMarginPill.isShowing(model: model)
    }

    var body: some View {
        let _ = playbackTick
        // With no tip waiting or showing, nothing is read: building the pinned card on every tick is not free.
        let calm = (controller.isArmed || controller.current != nil) && isCalm
        VStack(spacing: 0) {
            if calm, let tip = controller.current {
                MarginWayTipCard(tip: tip, open: { openTip(tip) }, dismiss: controller.dismiss)
                    .onAppear {
                        if controller.shouldAnnounce() { AccessibilityNotification.Announcement(tip.words).post() }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 620)
                    .guardedOnArrival()
                    .transition(.opacity)
            }
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        // A card can leave on its own time with nothing published (the saved card, while paused), and the clock is
        // still then, so a waiting or showing tip looks again each second.
        .task(id: controller.isArmed || controller.current != nil) {
            while controller.isArmed || controller.current != nil {
                guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                playbackTick &+= 1
            }
        }
        // A moment of quiet first, so a tip never flashes ahead of the save's own play-back or cards.
        // `current`: an offer that came while another tip showed takes its turn once that one is gone.
        .task(id: calm && controller.isArmed && controller.current == nil) {
            guard calm, controller.isArmed else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            controller.present(in: Self.context())
        }
        .trackedSheet(isPresented: Binding(get: { sheet != nil }, set: { if !$0 { sheet = nil } })) {
            NavigationStack {
                Group {
                    if sheet == .backTap {
                        MarginsButtonSetupHelp()
                    } else {
                        MarginsAwayHelp()
                    }
                }
                .miniPlayerKeepOut()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { sheet = nil }
                            .accessibilityIdentifier("marginTip.sheet.done")
                    }
                }
            }
        }
        .pauseComparisonSheet($pauses, services: { model.pauseComparisonServices })
    }

    private func openTip(_ tip: MarginWayTip) {
        if tip == .hearPauses {
            pauses = controller.pausesMargin.map { PauseComparisonRequest(source: .margin($0)) }
        } else {
            sheet = tip
        }
        controller.dismiss()
    }

    static func context() -> MarginWayTipContext {
        var liveActivitiesOn = false
        #if canImport(ActivityKit)
        liveActivitiesOn = ActivityAuthorizationInfo().areActivitiesEnabled
        #endif
        var watchAppReady = false
        #if canImport(WatchConnectivity)
        if WCSession.isSupported() {
            watchAppReady = WCSession.default.isPaired && WCSession.default.isWatchAppInstalled
        }
        #endif
        let stored = UserDefaults.standard.string(forKey: HeadphoneDoublePressAction.storageKey)
        return MarginWayTipContext(
            liveActivitiesOn: liveActivitiesOn,
            doublePressStillSkips: HeadphoneDoublePressAction(storedValue: stored) == .skipForward,
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            watchAppReady: watchAppReady)
    }
}

/// The next recording or another item takes the card away. On the root view, not the slot: a recording screen replaces
/// the player before the slot could hear of it (audit on 678d241).
struct MarginWayTipLeaves: ViewModifier {
    @ObservedObject var model: Gate1AppModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.recordingNavigationIsLocked) { _, locked in
                if locked { MarginWayTipController.shared.leave() }
            }
            .onChange(of: model.snapshot.itemId) { _, _ in MarginWayTipController.shared.leave() }
    }
}

/// A small moving picture of the way, its words, its link and ✕.
struct MarginWayTipCard: View {
    let tip: MarginWayTip
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moves = false

    var body: some View {
        HStack(spacing: 12) {
            // At accessibility sizes the words need the room.
            if !dynamicTypeSize.isAccessibilitySize {
                if tip == .hearPauses { PauseTipPicture() } else { picture }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(tip.words)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("marginTip.words")
                Button(action: open) {
                    Text(tip.actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppColors.listeningAccent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("marginTip.open")
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(AppColors.watchSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss tip")
            .accessibilityIdentifier("marginTip.dismiss")
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            // Opaque under the lift, so the passage doesn't read through the words.
            shape.fill(AppColors.listeningBackground)
            shape.fill(Color.white.opacity(0.08))
            shape.strokeBorder(AppColors.listeningAccent.opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marginTip.card")
        .onAppear {
            if !reduceMotion { moves = true }
        }
    }

    private var symbols: (way: String, result: String) {
        switch tip {
        case .write: ("square.and.pencil", "text.alignleft")
        case .lockScreen: ("lock.iphone", "mic.fill")
        case .headphones: ("airpods", "2.circle")
        case .backTap: ("iphone.radiowaves.left.and.right", "mic.fill")
        case .watch: ("applewatch", "mic.fill")
        case .hearPauses: ("waveform", "scissors") // drawn by PauseTipPicture
        }
    }

    private var picture: some View {
        HStack(spacing: 8) {
            Image(systemName: symbols.way)
                .foregroundStyle(AppColors.listeningAccent)
                .symbolEffect(.bounce, options: .repeat(2), value: moves)
            Image(systemName: symbols.result)
                .foregroundStyle(AppColors.interjectText)
                .frame(width: 30, height: 30)
                .background(AppColors.captureBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .symbolEffect(.bounce, options: .repeat(2), value: moves)
        }
        .font(.system(size: 18, weight: .semibold)) // fixed: it is a picture, hidden at accessibility sizes
        .frame(width: 84, height: 56)
        .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
