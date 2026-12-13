import Foundation

/// The player pill a cold launch shows before its Library read is in (#6181).
///
/// The real pill needs the restored session, which the launch makes only after reading the whole Library off the main
/// thread (#3752), seconds on a big Library. This is the small read made before that one: the newest resumable session
/// whose item is still in the Library, by the rule the restore uses, so the pill names what the restore will restore.
/// It reads the live store, so a trashed or deleted item is never shown.
public struct LaunchResumePreview: Equatable, Sendable {
    public let sessionId: String
    public let itemId: String
    public let title: String
    /// The session's stored percent: the number the Library's Continue row shows.
    public let percent: Int

    public init(sessionId: String, itemId: String, title: String, percent: Int) {
        self.sessionId = sessionId
        self.itemId = itemId
        self.title = title
        self.percent = percent
    }

    /// At most this many items are looked up; past them the launch shows no early pill rather than read on.
    public static let maxItemLookups = 8

    /// `sessions` newest first, as the store lists them. `item` reads one item's summary, nil when it is gone.
    public static func pick(
        sessions: [Session],
        item: (String) throws -> LibraryItemSummary?
    ) rethrows -> LaunchResumePreview? {
        var lookups = 0
        for session in sessions where SessionContinuation.isResumableSession(session) {
            guard lookups < maxItemLookups else { return nil }
            lookups += 1
            guard let summary = try item(session.itemId), summary.deletedAt == nil else { continue }
            let title = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil } // the real pill would name it; a blank pill helps no one
            return LaunchResumePreview(
                sessionId: session.id, itemId: session.itemId, title: title,
                percent: min(100, max(0, session.completionPercent))
            )
        }
        return nil
    }

    /// Whether a tap made on the early pill may act once the launch is in: only on the session it showed. When the
    /// launch restored another, or a link or Shortcut started something meanwhile, the tap is dropped rather than play
    /// what the listener didn't pick.
    public func tapStillApplies(restoredSessionId: String?, restoredItemId: String?) -> Bool {
        restoredSessionId == sessionId && restoredItemId == itemId
    }
}
