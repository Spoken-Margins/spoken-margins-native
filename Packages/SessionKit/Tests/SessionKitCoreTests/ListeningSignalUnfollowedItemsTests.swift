import Foundation
@testable import SessionKit
import SessionKitPersistence
import XCTest

/// #5870: Export Listening Signals held only items from followed feeds. A page shared in from
/// Safari, with eight spoken Margins, left no row at all, so an assistant reading the export said
/// the owner hadn't read an essay he had margined. Every Library item is logged now; one with no
/// followed source carries `subscription_kind: none` and never counts toward ranking a feed.
final class ListeningSignalUnfollowedItemsTests: XCTestCase {
    private var root: URL!
    private let epoch = Date(timeIntervalSince1970: 1_764_536_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("unfollowed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private struct Intake {
        var name: String
        var item: Item
        var sourceId: String
        var sourceTitle: String
        var contentKind: String
    }

    /// One item shaped like each way in that isn't a follow, as the importers store them.
    private var intakes: [Intake] {
        [
            Intake(name: "Safari extension",
                   item: Item(id: "item-browser-pace", title: "We Must Pace the Frontier, Part 2", mediaType: "text", text: "Words",
                              externalReference: "https://www.darioamodei.com/essay/pace-2", status: "ready", externalReferenceType: "url"),
                   sourceId: "none-darioamodei.com", sourceTitle: "darioamodei.com", contentKind: "article"),
            Intake(name: "share sheet with a site name",
                   item: Item(id: "item-share", title: "Queues", mediaType: "text", text: "Words",
                              externalReference: "https://example.org/queues", status: "ready", externalReferenceType: "url",
                              sourceTitle: "Systems Weekly"),
                   sourceId: "none-systems-weekly", sourceTitle: "Systems Weekly", contentKind: "article"),
            Intake(name: "pasted podcast link",
                   item: Item(id: "item-episode", title: "Episode 12", mediaType: "podcast", text: nil,
                              externalReference: "https://podcasts.apple.com/us/podcast/id1?i=2", status: "ready",
                              externalReferenceType: "url",
                              media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.net/ep12.mp3", durationMs: 1_800_000)),
                   sourceId: "none-podcasts.apple.com", sourceTitle: "podcasts.apple.com", contentKind: "podcast"),
            Intake(name: "PDF from Files",
                   item: Item(id: "item-pdf", title: "Attention Is All You Need", mediaType: "pdf", text: "Words",
                              externalReference: "file:///private/var/mobile/attention.pdf", status: "ready", externalReferenceType: "file"),
                   sourceId: "none-pdf", sourceTitle: "PDFs", contentKind: "pdf"),
            Intake(name: "EPUB",
                   item: Item(id: "item-epub", title: "A Book", mediaType: "epub", text: "Words",
                              externalReference: "book.epub", status: "ready", externalReferenceType: "epub"),
                   sourceId: "none-book", sourceTitle: "Books", contentKind: "book"),
            Intake(name: "Markdown note from an Obsidian vault",
                   item: Item(id: "item-md", title: "Reading list", mediaType: "text", text: "# Notes",
                              externalReference: "file:///vault/Reading%20list.md", status: "ready", externalReferenceType: "file"),
                   sourceId: "none-document", sourceTitle: "Documents", contentKind: "document"),
        ]
    }

    func testListensMarginsAndFinishesOnItemsWithNoFollowedSourceAreExported() throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        // A followed feed exists, so the log has feed rows too, and these items match none of it.
        try store.saveFeedSubscription(FeedSubscription(id: "subscription", source: SourceIdentity(
            id: "source", kind: .articleFeed, canonicalURL: "https://feeds.example.com/notes", host: "feeds.example.com", title: "Notes")))
        let recorder = ListeningSignalRecorder(fileURL: root.appendingPathComponent("signals/i4-engagement.jsonl"), flushDelay: 60)
        let collector = ListeningSignalCollector(recorder: recorder)

        for (index, intake) in intakes.enumerated() {
            try store.saveItem(intake.item)
            let start = epoch.addingTimeInterval(Double(index) * 100)
            for second in 0...3 {
                collector.playbackProgress(itemId: intake.item.id, status: .playing, repository: store,
                                           at: start.addingTimeInterval(Double(second)))
            }
            collector.endListening()
            collector.record(.margin(kind: .spoken, length: 20), itemId: intake.item.id, repository: store, at: start.addingTimeInterval(4))
            collector.record(.finish, itemId: intake.item.id, repository: store, at: start.addingTimeInterval(5))
        }

        let exported = try XCTUnwrap(try collector.exportCopy(to: root.appendingPathComponent("export")))
        let rows = ListeningSignalRecorder.read(exported)
        let lines = try String(contentsOf: exported, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, rows.count, "every written line reads back")

        for intake in intakes {
            let itemId = ListeningSignalContext.unfollowedItemId(intake.item.id)
            XCTAssertFalse(itemId.contains(intake.item.id), "the Library id, which can hold a slug of the link, is not logged")
            let itemRows = rows.filter { $0.item?.id == itemId }
            XCTAssertEqual(itemRows.map(\.event.name), ["listened", "margin", "finish"], intake.name)
            for row in itemRows {
                XCTAssertEqual(row.source.id, intake.sourceId, intake.name)
                XCTAssertEqual(row.source.title, intake.sourceTitle, intake.name)
                XCTAssertEqual(row.source.subscriptionKind, "none", intake.name)
                XCTAssertEqual(row.source.contentKind, intake.contentKind, intake.name)
                                XCTAssertEqual(row.item?.title, intake.item.title, intake.name)
            }
        }
        // Rows for unfollowed items say so in their version; no row carries a link.
        for line in lines {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertEqual(object["schema_version"] as? String, "i4-engagement.2")
            XCTAssertFalse(line.contains("://"), String(line))
        }
        XCTAssertEqual(rows.compactMap(\.item?.durationSeconds), [1_800, 1_800, 1_800], "the episode's own duration is on each of its rows")
    }

    func testFollowedItemsKeepTheirVersionOneRowsAndRankingIgnoresUnfollowedOnes() throws {
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        try store.saveFeedSubscription(FeedSubscription(id: "subscription", source: SourceIdentity(
            id: "source", kind: .articleFeed, canonicalURL: "https://example.com/feed", host: "example.com", title: "Notes")))
        try store.saveFeedEntry(FeedEntry(id: "entry", subscriptionId: "subscription", canonicalURL: "https://example.com/posts/1",
                                          title: "One", publishedAt: epoch, state: .imported))
        try store.saveItem(Item(id: "followed", title: "One", mediaType: "text", text: "Words",
                                externalReference: "https://example.com/posts/1", status: "ready", sourceURL: "https://example.com/feed"))
        try store.saveItem(Item(id: "browser", title: "Elsewhere", mediaType: "text", text: "Words",
                                externalReference: "https://elsewhere.net/a", status: "ready"))
        let recorder = ListeningSignalRecorder(fileURL: root.appendingPathComponent("i4-engagement.jsonl"), flushDelay: 60)
        let collector = ListeningSignalCollector(recorder: recorder)
        collector.record(.margin(kind: .written, length: 9), itemId: "followed", repository: store, at: epoch)
        collector.record(.margin(kind: .written, length: 9), itemId: "browser", repository: store, at: epoch)
        collector.record(.finish, itemId: "browser", repository: store, at: epoch)
        collector.flush()

        let lines = try String(contentsOf: recorder.fileURL, encoding: .utf8).split(separator: "\n").map(String.init)
        guard lines.count == 3 else { return XCTFail("expected three rows, got \(lines)") }
        XCTAssertTrue(lines[0].contains(#""schema_version":"i4-engagement.1""#), lines[0])
        XCTAssertTrue(lines[0].contains(#""id":"entry""#), "the followed item keeps its feed entry id: \(lines[0])")
        XCTAssertTrue(lines[0].contains(#""subscription_kind":"article_feed""#), lines[0])
        XCTAssertTrue(lines[1].contains(#""schema_version":"i4-engagement.2""#), lines[1])

        let signals = FollowingSignalLog.signals(contentsOf: recorder.fileURL)
        XCTAssertEqual(Set(signals.keys), ["source"], "an unfollowed site ranks nothing and suggests nothing")
        XCTAssertEqual(signals["source"]?.marginCount, 1)
    }

    func testWebHostAndSourceKeyTable() {
        let hosts: [(String?, String?)] = [
            ("https://www.Example.com/a?b=c", "example.com"),
            ("http://sub.example.co.uk", "sub.example.co.uk"),
            ("HTTPS://WWW.EXAMPLE.COM", "example.com"),
            ("  https://example.com/x  ", "example.com"),
            ("file:///tmp/a.pdf", nil),
            ("feed://example.com/rss", nil),
            ("book.epub", nil),
            ("", nil),
            (nil, nil),
            ("https://", nil),
            ("https://www.", nil),
        ]
        for (link, expected) in hosts {
            XCTAssertEqual(ListeningSignalContext.webHost(link), expected, link ?? "nil")
        }
        let keys: [(String, String)] = [
            ("Systems Weekly", "systems-weekly"),
            ("  Systems   Weekly  ", "systems-weekly"),
            ("SYSTEMS WEEKLY", "systems-weekly"),
            ("darioamodei.com", "darioamodei.com"),
            ("Café Ölçü", "café-ölçü"),
            ("新闻 播客", "新闻-播客"),
            ("a/b:c", "a-b-c"),
            ("...", "untitled"),
            ("", "untitled"),
            ("Ends with dot.", "ends-with-dot"),
            (String(repeating: "x", count: 500), String(repeating: "x", count: 500)),
        ]
        for (name, expected) in keys {
            XCTAssertEqual(ListeningSignalContext.sourceKey(name), expected, name)
        }
    }

    func testTheOnboardingTourLogsNothing() {
        let tour = Item(id: "tour", title: "Welcome", mediaType: "guided_tour", text: "Hi", externalReference: nil,
                        status: "ready", externalReferenceType: "guided_onboarding")
        XCTAssertNil(ListeningSignalContext.unfollowedContext(for: tour))
    }

    /// A title that is itself a link never reaches the log as one, and a slug of the link in the
    /// Library id (`item-browser-…-https-host-path`) doesn't either.
    func testNoLinkReachesARowThroughATitleOrTheItemId() throws {
        let names: [(String?, String?)] = [
            ("https://secret.example/feed?token=abc", "secret.example"),
            ("Feed at feed://secret.example/abc", nil),
            ("Systems Weekly", "Systems Weekly"),
            ("   ", nil),
            (nil, nil),
        ]
        for (name, expected) in names {
            XCTAssertEqual(ListeningSignalContext.displayName(name), expected, name ?? "nil")
        }
        var item = Item(id: "item-browser-https-host-example-private-path-token-abc", title: "A page", mediaType: "text",
                        text: "Words", externalReference: "https://host.example/private/path?token=abc", status: "ready",
                        externalReferenceType: "url")
        item.showTitle = "https://host.example/private/path"
        let context = try XCTUnwrap(ListeningSignalContext.unfollowedContext(for: item))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let row = String(decoding: try encoder.encode(ListeningSignal(event: .finish, at: epoch, source: context.source, item: context.item)), as: UTF8.self)
        for secret in ["private", "path", "token", "https"] {
            XCTAssertFalse(row.contains(secret), "\(secret) in \(row)")
        }
        XCTAssertEqual(context.source.id, "none-host.example")
        XCTAssertEqual(context.item.id, ListeningSignalContext.unfollowedItemId(item.id))
        XCTAssertEqual(context.item.id, ListeningSignalContext.unfollowedItemId(item.id), "stable across calls")
        XCTAssertEqual(context.item.id.count, "library-".count + 24)
    }
}
