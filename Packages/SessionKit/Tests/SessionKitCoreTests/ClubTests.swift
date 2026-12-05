#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// The phone's side of a book club (#1799, Design on the issue, "Host tests" 1 to 9): the record on real SQLite, the
/// check that brings posts in, starting, joining and posting, the screen rules, links and sender ids. The server is
/// `FakeClubServer` (ClubClientTests), which follows the design note's table.
final class ClubTests: XCTestCase {
    // MARK: Stand-ins

    /// One phone's importer: a packet becomes a layer named by its digest, once. A packet already in comes back as the
    /// same layer with nothing new, as the real importer does (#468).
    final class Library: ClubImporting, @unchecked Sendable {
        private let lock = NSLock()
        private var layers: [String: String] = [:]
        private(set) var imports: [Data] = []
        var answerNotNowTimes = 0
        /// This phone's club sender id: a packet carrying it is the phone's own post, imported as nothing.
        var ownSenderId: String?
        /// Books the listener supplies that this Library doesn't have yet: a post on one waits.
        var missingItems: Set<String> = []

        var layerCount: Int { lock.withLock { layers.count } }
        var packets: Set<Data> { lock.withLock { Set(imports) } }

        func importPost(_ post: ClubIncomingPost) async -> ClubImportOutcome {
            lock.withLock {
                if answerNotNowTimes > 0 { answerNotNowTimes -= 1; return .notNow }
                let body = try? JSONDecoder().decode(TestPacket.self, from: post.packet)
                if let item = body?.item, missingItems.contains(item) { return .waitingForItem }
                let digest = ClubTests.digest(post.packet)
                let isNew = layers[digest] == nil
                layers[digest] = "layer-\(digest.prefix(8))"
                imports.append(post.packet)
                if let own = ownSenderId, body?.senderId == own {
                    return .imported(ClubImported(layerId: nil, packageDigest: digest, itemId: body?.item ?? "item-1",
                                                  senderId: own, senderLabel: body?.label, newMarginCount: 0, isOwn: true))
                }
                return .imported(ClubImported(
                    layerId: layers[digest], packageDigest: digest, itemId: body?.item ?? "item-1",
                    senderId: body?.senderId, senderLabel: body?.label, newMarginCount: isNew ? 1 : 0
                ))
            }
        }
    }

    struct TestPacket: Codable {
        var label: String
        var senderId: String
        var item: String
        var words: String
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    /// One member's phone: its own store, Library, actions and pickup, on the shared server.
    struct Phone {
        let name: String
        let senderId: String
        let store: InMemoryClubStore
        let library: Library
        let actions: ClubActions
        let pickup: ClubPickup

        init(name: String, server: FakeClubServer, clock: Clock, allowed: Bool = true) {
            self.name = name
            senderId = SenderID.generate()
            let store = InMemoryClubStore()
            let library = Library()
            self.store = store
            self.library = library
            actions = ClubActions(client: server.client, store: { store }, now: { clock.now })
            pickup = ClubPickup(
                client: server.client, store: { store }, importer: library, isAllowed: { allowed }, now: { clock.now }
            )
        }

        func packet(_ words: String, item: String = "item-1") -> ClubOutgoingPacket {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try! encoder.encode(TestPacket(label: name, senderId: senderId, item: item, words: words))
            return ClubOutgoingPacket(itemId: item, packageDigest: ClubTests.digest(data), marginIds: ["\(name)-\(words)"], packet: data)
        }

        func club() throws -> ClubRecord { try XCTUnwrap(store.loadClubs().first) }
    }

    private var clock: Clock!
    private var server: FakeClubServer!

    override func setUp() {
        clock = Clock()
        server = FakeClubServer()
    }

    // MARK: 6. Ten members

    func testTenMembersPostThreeEachAndAllEndWithTheSameThirtyPostsOnceEach() async throws {
        let phones = (0..<10).map { Phone(name: "Member \($0)", server: server, clock: clock) }
        let started = try await phones[0].actions.start(name: "Thursday Readers", creatorLabel: "Member 0")
        let invite = try XCTUnwrap(started.invite)
        for phone in phones.dropFirst() {
            let joined = try await phone.actions.join(ClubInvite.parse(invite.url()).invite!)
            XCTAssertEqual(joined.name, "Thursday Readers")
        }
        for round in 0..<3 {
            for phone in phones {
                let result = await phone.actions.post([phone.packet("round \(round)")], to: invite.id)
                XCTAssertNil(result.failure)
                clock.advance(60)
                // Members check at odd times, so posts arrive in every order relative to their own.
                if round == 1 { _ = await phones.randomElement()!.pickup.check(.pullToRefresh) }
            }
        }
        for phone in phones { _ = await phone.pickup.check(.pullToRefresh) }
        // A second pass finds nothing new and imports nothing twice.
        for phone in phones {
            let again = await phone.pickup.check(.pullToRefresh)
            XCTAssertEqual(again.newMarginsByClub, [:])
        }

        let everyPacket = Set(phones.flatMap { phone in (0..<3).map { phone.packet("round \($0)").packet } })
        XCTAssertEqual(everyPacket.count, 30)
        for phone in phones {
            let record = try phone.club()
            XCTAssertEqual(record.posts.count, 30, "\(phone.name) knows every post")
            XCTAssertEqual(Set(record.posts.map(\.seq)).count, 30)
            XCTAssertEqual(record.ownPostNumbers.count, 3)
            XCTAssertEqual(record.cursor, 30)
            XCTAssertEqual(phone.library.imports.count, 27, "\(phone.name) imported each friend's post once and skipped its own")
            let own = Set((0..<3).map { phone.packet("round \($0)").packet })
            XCTAssertEqual(phone.library.packets.union(own), everyPacket)
            XCTAssertTrue(phone.library.packets.isDisjoint(with: own), "a phone never fetches its own post back")
        }
    }

    // MARK: Pickup rules

    func testNothingIsSentWithoutConsent() async throws {
        let creator = Phone(name: "Ana", server: server, clock: clock)
        let club = try await creator.actions.start(name: "Readers", creatorLabel: "Ana")
        let shy = Phone(name: "Ben", server: server, clock: clock, allowed: false)
        try shy.store.saveClub(club)
        let before = server.requests.count
        let result = await shy.pickup.check(.pullToRefresh)
        XCTAssertEqual(result.status, .notAllowed)
        XCTAssertEqual(server.requests.count, before, "no request without club consent")
    }

    func testComingToTheFrontChecksAtMostEveryTwoMinutesButAPullAlwaysChecks() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        _ = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        var status = await ana.pickup.check(.becameActive).status
        XCTAssertEqual(status, .checked)
        clock.advance(60)
        status = await ana.pickup.check(.becameActive).status
        XCTAssertEqual(status, .throttled)
        status = await ana.pickup.check(.pullToRefresh).status
        XCTAssertEqual(status, .checked)
        // The pull counts as the latest check.
        clock.advance(61)
        status = await ana.pickup.check(.becameActive).status
        XCTAssertEqual(status, .throttled)
        clock.advance(60)
        status = await ana.pickup.check(.becameActive).status
        XCTAssertEqual(status, .checked)
    }

    func testAnEndedClubIsMarkedWithTheReasonThePhoneCanTellAndNeverAskedAgain() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        clock.advance(ClubRecord.firstPostWindow + 60)
        server.end(club.invite!)
        let result = await ana.pickup.check(.pullToRefresh)
        XCTAssertEqual(result.endedClubIds, [club.clubId])
        XCTAssertEqual(try ana.club().endedReason, .noFirstPost)
        let before = server.requests.count
        _ = await ana.pickup.check(.pullToRefresh)
        XCTAssertEqual(server.requests.count, before, "an ended club is never asked again")
    }

    func testEndedReasons() {
        let start = Date(timeIntervalSince1970: 0)
        var record = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .started, joinedAt: start)
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: start.addingTimeInterval(3600)), .takenDown)
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: start.addingTimeInterval(8 * 86_400)), .noFirstPost)
        record = record.adding(.init(seq: 1, packageDigest: "d", layerId: "l", senderId: nil, senderLabel: "Ana", itemId: "i", receivedAt: start))
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: start.addingTimeInterval(8 * 86_400)), .takenDown)
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: start.addingTimeInterval(91 * 86_400)), .idle)
        record.lastChecked = start.addingTimeInterval(60 * 86_400)
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: start.addingTimeInterval(91 * 86_400)), .takenDown)
    }

    func testClubsSwitchedOffStopTheCheckAsPausedAndKeepTheCursor() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        _ = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        server.failOnPath = ("after=0", .answer(503, Data(#"{"error":"disabled"}"#.utf8)))
        let result = await ana.pickup.check(.pullToRefresh)
        XCTAssertEqual(result.stoppedBy, .disabled)
        XCTAssertEqual(ClubFeed.connection(after: result.stoppedBy), .paused)
        XCTAssertEqual(try ana.club().cursor, 0)
        XCTAssertNil(try ana.club().endedReason)
    }

    func testStatusToFailureMapping() {
        func failure(_ status: Int, _ code: String) -> ClubClient.Failure {
            .forStatus(status, body: Data(#"{"error":"\#(code)"}"#.utf8))
        }
        XCTAssertEqual(failure(503, "disabled"), .disabled)
        XCTAssertEqual(failure(503, "busy"), .serverProblem)
        XCTAssertEqual(failure(503, "full"), .serverProblem)
        XCTAssertEqual(failure(429, "rate_limited"), .serverProblem)
        XCTAssertEqual(failure(410, "expired_or_removed"), .gone)
        XCTAssertEqual(failure(409, "club_full"), .clubFull)
        XCTAssertEqual(ClubFeed.connection(after: .offline), .offline)
        XCTAssertEqual(ClubFeed.connection(after: .serverProblem), .unreachable)
        XCTAssertEqual(ClubFeed.connection(after: nil), .ok)
    }

    func testTheImporterSayingNotNowLeavesThatPostForTheNextCheck() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let ben = Phone(name: "Ben", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        _ = try await ben.actions.join(club.invite!)
        _ = await ana.actions.post([ana.packet("one"), ana.packet("two")], to: club.clubId)
        ben.library.answerNotNowTimes = 1
        let first = await ben.pickup.check(.pullToRefresh)
        XCTAssertTrue(first.interrupted)
        XCTAssertEqual(try ben.club().cursor, 0)
        _ = await ben.pickup.check(.pullToRefresh)
        XCTAssertEqual(try ben.club().posts.map(\.seq), [1, 2])
        XCTAssertEqual(ben.library.imports.count, 2)
    }

    /// Audit on dc9d695, finding 1: a post on a book Ben doesn't have moved the cursor and was never fetched again.
    func testAPostOnABookNotInTheLibraryWaitsAndImportsOnceTheBookIsAdded() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let ben = Phone(name: "Ben", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        _ = try await ben.actions.join(club.invite!)
        ben.library.missingItems = ["book-epub"]
        _ = await ana.actions.post([ana.packet("chapter one", item: "book-epub"), ana.packet("on the podcast")], to: club.clubId)

        let firstSeen = clock.now
        let first = await ben.pickup.check(.pullToRefresh)
        XCTAssertEqual(first.waitingCount, 1)
        XCTAssertEqual(first.droppedCount, 0)
        XCTAssertEqual(try ben.club().cursor, 2, "the post after it still comes in")
        XCTAssertEqual(try ben.club().posts.map(\.seq), [2])
        XCTAssertEqual(try ben.club().waitingPosts.map(\.seq), [1])

        // Coming to the front soon after fetches only the list, not the waiting packet again.
        clock.advance(ClubPickup.throttle + 1)
        var before = server.requests.count
        _ = await ben.pickup.check(.becameActive)
        XCTAssertEqual(server.requests.dropFirst(before).map(\.path), ["/api/v1/clubs/\(club.clubId)/posts?after=2"])
        XCTAssertEqual(try ben.club().waitingPosts.map(\.seq), [1])

        // Once it has waited long enough, coming to the front tries it again; still no book, so it keeps waiting.
        clock.advance(ClubPickup.waitingRetry)
        before = server.requests.count
        let retried = await ben.pickup.check(.becameActive)
        XCTAssertEqual(server.requests.count - before, 2, "the list and the waiting post")
        XCTAssertEqual(retried.waitingCount, 1)
        XCTAssertEqual(
            try ben.club().waitingPosts, [ClubRecord.WaitingPost(seq: 1, lastTried: clock.now, firstSeen: firstSeen)],
            "a retry keeps when the post was first seen"
        )

        // Ben adds his copy; a pull brings the post in.
        ben.library.missingItems = []
        let added = await ben.pickup.check(.pullToRefresh)
        XCTAssertEqual(added.newMarginsByClub, [club.clubId: 1])
        XCTAssertEqual(try ben.club().posts.map(\.seq), [1, 2])
        XCTAssertEqual(try ben.club().waitingPosts, [])
        XCTAssertEqual(try ben.club().cursor, 2)

        // The list survives the record's JSON.
        var record = try ben.club()
        record.waitingPosts = [.init(seq: 7, lastTried: clock.now)]
        let decoded = try JSONDecoder().decode(ClubRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded.waitingPosts, record.waitingPosts)
    }

    func testOnlyChecksTheOneClubAskedFor() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let first = try await ana.actions.start(name: "One", creatorLabel: "Ana")
        clock.advance(1)
        let second = try await ana.actions.start(name: "Two", creatorLabel: "Ana")
        let before = server.requests.count
        _ = await ana.pickup.check(.pullToRefresh, only: second.clubId)
        XCTAssertEqual(server.requests.dropFirst(before).map(\.path), ["/api/v1/clubs/\(second.clubId)/posts?after=0"])
        XCTAssertNotEqual(first.clubId, second.clubId)
    }

    // MARK: Starting, joining, posting

    func testJoiningAClubAlreadyJoinedSendsNothing() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        let before = server.requests.count
        let again = try await ana.actions.join(club.invite!)
        XCTAssertEqual(again, club)
        XCTAssertEqual(server.requests.count, before)
    }

    func testAJoinThatFailsSavesNoClub() async throws {
        let ben = Phone(name: "Ben", server: server, clock: clock)
        do {
            _ = try await ben.actions.join(.random())
            XCTFail("an unknown club should not join")
        } catch {
            XCTAssertEqual(error, .client(.notFound))
            XCTAssertEqual(ClubWords.joinFailure(.notFound), ClubWords.damagedLink)
        }
        XCTAssertEqual(try ben.store.loadClubs(), [])
    }

    /// Audit on dc9d695, finding 3: a Start that failed showed Join's words, which talk about a link Start doesn't have.
    func testAFailedStartSaysTheClientsWordsAndAFailedJoinTalksAboutTheLink() {
        for failure in [ClubClient.Failure.offline, .disabled, .clubFull, .unexpected, .tooLarge, .serverProblem] {
            let start = ClubWords.actionFailure(.client(failure), joining: false)
            XCTAssertEqual(start, failure.message)
            XCTAssertFalse(start.localizedCaseInsensitiveContains("link"), "Start has no link: \(start)")
            XCTAssertEqual(ClubWords.actionFailure(.client(failure), joining: true), ClubWords.joinFailure(failure))
        }
        XCTAssertEqual(ClubWords.actionFailure(.client(.offline), joining: true), "You're offline. Tap the link again when you're online.")
        XCTAssertEqual(ClubWords.actionFailure(.badName, joining: false), "Give the club a name with at least one letter.")
        XCTAssertEqual(ClubWords.actionFailure(nil, joining: false), ClubClient.Failure.unexpected.message)
    }

    func testANameWithNoLetterStartsNothing() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        do {
            _ = try await ana.actions.start(name: " 42 ", creatorLabel: nil)
            XCTFail("expected badName")
        } catch {
            XCTAssertEqual(error, .badName)
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testAPostMarksItsMarginsPostedOnlyAfterTheServerTookItAndIsNeverSentTwice() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        server.failOnPath = ("/posts", .failure(URLError(.notConnectedToInternet)))
        let offline = await ana.actions.post([ana.packet("one")], to: club.clubId)
        XCTAssertEqual(offline.failure, .offline)
        XCTAssertEqual(try ana.club().postedMarginIds, [])
        server.failOnPath = nil
        let posted = await ana.actions.post([ana.packet("one")], to: club.clubId)
        XCTAssertEqual(posted.postedItemIds, ["item-1"])
        XCTAssertEqual(try ana.club().postedMarginIds, ["Ana-one"])
        XCTAssertEqual(try ana.club().ownPostNumbers, [1])
        let before = server.requests.count
        _ = await ana.actions.post([ana.packet("one")], to: club.clubId)
        XCTAssertEqual(server.requests.count, before, "the same packet is not posted twice")
    }

    /// Audit on dc9d695, finding 6: the Post button said "Posting…" through a two-item post; the Design says "Posting 1
    /// of 2…". Each packet's number is reported as it is sent, after the one before it went.
    func testAPostReportsEachPacketAsItIsSent() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        let seen = Seen()
        let server = self.server!
        let before = server.requests.count
        let result = await ana.actions.post([ana.packet("one"), ana.packet("two", item: "item-2")], to: club.clubId) { index in
            seen.append("\(index) after \(server.requests.count - before) sent")
        }
        XCTAssertNil(result.failure)
        XCTAssertEqual(seen.values, ["1 after 0 sent", "2 after 1 sent"])
        XCTAssertEqual(ClubWords.posting(2, of: 2), "Posting 2 of 2…")
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var values: [String] { lock.withLock { list } }
        func append(_ value: String) { lock.withLock { list.append(value) } }
    }

    func testAPacketThePhoneCouldNotBuildSaysNothingWasSentNotTheServersWords() {
        struct Plain: Error, LocalizedError { var errorDescription: String? { "The recording is missing." } }
        let built = ClubPostResult.notBuilt(Plain())
        XCTAssertNil(built.failure)
        XCTAssertEqual(built.message, "Nothing was sent. The recording is missing.")
        XCTAssertNotEqual(built.message, ClubClient.Failure.unexpected.message)
        XCTAssertEqual(ClubPostResult.notBuilt(ClubClient.Failure.tooLarge), ClubPostResult(failure: .tooLarge))
        XCTAssertNil(ClubPostResult(postedItemIds: ["i"]).message)
    }

    /// Leave drops the record with its own post numbers and posted ids. Joined again, the phone's own old post comes
    /// back from the box: it is the listener's own (no friend face, no layer), and its Margins still count as posted.
    func testAfterLeaveAndJoiningAgainTheListenersOwnPostIsTheirsAndStillPosted() async throws {
        let ana = Phone(name: "Ana", server: server, clock: clock)
        ana.library.ownSenderId = ana.senderId
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        let sent = ana.packet("one")
        _ = await ana.actions.post([sent], to: club.clubId)
        try await ana.actions.leave(club.clubId)
        _ = try await ana.actions.join(try XCTUnwrap(club.invite))
        _ = await ana.pickup.check(.pullToRefresh)

        let again = try ana.club()
        XCTAssertEqual(again.posts.map(\.isOwn), [true])
        XCTAssertEqual(again.ownPostNumbers, [1])
        XCTAssertEqual(again.ownedLayerIds, [])
        XCTAssertEqual(ClubFeed.faces(of: again, hidden: HiddenSenders()), [], "never a friend's face")
        let margin = ClubFeed.OwnMargin(marginId: "Ana-one", itemId: "item-1", createdAt: clock.now, canShare: true,
                                        sharedDigests: [sent.packageDigest])
        XCTAssertTrue(again.hasPosted(margin), "its packet is one of this phone's own posts")
        XCTAssertEqual(ClubFeed.postable([margin], in: again), [])
    }

    func testAFullClubIsKeptAsFull() async throws {
        server = FakeClubServer(postCap: 1)
        let ana = Phone(name: "Ana", server: server, clock: clock)
        let club = try await ana.actions.start(name: "Readers", creatorLabel: "Ana")
        _ = await ana.actions.post([ana.packet("one")], to: club.clubId)
        let result = await ana.actions.post([ana.packet("two")], to: club.clubId)
        XCTAssertEqual(result.failure, .clubFull)
        XCTAssertTrue(try ana.club().isFull)
        XCTAssertEqual(ClubFeed.pinnedAction(record: try ana.club(), postableCount: 1, hasOfferable: true, connection: .ok), .full)
    }

    // MARK: 1. The record on real SQLite

    func testTheRecordRoundTripsOnRealSQLiteAndLeaveKeepsTheLibrary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        let invite = ClubInvite.random()
        var record = ClubRecord(invite: invite, name: "Thursday Readers", creatorLabel: "Ana", role: .joined, joinedAt: Date(timeIntervalSince1970: 1_000))
        record = record.adding(.init(seq: 2, packageDigest: "d2", layerId: "layer-2", senderId: SenderID.generate(), senderLabel: "Ben", itemId: "item-1", receivedAt: Date(timeIntervalSince1970: 2_000)))
        record = record.adding(.init(seq: 3, packageDigest: "d3", layerId: nil, senderId: nil, senderLabel: nil, itemId: "item-1", receivedAt: Date(timeIntervalSince1970: 3_000), isOwn: true, marginIds: ["m1"]))
        record.cursor = 3
        record.muted = true
        try store.saveClub(record)

        let loaded = try XCTUnwrap(try store.loadClubs().first)
        XCTAssertEqual(loaded, record)
        XCTAssertEqual(loaded.invite, invite, "K survives the round trip")
        XCTAssertEqual(loaded.ownPostNumbers, [3])
        XCTAssertEqual(loaded.postedMarginIds, ["m1"])
        XCTAssertEqual(loaded.ownedLayerIds, ["layer-2"])
        XCTAssertFalse(String(describing: loaded).contains(invite.key.fragment))
        XCTAssertFalse(String(describing: loaded).contains("Thursday"))

        try store.updateClub(id: invite.id) { $0.cursor = 9 }
        XCTAssertEqual(try store.loadClubs().first?.cursor, 9)
        try store.deleteClub(id: invite.id)
        XCTAssertEqual(try store.loadClubs(), [])
        XCTAssertEqual(ClubRecord.recordKind, "club")
    }

    func testARecordFromALaterBuildWithUnknownFieldsStillReads() throws {
        let invite = ClubInvite.random()
        let json = """
        {"clubId":"\(invite.id)","key":"\(invite.key.fragment)","name":"R","joinedAt":0,"cursor":-4,"role":"admin",
         "posts":[{"seq":1,"packageDigest":"d","itemId":"i","receivedAt":0,"layerId":"l"},{"broken":true}],"future":1}
        """
        let record = try JSONDecoder().decode(ClubRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.cursor, 0)
        XCTAssertEqual(record.role, .joined)
        XCTAssertEqual(record.posts.map(\.seq), [1])
        XCTAssertEqual(record.invite, invite)
    }

    // MARK: 2. N, the ticked rule and the bar

    private func margin(_ id: String, item: String, at seconds: TimeInterval, canShare: Bool = true) -> ClubFeed.OwnMargin {
        .init(marginId: id, itemId: item, createdAt: Date(timeIntervalSince1970: seconds), canShare: canShare)
    }

    func testNCountsUnpostedMarginsOnClubItemsOrMadeSinceJoining() {
        var record = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .joined, joinedAt: Date(timeIntervalSince1970: 1_000))
        record = record.adding(.init(seq: 1, packageDigest: "d", layerId: "l", senderId: nil, senderLabel: "Ana", itemId: "club-item", receivedAt: .init(timeIntervalSince1970: 1_100)))
        record.postedMarginIds = ["posted"]
        let own = [
            margin("old-on-club-item", item: "club-item", at: 10),
            margin("old-elsewhere", item: "other", at: 10),
            margin("new-elsewhere", item: "other", at: 2_000),
            margin("welcome", item: "welcome", at: 2_000, canShare: false),
            margin("posted", item: "club-item", at: 2_000),
        ]
        XCTAssertEqual(ClubFeed.postable(own, in: record).map(\.marginId), ["old-on-club-item", "new-elsewhere"])
        XCTAssertEqual(ClubFeed.tickedItemIds(own, in: record), ["club-item", "other"])
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 2, hasOfferable: true, connection: .ok), .postNew(count: 2, enabled: true))
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 2, hasOfferable: true, connection: .offline), .postNew(count: 2, enabled: false))
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 0, hasOfferable: true, connection: .ok), .invite)
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 2, hasOfferable: true, connection: .paused), .none)
        XCTAssertEqual(ClubWords.postNew(2), "Post 2 new Margins")
        XCTAssertEqual(ClubWords.postNew(1), "Post 1 new Margin")
    }

    func testAnEmptyClubTicksTheItemOfYourNewestMarginAndOffersPostYours() {
        let record = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .started, joinedAt: Date(timeIntervalSince1970: 5_000))
        let own = [margin("a", item: "older", at: 10), margin("b", item: "newest", at: 20), margin("w", item: "welcome", at: 30, canShare: false)]
        XCTAssertEqual(ClubFeed.postable(own, in: record), [])
        XCTAssertEqual(ClubFeed.tickedItemIds(own, in: record), ["newest"])
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 0, hasOfferable: true, connection: .ok), .postYours(enabled: true))
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 0, hasOfferable: false, connection: .ok), .invite)
        var ended = record
        ended.endedReason = .idle
        XCTAssertEqual(ClubFeed.pinnedAction(record: ended, postableCount: 3, hasOfferable: true, connection: .ok), .startNew)
    }

    /// Audit on c3f55bf, finding 1: a club whose only post waits for its book read as having no post at all ("Just you
    /// so far", "Post your Margins", the empty state, and "Nobody posted in its first week" once it ended).
    func testAPostWaitingForItsBookCountsAsAPostEverywhere() {
        let joined = Date(timeIntervalSince1970: 1_800_000_000)
        let seen = joined.addingTimeInterval(3_600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var record = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .started, joinedAt: joined)
        record.waitingPosts = [.init(seq: 1, lastTried: seen.addingTimeInterval(86_400), firstSeen: seen)]
        XCTAssertTrue(record.hasAnyPost)
        XCTAssertNil(record.lastPostAt, "nothing imported yet")
        XCTAssertEqual(record.lastAnyPostAt, seen)

        let tenDays = joined.addingTimeInterval(10 * 86_400)
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: tenDays), .takenDown, "a friend did post")
        XCTAssertEqual(ClubRecord.endedReason(for: record, at: seen.addingTimeInterval(91 * 86_400)), .idle)

        let line = ClubFeed.rowSubtitle(record: record, newCount: 0, newSenders: [], newestTitle: nil, lastTitle: nil, now: tenDays, calendar: calendar)
        XCTAssertNotEqual(line, ClubWords.justYou)
        XCTAssertTrue(line.hasPrefix("Last post "), line)
        XCTAssertEqual(ClubFeed.sortDate(of: record), seen)

        // An older imported post doesn't lend its title to a newer waiting one.
        var mixed = record
        mixed = mixed.adding(.init(seq: 0, packageDigest: "d0", layerId: "l0", senderId: nil, senderLabel: "Ana", itemId: "i", receivedAt: joined))
        XCTAssertEqual(
            ClubFeed.rowSubtitle(record: mixed, newCount: 0, newSenders: [], newestTitle: nil, lastTitle: "Ch. 1", now: tenDays, calendar: calendar),
            ClubFeed.rowSubtitle(record: record, newCount: 0, newSenders: [], newestTitle: nil, lastTitle: nil, now: tenDays, calendar: calendar)
        )

        XCTAssertEqual(ClubFeed.faces(of: record, hidden: HiddenSenders()).map(\.name), ["A friend"])
        let people = ClubFeed.people(of: record, hidden: HiddenSenders())
        XCTAssertEqual(people.map(\.name), ["A friend"])
        XCTAssertNotEqual(ClubFeed.peopleLine(people), ClubWords.justYou)

        let own = [margin("b", item: "newest", at: 20)]
        XCTAssertEqual(ClubFeed.tickedItemIds(own, in: record), [], "not a club with no posts")
        XCTAssertEqual(ClubFeed.pinnedAction(record: record, postableCount: 0, hasOfferable: true, connection: .ok), .invite)

        // A record written before `firstSeen` reads, with the last try standing in.
        let old = try? JSONDecoder().decode(ClubRecord.WaitingPost.self, from: Data(#"{"seq":3,"lastTried":0}"#.utf8))
        XCTAssertEqual(old?.seenAt, Date(timeIntervalSinceReferenceDate: 0))
    }

    // MARK: 3. Faces and the row's second line

    func testFacesLeaveOutHiddenSendersAndOwnPostsAndKeepOneTonePerPerson() {
        let ana = SenderID.generate(), ben = SenderID.generate(), sam = SenderID.generate(), dee = SenderID.generate()
        var record = ClubRecord(invite: .random(), name: "R", creatorLabel: "Ana", role: .joined, joinedAt: .init(timeIntervalSince1970: 0))
        for (seq, sender, label) in [(1, ana, "Ana"), (2, ben, "Ben"), (3, sam, "Sam"), (4, dee, "Dee"), (5, ana, "Ana")] {
            record = record.adding(.init(seq: seq, packageDigest: "d\(seq)", layerId: "l\(seq)", senderId: sender, senderLabel: label, itemId: "i", receivedAt: .init(timeIntervalSince1970: Double(seq))))
        }
        record = record.adding(.init(seq: 6, packageDigest: "d6", layerId: nil, senderId: nil, senderLabel: nil, itemId: "i", receivedAt: .init(timeIntervalSince1970: 6), isOwn: true))
        record = record.adding(.init(seq: 7, packageDigest: "d7", layerId: "l7", senderId: SenderID.generate(), senderLabel: "Someone", itemId: "i", receivedAt: .init(timeIntervalSince1970: 7)))
        var hidden = HiddenSenders()
        hidden.hide(sam, displayLabel: "Sam")

        let faces = ClubFeed.faces(of: record, hidden: hidden)
        XCTAssertEqual(faces.map(\.name), ["A friend", "Ana", "Dee"])
        XCTAssertEqual(faces.map(\.initial), ["?", "A", "D"])
        XCTAssertFalse(faces.contains { $0.tone == .you })
        XCTAssertEqual(ClubFeed.face(senderId: ana, label: "Ana").tone, ClubFeed.face(senderId: ana, label: "Ana").tone)

        let people = ClubFeed.people(of: record, hidden: hidden)
        XCTAssertEqual(people.map(\.name), ["Ana", "Ben", "Dee", "A friend"], "the creator once, hidden Sam left out")
        XCTAssertEqual(ClubFeed.peopleLine(people), "Ana, Ben, Dee, A friend and you")
        XCTAssertEqual(ClubFeed.peopleLine([]), "Just you so far")
    }

    func testTheRowsSecondLine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var record = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .started, joinedAt: now.addingTimeInterval(-30 * 86_400))
        XCTAssertEqual(ClubFeed.rowSubtitle(record: record, newCount: 0, newSenders: [], newestTitle: nil, lastTitle: nil, now: now, calendar: calendar), "Just you so far")
        record = record.adding(.init(seq: 1, packageDigest: "d", layerId: "l", senderId: nil, senderLabel: "Ana", itemId: "i", receivedAt: now.addingTimeInterval(-20 * 86_400)))
        XCTAssertEqual(
            ClubFeed.rowSubtitle(record: record, newCount: 3, newSenders: ["Ana", "Ben"], newestTitle: "The Salt Road", lastTitle: nil, now: now, calendar: calendar),
            "Ana and Ben · The Salt Road"
        )
        XCTAssertEqual(ClubFeed.namesLine(["Ana", "Ben", "Sam", "Dee"]), "Ana, Ben and 2 others")
        XCTAssertEqual(ClubFeed.namesLine(["Ana", "ana ", "Ben", "Sam"]), "Ana, Ben and 1 other")
        let line = ClubFeed.rowSubtitle(record: record, newCount: 0, newSenders: [], newestTitle: nil, lastTitle: "Ch. 3", now: now, calendar: calendar)
        XCTAssertTrue(line.hasPrefix("Last post "), line)
        XCTAssertTrue(line.hasSuffix(" · Ch. 3"), line)
        XCTAssertEqual(ClubFeed.dateWords(now, now: now, calendar: calendar), "today")
        XCTAssertEqual(ClubFeed.dateWords(now.addingTimeInterval(-86_400), now: now, calendar: calendar), "yesterday")
        XCTAssertEqual(
            ClubWords.rowAccessibility(clubName: "Thursday Readers", subtitle: "Ana and Ben · The Salt Road chapter 4", newCount: 3),
            "Thursday Readers, book club, Ana and Ben, The Salt Road chapter 4, 3 new"
        )
    }

    // MARK: 5. Friend rows

    func testFriendRowsLeaveOutLayersAClubOwnsAndGetThemBackAfterLeave() {
        func entry(_ layerId: String, _ id: String) -> MarginCollection.SharedEntry {
            let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.com/salt", title: "The Salt Road")
            let layer = ImportedCommentaryLayer(
                id: layerId, itemId: "item-1", packageDigest: "d-\(layerId)", packageId: "p", itemIdentity: identity,
                displayLabel: "Ana", importedAt: Date(timeIntervalSince1970: 0), isEnabled: true
            )
            let margin = ImportedCommentaryInterjection(
                id: id, layerId: layerId, packageScopedId: id, createdAt: Date(timeIntervalSince1970: 0),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000), approvedTranscript: id
            )
            return .init(interjection: margin, layer: layer, itemTitle: "The Salt Road")
        }
        let entries = [entry("direct", "m1"), entry("club", "m2")]
        XCTAssertEqual(FollowingFriends.friends(from: entries).first?.marginCount, 2)
        XCTAssertEqual(FollowingFriends.friends(from: entries, excludingLayerIds: ["club"]).first?.marginCount, 1)
        XCTAssertEqual(FollowingFriends.friends(from: [entry("club", "m2")], excludingLayerIds: ["club"]), [])
    }

    /// After Leave and joining again the record is new and owns nothing, and every old post comes back as a duplicate
    /// of a layer already in the Library. The club takes it back, unless another club owns it.
    func testAPostAlreadyInTheLibraryIsClaimedAgainAfterLeaveUnlessAnotherClubOwnsIt() {
        let rejoined = ClubRecord(invite: .random(), name: "Thursday Readers", creatorLabel: nil, role: .joined, joinedAt: Date())
        let other = ClubRecord(invite: .random(), name: "Night Owls", creatorLabel: nil, role: .joined, joinedAt: Date())
            .adding(ClubRecord.Post(seq: 1, packageDigest: "d", layerId: "theirs", senderId: nil, senderLabel: nil,
                                    itemId: "i", receivedAt: Date()))
        let mine = rejoined.adding(ClubRecord.Post(seq: 2, packageDigest: "e", layerId: "mine", senderId: nil,
                                                   senderLabel: nil, itemId: "i", receivedAt: Date()))
        let all = [mine, other]
        XCTAssertEqual(ClubImportPlacement.claimedLayerId(.duplicate(existingLayerId: "old"), record: rejoined, otherClubs: all), "old")
        XCTAssertEqual(ClubImportPlacement.claimedLayerId(.duplicate(existingLayerId: "mine"), record: mine, otherClubs: all), "mine")
        XCTAssertNil(ClubImportPlacement.claimedLayerId(.duplicate(existingLayerId: "theirs"), record: mine, otherClubs: all))
        XCTAssertEqual(ClubImportPlacement.claimedLayerId(.imported(layerId: "new", interjectionIds: ["m"]), record: mine, otherClubs: all), "new")
    }

    /// #5827: a text post with no matching item was committed with no item, then dropped as rejected, leaving its
    /// layer behind. The text it carries becomes the item; anything that would have to be fetched waits.
    func testAPostWithNoMatchInstallsItsTextOrWaitsNeverCommitsWithoutAnItem() {
        func source(_ match: String?, _ kind: SharedItemTransportKind, _ type: SharedItemType) -> ClubImportPlacement.ItemSource {
            ClubImportPlacement.itemSource(matchingItemId: match, transportKind: kind, itemType: type)
        }
        XCTAssertEqual(source("item-1", .embeddedText, .text), .existing(itemId: "item-1"), "a match always wins")
        XCTAssertEqual(source("item-1", .reference, .podcast), .existing(itemId: "item-1"))
        XCTAssertEqual(source(nil, .embeddedText, .text), .embeddedText, "the packet's text becomes the item")
        XCTAssertEqual(source(nil, .reference, .podcast), .waitForListenersCopy, "no episode fetched in the background")
        XCTAssertEqual(source(nil, .reference, .text), .waitForListenersCopy, "no publisher's page fetched in the background")
        XCTAssertEqual(source(nil, .reference, .pdf), .waitForListenersCopy)
        XCTAssertEqual(source(nil, .recipientSupplied, .epub), .waitForListenersCopy)
    }

    // MARK: 8. Links

    /// Audit on dc9d695, finding 2: a post whose Margins were all held in Ana's direct layer made the club take that
    /// layer, so it left her friend row. The club takes only a layer made from this packet, or one it owns.
    func testAPostThatOnlyRepeatsADirectLayerLeavesItWithTheFriendRow() {
        let club = ClubRecord(invite: .random(), name: "R", creatorLabel: nil, role: .joined, joinedAt: Date())
            .adding(.init(seq: 1, packageDigest: "p1", layerId: "club-layer", senderId: nil, senderLabel: "Ana", itemId: "i", receivedAt: Date()))
        let other = ClubRecord(invite: .random(), name: "S", creatorLabel: nil, role: .joined, joinedAt: Date())
            .adding(.init(seq: 1, packageDigest: "p9", layerId: "other-layer", senderId: nil, senderLabel: "Ana", itemId: "i", receivedAt: Date()))
        func claimed(_ layer: String, digest: String?) -> String? {
            ClubImportPlacement.claimedLayerId(committed: layer, layerDigest: digest, packetDigest: "p2", record: club, otherClubs: [club, other])
        }
        XCTAssertEqual(claimed("new-layer", digest: "p2"), "new-layer", "a layer made from this packet")
        XCTAssertNil(claimed("direct-layer", digest: "d1"), "a direct layer that already held every Margin stays the friend's")
        XCTAssertNil(claimed("other-layer", digest: "p9"), "another club's layer stays that club's")
        XCTAssertEqual(claimed("club-layer", digest: "p1"), "club-layer", "a repeat of this club's own post")
        XCTAssertEqual(claimed("deleted-layer", digest: "p2"), "deleted-layer", "a deleted layer of this packet, repaired")
    }

    /// A config stand-in: what `state` answers, and how often the config was fetched.
    final class Config: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: ServerFeatureState
        private(set) var fetches = 0
        private(set) var stateReads = 0
        /// When set, a fetch waits until the test opens it, so a read can be held in flight.
        private var held = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ answer: ServerFeatureState, holdFetches: Bool = false) { self.answer = answer; held = holdFetches }
        func set(_ state: ServerFeatureState) { lock.withLock { answer = state } }
        func state() -> ServerFeatureState { lock.withLock { stateReads += 1; return answer } }
        func fetch() async {
            lock.withLock { fetches += 1 }
            await withCheckedContinuation { continuation in
                let wait = lock.withLock { () -> Bool in
                    guard held else { return false }
                    waiting.append(continuation)
                    return true
                }
                if !wait { continuation.resume() }
            }
        }
        func openFetches() {
            let resumed = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                held = false
                defer { waiting = [] }
                return waiting
            }
            resumed.forEach { $0.resume() }
        }
    }

    /// Audit on dc9d695, finding 5: Following read the switch once a launch, so an offline first look left it unread
    /// and the Follow sheet had no "Start a book club" card for the rest of the launch, even back online.
    func testAnUnreadSwitchIsReadAgainUntilItReadsAndThenNotEachTime() async {
        let config = Config(.off(.noConfig))
        let clubSwitch = ClubSwitch(state: { config.state() }, refreshConfig: { await config.fetch() })
        let offline = await clubSwitch.read()
        XCTAssertNil(offline.isOn, "offline is unread, not off")
        XCTAssertEqual(config.fetches, 1)

        // Back online: the next look at Following or the Follow sheet reads it.
        config.set(.on)
        let online = await clubSwitch.readIfUnread()
        XCTAssertEqual(online?.isOn, true)
        let reads = config.stateReads
        let again = await clubSwitch.readIfUnread()
        XCTAssertNil(again, "read already: nothing is fetched or read on each look")
        XCTAssertEqual(config.stateReads, reads)

        // Switched off by the owner reads as off, with no fetch while the config is fresh.
        config.set(.off(.switchedOff))
        let off = await clubSwitch.read()
        XCTAssertEqual(off.isOn, false)
        XCTAssertEqual(config.fetches, 1)
        let afterOff = await clubSwitch.readIfUnread()
        XCTAssertNil(afterOff)
    }

    /// The fetch is held until the second read has joined the first: without the hold the first could finish before
    /// the second began, and the second would rightly fetch again (seen failing on a busy Linux run).
    func testTwoSwitchReadsAtOnceShareOneConfigFetch() async throws {
        let config = Config(.off(.staleConfig), holdFetches: true)
        let clubSwitch = ClubSwitch(state: { config.state() }, refreshConfig: { await config.fetch() })
        async let first = clubSwitch.read()
        async let second = clubSwitch.read()
        let deadline = Date().addingTimeInterval(10)
        while await clubSwitch.joinedReads < 1 {
            guard Date() < deadline else { config.openFetches(); return XCTFail("the second read never joined the first") }
            await Task.yield()
        }
        config.openFetches()
        let readings = await [first, second]
        XCTAssertEqual(readings.map(\.isOn), [nil, nil])
        XCTAssertEqual(config.fetches, 1)
    }

    func testInviteLinksOnBothHostsAndTheHandOffAreClubLinksAndShareLinksAreNot() {
        let invite = ClubInvite.random()
        for host in ShareLinkURL.shareHosts {
            XCTAssertEqual(ClubIncomingLink.parse(invite.url(host: host)), .invite(invite), host)
        }
        XCTAssertEqual(ClubIncomingLink.parse(ClubInviteHandoff.url(carrying: invite)), .invite(invite))
        XCTAssertEqual(ClubIncomingLink.parse(pasted: "  \(invite.url().absoluteString)\n"), .invite(invite))
        XCTAssertEqual(ClubIncomingLink.parse(pasted: "Join my book club: \(invite.url().absoluteString)."), .invite(invite),
                       "a whole invite message pasted is still the invite, never a list lookup")
        XCTAssertEqual(ClubIncomingLink.parse(pasted: "see https://example.com/feed and <\(invite.url().absoluteString)>"), .invite(invite))
        XCTAssertEqual(ClubIncomingLink.parse(pasted: "join https://spokenmargins.com/c/\(invite.id)"), .incompleteOrDamaged)
        XCTAssertEqual(ClubIncomingLink.parse(pasted: "a show: https://example.com/feed.xml"), .notAClubLink)
        XCTAssertEqual(ClubIncomingLink.parse(URL(string: "https://spokenmargins.com/c/\(invite.id)")!), .incompleteOrDamaged)
        XCTAssertEqual(ClubIncomingLink.parse(URL(string: "https://spokenmargins.com/l/\(invite.id)#abc")!), .notAClubLink)
        XCTAssertEqual(ClubIncomingLink.parse(URL(string: "https://example.com/c/\(invite.id)#\(invite.key.fragment)")!), .notAClubLink)
        XCTAssertEqual(ClubIncomingLink.parse(URL(string: "spokenmargins://listening-edition?x=1")!), .notAClubLink)
    }

    // MARK: 9. Sender ids

    func testClubSenderIdsDifferBetweenClubsAndFromThePhonesShareId() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = SenderIdentityFileStore<SenderIDLedger>.ledger(in: folder)
        let phone = try XCTUnwrap(ledger.phoneSenderID())
        let one = try XCTUnwrap(ledger.clubSenderID(clubId: "a"))
        let two = try XCTUnwrap(ledger.clubSenderID(clubId: "b"))
        XCTAssertEqual(Set([phone, one, two]).count, 3)
        XCTAssertEqual(ledger.clubSenderID(clubId: "a"), one, "kept after the first use")
        XCTAssertEqual(ledger.phoneSenderID(), phone)
    }

    // MARK: Words

    func testEndedWordsAndTheDestinationStep() {
        XCTAssertEqual(ClubWords.ended(.idle), "Nobody posted or opened it for 90 days, so it was deleted. The Margins you got are still in your Library.")
        XCTAssertEqual(ClubWords.ended(.noFirstPost),
                       "Nobody posted in its first week, so it was deleted. The Margins you got are still in your Library.",
                       "the Design follows every reason with the Library sentence")
        XCTAssertEqual(ClubWords.ended(.takenDown), "It was taken down. The Margins you got are still in your Library.")
        XCTAssertTrue(ClubWords.isUsableClubName("Thursday Readers"))
        XCTAssertFalse(ClubWords.isUsableClubName("  "))
        XCTAssertFalse(ClubWords.isUsableClubName(String(repeating: "a", count: 101)))
    }
}

private extension ClubInvite.Parsed {
    var invite: ClubInvite? {
        if case .invite(let invite) = self { return invite }
        return nil
    }
}
