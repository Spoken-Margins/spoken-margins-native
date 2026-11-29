import Foundation

/// What a live session screen opened by a Live Activity link shows (#5465). A link asks for the running session. When
/// the screen finds none (the session was saved or discarded while the link's screen waited behind another cover, or
/// it ended elsewhere), it closes instead of showing the setup card: nothing offers a new session by itself, and the
/// owner met that card over the Library after Save as Notes on the Lock Screen path.
///
/// A screen opened from + or the Library's Live row is not a link's and always shows (the setup card on +).
public enum LiveSessionLinkLanding: Equatable {
    /// Show the session, or the setup card on a screen that isn't a link's.
    case show
    /// A link's screen still reading the store: show nothing yet, so the setup card never flashes.
    case waiting
    /// A link's screen that found no session: close it.
    case close

    public static func landing(openedByLink: Bool, didLoad: Bool, hasSession: Bool) -> LiveSessionLinkLanding {
        guard openedByLink, !hasSession else { return .show }
        return didLoad ? .close : .waiting
    }
}
