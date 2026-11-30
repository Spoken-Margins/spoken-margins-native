import Foundation

/// One word on both tabs (#4343, Cole 2026-11-29): a collection can hold things from the Library, shows the listener
/// follows, or both. Its Library part is an `ItemCollection` and its Following part a `FollowList`; they are one
/// collection when their names have the same `key`. Nothing new is stored, so this is the one place the pairing lives:
/// the sheets, the link rows, the name checks and the rename and delete of both parts all ask it.
public enum CollectionNames {
    /// The key two names share when they are one collection: whitespace and control characters made one space and
    /// trimmed (`FollowListName.cleaned`), folded for case and diacritics, in canonical (NFC) form.
    public static func key(_ name: String) -> String {
        FollowListName.cleaned(name)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    /// One collection as the listener sees it: a Library part, a Following part, or both.
    public struct Pair: Equatable, Sendable, Identifiable {
        public var collection: ItemCollection?
        public var list: FollowList?

        public init(collection: ItemCollection?, list: FollowList?) {
            self.collection = collection
            self.list = list
        }

        /// The name shown: the Library part's, else the Following part's. Both are the same name up to `key`.
        public var name: String { collection?.name ?? list?.name ?? "" }
        public var hasBothParts: Bool { collection != nil && list != nil }
        public var id: String { "\(collection?.id ?? "-")|\(list?.id ?? "-")" }
    }

    /// Every collection, in the chips' order (locale-aware, case-insensitive, ties by id). A Library part pairs with at
    /// most one Following part and the other way round; when two parts on one tab share a key (only possible for names
    /// that differ by a control character, or from an older build), the lowest id pairs and the other stays alone.
    public static func pairs(collections: [ItemCollection], lists: [FollowList]) -> [Pair] {
        var listsByKey: [String: FollowList] = [:]
        for list in lists.sorted(by: { $0.id < $1.id }) where listsByKey[key(list.name)] == nil {
            listsByKey[key(list.name)] = list
        }
        var pairedListIDs = Set<String>()
        var result: [Pair] = []
        for collection in collections.sorted(by: { $0.id < $1.id }) {
            let k = key(collection.name)
            if let list = listsByKey[k], !pairedListIDs.contains(list.id) {
                pairedListIDs.insert(list.id)
                result.append(Pair(collection: collection, list: list))
            } else {
                result.append(Pair(collection: collection, list: nil))
            }
        }
        for list in lists where !pairedListIDs.contains(list.id) {
            result.append(Pair(collection: nil, list: list))
        }
        return result.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// The Following part paired with this Library collection, if any.
    public static func list(pairedWith collectionID: String, collections: [ItemCollection], lists: [FollowList]) -> FollowList? {
        pairs(collections: collections, lists: lists).first { $0.collection?.id == collectionID }?.list
    }

    /// The Library part paired with this Following part, if any.
    public static func collection(pairedWith listID: String, collections: [ItemCollection], lists: [FollowList]) -> ItemCollection? {
        pairs(collections: collections, lists: lists).first { $0.list?.id == listID }?.collection
    }

    /// Taken means taken in either tab: any Library part or Following part already uses the name's key. `excluding…`
    /// leaves out the collection being renamed (both its parts, when the caller passes both).
    public static func isTaken(
        _ name: String,
        collections: [ItemCollection],
        lists: [FollowList],
        excludingCollection collectionID: String? = nil,
        excludingList listID: String? = nil
    ) -> Bool {
        let wanted = key(name)
        return collections.contains { $0.id != collectionID && key($0.name) == wanted }
            || lists.contains { $0.id != listID && key($0.name) == wanted }
    }

    /// The other tab's names, for a name check on one tab: every Following part's name, less the one paired with the
    /// Library collection `collectionID` (it is the same collection, so its name is not a clash).
    public static func followingNames(exceptPairOf collectionID: String?, collections: [ItemCollection], lists: [FollowList]) -> [String] {
        let paired = collectionID.flatMap { list(pairedWith: $0, collections: collections, lists: lists)?.id }
        return lists.filter { $0.id != paired }.map(\.name)
    }

    /// Every Library part's name, less the one paired with the Following part `listID`.
    public static func libraryNames(exceptPairOf listID: String?, collections: [ItemCollection], lists: [FollowList]) -> [String] {
        let paired = listID.flatMap { collection(pairedWith: $0, collections: collections, lists: lists)?.id }
        return collections.filter { $0.id != paired }.map(\.name)
    }

    /// Why a Library-only collection can't gain a Following part under its name, or nil when it can: a Following part
    /// holds no comma or slash and at most `FollowListName.maxLength` characters (OPML categories).
    public static func followingRefusal(forName name: String) -> String? {
        let cleaned = FollowListName.cleaned(name)
        if cleaned.unicodeScalars.contains(where: { $0 == "," || $0 == "/" }) { return CollectionNamesWords.renameWithoutCommaToAddShows }
        if cleaned.count > FollowListName.maxLength { return CollectionNamesWords.renameShorterToAddShows }
        return nil
    }

    // MARK: Offers

    /// A row of "Collections for <show>".
    public enum ShowSheetRow: Equatable, Sendable, Identifiable {
        /// A collection with a Following part. `alsoInLibrary` adds the line "In your Library".
        case following(FollowList, alsoInLibrary: Bool)
        /// A Library-only collection. Tapping it makes its Following part with this show; `refusal` disables it.
        case libraryOnly(ItemCollection, refusal: String?)

        public var id: String {
            switch self {
            case .following(let list, _): "list:\(list.id)"
            case .libraryOnly(let collection, _): "collection:\(collection.id)"
            }
        }

        public var name: String {
            switch self {
            case .following(let list, _): list.name
            case .libraryOnly(let collection, _): collection.name
            }
        }
    }

    /// Every collection for a show's sheet, alphabetical. Library-only rows are offered only once the Library has been
    /// read (`libraryRead`), so a row never appears and then vanishes; until then the sheet lists Following parts alone.
    public static func offersForShowSheet(collections: [ItemCollection], lists: [FollowList], libraryRead: Bool) -> [ShowSheetRow] {
        pairs(collections: libraryRead ? collections : [], lists: lists).compactMap { pair in
            if let list = pair.list { return .following(list, alsoInLibrary: pair.collection != nil) }
            guard let collection = pair.collection else { return nil }
            return .libraryOnly(collection, refusal: followingRefusal(forName: collection.name))
        }
    }

    /// A row of an Add to Collection sheet (one item, or Select's).
    public enum CollectionSheetRow: Equatable, Sendable, Identifiable {
        case library(ItemCollection)
        /// A Following-only collection: tapping it makes its Library part. Carries its show count.
        case followingOnly(FollowList, showCount: Int)

        public var id: String {
            switch self {
            case .library(let collection): "collection:\(collection.id)"
            case .followingOnly(let list, _): "list:\(list.id)"
            }
        }

        public var name: String {
            switch self {
            case .library(let collection): collection.name
            case .followingOnly(let list, _): list.name
            }
        }
    }

    /// Every collection for an Add to Collection sheet, alphabetical. Following-only rows wait for the first read of the
    /// Following parts (`followingRead`). `showCount` counts a Following part's shows still followed.
    public static func offersForCollectionSheet(
        collections: [ItemCollection],
        lists: [FollowList],
        followingRead: Bool,
        showCount: (FollowList) -> Int
    ) -> [CollectionSheetRow] {
        pairs(collections: collections, lists: followingRead ? lists : []).compactMap { pair in
            if let collection = pair.collection { return .library(collection) }
            guard let list = pair.list else { return nil }
            return .followingOnly(list, showCount: showCount(list))
        }
    }

    // MARK: Rename

    public enum RenamePlan: Equatable, Sendable {
        /// The cleaned name to save on every part the collection has.
        case rename(String)
        case refused(String)
    }

    /// Checks a new name for a collection with the given parts, before anything is saved. Taken means taken in either
    /// tab by another collection; a case-only change of its own name is allowed. With a Following part, the Following
    /// rules apply (no comma or slash, at most 40 characters); a Library-only collection keeps its 60-character rule.
    public static func renamePlan(
        _ raw: String,
        collection: ItemCollection?,
        list: FollowList?,
        collections: [ItemCollection],
        lists: [FollowList]
    ) -> RenamePlan {
        let cleaned = FollowListName.cleaned(raw)
        guard !cleaned.isEmpty else { return .refused(ItemCollectionEditing.Wording.nameRequired) }
        if isTaken(cleaned, collections: collections, lists: lists, excludingCollection: collection?.id, excludingList: list?.id) {
            return .refused(ItemCollectionEditing.Wording.nameTaken)
        }
        if list != nil {
            if cleaned.unicodeScalars.contains(where: { $0 == "," || $0 == "/" }) {
                return .refused(FollowListName.Problem.containsCommaOrSlash.message)
            }
            if cleaned.count > FollowListName.maxLength { return .refused(FollowListName.Problem.tooLong.message) }
            return .rename(cleaned)
        }
        guard let libraryName = ItemCollectionEditing.normalizedName(cleaned) else {
            return .refused(ItemCollectionEditing.Wording.nameRequired)
        }
        return .rename(libraryName)
    }

    /// The rename alert's message: one for a collection with both parts, none otherwise.
    public static func renameMessage(hasBothParts: Bool) -> String? {
        hasBothParts ? CollectionNamesWords.renamesBothParts : nil
    }
}

/// What the steps of a rename or delete of both parts came to (#4343).
public enum CollectionPairOutcome: Equatable, Sendable {
    case done
    /// The line to show where the listener tried it.
    case failed(String)
}

/// A step that declined without throwing a store error: a name the store refused after the plan passed (another path
/// took it meanwhile). Its message is shown as it is.
public struct CollectionPairRefusal: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// The order of saves when one collection's two parts are renamed or deleted (#4343). The Following part goes first,
/// because its name rules are stricter; a failure afterwards is put back where it can be, and said plainly where it
/// can't. The steps are passed in, so the order is tested here with steps that fail on purpose.
public enum CollectionPairSteps {
    /// - Parameters:
    ///   - following: renames the Following part, and puts its old name back; nil when the collection has none.
    ///   - library: renames the Library part; nil when the collection has none.
    public static func rename(
        following: (rename: @Sendable () async throws -> Void, restore: @Sendable () async throws -> Void)?,
        library: (@Sendable () async throws -> Void)?
    ) async -> CollectionPairOutcome {
        if let following {
            do { try await following.rename() } catch { return .failed(message(for: error)) }
        }
        guard let library else { return .done }
        do {
            try await library()
            return .done
        } catch {
            guard let following else { return .failed(message(for: error)) }
            do {
                try await following.restore()
                return .failed(message(for: error))
            } catch {
                return .failed(CollectionNamesWords.renamedOnlyInFollowing)
            }
        }
    }

    /// Deletes the Following part, then the Library part. Items stay in the Library and shows stay followed.
    public static func delete(
        following: (@Sendable () async throws -> Void)?,
        library: (@Sendable () async throws -> Void)?
    ) async -> CollectionPairOutcome {
        if let following {
            do { try await following() } catch { return .failed(message(for: error)) }
        }
        guard let library else { return .done }
        do {
            try await library()
            return .done
        } catch {
            return .failed(following == nil ? message(for: error) : CollectionNamesWords.deletedOnlyInFollowing)
        }
    }

    private static func message(for error: Error) -> String {
        (error as? CollectionPairRefusal)?.message ?? ItemCollectionEditing.Wording.saveFailed
    }
}

/// Every new string the joined collections show (#4343). Counts use the singular for 1.
public enum CollectionNamesWords {
    public static let inYourLibrary = "In your Library"
    public static let renamesBothParts = "Renames it in your Library and in Following."
    public static let renameWithoutCommaToAddShows = "Rename it without a comma or slash to add shows"
    public static let renameShorterToAddShows = "Rename it to \(FollowListName.maxLength) characters or fewer to add shows"
    public static let noCollectionsFooter = "You have no collections yet. Make one to group the shows you follow."
    public static let renamedOnlyInFollowing = "Renamed in Following, but not in your Library. Try again in the Library."
    public static let deletedOnlyInFollowing = "Deleted in Following, but not in your Library. Try again in the Library."

    /// "In Following · 3 shows", "In Following · 1 show", "In Following · No shows yet".
    public static func inFollowing(showCount: Int) -> String {
        "In Following · " + (showCount == 0 ? "No shows yet" : FollowListWords.showCount(showCount))
    }

    /// "In your Library · 12 saved", "In your Library · Nothing saved yet".
    public static func inLibrary(savedCount: Int) -> String {
        "In your Library · " + (savedCount == 0 ? "Nothing saved yet" : "\(savedCount) saved")
    }

    /// VoiceOver for the link row on Following: "HIST 210 in your Library, 12 saved. Opens the Library."
    public static func libraryLinkAccessibilityLabel(name: String, savedCount: Int) -> String {
        let count = savedCount == 0 ? "nothing saved yet" : "\(savedCount) saved"
        return "\(name) in your Library, \(count). Opens the Library."
    }

    /// VoiceOver for the link row on the collection screen: "HIST 210 in Following, 1 show. Opens Following."
    public static func followingLinkAccessibilityLabel(name: String, showCount: Int) -> String {
        let count = showCount == 0 ? "no shows yet" : FollowListWords.showCount(showCount)
        return "\(name) in Following, \(count). Opens Following."
    }

    /// VoiceOver for a show-sheet row: "HIST 210, in this collection, also in your Library".
    public static func showSheetRowAccessibilityLabel(name: String, isMember: Bool, alsoInLibrary: Bool) -> String {
        name + (isMember ? ", in this collection" : ", not in this collection") + (alsoInLibrary ? ", also in your Library" : "")
    }

    /// VoiceOver for a Following-only row in an Add to Collection sheet: "HIST 210, in Following, 3 shows".
    public static func followingOnlyRowAccessibilityLabel(name: String, showCount: Int) -> String {
        "\(name), in Following, " + (showCount == 0 ? "no shows yet" : FollowListWords.showCount(showCount))
    }

    /// The Following screen's delete body: "Its shows stay followed.", and with a Library part also that the Library stays.
    public static func followingDeleteBody(alsoInLibrary: Bool) -> String {
        alsoInLibrary ? "Its shows stay followed, and everything in your Library stays." : FollowListWords.deleteMessage
    }
}
