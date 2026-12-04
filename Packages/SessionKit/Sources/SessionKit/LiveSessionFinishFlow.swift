import Foundation

/// How the live session screen closes on a saved or discarded session (#4168, #5465). Save as Notes used to open the
/// item while the screen was still up, which replaced the screen under its cover, and let go of the session, so the
/// cover was left on the setup card for a new session. #4168 closed the screen first and opened the item once it had
/// gone, and the owner still met the setup card (#5465). Now nothing replaces the screen at all: the screen closes,
/// and once it has gone the save is announced, once, on the tab the listener came from ("Saved <title>" with Open).
/// A closing screen never shows the setup card.
///
/// The rules are here so they run on the host (#318). `Saved` is whatever the app needs to announce the save.
/// The app's `LiveSessionFinish` wraps this in an `ObservableObject` for the screen.
public struct LiveSessionFinishFlow<Saved: Equatable>: Equatable {
    public enum State: Equatable {
        case open
        case saving
        case saved(Saved)
        case closed
    }

    public private(set) var state: State = .open
    private var isGone = false

    public init() {}

    /// Only an open screen with no session shows the setup card.
    public var showsSetup: Bool { state == .open }
    public var isSaving: Bool { state != .open }

    /// False while a save is under way or done, so a second tap never saves the session twice.
    public mutating func beginSaving() -> Bool {
        guard state == .open else { return false }
        state = .saving
        return true
    }

    /// The save failed: the session is still there to save again.
    public mutating func saveFailed() {
        if state == .saving { state = .open }
    }

    /// The save finished. The screen closes, and the save is announced once it has gone; if it already went (Back
    /// during Saving…, the app sent to the background, or a cover dropped by its presenter) it is announced now.
    public mutating func saved(_ saved: Saved, dismiss: () -> Void, announce: (Saved) -> Void) {
        guard state == .open || state == .saving else { return }
        state = .saved(saved)
        if isGone { screenGone(announce: announce) } else { dismiss() }
    }

    public mutating func discarded() { state = .closed }

    /// The screen is showing, or showing again after a cover of its own (recording, writing) went away.
    public mutating func screenAppeared() { isGone = false }

    /// The screen has gone. A saved session is announced, once.
    public mutating func screenGone(announce: (Saved) -> Void) {
        isGone = true
        guard case .saved(let saved) = state else { return }
        state = .closed
        announce(saved)
    }
}
