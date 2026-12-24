#if canImport(Android)
import Android
#endif
import Foundation

/// Why one attempt of the share extension's walk handed off nothing, when the file was the right kind (#6562).
///
/// The walk tries a share's representations one after another. Before, a file of the right kind that couldn't be
/// copied (a full phone, say) reported "nothing here", the same as a representation of the wrong kind, and a share that
/// ended with nothing said "could not read this share… share an audio file (.mp3, .m4a or .m4b)" to a listener who had
/// just shared one. Each failed attempt now says why, and `ShareFailureLog` chooses the one sentence the card shows.
///
/// Foundation-only: the share extension compiles this file itself, like `SharedPDFTooLarge`.
public struct ShareAttemptFailure: Error, LocalizedError, CustomNSError, Equatable, Sendable {
    /// The kind of file the attempt was copying.
    public enum Kind: String, CaseIterable, Equatable, Sendable {
        case packet
        case pdf
        case audio
        case transcript
        /// Added last, so the other kinds keep their diagnostics codes.
        case textFile
    }

    public enum Reason: String, CaseIterable, Equatable, Sendable {
        /// The copy failed because the device is out of storage.
        case noSpace
        /// The copy failed for another reason (the file vanished, a permission, the App Group).
        case copyFailed
        /// The sharing app named a file of this kind but handed over no file and no bytes.
        case providerGaveNothing
        /// The shared folder the extension copies into couldn't be opened: no fault of the file.
        case appGroupUnavailable
    }

    public var kind: Kind
    public var reason: Reason
    /// The name the share gave the file, if any.
    public var fileName: String?

    public init(kind: Kind, reason: Reason, fileName: String?) {
        self.kind = kind
        self.reason = reason
        self.fileName = fileName
    }

    /// The share's diagnostics record errors as `domain:code` only, never names (#5338): the code is the reason's
    /// place (from 1) times ten plus the kind's (from 0), so `21` is a PDF whose copy failed.
    public static var errorDomain: String { "SpokenMargins.ShareAttemptFailure" }

    public var errorCode: Int {
        let reasonIndex = Reason.allCases.firstIndex(of: reason) ?? 0
        let kindIndex = Kind.allCases.firstIndex(of: kind) ?? 0
        return (reasonIndex + 1) * 10 + kindIndex
    }

    /// A failed copy, with its reason read from the error the file system gave.
    public static func copy(_ error: Error, kind: Kind, fileName: String?) -> ShareAttemptFailure {
        ShareAttemptFailure(kind: kind, reason: isOutOfSpace(error) ? .noSpace : .copyFailed, fileName: fileName)
    }

    /// The sharing app handed over no file for this representation, and nothing else came of it either. A full disk is
    /// read from the app's own error; otherwise only a file the share named is said to be unreadable. Nil for an unnamed
    /// representation, which keeps the line naming what can be shared.
    public static func handOver(_ error: Error?, kind: Kind, fileName: String?) -> ShareAttemptFailure? {
        if let error, isOutOfSpace(error) {
            return ShareAttemptFailure(kind: kind, reason: .noSpace, fileName: fileName)
        }
        guard let fileName, !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ShareAttemptFailure(kind: kind, reason: .providerGaveNothing, fileName: fileName)
    }

    /// Whether an error, or an error under it, says the disk is full.
    public static func isOutOfSpace(_ error: Error) -> Bool {
        if let failure = error as? ShareAttemptFailure { return failure.reason == .noSpace }
        if let posix = error as? POSIXError, posix.code == .ENOSPC || posix.code == .EDQUOT { return true }
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 8 {
            if nsError.domain == NSCocoaErrorDomain, nsError.code == CocoaError.Code.fileWriteOutOfSpace.rawValue { return true }
            if nsError.domain == NSPOSIXErrorDomain,
               nsError.code == Int(POSIXErrorCode.ENOSPC.rawValue) || nsError.code == Int(POSIXErrorCode.EDQUOT.rawValue) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// The name in curly quotes, cleaned as the transcript sentences clean it, or nil when the share gave none.
    private var quotedName: String? {
        guard let fileName, !fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "\u{201C}\(TranscriptImportMessage.displayName(for: fileName))\u{201D}"
    }

    public var errorDescription: String? {
        switch reason {
        case .noSpace:
            let what = quotedName ?? "this file"
            return "There isn't enough free storage to send \(what) to Spoken Margins, so nothing was added. Free up some space, then share it again."
        case .copyFailed:
            let what = quotedName ?? "This file"
            return "\(what) couldn't be copied to Spoken Margins, so nothing was added. Try sharing it again."
        case .providerGaveNothing:
            // The transcript sentence for a file that can't be read yet, which is true for any kind of file.
            if let fileName, quotedName != nil {
                return TranscriptImportMessage(.couldNotRead, fileName: fileName).errorDescription
            }
            return "This file couldn't be read. If it's in iCloud Drive, open it in Files so it downloads, then try again."
        case .appGroupUnavailable:
            return ListenerErrorText.fallback
        }
    }
}

/// The failures a share's walk met, kept while the walk goes on, and the one sentence for a share that handed off
/// nothing (#6562, generalising #6446's too-large PDF). The walk's loads report from the providers' queues.
public final class ShareFailureLog: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Error] = []

    public init() {}

    /// Keeps `error` and returns true when it is a failure the walk goes on past, so a link or another representation
    /// elsewhere in the share can still win. Returns false, keeping nothing, for an error that ends the share at once.
    @discardableResult
    public func carriesOn(after error: Error) -> Bool {
        guard Self.isKept(error) else { return false }
        lock.lock()
        defer { lock.unlock() }
        kept.append(error)
        return true
    }

    /// Every failure kept, in the order the walk met them.
    public var failures: [Error] {
        lock.lock()
        defer { lock.unlock() }
        return kept
    }

    /// The failure to show for a share that handed off nothing, or nil for the generic "could not read this share".
    public var refusal: Error? { Self.refusal(for: failures) }

    /// The failures the walk goes on past: a copy that failed, and a file refused with its own sentence (a PDF over
    /// 50 MB, a transcript over 10 MB or empty, a text file too large or in an encoding the decoder won't read, #6477, or a
    /// Safari page with no text, #6756).
    /// A packet's failure is never kept: it ends the share at once, as before, so a link beside a friend's packet is
    /// never sent in its place while the packet is silently dropped.
    public static func isKept(_ error: Error) -> Bool {
        if let failure = error as? ShareAttemptFailure { return failure.kind != .packet }
        return error is SharedPDFTooLarge || error is TranscriptImportMessage || error is PlainTextFileRefusal
            || error is EmptySafariPage
    }

    /// The one sentence's failure, by what the listener can act on: a full disk first, since every other attempt fails
    /// for it too; then a refusal with its own sentence (too large, empty); then a failed copy; then a file the sharing
    /// app didn't hand over. Within a rank, the first the walk met. Nil when nothing was kept.
    public static func refusal(for failures: [Error]) -> Error? {
        failures.enumerated().min { lhs, rhs in
            (rank(lhs.element), lhs.offset) < (rank(rhs.element), rhs.offset)
        }?.element
    }

    private static func rank(_ error: Error) -> Int {
        guard let failure = error as? ShareAttemptFailure else { return 1 }
        switch failure.reason {
        case .noSpace: return 0
        case .copyFailed, .appGroupUnavailable: return 2
        case .providerGaveNothing: return 3
        }
    }
}
