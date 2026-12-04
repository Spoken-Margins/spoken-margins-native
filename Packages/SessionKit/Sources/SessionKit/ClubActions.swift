import Foundation

/// One item's share packet, ready to post to a club: the packet half of Share, with the club's sender id in it.
public struct ClubOutgoingPacket: Equatable, Sendable {
    public let itemId: String
    public let packageDigest: String
    /// The listener's own Margins it carries, by id, so they are marked posted once the server takes it.
    public let marginIds: [String]
    public let packet: Data

    public init(itemId: String, packageDigest: String, marginIds: [String], packet: Data) {
        self.itemId = itemId
        self.packageDigest = packageDigest
        self.marginIds = marginIds
        self.packet = packet
    }
}

public struct ClubPostResult: Equatable, Sendable {
    /// Items whose packet the server took, in the order they were posted.
    public var postedItemIds: [String] = []
    /// The failure that stopped the post, or nil when every packet went. Items after it were not sent.
    public var failure: ClubClient.Failure?
    /// Set when this phone couldn't make a packet, so nothing was sent: the sheet says that, not the server's words.
    public var notBuiltMessage: String?

    public init(postedItemIds: [String] = [], failure: ClubClient.Failure? = nil, notBuiltMessage: String? = nil) {
        self.postedItemIds = postedItemIds
        self.failure = failure
        self.notBuiltMessage = notBuiltMessage
    }

    /// A packet build that threw before anything was sent: its own sentence when it has one, never the generic
    /// "the server gave an answer" words.
    public static func notBuilt(_ error: Error) -> ClubPostResult {
        if let failure = error as? ClubClient.Failure { return ClubPostResult(failure: failure) }
        return ClubPostResult(notBuiltMessage: ClubWords.postNotBuilt(ListenerErrorText.message(for: error)))
    }

    /// What the Post sheet says when the post stopped, or nil when every packet went.
    public var message: String? { notBuiltMessage ?? failure?.message }
}

/// Starting, joining and posting (#1799, Design "Flow"). Each call is the listener's own tap, after club consent; the
/// caller checks consent first. A second tap while one is running sends nothing (Design "burst").
public actor ClubActions {
    public enum Failure: Error, Equatable, Sendable {
        case client(ClubClient.Failure)
        /// The name has no letter, or is too long for the sealed header.
        case badName
        /// A tap while the same action is running.
        case busy
        /// The record couldn't be saved.
        case store
    }

    private let client: ClubClient
    private let store: @Sendable () async throws -> any ClubStoring
    private let now: @Sendable () -> Date
    private var running: Set<String> = []

    public init(
        client: ClubClient,
        store: @escaping @Sendable () async throws -> any ClubStoring,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.client = client
        self.store = store
        self.now = now
    }

    /// Makes a club on the server and saves its record. The invite to send is `record.invite`.
    public func start(name: String, creatorLabel: String?, invite: ClubInvite = .random()) async throws(Failure) -> ClubRecord {
        guard ClubWords.isUsableClubName(name), let header = ClubHeader(name: name, creatorLabel: creatorLabel) else {
            throw .badName
        }
        guard running.insert("start").inserted else { throw .busy }
        defer { running.remove("start") }
        do {
            try await client.create(invite, header: header)
        } catch let failure as ClubClient.Failure {
            throw .client(failure)
        } catch {
            throw .client(.unexpected)
        }
        let record = ClubRecord(
            invite: invite, name: header.name, creatorLabel: header.creatorLabel, role: .started, joinedAt: now()
        )
        do {
            try await store().saveClub(record)
        } catch {
            throw .store
        }
        return record
    }

    /// Reads the club's sealed header and saves its record. A club this phone is already in comes back as it is,
    /// with nothing sent.
    public func join(_ invite: ClubInvite) async throws(Failure) -> ClubRecord {
        let store: any ClubStoring
        do {
            store = try await self.store()
            if let existing = try store.loadClubs().first(where: { $0.clubId == invite.id }) { return existing }
        } catch {
            throw .store
        }
        guard running.insert("join:\(invite.id)").inserted else { throw .busy }
        defer { running.remove("join:\(invite.id)") }
        let header: ClubHeader
        do {
            header = try await client.header(of: invite)
        } catch let failure as ClubClient.Failure {
            throw .client(failure)
        } catch {
            throw .client(.unexpected)
        }
        let record = ClubRecord(
            invite: invite, name: header.name, creatorLabel: header.creatorLabel, role: .joined, joinedAt: now()
        )
        do {
            try store.saveClub(record)
        } catch {
            throw .store
        }
        return record
    }

    /// Posts each packet in turn. A packet's Margins are marked posted, and its number kept as this phone's own, only
    /// after the server's `201`. The first failure stops the rest: a `410` marks the club ended, a full club is kept as
    /// full. A packet already posted (its digest is among this phone's posts) is not sent again. `progress` is called
    /// with each packet's number, from 1, as it is dealt with, for "Posting 1 of 2…".
    public func post(
        _ packets: [ClubOutgoingPacket], to clubId: String, progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async -> ClubPostResult {
        guard running.insert("post:\(clubId)").inserted else { return ClubPostResult(failure: nil) }
        defer { running.remove("post:\(clubId)") }
        let store: any ClubStoring
        let record: ClubRecord
        do {
            store = try await self.store()
            guard let found = try store.loadClubs().first(where: { $0.clubId == clubId }) else {
                return ClubPostResult(failure: .notFound)
            }
            record = found
        } catch {
            return ClubPostResult(failure: .unexpected)
        }
        guard let invite = record.invite else { return ClubPostResult(failure: .incompleteOrDamaged) }
        guard !record.hasEnded else { return ClubPostResult(failure: .gone) }
        var result = ClubPostResult()
        let alreadyPosted = Set(record.posts.filter(\.isOwn).map(\.packageDigest))
        for (index, packet) in packets.enumerated() {
            progress(index + 1)
            if alreadyPosted.contains(packet.packageDigest) {
                _ = try? store.updateClub(id: clubId) { current in
                    for id in packet.marginIds where !current.postedMarginIds.contains(id) { current.postedMarginIds.append(id) }
                }
                result.postedItemIds.append(packet.itemId)
                continue
            }
            if Task.isCancelled { result.failure = .offline; break }
            let number: Int
            do {
                number = try await client.post(packet.packet, to: invite)
            } catch {
                let failure = (error as? ClubClient.Failure) ?? (error is CancellationError ? .offline : .unexpected)
                result.failure = failure
                let date = now()
                _ = try? store.updateClub(id: clubId) { current in
                    switch failure {
                    case .gone:
                        if current.endedReason == nil { current.endedReason = ClubRecord.endedReason(for: current, at: date) }
                    case .clubFull: current.isFull = true
                    default: break
                    }
                }
                break
            }
            let post = ClubRecord.Post(
                seq: number, packageDigest: packet.packageDigest, layerId: nil, senderId: nil, senderLabel: nil,
                itemId: packet.itemId, receivedAt: now(), isOwn: true, marginIds: packet.marginIds
            )
            _ = try? store.updateClub(id: clubId) { $0 = $0.adding(post) }
            result.postedItemIds.append(packet.itemId)
        }
        return result
    }

    /// Leave, or Remove after an end: the record goes, and the Margins already imported stay in the Library, where
    /// friend rows pick them up again (Design, "Leave").
    public func leave(_ clubId: String) async throws(Failure) {
        do {
            try await store().deleteClub(id: clubId)
        } catch {
            throw .store
        }
    }

    public func setMuted(_ muted: Bool, clubId: String) async throws(Failure) {
        do {
            _ = try await store().updateClub(id: clubId) { $0.muted = muted }
        } catch {
            throw .store
        }
    }

    /// After a report went through: the post is hidden here at once.
    public func markReported(post number: Int, clubId: String) async throws(Failure) {
        do {
            _ = try await store().updateClub(id: clubId) { record in
                if !record.reportedPostNumbers.contains(number) { record.reportedPostNumbers.append(number) }
            }
        } catch {
            throw .store
        }
    }
}
