import Foundation

/// What a member's phone keeps for one book club (#1799, Design on the issue, `docs/design/club-mailbox.md`). Its own
/// record kind, `club`, with no item_id, as `reply_box` is: no table or index changes, schema 5 stays, an older build
/// never queries the kind, and deleting an item never deletes one. It stays on this phone (never synced). `K` is kept
/// here, protected like the rest of the database: whoever has it is a member, so it never goes into a log or a
/// description.
public struct ClubRecord: Codable, Equatable, Identifiable, Sendable, CustomStringConvertible {
    public static let recordKind = "club"
    /// A club nobody posts to in its first 7 days is deleted by the server (`clubs.go`).
    public static let firstPostWindow: TimeInterval = 7 * 24 * 60 * 60
    /// A club with no post and no read for 90 days is deleted (owner, 2026-11-07).
    public static let idleLifetime: TimeInterval = 90 * 24 * 60 * 60

    public enum Role: String, Codable, Equatable, Sendable {
        case started
        case joined
    }

    /// Why the server said the club has ended (`410`). The server says only "ended"; the phone tells the three apart
    /// by what it saw, so the listener reads the likely reason (Design, "Ended").
    public enum EndedReason: String, Codable, Equatable, Sendable {
        /// Nobody posted in its first 7 days.
        case noFirstPost
        /// No post and no visit for 90 days.
        case idle
        /// Anything else: it was reported or taken down.
        case takenDown
    }

    /// One post this phone dealt with that became Margins in the Library: its number, the packet's digest and the
    /// layer it became. Posts that didn't open, or that the importer turned down, move the cursor and leave no entry.
    public struct Post: Codable, Equatable, Hashable, Sendable {
        public var seq: Int
        public var packageDigest: String
        /// The commentary layer the post landed in. Two posts that merged into one layer name the same id. Nil for
        /// this phone's own post, whose Margins are the listener's own.
        public var layerId: String?
        /// This phone's own Margins the post carried, by id. Empty for a friend's post.
        public var marginIds: [String]
        /// The poster's club sender id (one per club per phone), or nil from a packet that carried none.
        public var senderId: String?
        /// The name the poster typed, as the packet carries it.
        public var senderLabel: String?
        /// The item it landed on, in this Library.
        public var itemId: String
        public var receivedAt: Date
        /// This phone posted it.
        public var isOwn: Bool

        public init(
            seq: Int, packageDigest: String, layerId: String?, senderId: String?, senderLabel: String?, itemId: String,
            receivedAt: Date, isOwn: Bool = false, marginIds: [String] = []
        ) {
            self.seq = seq
            self.packageDigest = packageDigest
            self.layerId = layerId
            self.marginIds = marginIds
            self.senderId = senderId
            self.senderLabel = senderLabel
            self.itemId = itemId
            self.receivedAt = receivedAt
            self.isOwn = isOwn
        }

        private enum CodingKeys: String, CodingKey {
            case seq, packageDigest, layerId, marginIds, senderId, senderLabel, itemId, receivedAt, isOwn
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            seq = try container.decode(Int.self, forKey: .seq)
            packageDigest = try container.decode(String.self, forKey: .packageDigest)
            layerId = try container.decodeIfPresent(String.self, forKey: .layerId)
            marginIds = (try? container.decodeIfPresent([String].self, forKey: .marginIds)) ?? []
            senderId = try container.decodeIfPresent(String.self, forKey: .senderId)
            senderLabel = try container.decodeIfPresent(String.self, forKey: .senderLabel)
            itemId = try container.decode(String.self, forKey: .itemId)
            receivedAt = try container.decode(Date.self, forKey: .receivedAt)
            isOwn = (try? container.decodeIfPresent(Bool.self, forKey: .isOwn)) ?? false
        }
    }

    /// A post on a book this Library doesn't have yet (a file the listener supplies): the cursor moved past it, and a
    /// check fetches it again until the listener adds their copy and it imports (Join: "You'll hear everything posted
    /// so far").
    public struct WaitingPost: Codable, Equatable, Hashable, Sendable {
        public var seq: Int
        /// When a check last fetched it.
        public var lastTried: Date
        /// When a check first fetched it, which stands in for when it was posted: the post's own time is sealed in a
        /// packet this phone couldn't import yet. Nil in a record written before this field; `lastTried` stands in.
        public var firstSeen: Date?

        public init(seq: Int, lastTried: Date, firstSeen: Date? = nil) {
            self.seq = seq
            self.lastTried = lastTried
            self.firstSeen = firstSeen ?? lastTried
        }

        /// When this phone first saw the post.
        public var seenAt: Date { firstSeen ?? lastTried }
    }

    /// The club id, which is the record id.
    public var id: String { clubId }
    public var clubId: String
    /// `K` in base64url, no padding.
    public var key: String
    /// The name from the sealed header. Never sent in the clear.
    public var name: String
    public var creatorLabel: String?
    public var role: Role
    /// When this phone started or joined it.
    public var joinedAt: Date
    /// The number of the last post dealt with: imported, skipped, dropped, or this phone's own.
    public var cursor: Int
    /// Numbers the server gave this phone's own posts. A fetch passes over them.
    public var ownPostNumbers: [Int]
    public var posts: [Post]
    /// Posts this listener reported: hidden here at once.
    public var reportedPostNumbers: [Int]
    /// This listener's Margins posted here, by Margin id, so "Post N new Margins" never counts one twice.
    public var postedMarginIds: [String]
    public var muted: Bool
    /// Set once the server answered `410`. Nothing more is fetched or posted; the threads stay readable.
    public var endedReason: EndedReason?
    /// The server answered `409 club_full` to a post.
    public var isFull: Bool
    /// The last check of this club that finished.
    public var lastChecked: Date?
    /// Posts waiting for their book, oldest first.
    public var waitingPosts: [WaitingPost]

    public init(
        invite: ClubInvite, name: String, creatorLabel: String?, role: Role, joinedAt: Date, cursor: Int = 0,
        ownPostNumbers: [Int] = [], posts: [Post] = [], reportedPostNumbers: [Int] = [], postedMarginIds: [String] = [],
        muted: Bool = false, endedReason: EndedReason? = nil, isFull: Bool = false, lastChecked: Date? = nil,
        waitingPosts: [WaitingPost] = []
    ) {
        self.clubId = invite.id
        self.key = invite.key.fragment
        self.name = name
        self.creatorLabel = creatorLabel
        self.role = role
        self.joinedAt = joinedAt
        self.cursor = max(0, cursor)
        self.ownPostNumbers = ownPostNumbers
        self.posts = posts
        self.reportedPostNumbers = reportedPostNumbers
        self.postedMarginIds = postedMarginIds
        self.muted = muted
        self.endedReason = endedReason
        self.isFull = isFull
        self.lastChecked = lastChecked
        self.waitingPosts = waitingPosts
    }

    /// The invite, from `K`. Nil when the saved key is damaged, or is not this club's key.
    public var invite: ClubInvite? {
        guard let key = ClubInvite.Key(fragment: key) else { return nil }
        let invite = ClubInvite(key: key)
        return invite.id == clubId ? invite : nil
    }

    public var hasEnded: Bool { endedReason != nil }

    /// Whether a check may read this club: not ended, and its key still opens it.
    public var isOpenForChecks: Bool { !hasEnded && invite != nil }

    /// The sender-id group for this club on this phone (``SenderIDLedger``): one id per club per install, never the
    /// phone's share id, so a friend in two clubs can't link the two.
    public var senderGroup: String { Self.senderGroup(clubId: clubId) }

    public static func senderGroup(clubId: String) -> String { "club:\(clubId)" }

    /// Every layer a post here landed in: the layers this club owns. A direct import never merges into one, and a
    /// friend row leaves them out while the record exists.
    public var ownedLayerIds: Set<String> { Set(posts.compactMap(\.layerId)) }

    /// Items any post here is on.
    public var itemIds: Set<String> { Set(posts.map(\.itemId)) }

    /// The visible posts: reported ones are left out.
    public var shownPosts: [Post] {
        let reported = Set(reportedPostNumbers)
        return posts.filter { !reported.contains($0.seq) }
    }

    /// Whether the club screen leaves `layer` out: the post whose packet made it was reported. A post that only
    /// carried the same Margins again names the layer too, but reporting it hides nothing.
    public func hidesReported(_ layer: ImportedCommentaryLayer) -> Bool {
        let reported = Set(reportedPostNumbers)
        return posts.contains { reported.contains($0.seq) && $0.layerId == layer.id && $0.packageDigest == layer.packageDigest }
    }

    /// Whether this listener's Margin is already posted here: by id, or because it went out in a packet that is one of
    /// this phone's own posts (found again after Leave and joining again, when the ids were lost with the old record).
    public func hasPosted(_ margin: ClubFeed.OwnMargin) -> Bool {
        if postedMarginIds.contains(margin.marginId) { return true }
        guard !margin.sharedDigests.isEmpty else { return false }
        return posts.contains { $0.isOwn && margin.sharedDigests.contains($0.packageDigest) }
    }

    /// Whether anyone has posted here: a post received or made, or one still waiting for its book. Every "nobody has
    /// posted" reading (the empty club screen, "Just you so far", "Post your Margins", the "nobody posted" ending)
    /// asks this, never `posts.isEmpty`, so a friend's post on a book this Library lacks is never read as no post.
    public var hasAnyPost: Bool { !posts.isEmpty || !waitingPosts.isEmpty }

    /// The newest post received or made, or nil when there are none.
    public var lastPostAt: Date? { posts.map(\.receivedAt).max() }

    /// The newest post received, made, or first seen while waiting for its book; nil when there are none.
    public var lastAnyPostAt: Date? { (posts.map(\.receivedAt) + waitingPosts.map(\.seenAt)).max() }

    /// The phone's best reading of why the club ended, from what it saw: no post at all and past the first week is
    /// "nobody posted"; no post and no visit for 90 days is "idle"; anything else was taken down.
    public static func endedReason(for record: ClubRecord, at now: Date) -> EndedReason {
        if !record.hasAnyPost, now.timeIntervalSince(record.joinedAt) >= firstPostWindow { return .noFirstPost }
        let lastUse = [record.lastAnyPostAt, record.lastChecked, record.joinedAt].compactMap { $0 }.max() ?? record.joinedAt
        if now.timeIntervalSince(lastUse) >= idleLifetime { return .idle }
        return .takenDown
    }

    /// The record after a post came in or was made. A number already recorded changes nothing.
    public func adding(_ post: Post) -> ClubRecord {
        var copy = self
        if !copy.posts.contains(where: { $0.seq == post.seq }) {
            copy.posts.append(post)
            copy.posts.sort { $0.seq < $1.seq }
        }
        if post.isOwn, !copy.ownPostNumbers.contains(post.seq) { copy.ownPostNumbers.append(post.seq) }
        for id in post.marginIds where !copy.postedMarginIds.contains(id) { copy.postedMarginIds.append(id) }
        return copy
    }

    /// Never prints `K` or the name.
    public var description: String { "ClubRecord(clubId: \(clubId), …)" }

    // A record a later build wrote with fields this one doesn't know, or without the optional ones, still reads.
    private enum CodingKeys: String, CodingKey {
        case clubId, key, name, creatorLabel, role, joinedAt, cursor, ownPostNumbers, posts, reportedPostNumbers
        case postedMarginIds, muted, endedReason, isFull, lastChecked, waitingPosts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clubId = try container.decode(String.self, forKey: .clubId)
        key = try container.decode(String.self, forKey: .key)
        name = try container.decode(String.self, forKey: .name)
        creatorLabel = try container.decodeIfPresent(String.self, forKey: .creatorLabel)
        role = (try? container.decodeIfPresent(Role.self, forKey: .role)) ?? .joined
        joinedAt = try container.decode(Date.self, forKey: .joinedAt)
        cursor = max(0, try container.decodeIfPresent(Int.self, forKey: .cursor) ?? 0)
        ownPostNumbers = (try? container.decodeIfPresent([Int].self, forKey: .ownPostNumbers)) ?? []
        posts = (try? container.decodeIfPresent([LossyPost].self, forKey: .posts))?.compactMap(\.post) ?? []
        reportedPostNumbers = (try? container.decodeIfPresent([Int].self, forKey: .reportedPostNumbers)) ?? []
        postedMarginIds = (try? container.decodeIfPresent([String].self, forKey: .postedMarginIds)) ?? []
        muted = (try? container.decodeIfPresent(Bool.self, forKey: .muted)) ?? false
        endedReason = try? container.decodeIfPresent(EndedReason.self, forKey: .endedReason)
        isFull = (try? container.decodeIfPresent(Bool.self, forKey: .isFull)) ?? false
        lastChecked = try container.decodeIfPresent(Date.self, forKey: .lastChecked)
        waitingPosts = (try? container.decodeIfPresent([WaitingPost].self, forKey: .waitingPosts)) ?? []
    }

    private struct LossyPost: Decodable {
        let post: Post?
        init(from decoder: Decoder) throws { post = try? Post(from: decoder) }
    }
}

/// Where club records are kept. `SQLiteSessionStore` keeps them (SessionKitPersistence); tests may pass their own.
public protocol ClubStoring: Sendable {
    func loadClubs() throws -> [ClubRecord]
    func saveClub(_ record: ClubRecord) throws
    func deleteClub(id: String) throws
    /// Reads one record, changes it and saves it as one step. Nil when there is no such record.
    @discardableResult
    func updateClub(id: String, _ change: (inout ClubRecord) throws -> Void) throws -> ClubRecord?
}

/// An in-memory ``ClubStoring``, for previews and tests.
public final class InMemoryClubStore: ClubStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: ClubRecord] = [:]

    public init(_ records: [ClubRecord] = []) {
        for record in records { self.records[record.clubId] = record }
    }

    public func loadClubs() throws -> [ClubRecord] {
        lock.withLock { records.values.sorted { ($0.joinedAt, $0.clubId) < ($1.joinedAt, $1.clubId) } }
    }

    public func saveClub(_ record: ClubRecord) throws {
        lock.withLock { records[record.clubId] = record }
    }

    public func deleteClub(id: String) throws {
        _ = lock.withLock { records.removeValue(forKey: id) }
    }

    @discardableResult
    public func updateClub(id: String, _ change: (inout ClubRecord) throws -> Void) throws -> ClubRecord? {
        try lock.withLock {
            guard var record = records[id] else { return nil }
            try change(&record)
            records[id] = record
            return record
        }
    }
}
