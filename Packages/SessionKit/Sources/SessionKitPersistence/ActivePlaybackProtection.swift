import Foundation
import SessionKit

/// Moves the `activePlayback` protection on podcast ledger rows to the episode now playing (#287, #530, #3752).
///
/// The protection must be in the ledger before any eviction that follows, so this runs on the caller's thread and
/// finishes before it returns. What changed in #3752 is the read: it used to decode every ledger row of every category to
/// find the one or two rows to change, and the Build 36 export shows that read, with its writes, holding the main thread for
/// up to 2.4 s as a podcast started. It now asks SQLite for just the rows that can change, and labels the read and the
/// writes apart, so the next export says which half costs.
public enum ActivePlaybackProtection {
    public static let readLabel = "offlineAssets.read"
    public static let writeLabel = "offlineAssets.write"

    /// Makes `itemId`'s podcast rows (and the row at `activePath`) the only ones carrying `activePlayback`; with a nil
    /// `itemId` it takes the protection off every row. Returns how many rows it changed.
    @discardableResult
    public static func move(
        in store: SQLiteSessionStore, toItem itemId: String?, activePath: String?,
        prefetched: Prefetch? = nil, labels: MainThreadOperationLabels = .shared
    ) -> Int {
        let candidates: [OwnedOfflineAsset]
        if let prefetched, prefetched.itemId == itemId, prefetched.activePath == activePath {
            // Read off the main thread a moment ago (#3752), plus the item's own rows again: those come through the
            // `item_id` index, so they cost little, and a row the item gained since the prefetch is still protected.
            let fresh = labels.scoped(readLabel) {
                itemId.map { id in ((try? store.loadOwnedOfflineAssets(itemId: id)) ?? []).filter { $0.category == .podcast } } ?? []
            }
            let freshIds = Set(fresh.map(\.id))
            candidates = fresh + prefetched.candidates.filter { !freshIds.contains($0.id) }
        } else {
            candidates = labels.scoped(readLabel) { readCandidates(in: store, toItem: itemId, activePath: activePath) }
        }
        var changed = 0
        for asset in candidates {
            let isActive = itemId != nil && (asset.itemId == itemId
                || (activePath != nil && asset.relativePath == activePath))
            let wasActive = asset.protections.contains(.activePlayback)
            guard isActive != wasActive else { continue }
            // One atomic row update, so a ledger reconcile can't write back a copy without it (#287).
            let saved = labels.scoped(writeLabel) {
                try? store.updateOwnedOfflineAsset(id: asset.id) { current in
                    if isActive { current.protections.insert(.activePlayback) }
                    else { current.protections.remove(.activePlayback) }
                }
            }
            if saved != nil { changed += 1 }
        }
        return changed
    }

    /// The rows a `move` to `itemId` would look at, read ahead of it (#3752). The read is the slow half: it scans the whole
    /// ledger, and a cold launch that restored a podcast waited on it for 5 s on the main thread until iOS killed the app
    /// (Build 39, 2026-12-07). A launch reads it off the main thread, beside the Library, and hands it to `move`.
    ///
    /// The writes still run in `move`, on the caller's thread, so the protection is in the ledger before any eviction that
    /// follows the call, as before. Each write reads its row again in a transaction, so a row that changed or went in
    /// between is written from what it holds then. The caller must only pass a prefetch when nothing else can have given
    /// a row `activePlayback` since it was read; `PodcastDownloadCoordinator` checks that the active item is unchanged.
    public struct Prefetch: Sendable {
        public let itemId: String?
        public let activePath: String?
        public let candidates: [OwnedOfflineAsset]
    }

    public static func prefetch(in store: SQLiteSessionStore, toItem itemId: String?, activePath: String?) -> Prefetch {
        Prefetch(itemId: itemId, activePath: activePath, candidates: readCandidates(in: store, toItem: itemId, activePath: activePath))
    }

    private static func readCandidates(in store: SQLiteSessionStore, toItem itemId: String?, activePath: String?) -> [OwnedOfflineAsset] {
        (try? store.loadOwnedOfflineAssets(
            category: .podcast, itemId: itemId, relativePath: activePath, holding: .activePlayback
        )) ?? []
    }
}
