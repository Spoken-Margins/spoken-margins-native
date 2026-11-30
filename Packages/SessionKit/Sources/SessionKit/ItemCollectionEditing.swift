import Foundation

/// The edits the "Add to Collection" sheet makes, as pure functions so they can be tested without the app (#490).
/// Each returns the collection to save, or nil when the edit isn't allowed; nothing here touches the store.
public enum ItemCollectionEditing {
    public static let maximumNameCharacters = 60

    /// The words a collection's sheets and chips use, in one place so the Add to Collection sheet and the Library's chip
    /// row never drift apart (#4343).
    public enum Wording {
        public static let nameRequired = "Type a name for the collection."
        public static let nameTaken = "You already have a collection with that name."
        public static let renameRefused = "That name is empty or already used by another collection."
        public static let saveFailed = "Couldn't save the collection. Try again."
        public static let deleteKeepsEverything = "Deleting a collection keeps everything in it, and all Margins."

        /// The delete confirmation's body. A collection that also holds shows says they stay followed (#4343).
        public static func deleteBody(alsoInFollowing: Bool) -> String {
            alsoInFollowing ? deleteKeepsEverything + " Its shows stay followed." : deleteKeepsEverything
        }
    }

    /// The name as it will be saved: trimmed, runs of whitespace made one space, cut to a sane length. nil when empty.
    public static func normalizedName(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: " ").prefix(maximumNameCharacters))
    }

    /// Two collections can't share a name, ignoring case and accents. `excluding` is the collection being renamed.
    /// `otherNames` are Following's collection names less this one's pair (#4343): taken means taken in either tab.
    public static func isNameTaken(
        _ name: String, in collections: [ItemCollection], excluding id: String? = nil, otherNames: [String] = []
    ) -> Bool {
        let wanted = fold(name)
        if collections.contains(where: { $0.id != id && fold($0.name) == wanted }) { return true }
        let key = CollectionNames.key(name)
        return otherNames.contains { CollectionNames.key($0) == key }
    }

    /// A new collection holding `itemID`, if the name is usable.
    public static func creating(
        name: String, itemID: String?, id: String, now: Date, in collections: [ItemCollection], otherNames: [String] = []
    ) -> ItemCollection? {
        guard let name = normalizedName(name), !isNameTaken(name, in: collections, otherNames: otherNames) else { return nil }
        return ItemCollection(id: id, name: name, itemIDs: itemID.map { [$0] } ?? [], createdAt: now)
    }

    /// A new collection holding `itemIDs` in the order given, if the name is usable. An empty list is allowed: an empty
    /// collection is fine (#4343). Ids that repeat count once.
    public static func creating(
        name: String, itemIDs: [String], id: String, now: Date, in collections: [ItemCollection], otherNames: [String] = []
    ) -> ItemCollection? {
        guard let name = normalizedName(name), !isNameTaken(name, in: collections, otherNames: otherNames) else { return nil }
        return ItemCollection(id: id, name: name, itemIDs: itemIDs, createdAt: now)
    }

    /// The collection with exactly `itemIDs` in it, for Edit Items. Members that are not in `choosable` (they are in
    /// Recently Deleted, so the checklist cannot show them) are kept where they are, so restoring the item brings it
    /// back into the collection (#4343); members the checklist showed and the listener unticked are taken out.
    public static func settingItems(
        _ chosen: Set<String>, in collection: ItemCollection, choosable: [String], now: Date
    ) -> ItemCollection {
        var edited = collection
        let shown = Set(choosable)
        let kept = collection.itemIDs.filter { !shown.contains($0) || chosen.contains($0) }
        let keptSet = Set(kept)
        // Newly ticked items join in the Library's order, after the ones already there.
        let added = choosable.filter { chosen.contains($0) && !keptSet.contains($0) }
        edited.itemIDs = kept + added
        if edited.itemIDs != collection.itemIDs { edited.updatedAt = now }
        return edited
    }

    public static func renaming(
        _ collection: ItemCollection, to name: String, now: Date, in collections: [ItemCollection], otherNames: [String] = []
    ) -> ItemCollection? {
        guard let name = normalizedName(name),
              !isNameTaken(name, in: collections, excluding: collection.id, otherNames: otherNames) else { return nil }
        var renamed = collection
        renamed.name = name
        renamed.updatedAt = now
        return renamed
    }

    /// Puts the item in (at the end) or takes it out, whatever the collection held. The Add to Collection sheet decides
    /// `included` from the row it drew and applies it to the stored collection, so a tick never undoes a change made
    /// since the row was drawn (#3769 audit). Unchanged, `updatedAt` included, when the item is already where asked.
    public static func setting(itemID: String, included: Bool, in collection: ItemCollection, now: Date) -> ItemCollection {
        guard collection.itemIDs.contains(itemID) != included else { return collection }
        return toggling(itemID: itemID, in: collection, now: now)
    }

    /// Adds the item at the end of the collection, or takes it out when it is already there.
    public static func toggling(itemID: String, in collection: ItemCollection, now: Date) -> ItemCollection {
        var edited = collection
        if edited.itemIDs.contains(itemID) {
            edited.itemIDs.removeAll { $0 == itemID }
        } else {
            edited.itemIDs.append(itemID)
        }
        edited.updatedAt = now
        return edited
    }

    private static func fold(_ name: String) -> String {
        (normalizedName(name) ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension MarginCollectionQuery {
    /// Tags a Margins scope picker uses: an item's ID for one item, this prefix plus the ID for a collection.
    public static let collectionTagPrefix = "collection:"

    /// The picker's current choice: nil for all items.
    public var scopeTag: String? {
        collection.map { Self.collectionTagPrefix + $0.collectionID } ?? itemID
    }

    /// Applies the picker's choice. A collection and a single item are never both in scope.
    public mutating func selectScope(tag: String?, collections: [ItemCollection]) {
        collection = nil
        itemID = nil
        guard let tag else { return }
        guard tag.hasPrefix(Self.collectionTagPrefix) else {
            itemID = tag
            return
        }
        let id = String(tag.dropFirst(Self.collectionTagPrefix.count))
        collection = collections.first { $0.id == id }.map(ItemCollectionScope.init)
    }

    /// Brings the scope up to date after the collections changed: new items count, and a deleted collection
    /// stops being the scope.
    public mutating func refreshCollection(from collections: [ItemCollection]) {
        guard let current = collection else { return }
        collection = collections.first { $0.id == current.collectionID }.map(ItemCollectionScope.init)
    }

    /// The scope menu's collection rows, in the collections' order.
    public static func scopeChoices(collections: [ItemCollection]) -> [MarginScopeChoice] {
        collections.map { MarginScopeChoice(tag: collectionTagPrefix + $0.id, title: $0.name) }
    }

    /// The scope menu's item rows, in the items' order.
    public static func scopeChoices(items: [LibraryItemRow]) -> [MarginScopeChoice] {
        items.map { MarginScopeChoice(tag: $0.id, title: $0.title) }
    }
}

/// One row of the Margins scope menu: the tag the picker writes and the title it shows. Only these two, so a
/// playing item's progress or audio preparation doesn't count as a change to the menu (#3605).
public struct MarginScopeChoice: Hashable, Sendable, Identifiable {
    public let tag: String
    public let title: String
    public var id: String { tag }

    public init(tag: String, title: String) {
        self.tag = tag
        self.title = title
    }
}
