import Foundation

/// When a live session offers Paste for a copied picture, and what it says (#6389). No UIKit: the app reads the
/// clipboard's facts (`UIPasteboard.hasImages` and `changeCount`, neither of which asks the listener anything) and asks
/// this type, so every row of the rule is tested on the host.
///
/// Paste is a second way into the photo Margin of #2708: the picture goes through the same encoder, store and size rules
/// as a camera photo, and opens the same recorder. So it is offered in the same session kinds as Photo
/// (`LiveSessionPhotoMargin.offers`): a meeting screenshot shows other people, the reason Photo stays out of meetings.
public enum LiveSessionPastedPicture {
    /// Where the Paste key is drawn.
    public enum Place: Equatable, Sendable {
        /// The dock's add row: a tap begins a new Margin with the picture.
        case dock
        /// Beside the empty picture slot of a Margin already being recorded or written: a tap adds the picture to it.
        case openMargin
    }

    /// What the screen knows when it decides whether to show Paste.
    public struct Facts: Equatable, Sendable {
        public var kind: ElsewhereKind
        public var isRunning: Bool
        /// A spoken Margin is recording (or being filed).
        public var isRecording: Bool
        /// The camera is open, or a picture is being read and fitted.
        public var isCapturingPhoto: Bool
        /// A picture is already waiting for this Margin's words, or is on the open Margin.
        public var hasPhotoWaiting: Bool
        /// `UIPasteboard.hasImages`.
        public var clipboardHasImages: Bool
        /// `UIPasteboard.changeCount` now.
        public var clipboardChangeCount: Int
        /// The clipboard's change count when this session started (or when the screen first saw it). A picture copied
        /// before the session is not offered: it may be old, and private.
        public var sessionBaselineChangeCount: Int?
        /// The change count of the last picture pasted in this session, until its Margin is cancelled.
        public var pastedChangeCount: Int?

        public init(
            kind: ElsewhereKind, isRunning: Bool, isRecording: Bool, isCapturingPhoto: Bool, hasPhotoWaiting: Bool,
            clipboardHasImages: Bool, clipboardChangeCount: Int, sessionBaselineChangeCount: Int?, pastedChangeCount: Int?
        ) {
            self.kind = kind
            self.isRunning = isRunning
            self.isRecording = isRecording
            self.isCapturingPhoto = isCapturingPhoto
            self.hasPhotoWaiting = hasPhotoWaiting
            self.clipboardHasImages = clipboardHasImages
            self.clipboardChangeCount = clipboardChangeCount
            self.sessionBaselineChangeCount = sessionBaselineChangeCount
            self.pastedChangeCount = pastedChangeCount
        }
    }

    /// Whether Paste is drawn at `place`. Never with no picture on the clipboard: a Paste key that can't paste is a
    /// dead tap.
    public static func offers(at place: Place, _ facts: Facts) -> Bool {
        guard LiveSessionPhotoMargin.offers(facts.kind), facts.isRunning, facts.clipboardHasImages,
              !facts.isCapturingPhoto, !facts.hasPhotoWaiting else { return false }
        // A picture copied before the session, or one already pasted, is not offered again.
        guard let baseline = facts.sessionBaselineChangeCount, facts.clipboardChangeCount != baseline,
              facts.clipboardChangeCount != facts.pastedChangeCount else { return false }
        switch place {
        case .dock: return !facts.isRecording
        case .openMargin: return true
        }
    }

    /// The largest pasted picture read at all, before it is fitted. A screenshot is a few megabytes; anything far past
    /// that is not a picture worth decoding on the phone.
    public static let maxRawByteCount = 40_000_000

    /// Whether pasted data may be handed to the encoder. Empty or oversized data is refused before any decoding.
    public static func mayRead(byteCount: Int) -> Bool {
        byteCount > 0 && byteCount <= maxRawByteCount
    }

    public static let accessibilityLabel = "Paste the copied picture"
    public static let dockAccessibilityHint = "Adds it to a new Margin"
    public static let openMarginAccessibilityHint = "Adds it to this Margin"
    /// Nothing was saved: the picture was unreadable, too large, or failed the photo rules.
    public static let couldNotUseLine = "The copied picture couldn't be used. Try again, or add a Margin without it."
}
