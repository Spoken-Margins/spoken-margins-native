import SwiftUI
import SessionKit

/// #5602: the guided start's app state. The pick screen ("What do you want to hear first?") shows on a fresh install
/// in place of the drawer that used to open by itself, and a small eyebrow ("Guided start · N of 3") follows the
/// listener to Now Playing until their first Margin. The rules are `FirstRunPickPolicy` and `FirstRunGuide` in
/// SessionKit; this keeps the two `UserDefaults` keys and what the screens show.
@MainActor
final class FirstRunGuideModel: ObservableObject {
    /// Set once a tile reached sound, the listener tapped Skip, or a friend's item opened: the pick never shows again.
    static let pickSeenKey = "firstRun.pickSeen"
    /// The guide's step (`FirstRunGuide.Step`); absent on an install that never saw the pick.
    static let guideStepKey = "firstRun.guideStep"

    /// #6008: how the screen came up. A friend and a replay from Help see it with no guide: no eyebrow, Close for Skip.
    enum PickMode: Equatable { case first, friend, replay }
    /// #6008: the first screen's steps: the four pictures, something to hear, or a path's files.
    enum PickStep: Equatable {
        case pictures
        case hear(FirstRunPath?)
        case files(FirstRunPath)
    }

    @Published private(set) var showsPick = false
    @Published private(set) var pickMode = PickMode.first
    @Published var pickStep = PickStep.pictures
    @Published private(set) var guide: FirstRunGuide
    /// The tile sheet presented from the root: the article or the document sheet.
    @Published var openSheet: FirstRunGuide.Tile?
    /// "Guided start done" shows for a moment after the Margin that ends the guide.
    @Published private(set) var showsDoneLine = false

    /// Set by the catalog drawer, which keeps the launch order: the pick closed by Skip or by a tile reaching sound.
    var onPickClosed: (@MainActor () -> Void)?
    /// What was shared before the first launch, offered on the pick (#5626). Its claim ends when the pick goes.
    weak var arrival: FirstRunArrivalFeed?

    private let defaults: UserDefaults
    private var doneLineTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guide = FirstRunGuide(stored: defaults.string(forKey: Self.guideStepKey))
    }

    var pickSeen: Bool { defaults.bool(forKey: Self.pickSeenKey) }

    /// The launch order says the pick is owed and the launch has settled.
    func presentPick() {
        guard !pickSeen, !showsPick else { return }
        if guide.step == nil { guide = .started; store() }
        show(.first)
    }

    /// The friend has finished what they were sent and arrived on the Library (#6008).
    func presentFriendPictures() {
        guard !showsPick else { return }
        show(.friend)
    }

    /// Help's "See what it does": the same screen as a friend's, whenever it is asked for (#6008).
    func presentReplay() {
        guard !showsPick else { return }
        show(.replay)
    }

    private func show(_ mode: PickMode) {
        pickMode = mode
        pickStep = .pictures
        showsPick = true
    }

    /// The eyebrow is the first run's alone.
    var pickEyebrowShows: Bool { pickMode == .first }

    /// A friend's file arrived while the pick was up and untouched: it makes way, still owed.
    func withdrawPick() {
        showsPick = false
        openSheet = nil
        arrival?.pickWithdrawn()
    }

    /// A friend's item opened: that listener has something to hear, so the pick goes. The four stay owed until the
    /// friend's Margins have been heard (#6008); with none owed it is spent for good.
    func spendPick() {
        showsPick = false
        openSheet = nil
        if !FirstRunPathStore(defaults: defaults).picturesOwed { markPickSeen() }
        arrival?.pickWithdrawn() // a page sent alongside the friend's file gets today's banner (#5626 Design)
    }

    /// Skip, or Close for a friend or a replay. No path is owed after it.
    func skip() {
        showsPick = false
        openSheet = nil
        let paths = FirstRunPathStore(defaults: defaults)
        paths.spendPictures()
        // Past the pictures, or on a first run, the path goes; Close on a replay's pictures keeps an earlier one.
        if pickStep != .pictures || pickMode == .first { paths.forget() }
        markPickSeen()
        if pickMode != .first { return }
        arrival?.pickSpent()
        onPickClosed?()
        if guide.finish() { store() }
    }

    /// Something started playing while the pick (or a tile's sheet over it) was up: the tile reached sound.
    func soundStarted() {
        guard showsPick else { return }
        showsPick = false
        openSheet = nil
        FirstRunPathStore(defaults: defaults).spendPictures()
        markPickSeen()
        arrival?.pickSpent()
        onPickClosed?()
        if pickMode == .first, guide.soundStarted() { store() }
    }

    func promptShown() {
        if guide.promptShown() { store() }
    }

    func promptDismissed() {
        if guide.finish() { store() }
    }

    /// The listener's first Margin was heard back (#5873, was the save): the guide ends and says so for two seconds,
    /// and VoiceOver hears it too, after hear it land's own voice.
    func marginHeard() {
        guard guide.showsOnNowPlaying, guide.finish() else { return }
        store()
        showsDoneLine = true
        AccessibilityNotification.Announcement(FirstRunGuide.doneLine).post()
        doneLineTask?.cancel()
        // Speak Screen doesn't hear the announcement, so a listener who needs more time to read gets longer (#6577).
        let seconds = ReadingTime.seconds(usual: 2, needsMoreTimeToRead: AssistiveTechnology.needsLongerTimers)
        doneLineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.showsDoneLine = false
        }
    }

    private func markPickSeen() {
        defaults.set(true, forKey: Self.pickSeenKey)
    }

    private func store() {
        defaults.set(guide.storedValue, forKey: Self.guideStepKey)
    }
}

extension EnvironmentValues {
    /// The guided start for screens that tests also host without it (Now Playing): nil there, and the eyebrow and the
    /// guide's steps simply don't show.
    @Entry var firstRunGuide: FirstRunGuideModel?
}

/// The eyebrow in Now Playing's top bar while the guide runs (#5602): "Guided start · 2 of 3", in `listeningAccent`,
/// then "Guided start done" for a moment after the Margin that ends it.
struct FirstRunGuideEyebrow: View {
    @ObservedObject var guide: FirstRunGuideModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if guide.showsDoneLine {
            label(FirstRunGuide.doneLine, accessibility: FirstRunGuide.doneLine)
        } else if guide.guide.showsOnNowPlaying, let eyebrow = guide.guide.eyebrow(accessibilitySize: dynamicTypeSize.isAccessibilitySize) {
            label(eyebrow, accessibility: guide.guide.accessibilityLabel ?? eyebrow)
        }
    }

    private func label(_ text: String, accessibility: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .tracking(1.15)
            .foregroundStyle(AppColors.listeningAccent)
            .lineLimit(1)
            .accessibilityLabel(accessibility)
            .accessibilityIdentifier("playback.guide.eyebrow")
    }
}
