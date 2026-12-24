import Foundation
import SessionKit
import SessionKitPersistence
import Testing
@testable import AndroidCore

@Suite struct MapHandlersTests {
    private func store() throws -> SQLiteSessionStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        try store.migrate()
        return store
    }

    private func add(_ text: String, to store: SQLiteSessionStore) throws -> String {
        let id = "item-\(UUID().uuidString.lowercased())"
        try store.saveItem(Item(id: id, title: "Tides", mediaType: "text", text: text, externalReference: nil, status: "ready"))
        return id
    }

    /// Each 🌊 is one Character and two UTF-16 units, so a chapter after it must move by one more than its Character.
    private let text = "🌊🌊 The sea was the first clock. Harbours kept their hours by it. A pilot who read it well was never late at all."

    @Test func offsetsConvertBothWays() {
        let units = UTF16Offsets("a🌊b\r\nc")
        #expect(units.characterCount == 5)
        #expect((0...5).map(units.offset) == [0, 1, 3, 4, 6, 7])
        #expect(units.offset(99) == 7)
        #expect(units.characterOffset(2) == 1)
        #expect(units.characterOffset(3) == 2)
        #expect(units.characterOffset(7) == 5)
    }

    @Test func aBuiltMapPlacesChaptersInUTF16() throws {
        let store = try store()
        let id = try add(text, to: store)
        #expect(try MapHandlers.outline(itemId: id, store: store).canBuild)
        try MapHandlers.build(itemId: id, store: store)
        let outline = try MapHandlers.outline(itemId: id, store: store)
        #expect(!outline.canBuild && outline.overview != nil)
        let second = try #require(outline.chapters.dropFirst().first)
        let start = try #require(second.charStart)
        #expect(String(decoding: Array(text.utf16)[start...], as: UTF16.self).hasPrefix("Harbours"))
    }

    @Test func aPastedMapReplacesTheChaptersAndABadOneSaysWhy() throws {
        let store = try store()
        let id = try add(text, to: store)
        let good = """
        ```json
        {"schemaVersion":"listening-map.v1","overview":"Clocks.","chapters":[
          {"id":"c1","title":"Pilots","description":"d","anchor":"A pilot who read it well"}]}
        ```
        """
        try MapHandlers.paste(itemId: id, response: good, store: store)
        let chapters = try MapHandlers.chapters(itemId: id, store: store)
        #expect(chapters.map(\.title) == ["Pilots"])
        #expect(chapters.first?.charStart == text.utf16.distance(from: text.utf16.startIndex, to: try #require(text.range(of: "A pilot")).lowerBound))

        let bad = good.replacingOccurrences(of: "A pilot who read it well", with: "words that are not there")
        let failure = #expect(throws: CoreFailure.self) { try MapHandlers.paste(itemId: id, response: bad, store: store) }
        #expect(failure?.code == "bad_map" && failure?.message == "manual_map_anchor_not_found:c1")
        #expect(try MapHandlers.chapters(itemId: id, store: store).map(\.title) == ["Pilots"])
    }

    @Test func aRecordingUsesThePublishersChapterTimes() throws {
        let store = try store()
        let id = "item-episode"
        try store.saveItem(Item(
            id: id, title: "Salt", mediaType: "transcript_backed_media", text: nil, externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, url: "https://example.com/salt.mp3", durationMs: 600_000)))
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "t1", itemId: id, createdAt: Date(), timeline: MediaTimeline(
                segments: [MediaTimelineSegment(id: "s2", startMs: 9_000, endMs: 12_000, text: "Second."),
                           MediaTimelineSegment(id: "s1", startMs: 0, endMs: 9_000, text: "First.")],
                chapters: [MediaTimelineChapter(id: "ch-publisher-2", title: "Roads", startMs: 300_000, transcriptSegmentId: "s2"),
                           MediaTimelineChapter(id: "ch-publisher-1", title: "Money", description: "Wages.", startMs: 0, transcriptSegmentId: "s1")],
                durationMs: 600_000)))
        let outline = try MapHandlers.outline(itemId: id, store: store)
        #expect(outline.chapters.map(\.title) == ["Money", "Roads"])
        #expect(outline.chapters.map(\.startMs) == [0, 300_000])
        #expect(outline.chapters.first?.summary == "Wages.")
        #expect(!outline.canPaste)
    }

    private func recording(durationMs: Int?, published: Bool, in store: SQLiteSessionStore) throws -> String {
        let id = "item-\(UUID().uuidString.lowercased())"
        try store.saveItem(Item(
            id: id, title: "Salt", mediaType: "transcript_backed_media", text: nil, externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, url: "https://example.com/\(id).mp3", durationMs: durationMs)))
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "t-\(id)", itemId: id, createdAt: Date(), timeline: MediaTimeline(
                segments: [MediaTimelineSegment(id: "s1-\(id)", startMs: 0, endMs: 9_000, text: "Salt was money. Roads carried it.")],
                chapters: published
                    ? [MediaTimelineChapter(id: "c-\(id)", title: "Money", startMs: 0, transcriptSegmentId: "s1-\(id)")] : [],
                durationMs: durationMs ?? 0)))
        return id
    }

    /// A built map places a recording's chapters by percent, so without a length (or behind the publisher's own
    /// chapters) it would report success and show nothing.
    @Test func aMapIsOfferedOnlyWhenItsChaptersWouldShow() throws {
        let store = try store()
        #expect(try !MapHandlers.outline(itemId: recording(durationMs: nil, published: false, in: store), store: store).canBuild)
        #expect(try !MapHandlers.outline(itemId: recording(durationMs: 600_000, published: true, in: store), store: store).canBuild)
        let good = try recording(durationMs: 600_000, published: false, in: store)
        #expect(try MapHandlers.outline(itemId: good, store: store).canBuild)
        try MapHandlers.build(itemId: good, store: store)
        #expect(try !MapHandlers.outline(itemId: good, store: store).chapters.isEmpty)
    }

    @Test func anItemWithNoMapHasNoSkim() throws {
        let store = try store()
        let id = try add(text, to: store)
        #expect(try MapHandlers.skim(itemId: id, backward: false, positionMs: nil, charStart: 5, store: store) == nil)
    }
}

@Suite struct TimelineAndSleepTests {
    private func store() throws -> SQLiteSessionStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        try store.migrate()
        return store
    }

    private func add(_ id: String, _ title: String, _ text: String, to store: SQLiteSessionStore) throws {
        try store.saveItem(Item(id: id, title: title, mediaType: "text", text: text, externalReference: nil, status: "ready"))
    }

    @Test func aFootnoteRowSitsAtTheSentenceThatCitesIt() throws {
        let store = try store()
        let text = "🌊 The sea kept time. Pilots read it.[^1] Nobody else did.\n\n[^1]: A pilot's own tables."
        try add("a", "Tides", text, to: store)
        let row = try #require(try MapHandlers.outline(itemId: "a", store: store).elements.first { $0.kind == "cited_footnote" })
        #expect(row.label == "Footnote 1")
        #expect(row.altText == "A pilot's own tables.")
        #expect(String(decoding: Array(text.utf16)[row.charStart...], as: UTF16.self).hasPrefix("Pilots read it."))
    }

    @Test func theSleepPreviewNamesTheQueuedItemTheTimerStopsIn() throws {
        let store = try store()
        try add("a", "Tides", "Short.", to: store)
        // 1,680 characters at 14 a second is two minutes.
        try add("b", "Harbours", String(repeating: "a", count: 1_680), to: store)
        func preview(_ mode: String, left: Double? = nil, queue: [String] = ["b"]) throws -> MapHandlers.SleepReply {
            try MapHandlers.sleepPreview(.init(
                itemId: "a", queue: queue, mode: mode, secondsLeft: left, currentRemainingSeconds: 60,
                chapterRemainingSeconds: 30, speed: 1), store: store)
        }
        let minutes = try preview("minutes", left: 120)
        #expect(minutes.line == "Stops 1 min into Harbours")
        #expect(minutes.strip?.segments.map(\.seconds) == [60, 120])
        #expect(minutes.strip?.stopIndex == 1)
        #expect(try preview("item").strip?.segments.map(\.playsFraction) == [1, 0])
        #expect(try preview("chapter").strip?.stopFraction == 0.5)
        #expect(try preview("minutes", left: 30, queue: []).strip == nil)
    }
}
