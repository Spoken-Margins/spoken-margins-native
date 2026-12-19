import Foundation

/// The photo a listener took for a live-session Margin, as it belongs to that Margin once the session is saved as a
/// Library item (#4180). The saved Margin is an ordinary database row with no photo field; the link back is the item's
/// `LiveSessionRecord`, whose `savedMarginIds` maps each live Margin id to the saved one. Nothing here is written to
/// the database or a packet.
public struct SavedMarginPhoto: Equatable, Sendable {
    public var photo: LiveSessionPhoto
    /// The live Margin's "where I am", kept for the text alternative.
    public var whereNote: String?
    /// The live Margin's place, kept for the text alternative.
    public var place: LiveSessionPlace?

    public init(photo: LiveSessionPhoto, whereNote: String?, place: LiveSessionPlace?) {
        self.photo = photo
        self.whereNote = whereNote
        self.place = place
    }

    /// The text alternative, from the saved Margin's words as they are now (Tidy or Transcribe again can change them
    /// after the session), falling back to the place and the "where I am" the live Margin had.
    public func altText(currentText: String) -> String {
        LiveSessionPhoto.altText(text: currentText, whereNote: whereNote, place: place)
    }

    /// The text alternative for the saved Margin: its shown words, else its cleaned transcript, else its transcript.
    /// A spoken Margin still transcribing has none of them and falls back to the place, never "Audio Margin".
    public func altText(for margin: Interjection) -> String {
        let words = [margin.displayText, margin.cleanedTranscript, margin.transcript]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return altText(currentText: words ?? "")
    }
}

/// Every saved live-session photo, keyed by `LiveSessionMarginPlacer.savedKey`: the saved Margin's id inside its item's
/// live-session session (#4180, #6435). Ids are numbered per session, so every item's placer starts again at the same
/// ids and a bare id would mix two items' photos. One value for the whole app: built from the
/// records once per launch (`load(from:)`, off the main thread), then kept current by `add` on a save and `remove` on
/// a purge. `merging(loaded:touchedItemIds:)` lets a save or purge that lands while the launch load is still reading
/// survive it.
public struct SavedMarginPhotos: Equatable, Sendable {
    /// Keyed by `LiveSessionMarginPlacer.savedKey(itemId:savedId:)`.
    public private(set) var byMarginId: [String: SavedMarginPhoto] = [:]
    /// Each item's saved Margin ids (bare, within the item) that have a photo.
    public private(set) var marginIdsByItem: [String: [String]] = [:]

    public init(records: [LiveSessionRecord]) {
        for record in records { add(record) }
    }

    /// The photo of the saved Margin `savedId` on `itemId`, as its item's record links it.
    public func photo(itemId: String, savedId: String) -> SavedMarginPhoto? {
        byMarginId[LiveSessionMarginPlacer.savedKey(itemId: itemId, savedId: savedId)]
    }

    /// The photo of `margin`, only when it is the very Margin a record links: one the live-session placer wrote on
    /// its item. Margin ids are numbered per session, so a bare-id lookup would put a session's photo on every other
    /// Margin in the Library with the same id (#6435).
    public func photo(for margin: Interjection) -> SavedMarginPhoto? {
        guard LiveSessionMarginPlacer.placed(margin) else { return nil }
        return photo(itemId: margin.itemId, savedId: margin.id)
    }

    /// Adds the record's photos, replacing whatever that item had before.
    ///
    /// A live Margin counts only when its photo keeps the rules (`validPhoto`) and its id is a key in
    /// `savedMarginIds`; the entry is stored under the saved id. A record saved before the links were kept (nil
    /// `savedMarginIds`) adds nothing. When two live Margins map to one saved id, the first in session order wins.
    public mutating func add(_ record: LiveSessionRecord) {
        remove(itemId: record.itemId)
        var ids: [String] = []
        // An outside book holds every session's photos under its one item (#1989).
        for part in OutsideBookAppend.parts(of: record) {
            guard let links = part.savedMarginIds else { continue }
            for margin in part.session.margins {
                guard let photo = margin.validPhoto, let savedId = links[margin.id] else { continue }
                let key = LiveSessionMarginPlacer.savedKey(itemId: record.itemId, savedId: savedId)
                guard byMarginId[key] == nil else { continue }
                byMarginId[key] = SavedMarginPhoto(photo: photo, whereNote: margin.whereNote, place: margin.place)
                ids.append(savedId)
            }
        }
        if !ids.isEmpty { marginIdsByItem[record.itemId] = ids }
    }

    public mutating func remove(itemId: String) {
        guard let ids = marginIdsByItem.removeValue(forKey: itemId) else { return }
        for id in ids { byMarginId[LiveSessionMarginPlacer.savedKey(itemId: itemId, savedId: id)] = nil }
    }

    /// The launch-load merge: items nobody touched since the load began come from `loaded`; items saved or purged
    /// meanwhile (`touchedItemIds`) keep what `self` holds now, which is nothing for a purged one.
    public func merging(loaded: SavedMarginPhotos, touchedItemIds: Set<String>) -> SavedMarginPhotos {
        var result = SavedMarginPhotos(records: [])
        // Touched items go in first. Keys are per item, so two items never compete for one entry.
        for itemId in touchedItemIds.sorted() {
            guard let ids = marginIdsByItem[itemId] else { continue }
            result.insert(itemId: itemId, ids: ids, from: self)
        }
        for (itemId, ids) in loaded.marginIdsByItem.sorted(by: { $0.key < $1.key }) where !touchedItemIds.contains(itemId) {
            result.insert(itemId: itemId, ids: ids, from: loaded)
        }
        return result
    }

    private mutating func insert(itemId: String, ids: [String], from source: SavedMarginPhotos) {
        var kept: [String] = []
        for id in ids {
            let key = LiveSessionMarginPlacer.savedKey(itemId: itemId, savedId: id)
            guard byMarginId[key] == nil, let entry = source.byMarginId[key] else { continue }
            byMarginId[key] = entry
            kept.append(id)
        }
        if !kept.isEmpty { marginIdsByItem[itemId] = kept }
    }

    /// Reads every saved session's record under `directory` (the folder `LiveSessionRecord.save(in:)` writes to). A
    /// missing folder gives an empty lookup. It reads files, so call it off the main thread.
    public nonisolated static func load(from directory: URL) -> SavedMarginPhotos {
        // Sorted by item id so the result doesn't depend on the order the file system lists the records in.
        SavedMarginPhotos(records: LiveSessionRecord.loadAll(from: directory).sorted { $0.itemId < $1.itemId })
    }
}
