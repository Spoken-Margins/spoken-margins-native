import Foundation
import SessionKit
import SwiftUI

/// Carries a live-session link (#2833) from `handleIncomingURL` to the live session screen. With no screen showing
/// the running session the root view presents one; with one open (from the Library's Live row, say) it takes the
/// action. A link nobody acts on soon is dropped, so it never starts a Margin the listener didn't just ask for.
///
/// It is also the one presenter for the Library's Live row (#4091). A cover presented from inside a Library list row
/// was dismissed and presented again whenever the list re-hosted that row, which built a new screen each time: the
/// listener saw the setup card flash and the End Session sheet close before it could be answered. The root view is
/// never re-hosted, so the screen presented from it stays up until it is closed.
@MainActor
final class LiveSessionLinkRouter: ObservableObject {
    static let shared = LiveSessionLinkRouter()

    struct Cover: Identifiable, Equatable {
        let id = UUID()
        /// The session to open (from the Live row); nil opens the running one, or the setup card.
        var sessionId: String?
        /// The window whose Live row asked (`liveSessionWindow`); only that window presents it. Nil (a link) is every
        /// window's.
        var window: UUID?
        /// Shows the recording screen for Record a Margin with nothing running (#4927), not a live session.
        var quickRecording = false
        /// Opened by the meetings door on "Where should this go?" (#4678): setup with the 30-second practice, and the
        /// screen stays up with no session running, as it does from the Add tile.
        var fromDoor = false
        /// A book's Start Session (its page or Library row, #1989): the Pick up sheet for this book.
        var pickUpBookId: String?
        /// A calendar meeting to start (#6059): the Library's meeting card or a reminder.
        var meeting: CalendarMeeting?
    }

    /// How long a link waits for a screen to load before it is dropped.
    static let timeToLive: TimeInterval = 10
    /// How long the root view gets to present a screen before the link is given up (another cover can block it).
    static let presentationGrace: Duration = .seconds(2)

    /// Set when the root view should present the live session screen. Dismissing the screen drops any waiting link.
    @Published var cover: Cover? {
        didSet { if cover == nil { pendingAction = nil; shownLinkCover = nil } }
    }
    /// What the link asked for, until the screen has a loaded session to act on.
    @Published private(set) var pendingAction: LiveSessionDeepLink.Action?
    private var pendingSince = Date.distantPast
    private var screensOpen = 0
    /// The link cover whose screen has appeared (`linkScreenAppeared`). A link cover that never did is dropped after
    /// `presentationGrace` (#5465).
    private var shownLinkCover: UUID?
    /// The Record a Margin recording screen (`QuickMarginRecordingView`) is on screen (#4927).
    private var quickScreenShowing = false
    /// The meeting cover whose meeting a screen has started (`claimMeeting`).
    private var claimedMeetingCover: UUID?

    /// Takes a live-session link from `onOpenURL`; false for any other URL, which the model handles.
    func handle(_ url: URL) -> Bool {
        guard let action = LiveSessionDeepLink.action(from: url) else { return false }
        open(action)
        return true
    }

    func open(_ action: LiveSessionDeepLink.Action, now: Date = Date()) {
        pendingAction = action
        pendingSince = now
        // A quick recording's screen is up: a link has nothing to start and must not replace the only Finish and Cancel.
        guard screensOpen == 0, cover?.quickRecording != true else { return }
        let presented = Cover()
        cover = presented
        Task { [weak self] in
            try? await Task.sleep(for: Self.presentationGrace)
            self?.presentationGraceEnded(for: presented.id)
        }
    }

    /// A link's cover whose screen hasn't appeared by now is dropped: another cover blocked it, and the next link must
    /// try again. Only the cover this link set: a screen the listener opened since is not the link's to close.
    ///
    /// It used to stay whenever any running screen had registered meanwhile. On the Lock Screen path that screen was
    /// the Add sheet's own live session screen, so the link's cover waited behind it and came up on the setup card over
    /// the Library once Save as Notes closed it (#5465).
    func presentationGraceEnded(for id: UUID) {
        guard cover?.id == id, shownLinkCover != id else { return }
        cover = nil
    }

    /// The screen of the link's cover appeared, so the grace leaves it up.
    func linkScreenAppeared() {
        guard let cover, cover.sessionId == nil, !cover.quickRecording else { return }
        shownLinkCover = cover.id
    }

    /// Opens a session's screen from the Library's Live row, in the row's window. No link waits on it, so nothing closes
    /// it but the screen.
    func openScreen(sessionId: String, window: UUID?) {
        pendingAction = nil
        cover = Cover(sessionId: sessionId, window: window)
    }

    /// Opens the live session screen with a book's Pick up sheet up (#1989), in the asking window.
    func openPickUp(bookItemId: String, window: UUID?) {
        pendingAction = nil
        cover = Cover(window: window, pickUpBookId: bookItemId)
    }

    /// Opens the live session screen on a calendar meeting (#6059), which it starts once the store has loaded. In the
    /// asking window (the card's), or every window (a reminder's, `window` nil). A cover already up is left as it is.
    ///
    /// Like a link's, a cover whose screen hasn't appeared after `presentationGrace` (another sheet or cover held the
    /// root) is dropped, so it never comes up later and starts a session the listener didn't just ask for.
    func openMeeting(_ meeting: CalendarMeeting, window: UUID? = nil) {
        guard cover == nil else { return }
        pendingAction = nil
        let presented = Cover(window: window, meeting: meeting)
        cover = presented
        Task { [weak self] in
            try? await Task.sleep(for: Self.presentationGrace)
            self?.presentationGraceEnded(for: presented.id)
        }
    }

    /// The meeting a screen opened on this cover may start, handed out once: with several windows each presents the
    /// cover, and only the first screen to load starts the session.
    func claimMeeting(_ meeting: CalendarMeeting) -> Bool {
        guard let cover, cover.meeting == meeting, claimedMeetingCover != cover.id else { return false }
        claimedMeetingCover = cover.id
        return true
    }

    /// Opens the recording screen for Record a Margin with nothing running (#4927), over the root and in every window.
    /// No link waits on it, so nothing closes it but the screen: `open` would drop the cover after `presentationGrace`,
    /// because this screen never registers as a running session screen.
    ///
    /// The recording is already going when this is called, so a screen that does not appear (another sheet or cover holds
    /// the root, or the app is still starting) must not leave it running with no Finish or Cancel: after the grace the
    /// recording is stopped and filed as it is, and the listener is told.
    func openQuickRecording(capture: LiveSessionSpokenCapture = .shared) {
        pendingAction = nil
        let presented = Cover(sessionId: nil, window: nil, quickRecording: true)
        cover = presented
        Task { [weak self] in
            try? await Task.sleep(for: Self.presentationGrace)
            guard let self, capture.isRecordingQuick, !quickScreenShowing else { return }
            if cover?.id == presented.id { cover = nil }
            capture.notice = "Record a Margin couldn't open its screen, so what you said up to now was saved."
            capture.stopAndFile()
        }
    }

    /// Opens Live session for the meetings door (#4678), over the root and in every window: the first-run sheet sits
    /// outside any window's Live row, so it has no window to pass (Design, Default 16). No link waits on it, so nothing
    /// closes it but the screen. A cover already up (a double tap, a link) is left as it is.
    func openSetup() {
        guard cover == nil else { return }
        pendingAction = nil
        cover = Cover(sessionId: nil, window: nil, fromDoor: true)
    }

    func quickScreenAppeared() { quickScreenShowing = true }

    func quickScreenDisappeared() { quickScreenShowing = false }

    /// A screen showing the running session appeared or went away.
    func runningScreenAppeared() { screensOpen += 1 }

    func runningScreenDisappeared() { screensOpen = max(0, screensOpen - 1) }

    /// Whether the cover's screen is a Live Activity link's, which closes when it finds no running session.
    static func opensAsLink(_ cover: Cover) -> Bool {
        cover.sessionId == nil && !cover.fromDoor && !cover.quickRecording && cover.pickUpBookId == nil && cover.meeting == nil
    }

    /// Hands over the waiting action once, unless it has waited too long.
    func takeAction(now: Date = Date()) -> LiveSessionDeepLink.Action? {
        defer { pendingAction = nil }
        guard now.timeIntervalSince(pendingSince) <= Self.timeToLive else { return nil }
        return pendingAction
    }
}

/// Presents the live session screen for a live-session link that finds none open, and for the Library's Live row. A modifier of its own so the root view,
/// which is size-capped, gains no lines for it.
///
/// Every window's root has one, and they share the router. A Live row's screen is presented only in the row's window:
/// presented in each, it was two screens for one session, and closing either closed both (#4091).
private struct LiveSessionLinkCover: ViewModifier {
    @ObservedObject private var links = LiveSessionLinkRouter.shared
    /// Made once for each window, because a `WindowGroup`'s content is built once for each scene and keeps its state.
    @State private var window = UUID()
    let model: Gate1AppModel

    func body(content: Content) -> some View {
        content
            .environment(\.liveSessionWindow, window)
            .trackedFullScreenCover(item: windowsCover) { cover in
                if cover.quickRecording {
                    QuickMarginRecordingView().environmentObject(model)
                } else {
                    // `.equatable()` so the root's redraw on each model publish stops here (#4091).
                    // The door's cover is not a link's: a link's screen closes when no session runs (#5465), which is
                    // exactly the door's case.
                    LiveSessionView(
                        model: model, sessionId: cover.sessionId,
                        openedByLink: LiveSessionLinkRouter.opensAsLink(cover),
                        offersPractice: cover.fromDoor,
                        pickUpBookId: cover.pickUpBookId,
                        meeting: cover.meeting
                    ).equatable()
                }
            }
    }

    private var windowsCover: Binding<LiveSessionLinkRouter.Cover?> {
        Binding {
            links.cover.flatMap { $0.window == nil || $0.window == window ? $0 : nil }
        } set: { newValue in
            guard newValue == nil, let shown = links.cover, shown.window == nil || shown.window == window else { return }
            links.cover = nil
        }
    }
}

extension View {
    func liveSessionLinkCover(_ model: Gate1AppModel) -> some View {
        modifier(LiveSessionLinkCover(model: model))
    }
}

extension EnvironmentValues {
    /// The window a view is in, for `LiveSessionLinkRouter.openScreen`; set by the window root's `liveSessionLinkCover`.
    @Entry var liveSessionWindow: UUID?
}
