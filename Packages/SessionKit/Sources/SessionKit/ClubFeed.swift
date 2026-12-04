import Foundation

/// The pure part of the club screens (#1799, Design "Screens"): the Following row's faces and second line, the club
/// screen's threads, how many of the listener's Margins wait to be posted ("N"), which items the Post sheet ticks, and
/// which one button is pinned. The app hands in what it read from the store; nothing here touches it.
public enum ClubFeed {
    /// One person on the club's avatar or faces line.
    public struct Face: Equatable, Hashable, Sendable {
        public enum Tone: String, Equatable, Hashable, Sendable, CaseIterable {
            case plum, ochre, slate
            /// Only ever the listener.
            case you
        }

        /// The grouping key: the sender id, else the folded name, else "" for "A friend".
        public let key: String
        public let name: String
        /// One letter, or "?" for a sender with no usable name. Identity is the letter, never the colour alone.
        public let initial: String
        public let tone: Tone

        /// The listener, on an empty club's avatar.
        public static let you = Face(key: "you", name: ClubWords.you, initial: "", tone: .you)
    }

    /// One of the listener's own Margins, as the Post rules see it.
    public struct OwnMargin: Equatable, Hashable, Sendable {
        public let marginId: String
        public let itemId: String
        public let createdAt: Date
        /// Share can send its item (`MarginPlacePresentation.offersShare`; never the welcome item).
        public let canShare: Bool
        /// The packets this Margin went out in (its `sharedAs` digests), so a post found again after Leave and joining
        /// again still counts it as posted.
        public let sharedDigests: Set<String>

        public init(marginId: String, itemId: String, createdAt: Date, canShare: Bool, sharedDigests: Set<String> = []) {
            self.marginId = marginId
            self.itemId = itemId
            self.createdAt = createdAt
            self.canShare = canShare
            self.sharedDigests = sharedDigests
        }
    }

    /// What the club screen can say about the server right now.
    public enum Connection: Equatable, Sendable {
        case ok
        /// The last check gave `.offline`.
        case offline
        /// `429` or another `5xx`.
        case unreachable
        /// `503 disabled`, or the switch is off after a fresh config fetch.
        case paused
        /// The owner switched clubs off for this build.
        case buildTooOld
        /// Clubs need the listener's OK again (a disclosure bump). No request is made until then.
        case needsConsent
    }

    /// The one pinned button (Design, "Pinned bar").
    public enum PinnedAction: Equatable, Sendable {
        /// "Post N new Margins". Disabled, as a secondary capsule, while offline.
        case postNew(count: Int, enabled: Bool)
        /// "Post your Margins": an empty club, and the listener has Margins to post.
        case postYours(enabled: Bool)
        case invite
        /// Ended: "Start a new club".
        case startNew
        /// "This club is full" (disabled) over "Start a new club".
        case full
        /// Paused or too old: no button.
        case none
    }

    // MARK: Faces

    /// The newest distinct posters, newest first, up to `limit`, leaving out hidden senders and the listener's own
    /// posts. Each keeps one tone, picked from their key.
    public static func faces(of record: ClubRecord, hidden: HiddenSenders, limit: Int = 3) -> [Face] {
        var seen = Set<String>()
        var faces: [Face] = []
        for post in record.shownPosts.reversed() where !post.isOwn && !hidden.isHidden(post.senderId) {
            let face = face(senderId: post.senderId, label: post.senderLabel)
            guard seen.insert(face.key).inserted else { continue }
            faces.append(face)
            if faces.count == limit { break }
        }
        // As in ``people(of:hidden:)``: a post waiting for its book has a sender this phone can't name yet.
        if faces.isEmpty, !record.waitingPosts.isEmpty { faces.append(face(senderId: nil, label: nil)) }
        return faces
    }

    /// Everyone the club screen's header names: the creator, then each poster in the order they first posted, hidden
    /// senders left out. The listener is added by ``peopleLine(_:)``.
    public static func people(of record: ClubRecord, hidden: HiddenSenders) -> [Face] {
        var seen = Set<String>()
        var people: [Face] = []
        var creatorName: String?
        if record.role == .joined, let creator = FriendName.usable(record.creatorLabel) {
            let face = face(senderId: nil, label: creator)
            creatorName = nameKey(face.name)
            seen.insert(face.key)
            people.append(face)
        }
        for post in record.shownPosts where !post.isOwn && !hidden.isHidden(post.senderId) {
            let face = face(senderId: post.senderId, label: post.senderLabel)
            // A creator named on the header who then posts under the same name is one person.
            if let creatorName, FriendName.usable(post.senderLabel) != nil, nameKey(face.name) == creatorName { continue }
            guard seen.insert(face.key).inserted else { continue }
            people.append(face)
        }
        // A post waiting for its book still has a sender, sealed in a packet this phone can't import yet: with nobody
        // else to name, say a friend posted, never "Just you so far".
        if people.isEmpty, !record.waitingPosts.isEmpty {
            people.append(face(senderId: nil, label: nil))
        }
        return people
    }

    /// "Ana, Ben, Sam and you", "Ana and you", or "Just you so far".
    public static func peopleLine(_ people: [Face]) -> String {
        let names = people.map(\.name)
        guard !names.isEmpty else { return ClubWords.justYou }
        return (names + ["you"]).dropLast().joined(separator: ", ") + " and you"
    }

    public static func face(senderId: String?, label: String?) -> Face {
        let name = FriendName.usable(label).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let key = SenderID.valid(senderId) ?? name.map(nameKey) ?? ""
        let initial = name.flatMap { $0.first.map { String($0).uppercased() } } ?? "?"
        return Face(key: key, name: name ?? FollowingFriends.unnamedFriendName, initial: initial, tone: tone(for: key))
    }

    /// A fixed tone per person, from their key: plum, ochre or slate. Never `.you`.
    public static func tone(for key: String) -> Face.Tone {
        // FNV-1a, so the tone is the same on every launch (Swift's `hashValue` is seeded per process).
        var hash: UInt32 = 2_166_136_261
        for byte in key.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return [Face.Tone.plum, .ochre, .slate][Int(hash % 3)]
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: The Following row

    /// The row's second line (Design, "Following row", Line 2).
    /// - `newCount`: the club's unheard Margins.
    /// - `newSenders`: the names behind them, newest first; `newestTitle` the item of the newest.
    /// - `lastTitle`: the item of the newest post when nothing is new.
    public static func rowSubtitle(
        record: ClubRecord, newCount: Int, newSenders: [String], newestTitle: String?, lastTitle: String?,
        now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        if newCount > 0, let newestTitle {
            let who = namesLine(newSenders)
            return who.isEmpty ? newestTitle : "\(who) · \(newestTitle)"
        }
        // A post waiting for its book still counts: only a club with none at all is "Just you so far". When the newest
        // post is one waiting for its book, its title is sealed in it, so the line names no title rather than an older one.
        guard let last = record.lastAnyPostAt else { return ClubWords.justYou }
        let date = dateWords(last, now: now, calendar: calendar, locale: locale)
        guard let lastTitle, record.lastPostAt == last else { return "Last post \(date)" }
        return "Last post \(date) · \(lastTitle)"
    }

    /// "Ana", "Ana and Ben", "Ana, Ben and 2 others".
    public static func namesLine(_ names: [String]) -> String {
        var seen = Set<String>()
        let distinct = names.filter { seen.insert(nameKey($0)).inserted }
        switch distinct.count {
        case 0: return ""
        case 1: return distinct[0]
        case 2: return "\(distinct[0]) and \(distinct[1])"
        default:
            let others = distinct.count - 2
            return "\(distinct[0]), \(distinct[1]) and \(others) \(others == 1 ? "other" : "others")"
        }
    }

    /// "today", "yesterday", a weekday within a week, then "2 Sep" (the Following rows' format).
    public static func dateWords(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        formatter.setLocalizedDateFormatFromTemplate(days >= 0 && days < 7 ? "EEEE" : "dMMM")
        return formatter.string(from: date)
    }

    /// When the row sorts: the newest post received, made or waiting for its book, else the start or join date.
    public static func sortDate(of record: ClubRecord) -> Date { record.lastAnyPostAt ?? record.joinedAt }

    // MARK: Threads

    /// The club's items, newest post first, each with the shown posts on it.
    public static func itemsInOrder(of record: ClubRecord) -> [(itemId: String, posts: [ClubRecord.Post])] {
        let grouped = Dictionary(grouping: record.shownPosts, by: \.itemId)
        return grouped
            .map { (itemId: $0.key, posts: $0.value.sorted { $0.seq < $1.seq }) }
            .sorted { ($0.posts.last?.seq ?? 0) > ($1.posts.last?.seq ?? 0) }
    }

    // MARK: Posting

    /// "N": the listener's Margins not yet posted here that are on one of the club's items, or made since joining or
    /// starting it. Margins on items Share can't send never count.
    public static func postable(_ own: [OwnMargin], in record: ClubRecord) -> [OwnMargin] {
        let items = record.itemIds
        return own.filter { margin in
            margin.canShare && !record.hasPosted(margin)
                && (items.contains(margin.itemId) || margin.createdAt >= record.joinedAt)
        }
    }

    /// Every one of the listener's Margins the Post sheet may offer: shareable and not posted here yet.
    public static func offerable(_ own: [OwnMargin], in record: ClubRecord) -> [OwnMargin] {
        return own.filter { $0.canShare && !record.hasPosted($0) }
    }

    /// The items the Post sheet ticks: those holding N's Margins, and in a club with no posts (none waiting either),
    /// the item of the listener's newest offerable Margin too.
    public static func tickedItemIds(_ own: [OwnMargin], in record: ClubRecord) -> Set<String> {
        var ticked = Set(postable(own, in: record).map(\.itemId))
        if !record.hasAnyPost, let newest = offerable(own, in: record).max(by: { $0.createdAt < $1.createdAt }) {
            ticked.insert(newest.itemId)
        }
        return ticked
    }

    /// The one pinned button, in the Design's order.
    public static func pinnedAction(record: ClubRecord, postableCount: Int, hasOfferable: Bool, connection: Connection) -> PinnedAction {
        if record.hasEnded { return .startNew }
        switch connection {
        case .paused, .buildTooOld, .needsConsent: return .none
        case .ok, .offline, .unreachable: break
        }
        if record.isFull { return .full }
        let enabled = connection != .offline
        if postableCount > 0 { return .postNew(count: postableCount, enabled: enabled) }
        if !record.hasAnyPost, hasOfferable { return .postYours(enabled: enabled) }
        return .invite
    }

    /// The connection a check's failure leaves the screen showing.
    public static func connection(after failure: ClubClient.Failure?) -> Connection {
        switch failure {
        case nil: .ok
        case .offline: .offline
        case .disabled: .paused
        case .serverProblem, .unexpected: .unreachable
        case .notFound, .gone, .clubFull, .tooLarge, .incompleteOrDamaged: .ok
        }
    }
}
