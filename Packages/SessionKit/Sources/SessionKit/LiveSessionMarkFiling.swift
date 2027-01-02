import Foundation

/// Files the waiting Lock Screen Marks and takes each out of its queue only afterwards (#7237).
///
/// A Mark leaves the queue once it is saved, on the item or in a session, or once the filing rule refuses it (its
/// session or the Mark itself was deleted). A Mark whose save failed, or that an ended app never got to, stays for the
/// next pass. Reading it twice is safe: the id comes from the tap time, and both saves recognise a repeat. The queue is
/// passed as closures because the app compiles its own copy of `LiveSessionMarkInbox`.
@MainActor
public enum LiveSessionMarkFiling {
    /// Returns true when something on screen changed. `applyResumes` runs after the Marks are read and before they are
    /// filed, so a Resume tapped before a Mark has opened its session. `prepare` opens the Library before a Mark is
    /// written onto an item, and `placeOnItem` returns true once it is saved there.
    public static func run(
        files: LiveSessionFileWorker,
        waiting: () -> [String: Date],
        remove: ([String]) -> Void,
        applyResumes: () async -> Bool,
        playerRuns: () -> [LiveSessionFiling.PlayerRun],
        filesAttached: () -> [LiveSessionFiling.FileAttachment],
        prepare: () async -> Void,
        placeOnItem: (LiveSessionFileWorker.PlayerPlacement) -> Bool,
        now: Date = Date()
    ) async -> Bool {
        let read = waiting()
        var changed = await applyResumes()
        guard !read.isEmpty else { return changed }
        let keys = Dictionary(grouping: read.keys, by: { LiveSessionFileWorker.markId(read[$0]!) })
        let pass = await files.fileMarks(
            read.values.sorted(), playerRuns: playerRuns(), filesAttached: filesAttached(), now: now)
        changed = pass.changed || changed
        let onItems = Set(pass.placements.map(\.marginId))
        remove(keys.filter { !pass.unsavedMarkIds.contains($0.key) && !onItems.contains($0.key) }.flatMap(\.value))
        if !pass.placements.isEmpty { await prepare() }
        for placement in pass.placements {
            if placeOnItem(placement) {
                changed = true
            } else {
                let quick = await files.quickSessionAttempt(placement, now: now)
                if quick.error != nil { continue }
                if quick.session != nil { changed = true }
            }
            // At once, with no suspension after an item's save: an item Margin is not among the sessions the filing
            // rule checks, so a later pass could file it a second time into a quick session.
            remove(keys[placement.marginId] ?? [])
        }
        return changed
    }
}
