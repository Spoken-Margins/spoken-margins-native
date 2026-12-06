import Foundation
import SessionKit

/// Reads the Margins list rows, all of them or one item's (#2505). Synchronous and made to be called inside
/// `StoreReader.read`, so the main thread never waits on it. A hidden sender's layers and any Margin hidden on its own are left out, so none of
/// them reach the Margins tab, the Now card or the skim stops (#2846); they stay in the store.
public enum MarginRowsReading {
    /// Every item's rows: the Margins tab opening, pull to refresh.
    /// `liveSessionDirectory`: where saved live-session records are, so an outside book's Margins say where in the book
    /// they were (#1989). Nil leaves them on the ordinary text place.
    public static func all(
        store: SQLiteSessionStore, hiddenSenders: HiddenSenders = HiddenSenders(), liveSessionDirectory: URL? = nil
    ) throws -> MarginCollection.Entries {
        try MarginCollection.build(
            items: store.listItems(), sessions: store.loadSessions(),
            loadMap: { try? store.loadListeningMap(itemId: $0) },
            loadMediaChapters: { (try? store.loadTranscriptTimelineChapters(itemId: $0)) ?? [] },
            loadTranscriptTimes: { try? store.loadTranscriptTimes(itemId: $0) },
            loadOutsideBookPlaces: outsideBookPlaces(liveSessionDirectory),
            loadInterjections: { try store.loadInterjections(sessionId: $0) },
            loadImportedLayers: { hiddenSenders.visible(try store.loadImportedCommentaryLayers()) },
            loadImportedInterjections: { hiddenSenders.visible(try store.loadImportedCommentaryInterjections(layerId: $0)) })
    }

    /// One item's rows, the same rows `all` gives for it. An item that is trashed or gone has none, so applying
    /// the result removes its Margins; once it is restored the same read brings them back.
    public static func item(
        _ itemId: String, store: SQLiteSessionStore, hiddenSenders: HiddenSenders = HiddenSenders(), liveSessionDirectory: URL? = nil
    ) throws -> MarginCollection.Entries {
        guard let item = try? store.loadItem(id: itemId) else {
            return MarginCollection.Entries(privateRows: [], sharedRows: [])
        }
        return try MarginCollection.build(
            items: [item], sessions: store.loadSessions(itemId: itemId),
            loadMap: { try? store.loadListeningMap(itemId: $0) },
            loadMediaChapters: { (try? store.loadTranscriptTimelineChapters(itemId: $0)) ?? [] },
            loadTranscriptTimes: { try? store.loadTranscriptTimes(itemId: $0) },
            loadOutsideBookPlaces: outsideBookPlaces(liveSessionDirectory),
            loadInterjections: { try store.loadInterjections(sessionId: $0) },
            loadImportedLayers: { hiddenSenders.visible(try store.loadImportedCommentaryLayers(itemId: itemId)) },
            loadImportedInterjections: { hiddenSenders.visible(try store.loadImportedCommentaryInterjections(layerId: $0)) })
    }

    private static func outsideBookPlaces(_ directory: URL?) -> ((String) -> [String: String])? {
        guard let directory else { return nil }
        return { itemId in LiveSessionRecord.load(itemId: itemId, from: directory).map(OutsideBookPlaces.labelsBySavedMarginId) ?? [:] }
    }
}
