#if canImport(Android)
import Android
#endif
import Foundation

/// The two places the phone can fail to keep a Watch Margin's file (#6551): moving it into the landing folder as it
/// arrives, and copying and saving it as it is filed.
public enum WatchStoreStage: String, Sendable {
    case landing
    case filing

    /// Debug builds only: `SPOKEN_MARGINS_FORCE_WATCH_STORE_FULL=landing` (or `filing`) makes the phone act full at that
    /// step, so the Watch's refusal can be seen without filling a phone. Compiled out of Release.
    public static let debugFault: @Sendable (WatchStoreStage) throws -> Void = { stage in
        #if DEBUG
        if ProcessInfo.processInfo.environment["SPOKEN_MARGINS_FORCE_WATCH_STORE_FULL"] == stage.rawValue {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #endif
    }
}

/// What the phone tells the Watch when it has no room for a Margin (#6551). Only out-of-space refuses: any other failure,
/// such as files locked while the phone is, passes by itself, and the Watch asks again on its backoff.
public enum WatchStoreRefusal {
    /// A refusal for an out-of-space error, else nil. It never confirms delivery, so the Watch keeps its recording.
    public static func answer(transfer: WatchMarginTransfer, error: any Error) -> WatchMarginAnswer? {
        guard isOutOfSpace(error) else { return nil }
        return WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: transfer.captureId, sha256: transfer.sha256, status: .stored),
            outcome: .rejected, reason: WatchMarginAnswer.notStoredWords
        )
    }

    /// Foundation's out-of-space error, POSIX `ENOSPC` alone or underneath one, or the Library's database being full.
    public static func isOutOfSpace(_ error: any Error) -> Bool {
        if case let SessionKitError.persistenceFailed(message) = error {
            // SQLite's SQLITE_FULL is 13; the store reports it as words, as "step_…:13", or both.
            let parts = message.split(separator: ":")
            return message.contains("database or disk is full")
                || (parts.count >= 2 && parts[0].hasPrefix("step_") && parts[1] == "13")
        }
        let found = error as NSError
        if found.domain == NSCocoaErrorDomain && found.code == CocoaError.Code.fileWriteOutOfSpace.rawValue { return true }
        if found.domain == NSPOSIXErrorDomain && found.code == Int(POSIXErrorCode.ENOSPC.rawValue) { return true }
        guard let underlying = found.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return isOutOfSpace(underlying)
    }
}
