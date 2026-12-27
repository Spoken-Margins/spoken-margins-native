import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
@testable import AndroidCore

/// The club mailbox server in memory: the routes `ClubClient` uses, checked by the proofs' presence only.
final class FakeClubServer: @unchecked Sendable {
    private let lock = NSLock()
    private var headers: [String: Data] = [:]
    private var posts: [String: [Data]] = [:]
    private(set) var reports: [String] = []
    var switchedOn = true
    var offline = false
    /// Runs before a request is answered, so a test can act while a check is under way.
    var willAnswer: (@Sendable (String) -> Void)?
    private(set) var requests: [String] = []

    var asked: [String] { lock.withLock { requests } }

    func answer(_ method: String, _ path: String, _ headerFields: [String: String], _ body: Data?) throws -> (status: Int, body: Data) {
        willAnswer?(path)
        return try lock.withLock {
            if offline { throw URLError(.notConnectedToInternet) }
            requests.append("\(method) \(path)")
            if path == "/api/v1/config.json" {
                return (200, Data(#"{"schema":"spokenmargins.server-config","version":1,"serial":1,"services":{"clubs":{"enabled":\#(switchedOn)}}}"#.utf8))
            }
            let parts = path.split(separator: "?")[0].split(separator: "/").map(String.init) // api v1 clubs <id> ...
            if parts.count == 3, method == "POST" {
                let object = try JSONSerialization.jsonObject(with: body!) as! [String: String]
                headers[object["id"]!] = Data(base64Encoded: object["header"]!)!
                return (201, Data("{}".utf8))
            }
            let id = parts[3]
            guard headers[id] != nil else { return (404, Data()) }
            switch (method, parts.count > 4 ? parts[4] : "", parts.count) {
            case ("POST", "posts", _):
                posts[id, default: []].append(body!)
                return (201, Data(#"{"seq":\#(posts[id]!.count)}"#.utf8))
            case ("GET", "posts", 5):
                let after = Int(path.split(separator: "=").last!)!
                let list = (1...max(1, posts[id]?.count ?? 0)).filter { $0 > after && $0 <= (posts[id]?.count ?? 0) }
                return (200, Data("{\"posts\":[\(list.map { "{\"seq\":\($0)}" }.joined(separator: ","))]}".utf8))
            case ("GET", "posts", 6):
                let number = Int(parts[5])!
                if number == 0 { return (200, headers[id]!) }
                return (200, posts[id]![number - 1])
            case ("POST", "report", 5):
                reports.append(String(decoding: body!, as: UTF8.self))
                return (200, Data(#"{"filed":true,"ref":"R-1","reasonOutstanding":true}"#.utf8))
            case ("POST", "report", 6):
                return (200, Data(#"{"ok":true}"#.utf8))
            default:
                return (404, Data())
            }
        }
    }
}

/// Two phones share one club through the handlers Kotlin calls. Each phone is its own Library folder. XCTest, so these
/// never run beside the swift-testing suites, which open Libraries of their own in the one process.
final class ClubTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("clubs-\(UUID().uuidString)")
    private let server = FakeClubServer()
    /// Set `SM_CLUB_SERVER=http://127.0.0.1:8795` to run the two-phone journey against a local `smserver`, never the live one.
    private let local = ProcessInfo.processInfo.environment["SM_CLUB_SERVER"].flatMap(URL.init(string:))

    private func call(_ method: String, _ input: [String: Any] = [:]) async throws -> [String: Any] {
        let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    private func ok(_ method: String, _ input: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) async throws -> [String: Any] {
        let reply = try await call(method, input)
        return try XCTUnwrap(reply["ok"] as? [String: Any], "\(method) \(reply)", file: file, line: line)
    }

    private func phone(_ name: String) async throws {
        _ = try await ok("core.open", ["filesDir": root.appendingPathComponent("\(name)/files").path,
                                       "cacheDir": root.appendingPathComponent("\(name)/cache").path])
        _ = try await ok("clubs.useTestServer", ["text": ""])
        let server = self.server
        ClubTransportConfiguration.shared.testStub = { try server.answer($0, $1, $2, $3) }
        if let local, local.host == "127.0.0.1" {
            ClubTransportConfiguration.shared.testStub = nil
            ClubTransportConfiguration.shared.testServer = local
        }
    }

    private func addArticle(_ text: String = "The sea comes in twice a day. The moon pulls it.") throws -> Item {
        var item = Item(id: "item-\(UUID().uuidString.lowercased())", title: "Tides", mediaType: "text",
                        text: text, externalReference: nil, status: "ready")
        item.createdAt = Date()
        try CoreContext.current().store.seed(item: item)
        return item
    }

    /// A written Margin of the listener's own on an article both phones can hold by its text.
    private func addMargin(_ text: String) throws -> (itemId: String, marginId: String) {
        let store = try CoreContext.current().store
        let item = try addArticle()
        let profile = RuntimeCapabilityProfile(id: "android", displayName: "Android", capabilities: [:])
        var session = Session(
            id: "session-\(item.id)", itemId: item.id, createdAt: Date(), updatedAt: Date(), completedAt: nil,
            status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: item.id,
            position: Position(charOffset: 0, chapterId: nil), completionPercent: 0, playbackRate: 1)
        session.position.charOffset = 0
        try store.saveSession(session)
        let engine = SessionEngine(profile: profile, repository: store)
        try engine.inspectSession(sessionId: session.id)
        let capture = try engine.beginWrittenInterjection(replyTo: nil)
        try engine.saveWrittenInterjection(captureId: capture.id, text: text)
        return (item.id, try XCTUnwrap(engine.lastSavedWrittenInterjection).id)
    }

    private func names(_ screen: [String: Any]) -> [[String: Any]] {
        (screen["threads"] as? [[String: Any]] ?? []).flatMap { $0["entries"] as? [[String: Any]] ?? [] }
    }

    /// A recording goes with the post and lands as a file on the friend's phone, which is what they hear.
    func testAFriendGetsTheRecordingAndCanMuteTheClub() async throws {
        try await phone("ana")
        let club = try await startClub()
        let item = try addArticle()
        let files = try CoreContext.current().files
        try FileManager.default.createDirectory(at: files.appendingPathComponent("SpokenMargins/interjections"), withIntermediateDirectories: true)
        // Not really audio: a Linux host checks only the header, and the bytes must arrive as they left.
        let recording = Data("\u{0}\u{0}\u{0}\u{18}ftypM4A carried byte for byte".utf8)
        try recording.write(to: files.appendingPathComponent("SpokenMargins/interjections/tide.m4a"))
        try CoreContext.current().store.saveInterjection(Interjection(
            id: "voice", itemId: item.id, sessionId: "s", targetType: .item, targetId: item.id, createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 8,
                                            anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: "interjections/tide.m4a", audioStatus: "saved", transcriptionStatus: "completed", transcript: "Listen.",
            cleanedTranscript: nil, displayText: "Listen.", status: "active"))
        _ = try await ok("clubs.post", ["appBuild": 1, "clubId": club.id, "durations": ["voice": 1_500],
                                        "items": [["itemId": item.id, "marginIds": ["voice"]]]])

        try await phone("ben")
        _ = try await ok("clubs.join", ["appBuild": 1, "link": club.link])
        _ = try addArticle()
        _ = try await ok("clubs.check", ["appBuild": 1, "clubId": club.id, "pull": true])
        let screen = try await ok("clubs.screen", ["appBuild": 1, "clubId": club.id])
        let entry = try XCTUnwrap(names(screen).first)
        XCTAssertEqual(entry["isSpoken"] as? Bool, true, "\(entry)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(entry["audioPath"] as? String))), recording)

        for muted in [true, false] {
            _ = try await ok("clubs.mute", ["clubId": club.id, "muted": muted])
            let after = try await ok("clubs.screen", ["appBuild": 1, "clubId": club.id])
            XCTAssertEqual(after["muted"] as? Bool, muted)
        }
    }

    func testAFriendHearsWhatWasPostedAndReportingHidesIt() async throws {
        try await phone("ana")
        let started = try await ok("clubs.start", ["appBuild": 1, "name": "Thursday Readers", "yourName": "Ana"])
        let clubId = try XCTUnwrap(started["clubId"] as? String)
        let link = try XCTUnwrap(started["link"] as? String)
        XCTAssert(link.contains("/c/\(clubId)#"))

        let margin = try addMargin("Twice a day, like clockwork.")
        let sheet = try await ok("clubs.postSheet", ["clubId": clubId])
        XCTAssert((sheet["groups"] as? [[String: Any]])?.count == 1)
        let posted = try await ok("clubs.post", ["appBuild": 1, "clubId": clubId, "yourName": "Ana", "durations": [String: Int](),
                                                 "items": [["itemId": margin.itemId, "marginIds": [margin.marginId]]]])
        XCTAssert(posted["confirmation"] as? String == "Posted to Thursday Readers", "\(posted) \(server.asked)")
        // A second look: the same Margin is not offered again.
        let value118 = (try await ok("clubs.postSheet", ["clubId": clubId])["groups"] as? [[String: Any]])?.isEmpty
        XCTAssert(value118 == true)
        let mine = try await ok("clubs.screen", ["appBuild": 1, "clubId": clubId])
        XCTAssert(names(mine).map { $0["name"] as? String } == ["You"])

        try await phone("ben")
        let read = try await ok("clubs.link", ["text": "Join us: \(link)."])
        XCTAssert(read["kind"] as? String == "invite" && read["joined"] as? Bool == false)
        _ = try await ok("clubs.join", ["appBuild": 1, "link": link])
        // Ben doesn't have the article yet, so the post waits for his copy rather than being dropped.
        let early = try await ok("clubs.check", ["appBuild": 1, "clubId": clubId, "pull": true])
        XCTAssert(early["newMargins"] as? Int == 0)
        XCTAssertEqual(try CoreContext.current().store.loadClubs().first?.waitingPosts.map(\.seq), [1])
        _ = try addArticle()
        let checked = try await ok("clubs.check", ["appBuild": 1, "clubId": clubId, "pull": true])
        XCTAssert(checked["newMargins"] as? Int == 1, "\(checked)")
        let theirs = try await ok("clubs.screen", ["appBuild": 1, "clubId": clubId])
        let entry = try XCTUnwrap(names(theirs).first)
        XCTAssert(entry["name"] as? String == "Ana" && entry["words"] as? String == "Twice a day, like clockwork.")
        XCTAssert(entry["isNew"] as? Bool == true)
        // Fetched again, nothing doubles.
        let value134 = try await ok("clubs.check", ["appBuild": 1, "clubId": clubId, "pull": true])["newMargins"] as? Int
        XCTAssert(value134 == 0)

        var reported = try await ok("clubs.report", ["clubId": clubId, "marginId": entry["id"]!, "category": "harassment"])
        // A second report from one address owes a written reason, which the sheet then sends with the reference.
        if let reference = reported["reference"] as? String {
            reported = try await ok("clubs.report", ["clubId": clubId, "marginId": entry["id"]!, "category": "harassment",
                                                     "reason": "It names a neighbour.", "reference": reference])
        }
        XCTAssert((reported["banner"] as? String)?.hasPrefix("Reported. Reference ") == true, "\(reported)")
        if local == nil { XCTAssert(server.reports.count == 1) }
        let after = try await ok("clubs.screen", ["appBuild": 1, "clubId": clubId])
        XCTAssert(names(after).isEmpty)
        _ = try await ok("clubs.leave", ["clubId": clubId])
        let value142 = try await ok("clubs.screen", ["appBuild": 1, "clubId": clubId])["present"] as? Bool
        XCTAssert(value142 == false)
    }

    func testNothingIsSentWithoutAClubOrWithTheSwitchOff() async throws {
        try XCTSkipIf(local != nil, "reads the in-memory server")
        try await phone("new")
        _ = try await ok("clubs.check", ["appBuild": 1, "pull": true])
        XCTAssert(server.asked.isEmpty)
        server.switchedOn = false
        let overview = try await ok("clubs.overview", ["appBuild": 1])
        XCTAssert(overview["offered"] as? Bool == false)
        let refused = try await call("clubs.start", ["appBuild": 1, "name": "Readers"])
        XCTAssert((refused["error"] as? [String: Any])?["message"] as? String == ClubClient.Failure.disabled.message)
        XCTAssert(server.asked.allSatisfy { $0 == "GET /api/v1/config.json" })
    }

    private func startClub() async throws -> (id: String, link: String) {
        let started = try await ok("clubs.start", ["appBuild": 1, "name": "Readers", "yourName": "Ana"])
        return (try XCTUnwrap(started["clubId"] as? String), try XCTUnwrap(started["link"] as? String))
    }

    private func post(_ clubId: String, _ margin: (itemId: String, marginId: String)) async throws {
        _ = try await ok("clubs.post", ["appBuild": 1, "clubId": clubId, "durations": [String: Int](),
                                        "items": [["itemId": margin.itemId, "marginIds": [margin.marginId]]]])
    }

    private func written(_ item: Item, at startChar: Int, endChar: Int) throws -> String {
        let id = "p-\(UUID().uuidString.lowercased())"
        try CoreContext.current().store.saveInterjection(Interjection(
            id: id, itemId: item.id, sessionId: "s-\(item.id)", targetType: .item, targetId: item.id, createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: startChar, endChar: endChar,
                                            anchorBefore: "", anchorAfter: "", mediaTimeMs: nil),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "completed", transcript: "Here.",
            cleanedTranscript: nil, displayText: "Here.", status: "active"))
        return id
    }

    /// The core counts characters; the player counts UTF-16 units. An emoji before the Margin is one against two.
    func testAClubMarginPointsAtTheSamePlaceAfterEmoji() async throws {
        let text = "🌊🌊🌊 Tides. The sea comes in twice a day. The moon pulls it."
        let sentence = try XCTUnwrap(text.range(of: "The moon"))
        let characters = text.distance(from: text.startIndex, to: sentence.lowerBound)
        let units = sentence.lowerBound.utf16Offset(in: text)
        XCTAssertNotEqual(characters, units)
        try await phone("ana")
        let club = try await startClub()
        let item = try addArticle(text)
        let id = try written(item, at: characters, endChar: text.count)
        try await post(club.id, (item.id, id))
        let mine = try await ok("clubs.screen", ["appBuild": 1, "clubId": club.id])
        XCTAssertEqual(names(mine).first?["charStart"] as? Int, units)

        try await phone("ben")
        _ = try await ok("clubs.join", ["appBuild": 1, "link": club.link])
        _ = try addArticle(text)
        _ = try await ok("clubs.check", ["appBuild": 1, "clubId": club.id, "pull": true])
        let theirs = try await ok("clubs.screen", ["appBuild": 1, "clubId": club.id])
        XCTAssertEqual(names(theirs).first?["charStart"] as? Int, units)
    }

    func testAClubPostKeepsItsPodcastChapter() async throws {
        try await phone("ana")
        let words = "the harbour master wrote every tide into a ledger bound in green leather"
        var item = Item(id: "episode", title: "Tide hour", mediaType: "podcast", text: nil,
                        externalReference: "https://example.com/tides/42", status: "ready")
        item.media = ItemMedia(sourceType: .remoteStream, url: "https://example.com/tides/42.mp3", durationMs: 600_000)
        item.createdAt = Date()
        try CoreContext.current().store.saveItem(item)
        try CoreContext.current().store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "timeline", itemId: item.id, createdAt: Date(),
            timeline: TranscriptTimeline(
                segments: [MediaTimelineSegment(id: "s0", startMs: 20_000, endMs: 30_000, text: words)],
                chapters: [MediaTimelineChapter(id: "c1", title: "The ledger", description: nil, startMs: 0, transcriptSegmentId: "s0")],
                durationMs: 600_000)))
        try CoreContext.current().store.saveInterjection(Interjection(
            id: "p1", itemId: item.id, sessionId: "s", targetType: .item, targetId: item.id, createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0,
                                            anchorBefore: words, anchorAfter: "", mediaTimeMs: 25_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "completed", transcript: "Green leather.",
            cleanedTranscript: nil, displayText: "Green leather.", status: "active"))
        let built = try ClubPosting.build(itemId: item.id, marginIds: ["p1"], clubId: "0", senderName: nil, durations: [:])
        XCTAssertEqual(built.selections.first?.anchor.chapterTitle, "The ledger")
    }

    /// The app left the front: what is already in flight may finish, but nothing more is asked for.
    func testAStoppedCheckAsksForNoMorePosts() async throws {
        try XCTSkipIf(local != nil, "reads the in-memory server")
        try await phone("ana")
        let club = try await startClub()
        try await post(club.id, try addMargin("One."))
        try await post(club.id, try addMargin("Two."))
        try await phone("ben")
        _ = try await ok("clubs.join", ["appBuild": 1, "link": club.link])
        server.willAnswer = { path in
            if path.hasSuffix("/posts/1") { ClubRuntime.shared.stopChecks() }
        }
        _ = try await ok("clubs.check", ["appBuild": 1, "clubId": club.id, "pull": true])
        XCTAssert(server.asked.contains { $0.hasSuffix("/posts/1") }, "\(server.asked)")
        XCTAssertFalse(server.asked.contains { $0.hasSuffix("/posts/2") }, "\(server.asked)")
    }

    func testATestComputerNeverReachesTheLiveServer() async throws {
        try XCTSkipIf(local != nil, "a local server is named")
        try await phone("offline")
        ClubTransportConfiguration.shared.testStub = nil
        XCTAssert(ClubTransportConfiguration.shared.origin == nil)
        let reply = try await call("clubs.start", ["appBuild": 1, "name": "Readers"])
        XCTAssert(reply["error"] != nil)
    }

    func testOnlyClubRoutesLeaveThePhone() {
        for path in ["/api/v1/clubs", "/api/v1/clubs/abc/posts?after=3"] { XCTAssert(ClubHTTP.isClubRoute(path), path) }
        for path in ["/api/v1/links", "/api/v1/clubsx", "/api/v1/clubs/../links", "/api/v1/clubs/a%2F", "/api/v1/clubs#x",
                     "/api/v1/clubs//x"] { XCTAssertFalse(ClubHTTP.isClubRoute(path), path) }
    }
}
