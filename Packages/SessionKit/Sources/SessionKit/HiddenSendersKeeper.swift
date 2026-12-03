import Foundation

/// The senders this listener has hidden (#2846), kept on this device in `hidden-senders.json` beside the other app
/// files and never sent anywhere. The list lives outside the library database on purpose: the database stays exactly
/// as the last build wrote it, and a damaged or missing file only shows a sender again, it loses no Margin.
///
/// The rules and the file are here so they run on the host (#318). The app's `HiddenSendersController` wraps one in an
/// `ObservableObject` for the screens and hands `current` to the loaders that build the screens' Margins, so a hidden
/// sender's layers never reach a screen. Nothing in the library is deleted.
public struct HiddenSendersKeeper {
    public private(set) var current: HiddenSenders
    private let store: SenderIdentityFileStore<HiddenSenders>?

    /// `directory` is where the file lives; nil keeps the list in memory only (a test, or no writable folder).
    public init(directory: URL?) {
        let store = directory.map { SenderIdentityFileStore<HiddenSenders>.hiddenSenders(in: $0) }
        self.store = store
        current = store?.load() ?? HiddenSenders()
    }

    /// Beside the other app files, in a folder of its own. Nil when the phone gives no such folder.
    public static func defaultDirectory() -> URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "SpokenMargins/Senders", directoryHint: .isDirectory)
    }

    /// The random id this phone puts in every packet it shares (one per phone, #2846). Nil when the phone gives no
    /// way to keep it (no folder, a file that cannot be read or written), so the packet goes out without one rather than
    /// with an id that changes every time.
    public static func phoneSenderID() -> String? {
        defaultDirectory().flatMap { SenderIdentityFileStore<SenderIDLedger>.ledger(in: $0).phoneSenderID() }
    }

    /// The random id this phone puts in the packets it posts to one club (#1799): one per club, never the share id.
    public static func clubSenderID(clubId: String) -> String? {
        defaultDirectory().flatMap { SenderIdentityFileStore<SenderIDLedger>.ledger(in: $0).clubSenderID(clubId: clubId) }
    }

    public var isEmpty: Bool { current.isEmpty }

    public func isHidden(_ senderId: String?) -> Bool { current.isHidden(senderId) }

    /// Hides `senderId`. False when it isn't a sender id (a layer from a build that sends none), so no button offers it.
    @discardableResult
    public mutating func hide(_ senderId: String?, displayLabel: String?, at date: Date = Date()) -> Bool {
        var next = current
        guard next.hide(senderId, displayLabel: displayLabel, at: date) else { return false }
        apply(next)
        return true
    }

    public mutating func unhide(_ senderId: String) {
        var next = current
        next.unhide(senderId)
        apply(next)
    }

    public func isMarginHidden(_ marginId: String) -> Bool { current.isMarginHidden(marginId) }

    /// Hides one received Margin. False when it has no id, so no button offers it.
    @discardableResult
    public mutating func hideMargin(_ marginId: String, senderLabel: String?, text: String, at date: Date = Date()) -> Bool {
        var next = current
        guard next.hideMargin(marginId, senderLabel: senderLabel, text: text, at: date) else { return false }
        apply(next)
        return true
    }

    public mutating func unhideMargin(_ marginId: String) {
        var next = current
        next.unhideMargin(marginId)
        apply(next)
    }

    private mutating func apply(_ next: HiddenSenders) {
        guard next != current else { return }
        current = next
        // A file that can't be written leaves the sender hidden until the app closes; the next launch shows them again.
        try? store?.save(next)
    }
}
