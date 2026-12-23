import Foundation
import SessionKitFeeds
import XCTest

/// A feed longer than the entry limit keeps its newest entries by date, not the first in the file (#6464).
final class FeedNewestEntriesTests: XCTestCase {
    private static let count = 250
    private static let start = Date(timeIntervalSince1970: 1_600_000_000)

    private static func date(_ index: Int) -> Date { start.addingTimeInterval(Double(index) * 86_400) }

    private static func rfc822(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    private static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    /// Episode numbers in the order the file lists them; nil dates leave `pubDate` out.
    private static func rss(_ order: [Int], dated: Bool = true) -> Data {
        let items = order.map { n in
            let pub = dated ? "<pubDate>\(rfc822(date(n)))</pubDate>" : ""
            return """
            <item><title>Episode \(n)</title><guid>ep-\(n)</guid><link>https://example.com/\(n)</link>\(pub)\
            <enclosure url="https://example.com/\(n).mp3" type="audio/mpeg" length="1000"/></item>
            """
        }.joined(separator: "\n")
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Serial</title><link>https://example.com</link>
        \(items)
        </channel></rss>
        """.utf8)
    }

    private static func jsonFeed(_ order: [Int]) -> Data {
        let items = order.map { n in
            #"{"id":"ep-\#(n)","url":"https://example.com/\#(n)","title":"Episode \#(n)","date_published":"\#(iso(date(n)))"}"#
        }.joined(separator: ",")
        return Data(#"{"version":"https://jsonfeed.org/version/1.1","title":"Serial","items":[\#(items)]}"#.utf8)
    }

    private func ids(_ data: Data) throws -> [String] { try FeedParser().parse(data: data).items.map(\.id) }

    func testOldestFirstRSSKeepsItsNewestEpisodes() throws {
        let kept = try ids(Self.rss(Array(0..<Self.count)))
        XCTAssertEqual(kept.count, 200)
        XCTAssertTrue(kept.contains("ep-\(Self.count - 1)"), "the newest episode, last in the file, is kept")
        XCTAssertEqual(kept, (Self.count - 200..<Self.count).map { "ep-\($0)" }, "the 200 newest, in file order")
        let marked = try FeedParser().parse(data: Self.rss(Array(0..<Self.count))).itemIDsKeptOverFileOrder
        XCTAssertEqual(marked, Set((200..<Self.count).map { "ep-\($0)" }), "only the items past the first 200 in the file")
    }

    func testOldestFirstJSONFeedKeepsItsNewestEpisodes() throws {
        let kept = try ids(Self.jsonFeed(Array(0..<Self.count)))
        XCTAssertEqual(kept.count, 200)
        XCTAssertEqual(kept, (Self.count - 200..<Self.count).map { "ep-\($0)" })
        let marked = try FeedParser().parse(data: Self.jsonFeed(Array(0..<Self.count))).itemIDsKeptOverFileOrder
        XCTAssertEqual(marked, Set((200..<Self.count).map { "ep-\($0)" }))
    }

    func testNewestFirstFeedsKeepExactlyTheirFirstEntries() throws {
        let newestFirst = Array((0..<Self.count).reversed())
        let expected = newestFirst.prefix(200).map { "ep-\($0)" }
        XCTAssertEqual(try ids(Self.rss(newestFirst)), expected)
        XCTAssertEqual(try ids(Self.jsonFeed(newestFirst)), expected)
        XCTAssertEqual(try FeedParser().parse(data: Self.rss(newestFirst)).itemIDsKeptOverFileOrder, [])
        XCTAssertEqual(try FeedParser().parse(data: Self.jsonFeed(newestFirst)).itemIDsKeptOverFileOrder, [])
    }

    func testUndatedFeedKeepsItsFirstEntries() throws {
        let kept = try ids(Self.rss(Array(0..<Self.count), dated: false))
        XCTAssertEqual(kept, (0..<200).map { "ep-\($0)" })
    }

    func testAShuffledFeedKeepsTheNewestByDate() throws {
        var order = Array(0..<Self.count)
        var rng = SeededGenerator(seed: 6464)
        order.shuffle(using: &rng)
        let kept = try FeedParser().parse(data: Self.rss(order)).items
        XCTAssertEqual(Set(kept.map(\.id)), Set((Self.count - 200..<Self.count).map { "ep-\($0)" }))
        XCTAssertEqual(kept.map(\.id), order.filter { $0 >= Self.count - 200 }.map { "ep-\($0)" }, "file order is kept")
    }

    // MARK: The window itself

    func testTiesKeepTheEarlierEntry() {
        var window = NewestFeedEntries<String>(limit: 2)
        let day = Self.start
        window.offer("a", date: day)
        window.offer("b", date: day)
        window.offer("c", date: day)
        XCTAssertEqual(window.elements, ["a", "b"])
        window.offer("d", date: day.addingTimeInterval(1))
        XCTAssertEqual(window.elements, ["a", "d"], "the later of two equally old entries goes")
        XCTAssertEqual(window.keptOverEarlier, ["d"])
    }

    func testUndatedEntriesNeitherDisplaceNorAreDisplaced() {
        var window = NewestFeedEntries<String>(limit: 2)
        window.offer("undated", date: nil)
        window.offer("old", date: Self.start)
        window.offer("also undated", date: nil)
        XCTAssertEqual(window.elements, ["undated", "old"])
        window.offer("new", date: Self.date(5))
        XCTAssertEqual(window.elements, ["undated", "new"])
        window.offer("newer", date: Self.date(6))
        XCTAssertEqual(window.elements, ["undated", "newer"])
        window.offer("older", date: Self.date(1))
        XCTAssertEqual(window.elements, ["undated", "newer"])
    }

    func testZeroLimitKeepsNothing() {
        var window = NewestFeedEntries<Int>(limit: 0)
        window.offer(1, date: Self.start)
        XCTAssertEqual(window.elements, [])
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E9B9
        z = (z ^ (z >> 27)) &* 0x94D4_9CEB_133F_11EB
        return z ^ (z >> 31)
    }
}
