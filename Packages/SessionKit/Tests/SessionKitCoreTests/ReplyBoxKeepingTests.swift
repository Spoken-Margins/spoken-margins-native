import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// A reply link is offered only once its box's record is saved (#6185): a store that won't open or a save that throws
/// leaves the sender with no link, and a saved box is found after a relaunch and collects its answer. Real SQLite; the
/// club routes and the importer are `ReplyBoxPickupTests`' stand-ins.
final class ReplyBoxKeepingTests: XCTestCase {
    private typealias Pickup = ReplyBoxPickupTests

    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private let link = URL(string: "https://spokenmargins.com/l/abc")!
    private var path = ""

    override func setUp() {
        super.setUp()
        path = FileManager.default.temporaryDirectory.appending(path: "reply-keeping-\(UUID().uuidString).sqlite").path
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        super.tearDown()
    }

    /// The server's answer to a link upload that carried `box`, and the record the sender would keep for it.
    private func made(_ box: ReplyBox) throws -> (ShareLinkMade, ReplyBoxRecord) {
        let made = ShareLinkMade(
            result: .link(link, expiresAt: nil), linkId: String(repeating: "c", count: 32), replyBox: box)
        let record = try XCTUnwrap(made.replyBoxRecord(itemId: "item-1", sharedPackageDigest: "sha256:shared", now: start))
        return (made, record)
    }

    /// A store whose every save throws, as a full disk or a locked database would.
    final class RefusingSaves: ReplyBoxStoring, @unchecked Sendable {
        let inner: SQLiteSessionStore
        init(_ inner: SQLiteSessionStore) { self.inner = inner }
        func loadReplyBoxes() throws -> [ReplyBoxRecord] { try inner.loadReplyBoxes() }
        func saveReplyBox(_ record: ReplyBoxRecord) throws { throw NSError(domain: "disk-full", code: 28) }
        func deleteReplyBox(id: String) throws { try inner.deleteReplyBox(id: id) }
        func updateReplyBox(id: String, _ change: (inout ReplyBoxRecord) throws -> Void) throws -> ReplyBoxRecord? {
            try inner.updateReplyBox(id: id, change)
        }
    }

    func testAStoreThatCannotOpenLeavesNoReplyLink() async throws {
        let (made, record) = try made(.random())
        let kept = await ReplyBoxKeeping.save(record, in: { throw CocoaError(.fileReadNoPermission) })
        XCTAssertFalse(kept)
        XCTAssertEqual(ReplyBoxKeeping.result(made.result, boxKept: kept), .useFile(.failed))
        XCTAssertTrue(ShareLinkFallback.failed.shareLinkAfterwards.allowsShareLink, "Share link stays on for another try")
    }

    func testASaveThatThrowsLeavesNoReplyLinkAndNoRecord() async throws {
        let store = try SQLiteSessionStore(path: path)
        let refusing = RefusingSaves(store)
        let (made, record) = try made(.random())
        let kept = await ReplyBoxKeeping.save(record, in: { refusing })
        XCTAssertFalse(kept)
        XCTAssertEqual(ReplyBoxKeeping.result(made.result, boxKept: kept), .useFile(.failed))
        XCTAssertEqual(try store.loadReplyBoxes(), [])
    }

    func testAKeptBoxIsFoundAfterARelaunchAndCollectsOneAnswerOnTheSharedItem() async throws {
        let server = Pickup.BoxServer(), importer = Pickup.Importer(), clock = Pickup.Clock(start)
        let box = ReplyBox.random()
        server.make(box)
        let (made, record) = try made(box)
        do {
            let store = try SQLiteSessionStore(path: path)
            let kept = await ReplyBoxKeeping.save(record, in: { store })
            XCTAssertTrue(kept)
            XCTAssertEqual(ReplyBoxKeeping.result(made.result, boxKept: kept), .link(link, expiresAt: nil), "the link is offered")
        }
        // A friend answers on the web listener; the app is relaunched with a fresh store on the same file.
        server.post(Pickup.TestPacket(item: "item-1", parents: ["sha256:shared"], sender: "Dana").data, to: box)
        let relaunched = try SQLiteSessionStore(path: path)
        let result = await ReplyBoxPickup(
            client: server.client, store: { relaunched }, importer: importer, now: { clock.now }, diagnostics: { _ in }
        ).check()

        XCTAssertEqual(result.status, .checked)
        XCTAssertEqual(result.arrivals.map(\.seq), [1])
        XCTAssertEqual(result.banner?.destination, .item(id: "item-1"))
        let saved = try XCTUnwrap(try relaunched.loadReplyBox(id: box.id))
        XCTAssertEqual(saved.answers, [.init(seq: 1, layerId: "layer-1")])
    }

    func testAOneWayLinkAndTheNoLinkResultsGoThroughAsTheyCame() {
        XCTAssertEqual(ReplyBoxKeeping.result(.link(link, expiresAt: "x"), boxKept: true), .link(link, expiresAt: "x"))
        for other: ShareLinkResult in [.useFile(.busy), .useFile(.offline), .needsConsent] {
            XCTAssertEqual(ReplyBoxKeeping.result(other, boxKept: false), other)
        }
        // The server made no box (its replies switch is off): there's no record to keep, so the link is one way.
        let oneWay = ShareLinkMade(result: .link(link, expiresAt: nil), linkId: String(repeating: "d", count: 32))
        XCTAssertNil(oneWay.replyBoxRecord(itemId: "item-1", sharedPackageDigest: "sha256:shared"))
    }
}
