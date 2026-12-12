import Foundation
import SessionKit

extension LaunchResumePreview {
    /// The early pill's read (#6181): the session list and at most a few item rows, never the Library's tallies. Off the
    /// main thread, like the Library read it comes before (#3752).
    public static func read(store: SQLiteSessionStore) throws -> LaunchResumePreview? {
        try pick(sessions: store.loadSessions(), item: { try store.loadItemSummary(id: $0) })
    }
}
