import Foundation

/// The sentences for a page with no text in it (#6750, #6756), together so they stay in step.
/// Compiled into the share extension, which doesn't link SessionKit, so it stays Foundation-only.
public enum PageNothingToHear {
    /// The Import Inbox's reason for a page that reached the app empty.
    public static let pageReason = "There was no text on this page to listen to. Open it in Safari, wait until it has loaded, then share it again."
    /// The share card's words, said while the listener is still in Safari.
    public static let shareCard = "There was no text on this page to listen to. If it's still loading, wait, then share it again."
}

/// Safari shared a page with no text and no https address the app could read instead (#6756).
public struct EmptySafariPage: Error, LocalizedError, Equatable, Sendable {
    public init() {}
    public var errorDescription: String? { PageNothingToHear.shareCard }
}
