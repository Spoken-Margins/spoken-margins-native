import Foundation

/// A revised draft of a document the listener imported from a file, and the draft it follows (#5523).
///
/// One record per later draft, kept in the `records` table under its own kind, with the new draft's id as both its id
/// and its `item_id`: deleting that item for good takes its link with it, and an older build, which reads every record
/// by a kind it knows, never sees one. Item rows are never edited. Draft numbers and the first draft are never stored:
/// `DraftChains` works them out from the `linked` links every time, so a draft taken out of the chain, or deleted for
/// good, renumbers the rest.
public struct DraftLink: Codable, Equatable, Sendable {
    public static let recordKind = "draft_link"

    public enum State: String, Codable, Sendable {
        /// The item is the next draft of `previousItemId`.
        case linked
        /// The item has the title of `previousItemId` but mostly new words: it was added as its own document and the
        /// listener is asked whether it is a draft ("New draft?").
        case asked
        /// The listener said it is its own document (Keep separate, or Make it a separate document).
        case separate
    }

    public enum DecidedBy: String, Codable, Sendable {
        case match
        case listener
    }

    /// Why an `asked` item was asked about (#6006). Nil reads as `sameTitle`, which every link before it was; an older
    /// build ignores the field.
    public enum AskReason: String, Codable, Sendable {
        case sameTitle
        /// Another name, but most of the words.
        case similarWords
    }

    public var itemId: String
    public var previousItemId: String
    public var state: State
    public var decidedBy: DecidedBy
    public var at: Date
    /// The drafts before `previousItemId`, newest first, as they were when the link was written. Only read when
    /// `previousItemId` has been deleted for good, so the chain still reaches the draft before it.
    public var earlierItemIds: [String]?
    public var reason: AskReason?

    public init(
        itemId: String, previousItemId: String, state: State, decidedBy: DecidedBy, at: Date = Date(),
        earlierItemIds: [String]? = nil, reason: AskReason? = nil
    ) {
        self.itemId = itemId
        self.previousItemId = previousItemId
        self.state = state
        self.decidedBy = decidedBy
        self.at = at
        self.earlierItemIds = earlierItemIds
        self.reason = reason
    }
}

/// The store side of draft links. SQLite and the in-memory store both keep them.
public protocol DraftLinkRepository {
    func saveDraftLink(_ link: DraftLink) throws
    func loadDraftLinks() throws -> [DraftLink]
}

/// What a chain needs to know about each item: its id, when it was added, and whether it is in Recently Deleted.
public struct DraftChainMember: Equatable, Sendable {
    public var id: String
    public var createdAt: Date?
    public var isDeleted: Bool

    public init(id: String, createdAt: Date?, isDeleted: Bool) {
        self.id = id
        self.createdAt = createdAt
        self.isDeleted = isDeleted
    }

    public init(_ item: some LibraryItemFields) {
        self.init(id: item.id, createdAt: item.createdAt, isDeleted: item.deletedAt != nil)
    }
}

/// One draft as the item screen and the Drafts sheet list it.
public struct DraftSummary: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var number: Int
    public var addedAt: Date?
    public var isDeleted: Bool

    public init(id: String, number: Int, addedAt: Date?, isDeleted: Bool) {
        self.id = id
        self.number = number
        self.addedAt = addedAt
        self.isDeleted = isDeleted
    }
}

/// Every document's drafts, worked out from the links and the items (Recently Deleted included). Pure.
///
/// A `linked` link makes its item a child of the draft it follows. The first draft of a document is the one with no
/// parent; a document's drafts are numbered 1, 2, 3 in the order they were added (by `createdAt`, then id), so two
/// drafts that ever follow one parent still get one order. A link whose draft was deleted for good falls back to the
/// draft before it (`earlierItemIds`), and to no parent when none of those is left either.
public struct DraftChains: Sendable {
    private var membersById: [String: DraftChainMember] = [:]
    private var parentById: [String: String] = [:]
    private var rootById: [String: String] = [:]
    private var draftsByRoot: [String: [DraftChainMember]] = [:]
    private var askedById: [String: String] = [:]

    public static let empty = DraftChains(links: [], members: [])

    public init(links: [DraftLink], members: [DraftChainMember]) {
        for member in members { membersById[member.id] = member }
        for link in links where membersById[link.itemId] != nil {
            switch link.state {
            case .linked:
                let parent = ([link.previousItemId] + (link.earlierItemIds ?? []))
                    .first { $0 != link.itemId && membersById[$0] != nil }
                if let parent { parentById[link.itemId] = parent }
            case .asked:
                if membersById[link.previousItemId] != nil { askedById[link.itemId] = link.previousItemId }
            case .separate:
                break
            }
        }
        for id in membersById.keys {
            var root = id
            var seen: Set<String> = [id]
            while let parent = parentById[root], seen.insert(parent).inserted { root = parent }
            rootById[id] = root
        }
        // Each document in chain order: a draft always after the one it follows, and two that follow one draft by when
        // they were added. Stored dates can tie to the second, so the chain, not the clock, decides the order.
        var childrenById: [String: [DraftChainMember]] = [:]
        for (child, parent) in parentById where rootById[child] == rootById[parent] {
            if let member = membersById[child] { childrenById[parent, default: []].append(member) }
        }
        for key in childrenById.keys {
            childrenById[key]?.sort { lhs, rhs in
                let (l, r) = (lhs.createdAt ?? .distantPast, rhs.createdAt ?? .distantPast)
                return l != r ? l < r : lhs.id < rhs.id
            }
        }
        for (id, root) in rootById where id == root {
            guard let member = membersById[id] else { continue }
            var ordered: [DraftChainMember] = []
            var queue = [member]
            var seen: Set<String> = []
            while !queue.isEmpty {
                let next = queue.removeFirst()
                guard seen.insert(next.id).inserted else { continue }
                ordered.append(next)
                queue.insert(contentsOf: childrenById[next.id] ?? [], at: 0)
            }
            draftsByRoot[root] = ordered
        }
    }

    public init(links: [DraftLink], items: [some LibraryItemFields]) {
        self.init(links: links, members: items.map(DraftChainMember.init))
    }

    /// The document's drafts, oldest first, Recently Deleted ones included. One entry for an item with no other draft.
    public func drafts(of itemId: String) -> [DraftSummary] {
        guard let root = rootById[itemId], let members = draftsByRoot[root] else { return [] }
        return members.enumerated().map {
            DraftSummary(id: $1.id, number: $0 + 1, addedAt: $1.createdAt, isDeleted: $1.isDeleted)
        }
    }

    /// "Draft 2": the item's number, or nil when its document has only the one draft.
    public func number(of itemId: String) -> Int? {
        let drafts = drafts(of: itemId)
        guard drafts.count > 1 else { return nil }
        return drafts.first { $0.id == itemId }?.number
    }

    /// The document's first draft.
    public func root(of itemId: String) -> String { rootById[itemId] ?? itemId }

    /// The draft this one follows, or nil for a first draft.
    public func previous(of itemId: String) -> String? { parentById[itemId] }

    /// True when a later draft of the same document is still in the Library: the Library lists only the newest one.
    public func isOlderDraft(_ itemId: String) -> Bool {
        let drafts = drafts(of: itemId)
        guard let mine = drafts.first(where: { $0.id == itemId }) else { return false }
        return drafts.contains { $0.number > mine.number && !$0.isDeleted }
    }

    /// The newest draft still in the Library, or the item itself when none is newer.
    public func newestLiveDraft(of itemId: String) -> String {
        drafts(of: itemId).last { !$0.isDeleted }?.id ?? itemId
    }

    /// True for the document's newest draft, Recently Deleted ones counted: the only draft a new one can follow.
    public func isNewestDraft(_ itemId: String) -> Bool {
        drafts(of: itemId).last?.id ?? itemId == itemId
    }

    /// The other document an `asked` item shares its title with, while the question is open.
    public func askedAbout(_ itemId: String) -> String? { askedById[itemId] }

    /// Every item that is a draft of a document with more than one, for a delete that moves them all together.
    public func allDraftIds(of itemId: String) -> [String] {
        let drafts = drafts(of: itemId)
        return drafts.count > 1 ? drafts.map(\.id) : [itemId]
    }
}

/// The edits "Keep separate" and "Make it a draft of…" write, worked out without the store. Pure.
public enum DraftLinkEdit {
    /// Takes `itemId` out of its document: its own link reads `separate`, and any draft that followed it now follows
    /// the draft before it. Deletes nothing. Returns every link to save.
    public static func separate(_ itemId: String, links: [DraftLink], at: Date = Date()) -> [DraftLink] {
        let byItem = Dictionary(links.map { ($0.itemId, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        var changed: [DraftLink] = []
        let own = byItem[itemId]
        let before = own?.state == .linked ? own?.previousItemId : nil
        if var own {
            own.state = .separate
            own.decidedBy = .listener
            own.at = at
            changed.append(own)
        }
        for var link in links where link.itemId != itemId && link.state == .linked && link.previousItemId == itemId {
            if let before {
                link.previousItemId = before
                link.earlierItemIds = own?.earlierItemIds
                link.decidedBy = .listener
                link.at = at
            } else {
                // The first draft's follower becomes the first draft of what is left.
                link.state = .separate
                link.decidedBy = .listener
                link.at = at
            }
            changed.append(link)
        }
        return changed
    }

    /// Makes `itemId` the next draft of `previousItemId`, as the listener chose (the question panel's "Add as draft",
    /// or "Make it a draft of…").
    public static func link(_ itemId: String, to previousItemId: String, links: [DraftLink], at: Date = Date()) -> DraftLink {
        let byItem = Dictionary(links.map { ($0.itemId, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        var earlier: [String] = []
        var cursor = byItem[previousItemId]
        var seen: Set<String> = [itemId, previousItemId]
        while let link = cursor, link.state == .linked, seen.insert(link.previousItemId).inserted {
            earlier.append(link.previousItemId)
            cursor = byItem[link.previousItemId]
        }
        return DraftLink(
            itemId: itemId, previousItemId: previousItemId, state: .linked, decidedBy: .listener, at: at,
            earlierItemIds: earlier.isEmpty ? nil : earlier)
    }
}
