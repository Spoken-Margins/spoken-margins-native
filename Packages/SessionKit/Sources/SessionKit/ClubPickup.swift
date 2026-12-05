import Foundation

/// One fetched club post, handed to the app's importer. `record` is the club's record as it stands now.
public struct ClubIncomingPost: Equatable, Sendable {
    public let record: ClubRecord
    /// The post's number in the club.
    public let seq: Int
    /// The `.spokenmargins` packet's exact bytes, as the member posted it.
    public let packet: Data

    public init(record: ClubRecord, seq: Int, packet: Data) {
        self.record = record
        self.seq = seq
        self.packet = packet
    }
}

/// What the importer did with one club post.
public enum ClubImportOutcome: Equatable, Sendable {
    /// It is in the Library. Imports are idempotent by digest (#468), so a packet fetched again comes back as the same
    /// layer with `newMarginCount` 0.
    case imported(ClubImported)
    /// Left out, with a Diagnostics reason. The cursor moves past it.
    case dropped(ClubDropReason)
    /// It is on a book this Library doesn't have yet (a file the listener supplies). The cursor moves past it and the
    /// post waits on the record, fetched again until the listener adds their copy.
    case waitingForItem
    /// Not now: the app is leaving the front or the store went away. The check stops and the cursor stays before this
    /// post, so the next check fetches it again.
    case notNow
}

public struct ClubImported: Equatable, Sendable {
    /// The layer the post became or merged into, when this club owns it. Nil when the same packet is already in a
    /// layer another club owns, and stays there: it counts once, there (Design, "Friend rows").
    public let layerId: String?
    public let packageDigest: String
    public let itemId: String
    /// The poster's club sender id, or nil.
    public let senderId: String?
    /// The name the poster typed, as the packet carries it, or nil.
    public let senderLabel: String?
    /// How many Margins this import added that the listener hasn't heard. 0 for a packet already in.
    public let newMarginCount: Int
    /// The packet carries this phone's own club sender id: one of the listener's own posts, met again after Leave and
    /// joining again. Nothing is imported; the post is recorded as theirs.
    public let isOwn: Bool

    public init(
        layerId: String?, packageDigest: String, itemId: String, senderId: String?, senderLabel: String?,
        newMarginCount: Int, isOwn: Bool = false
    ) {
        self.isOwn = isOwn
        self.layerId = layerId
        self.packageDigest = packageDigest
        self.itemId = itemId
        self.senderId = senderId
        self.senderLabel = senderLabel
        self.newMarginCount = newMarginCount
    }
}

/// Why a club post was left out. `code` is the Diagnostics reason, which holds no content and no club id.
public enum ClubDropReason: String, Equatable, Hashable, Sendable, CaseIterable {
    /// The post didn't open with the club's key, or the box answered 404 for a post it listed.
    case unopenable = "unopenable"
    /// The packet isn't one this build can import.
    case unreadable = "unreadable"
    /// It would need the review sheet: a Listening Map.
    case needsReview = "needs_review"
    /// The importer turned it down for a reason of its own.
    case rejected = "rejected"

    public var code: String { rawValue }

    /// The Diagnostics line: `club.dropped reason=<code>`.
    public var diagnosticsLine: String { "club.dropped reason=\(code)" }
}

/// The app's side of a club check: it places each packet quietly (no arrival screen, nothing plays). Called off the
/// main actor.
public protocol ClubImporting: Sendable {
    func importPost(_ post: ClubIncomingPost) async -> ClubImportOutcome
}

/// The pure part of a club import: which layers it may merge into, and which layer the club then owns.
public enum ClubImportPlacement {
    /// Where a post's item comes from when the Library has no match.
    public enum ItemSource: Equatable, Sendable {
        /// The listener already has the matching Library item.
        case existing(itemId: String)
        /// The packet carries the text: install it, so the item arrives in the Library with the post.
        case embeddedText
        /// The item would have to be fetched (an episode, an article). A club post arrives in the background, and a
        /// publisher's page is fetched only on a listener's action, so the post waits until the listener adds the item.
        case waitForListenersCopy
    }

    /// The item a club post lands on. Without this the importer committed a layer with no item, then dropped the post
    /// as rejected, leaving the layer behind (#5827).
    public static func itemSource(
        matchingItemId: String?, transportKind: SharedItemTransportKind, itemType: SharedItemType
    ) -> ItemSource {
        switch PackageImportPolicy.itemSource(
            matchingItemId: matchingItemId, transportKind: transportKind, itemType: itemType
        ) {
        case .existing(let itemId): return .existing(itemId: itemId)
        case .embeddedText: return .embeddedText
        case .acquirePodcast, .acquireArticle: return .waitForListenersCopy
        }
    }

    /// A post merges only into layers this club owns.
    public static func scope(for record: ClubRecord) -> ImportedMarginResends.MergeScope {
        .club(ownedLayerIds: record.ownedLayerIds)
    }

    /// A direct import merges into no layer any club owns.
    public static func directScope(clubs: [ClubRecord]) -> ImportedMarginResends.MergeScope {
        .direct(clubOwnedLayerIds: clubs.reduce(into: Set<String>()) { $0.formUnion($1.ownedLayerIds) })
    }

    /// The layer the club owns after a commit named `layerId`, whose packet digest is `layerDigest`. A layer made from
    /// this packet (new, or a deleted one repaired in place) goes by ``claimedLayerId(_:record:otherClubs:)``. A layer
    /// from another packet means every Margin in the post is already held there (the sender shared it directly, or
    /// posted it to another club): it stays there and counts once, there (Design, "Friend rows"), so the club takes it
    /// only when it is already the club's.
    public static func claimedLayerId(
        committed layerId: String, layerDigest: String?, packetDigest: String, record: ClubRecord, otherClubs: [ClubRecord]
    ) -> String? {
        guard layerDigest == packetDigest else { return record.ownedLayerIds.contains(layerId) ? layerId : nil }
        return claimedLayerId(.duplicate(existingLayerId: layerId), record: record, otherClubs: otherClubs)
    }

    /// The layer the club owns after the import: a new layer, or one already in the Library that holds the same
    /// packet. The digest covers the packet's id, its creation time and its per-club sender id, so the same digest is
    /// the same club post: one this phone fetched before it left and joined again (Leave keeps the Margins), which the
    /// club takes back from the friend rows. Only a layer another club owns stays where it is (`otherClubs`), so no
    /// layer is ever in two clubs.
    public static func claimedLayerId(
        _ disposition: ImportedCommentaryImportDisposition, record: ClubRecord, otherClubs: [ClubRecord]
    ) -> String? {
        switch disposition {
        case .imported(let layerId, _):
            return layerId
        case .duplicate(let existing):
            if record.ownedLayerIds.contains(existing) { return existing }
            let ownedElsewhere = otherClubs.contains { $0.clubId != record.clubId && $0.ownedLayerIds.contains(existing) }
            return ownedElsewhere ? nil : existing
        }
    }
}

/// How far a check has got in one club: "Getting the club's Margins · 4 of 9".
public struct ClubCheckProgress: Equatable, Sendable {
    public let clubId: String
    public let done: Int
    public let total: Int

    public init(clubId: String, done: Int, total: Int) {
        self.clubId = clubId
        self.done = done
        self.total = total
    }
}

public struct ClubCheckResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// The check ran (it may have found nothing, or stopped partway: see `stoppedBy` and `interrupted`).
        case checked
        /// A check started less than two minutes ago.
        case throttled
        /// A check is running now.
        case alreadyRunning
        /// The store couldn't be opened. Nothing was read.
        case storeUnavailable
        /// No club consent, the Terms aren't agreed, or clubs are switched off: nothing was sent.
        case notAllowed
    }

    public var status: Status
    /// Margins that arrived in this check, per club id, counting only ones the listener hasn't heard.
    public var newMarginsByClub: [String: Int] = [:]
    public var droppedCount = 0
    /// Posts on a book this Library doesn't have yet, kept for a later check.
    public var waitingCount = 0
    /// Posts that didn't open, passed over.
    public var skippedCount = 0
    /// Clubs the server said have ended (`410`) in this check.
    public var endedClubIds: [String] = []
    /// Set when the server couldn't be reached, was busy or switched clubs off, which stops the check.
    public var stoppedBy: ClubClient.Failure?
    /// The check stopped because the app left the front (the task was cancelled) or the importer said not now.
    public var interrupted = false

    public init(status: Status) {
        self.status = status
    }
}

/// Reads every club this phone is in (#1799, Design "Around it", "Checks"). The app calls ``check(_:only:progress:)``
/// when it comes to the front, on Following's pull-to-refresh, and on the club screen's pull. It never runs in the
/// background: the app cancels the task when it leaves the front, and the check stops with each cursor where the last
/// finished import left it.
///
/// - Nothing is sent unless `isAllowed` says so (club consent, the Terms, the switch), checked at the start.
/// - At most every two minutes on coming to the front; a pull always checks.
/// - Each club once a check. New posts are listed, then fetched one at a time, so at most one packet is in memory.
/// - This phone's own posts are passed over by number.
/// - Each opened packet goes to the importer; the cursor and the post's entry are saved only after it answers.
/// - A post on a book this Library doesn't have yet waits on the record and is fetched again (``waitingRetry``) until
///   the listener adds their copy.
/// - A `410` marks the club ended, with the reason the phone can tell.
public actor ClubPickup {
    public enum Trigger: Equatable, Sendable {
        case becameActive
        case pullToRefresh
    }

    public static let throttle: TimeInterval = 2 * 60
    /// Coming to the front fetches a post waiting for its book again at most this often; a pull always does. Each try
    /// downloads the packet again, so a book the listener never adds costs at most four downloads a day.
    public static let waitingRetry: TimeInterval = 6 * 60 * 60

    private let client: ClubClient
    private let store: @Sendable () async throws -> any ClubStoring
    private let importer: any ClubImporting
    private let isAllowed: @Sendable () async -> Bool
    private let now: @Sendable () -> Date
    private let diagnostics: @Sendable (String) -> Void
    private var lastCheckStarted: Date?
    private var running = false

    /// `store` is awaited at the start of each check, so the app can hand it over only once its database is open.
    /// `diagnostics` gets one line per drop, with no content and no club id.
    public init(
        client: ClubClient,
        store: @escaping @Sendable () async throws -> any ClubStoring,
        importer: any ClubImporting,
        isAllowed: @escaping @Sendable () async -> Bool,
        now: @escaping @Sendable () -> Date = { Date() },
        diagnostics: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.client = client
        self.store = store
        self.importer = importer
        self.isAllowed = isAllowed
        self.now = now
        self.diagnostics = diagnostics
    }

    /// `only` limits the check to one club (the club screen's pull, or the first read after joining). `progress` is
    /// called with each post dealt with.
    public func check(
        _ trigger: Trigger = .becameActive,
        only clubId: String? = nil,
        progress: @escaping @Sendable (ClubCheckProgress) -> Void = { _ in }
    ) async -> ClubCheckResult {
        guard !running else { return ClubCheckResult(status: .alreadyRunning) }
        let started = now()
        if trigger == .becameActive, clubId == nil, let last = lastCheckStarted,
           started.timeIntervalSince(last) < Self.throttle, started >= last {
            return ClubCheckResult(status: .throttled)
        }
        running = true
        defer { running = false }
        guard await isAllowed() else { return ClubCheckResult(status: .notAllowed) }

        let store: any ClubStoring
        let records: [ClubRecord]
        do {
            store = try await self.store()
            records = try store.loadClubs()
        } catch {
            return ClubCheckResult(status: .storeUnavailable)
        }
        if clubId == nil { lastCheckStarted = started }
        var result = ClubCheckResult(status: .checked)
        let due = records
            .filter { $0.isOpenForChecks && (clubId == nil || $0.clubId == clubId) }
            .sorted { ($0.lastChecked ?? .distantPast, $0.clubId) < ($1.lastChecked ?? .distantPast, $1.clubId) }

        clubs: for listedRecord in due {
            if Task.isCancelled { result.interrupted = true; break }
            // Read again: a post made while this check worked through an earlier club adds its number to the own list.
            let record = (try? store.loadClubs())?.first { $0.clubId == listedRecord.clubId } ?? listedRecord
            guard let invite = record.invite else { continue }
            let listed: [Int]
            do {
                listed = try await client.listNew(for: invite, after: ClubClient.Cursor(lastPost: record.cursor))
            } catch {
                switch disposition(of: error) {
                case .stopCheck(let failure): result.stoppedBy = failure; break clubs
                case .interrupted: result.interrupted = true; break clubs
                case .ended:
                    markEnded(record, in: store, at: started, into: &result)
                    continue clubs
                case .nextClub:
                    _ = try? store.updateClub(id: record.clubId) { $0.lastChecked = started }
                    continue clubs
                }
            }
            let own = Set(record.ownPostNumbers)
            let fresh = listed.filter { !own.contains($0) }
            // Posts waiting for their book, after the new ones: a pull fetches each again, coming to the front only
            // once it has waited `waitingRetry`.
            let retries = record.waitingPosts
                .filter { trigger == .pullToRefresh || started.timeIntervalSince($0.lastTried) >= Self.waitingRetry }
                .map(\.seq)
                .filter { !fresh.contains($0) }
            let numbers = fresh + retries
            if let lastOwn = listed.filter(own.contains).max(), fresh.allSatisfy({ $0 > lastOwn }) {
                // Only this phone's posts lie before the first new one: move the cursor past them now.
                _ = try? store.updateClub(id: record.clubId) { $0.cursor = max($0.cursor, lastOwn) }
            }
            var done = 0
            progress(ClubCheckProgress(clubId: record.clubId, done: 0, total: numbers.count))
            var current = record
            for number in numbers {
                if Task.isCancelled { result.interrupted = true; break clubs }
                let packet: Data?
                do {
                    packet = try await client.fetchPost(number, of: invite)
                } catch {
                    switch disposition(of: error) {
                    case .stopCheck(let failure): result.stoppedBy = failure; break clubs
                    case .interrupted: result.interrupted = true; break clubs
                    case .ended:
                        markEnded(current, in: store, at: started, into: &result)
                        continue clubs
                    case .nextClub: continue clubs
                    }
                }
                defer {
                    done += 1
                    progress(ClubCheckProgress(clubId: record.clubId, done: done, total: numbers.count))
                }
                guard let packet else {
                    diagnostics(ClubDropReason.unopenable.diagnosticsLine)
                    result.skippedCount += 1
                    guard let saved = save(number, .done(nil), for: current.clubId, own: own, in: store) else { continue clubs }
                    current = saved
                    continue
                }
                // Leaving the front between the fetch and the import: nothing is imported and the cursor stays.
                if Task.isCancelled { result.interrupted = true; break clubs }
                switch await importer.importPost(ClubIncomingPost(record: current, seq: number, packet: packet)) {
                case .notNow:
                    result.interrupted = true
                    break clubs
                case .dropped(let reason):
                    diagnostics(reason.diagnosticsLine)
                    result.droppedCount += 1
                    guard let saved = save(number, .done(nil), for: current.clubId, own: own, in: store) else { continue clubs }
                    current = saved
                case .waitingForItem:
                    result.waitingCount += 1
                    guard let saved = save(number, .waiting(since: now()), for: current.clubId, own: own, in: store) else {
                        continue clubs
                    }
                    current = saved
                case .imported(let imported):
                    let post = ClubRecord.Post(
                        seq: number, packageDigest: imported.packageDigest, layerId: imported.isOwn ? nil : imported.layerId,
                        senderId: imported.senderId, senderLabel: imported.senderLabel, itemId: imported.itemId,
                        receivedAt: now(), isOwn: imported.isOwn
                    )
                    guard let saved = save(number, .done(post), for: current.clubId, own: own, in: store) else { continue clubs }
                    current = saved
                    if imported.newMarginCount > 0 {
                        result.newMarginsByClub[record.clubId, default: 0] += imported.newMarginCount
                    }
                }
            }
            _ = try? store.updateClub(id: record.clubId) { $0.lastChecked = started }
        }
        return result
    }

    // MARK: Steps

    private enum Disposition {
        case stopCheck(ClubClient.Failure)
        case interrupted
        case ended
        case nextClub
    }

    private func disposition(of error: Error) -> Disposition {
        if error is CancellationError { return .interrupted }
        guard let failure = error as? ClubClient.Failure else { return .nextClub }
        switch failure {
        case .gone: return .ended
        case .offline, .serverProblem, .disabled: return .stopCheck(failure)
        case .notFound, .clubFull, .tooLarge, .unexpected, .incompleteOrDamaged: return .nextClub
        }
    }

    private enum Settled {
        /// Dealt with: imported (with its entry) or left out (nil).
        case done(ClubRecord.Post?)
        /// Waiting for its book, tried at this time.
        case waiting(since: Date)
    }

    /// Saves the cursor (and the post, or its place in the waiting list) after the importer has answered, moving the
    /// cursor past any of this phone's own posts that follow. A waiting post fetched again leaves the list unless it is
    /// still waiting. Nil when the record is gone or the store failed, which ends this club for this check with the
    /// cursor where it was.
    private func save(
        _ number: Int, _ settled: Settled, for clubId: String, own: Set<Int>, in store: any ClubStoring
    ) -> ClubRecord? {
        try? store.updateClub(id: clubId) { record in
            let firstSeen = record.waitingPosts.first { $0.seq == number }?.seenAt
            record.waitingPosts.removeAll { $0.seq == number }
            switch settled {
            case .done(let post):
                if let post { record = record.adding(post) }
            case .waiting(let date):
                record.waitingPosts.append(ClubRecord.WaitingPost(seq: number, lastTried: date, firstSeen: firstSeen ?? date))
                record.waitingPosts.sort { $0.seq < $1.seq }
            }
            var cursor = max(record.cursor, number)
            while own.contains(cursor + 1) { cursor += 1 }
            record.cursor = cursor
        }
    }

    private func markEnded(_ record: ClubRecord, in store: any ClubStoring, at date: Date, into result: inout ClubCheckResult) {
        _ = try? store.updateClub(id: record.clubId) { current in
            if current.endedReason == nil { current.endedReason = ClubRecord.endedReason(for: current, at: date) }
            current.lastChecked = date
        }
        result.endedClubIds.append(record.clubId)
    }
}
