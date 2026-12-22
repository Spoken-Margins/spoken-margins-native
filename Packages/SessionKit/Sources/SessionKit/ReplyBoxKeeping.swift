import Foundation

/// A share link that promises replies is offered only once the phone has saved what it needs to collect them (#6185).
///
/// The box's key is made on the phone and kept only in its record (`ShareLinkMade.replyBoxRecord`), so a record that is
/// never saved can't be rebuilt: the server would accept a friend's answer, the web listener would say it was sent, and
/// the sender would never hear it. So the link waits for the save, and a save that fails turns the link into the share
/// screen's ordinary "Links aren't available right now" line, whose "Share link" button stays on for another try.
public enum ReplyBoxKeeping {
    /// Saves `record` in the store `store` opens. False when the store can't be opened or the save throws. Runs off the
    /// caller's actor: the open is awaited, then the save is one SQLite write.
    public static func save(
        _ record: ReplyBoxRecord, in store: @Sendable () async throws -> any ReplyBoxStoring
    ) async -> Bool {
        do {
            let opened = try await store()
            try opened.saveReplyBox(record)
            return true
        } catch {
            return false
        }
    }

    /// What the sender sees once the box's record was saved (`boxKept`) or wasn't. A link whose box wasn't kept is not
    /// offered; every other result goes through as it came.
    public static func result(_ result: ShareLinkResult, boxKept: Bool) -> ShareLinkResult {
        guard case .link = result, !boxKept else { return result }
        return .useFile(.failed)
    }
}
