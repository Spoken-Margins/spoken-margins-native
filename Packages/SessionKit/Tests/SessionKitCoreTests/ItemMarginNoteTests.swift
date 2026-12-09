import Foundation
import XCTest
@testable import SessionKit

/// "Send one note per item when I mark it complete" (#587): the per-item note, when it is written, and its file name.
final class ItemMarginNoteTests: XCTestCase {
    private let completedAt = Date(timeIntervalSince1970: 1_777_000_000)

    // MARK: The setting

    func testEachMarginStaysTheDefaultForAnyoneWhoNeverChose() {
        XCTAssertEqual(MarginNotesShape(storedValue: nil), .eachMargin)
        XCTAssertEqual(MarginNotesShape(storedValue: "a-later-build's-shape"), .eachMargin)
        XCTAssertEqual(MarginNotesShape(storedValue: "item_on_completion"), .itemOnCompletion)
        XCTAssertTrue(MarginNotesShape.eachMargin.writesEachMargin)
        XCTAssertFalse(MarginNotesShape.itemOnCompletion.writesEachMargin, "per-item mode sends the item note instead")
    }

    func testPerMarginModeWritesNoItemNote() throws {
        let export = try buildExport(margins: [spoken("m1", at: 60_000), spoken("m2", at: 120_000)])
        XCTAssertNil(ItemMarginNote.note(shape: .eachMargin, completedAt: completedAt, exports: [export]))
    }

    // MARK: When the note is written

    func testACompletedItemGetsOneNoteHoldingEveryMarginInOrder() throws {
        // Recorded out of order: the listener sought back to record the earlier one last. Ids sort the wrong way too.
        let export = try buildExport(margins: [
            spoken("a-later-in-episode", at: 754_000, says: "Second thought.", recordedAt: completedAt.addingTimeInterval(-600)),
            spoken("b-earlier-in-episode", at: 60_000, says: "First thought.", recordedAt: completedAt.addingTimeInterval(-60)),
        ])
        let note = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [export]))

        let properties = try FrontmatterParser.parse(note.markdown)
        XCTAssertEqual(properties["title"], .string("Episode 12"))
        XCTAssertEqual(properties["source"], .string("https://example.com/episodes/12"))
        XCTAssertEqual(properties["author"], .string("The Show"))
        XCTAssertEqual(properties["created"], .plain("2026-04-24T03:06:40Z"))
        XCTAssertEqual(properties["item_id"], .string("item-1"))
        XCTAssertEqual(properties["margin_count"], .plain("2"))
        XCTAssertEqual(properties["tags"], .list(["spoken-margins"]))
        XCTAssertEqual(Array(properties.keys).sorted(), ["author", "created", "item_id", "margin_count", "source", "tags", "title"])

        // The body is the session export the listener already uses.
        XCTAssertTrue(note.markdown.contains("\n# Episode 12\n"), note.markdown)
        XCTAssertFalse(note.markdown.contains("AI Handoff"), note.markdown)
        let first = try XCTUnwrap(note.markdown.range(of: "First thought."))
        let second = try XCTUnwrap(note.markdown.range(of: "Second thought."))
        XCTAssertLessThan(first.lowerBound, second.lowerBound, "Margins in listening order")
        XCTAssertTrue(note.markdown.contains("#### 12:34 — Listener interjection"), note.markdown)
    }

    /// #6003: notes already in the folder carry the old heading. The heading change alone must not rewrite them, add
    /// a second copy, or make an untouched note look edited; a real edit stays the listener's, and a later real change
    /// still updates the same file.
    func testANoteWrittenUnderTheOldHeadingIsNeitherRewrittenDuplicatedNorTakenForAnEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = AutomaticMarginWriter(journalURL: root.appendingPathComponent("journal.json"))
        let margins = [spoken("m1", at: 60_000)]
        let current = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [try buildExport(margins: margins)]))
        let legacyMarkdown = current.markdown.replacingOccurrences(
            of: "\n# Episode 12\n", with: "\n# Spoken Margins AI Handoff: Episode 12\n")
        XCTAssertNotEqual(legacyMarkdown, current.markdown, "the fixture really carries the old heading")
        let file = folder.appendingPathComponent(current.fileName)

        // What the last shipped build did: wrote the note under the old heading.
        _ = try await writer.deliver([.init(id: current.id, markdown: legacyMarkdown, fileName: current.fileName)], to: folder, destinationID: "vault")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), legacyMarkdown)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date

        // The same note under this build: left exactly as it is.
        let same = try await writer.deliverReportingKeptEdits(
            [.init(id: current.id, markdown: current.markdown, fileName: current.fileName)], to: folder, destinationID: "vault")
        XCTAssertEqual(same.summary, MarginNoteDelivery.Summary(saved: 1, keptEdits: 0))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), legacyMarkdown, "not rewritten")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [current.fileName], "no second copy")

        // A real change to the note still updates the same file, under the new heading.
        let more = try XCTUnwrap(ItemMarginNote.note(
            shape: .itemOnCompletion, completedAt: completedAt,
            exports: [try buildExport(margins: margins + [spoken("m2", at: 120_000)])]))
        _ = try await writer.deliver([.init(id: more.id, markdown: more.markdown, fileName: more.fileName)], to: folder, destinationID: "vault")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), more.markdown)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testAnEditedNoteUnderTheOldHeadingStaysTheListenersEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = AutomaticMarginWriter(journalURL: root.appendingPathComponent("journal.json"))
        let current = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [try buildExport(margins: [spoken("m1", at: 60_000)])]))
        let legacyMarkdown = current.markdown.replacingOccurrences(
            of: "\n# Episode 12\n", with: "\n# Spoken Margins AI Handoff: Episode 12\n")
        let file = folder.appendingPathComponent(current.fileName)
        _ = try await writer.deliver([.init(id: current.id, markdown: legacyMarkdown, fileName: current.fileName)], to: folder, destinationID: "vault")
        let edited = legacyMarkdown + "\nMy own line.\n"
        try Data(edited.utf8).write(to: file)

        let result = try await writer.deliverReportingKeptEdits(
            [.init(id: current.id, markdown: current.markdown, fileName: current.fileName)], to: folder, destinationID: "vault")
        XCTAssertEqual(result.keptEditIDs, [current.id])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testTheLegacyHeadingsAreOnlyTheHeadingsRenderWrites() {
        let text = "---\ntitle: \"A\"\n---\n# A\n\nbody\n\n# Quoted heading in a line\nnot a heading\n\n# B\n\n## Margin\n"
        XCTAssertEqual(
            SessionExportMarkdownRenderer.withLegacyHeadings(text),
            "---\ntitle: \"A\"\n---\n# Spoken Margins AI Handoff: A\n\nbody\n\n# Quoted heading in a line\nnot a heading\n\n# Spoken Margins AI Handoff: B\n\n## Margin\n")
    }

    func testListeningAgainDoesNotChangeTheNote() throws {
        let margins = [spoken("m1", at: 60_000)]
        let finished = try buildExport(margins: margins, completionPercent: 100)
        let replaying = try buildExport(margins: margins, completionPercent: 37)
        let first = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [finished]))
        let later = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [replaying]))
        XCTAssertEqual(first.markdown, later.markdown, "the writer would otherwise rewrite the note every pass")
        XCTAssertFalse(first.markdown.contains("Completion:"), first.markdown)
    }

    func testAnItemNotCompleteWritesNothing() throws {
        let export = try buildExport(margins: [spoken("m1", at: 60_000)])
        XCTAssertNil(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: nil, exports: [export]))
    }

    func testAnItemWithNoMarginsWritesNothing() throws {
        let empty = try buildExport(margins: [])
        XCTAssertNil(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [empty]))
        XCTAssertNil(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: []))
        let wordless = try buildExport(margins: [written("w1", says: "  ")])
        XCTAssertNil(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [wordless]),
                     "a written Margin with no words gets no note in per-Margin mode either")
    }

    func testCompletingAgainRewritesTheSameFileWithTheNewDate() throws {
        let export = try buildExport(margins: [spoken("m1", at: 60_000)])
        let first = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [export]))
        // Mark Unfinished, then complete again a day later.
        XCTAssertNil(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: nil, exports: [export]))
        let again = try XCTUnwrap(ItemMarginNote.note(
            shape: .itemOnCompletion, completedAt: completedAt.addingTimeInterval(86_400), exports: [export]
        ))
        XCTAssertEqual(again.fileName, first.fileName)
        XCTAssertEqual(again.id, first.id)
        XCTAssertNotEqual(again.markdown, first.markdown, "the new completion date reaches the file")
        XCTAssertEqual(try FrontmatterParser.parse(again.markdown)["created"], .plain("2026-04-25T03:06:40Z"))
    }

    func testMarginsFromEverySessionOfTheItemAreCounted() throws {
        let earlier = try buildExport(sessionId: "session-a", margins: [spoken("m1", at: 60_000)])
        let later = try buildExport(sessionId: "session-b", margins: [spoken("m2", at: 90_000), spoken("m3", at: 95_000)])
        let note = try XCTUnwrap(ItemMarginNote.note(shape: .itemOnCompletion, completedAt: completedAt, exports: [earlier, later]))
        XCTAssertEqual(try FrontmatterParser.parse(note.markdown)["margin_count"], .plain("3"))
    }

    // MARK: The file name

    func testTheFileNameIsTheTitleWithoutPathCharactersAndStaysPerItem() {
        let name = ItemMarginNote.fileName(title: "Critical / Reading: Notes", itemId: "item-1")
        XCTAssertTrue(name.hasPrefix("Critical Reading Notes — Margins "), name)
        XCTAssertTrue(name.hasSuffix(".md"))
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(":"))
        XCTAssertEqual(name, ItemMarginNote.fileName(title: "Critical / Reading: Notes", itemId: "item-1"))
        XCTAssertNotEqual(name, ItemMarginNote.fileName(title: "Critical / Reading: Notes", itemId: "item-2"),
                          "two items with the same title don't overwrite each other")
        XCTAssertTrue(ItemMarginNote.fileName(title: " / ", itemId: "item-1").hasPrefix("Untitled — Margins "))
    }

    func testCharactersShareFoldersRefuseAreDropped() {
        let name = ItemMarginNote.fileName(title: #"Why now? "Quoted" <a|b>*."#, itemId: "item-1")
        XCTAssertTrue(name.hasPrefix("Why now Quoted a b — Margins "), name)
    }

    func testALongTitleInAnyScriptStaysUnderTheFileNameLimit() {
        let japanese = String(repeating: "日本語のポッドキャスト", count: 20)
        let emoji = String(repeating: "👩‍👩‍👧‍👦", count: 40)
        for title in [japanese, emoji, String(repeating: "a", count: 400)] {
            let name = ItemMarginNote.fileName(title: title, itemId: "item-1")
            XCTAssertLessThanOrEqual(name.utf8.count, 255, name)
            XCTAssertTrue(name.hasSuffix(".md"))
        }
    }

    func testTheItemNoteNeverSharesAKeyWithAMarginNote() {
        // Margin notes use "<session id>:<margin id>".
        XCTAssertEqual(ItemMarginNote.noteID(itemId: "item-1"), "item:item-1")
    }

    // MARK: Fixtures

    private let item = Item(
        id: "item-1", title: "Episode 12", mediaType: "audio", text: nil,
        externalReference: "https://example.com/episodes/12", status: "ready",
        media: ItemMedia(sourceType: .nativeMediaFile, url: "https://cdn.example.com/12.mp3", durationMs: 3_600_000),
        author: "The Show"
    )

    private func spoken(_ id: String, at mediaTimeMs: Int, says text: String = "A thought.", recordedAt: Date? = nil) -> Interjection {
        var margin = margin(id, kind: nil, mediaTimeMs: mediaTimeMs, text: text)
        margin.createdAt = recordedAt ?? completedAt
        return margin
    }

    private func written(_ id: String, says text: String) -> Interjection {
        margin(id, kind: .written, mediaTimeMs: nil, text: text)
    }

    private func margin(_ id: String, kind: InterjectionCaptureKind?, mediaTimeMs: Int?, text: String) -> Interjection {
        Interjection(
            id: id, itemId: item.id, sessionId: "", targetType: .item, targetId: item.id,
            createdAt: completedAt, roughPercent: 0,
            anchor: Anchor(anchorType: mediaTimeMs == nil ? .text : .media, startChar: 0, endChar: 0,
                           anchorBefore: "Before.", anchorAfter: "After.", mediaTimeMs: mediaTimeMs),
            audioPath: nil, audioStatus: kind == .written ? "discarded" : "saved",
            transcriptionStatus: "transcribed", transcript: text, cleanedTranscript: nil,
            displayText: text, status: "active", captureKind: kind
        )
    }

    /// One session's export, built with the notes-folder gatherer's options for a whole session.
    private func buildExport(
        sessionId: String = "session-1", margins: [Interjection], completionPercent: Int = 100
    ) throws -> SessionExport {
        let session = Session(id: sessionId, itemId: item.id, status: completionPercent == 100 ? "completed" : "in_progress",
                              phase: .itemPlayback, currentTargetType: .transcriptBackedMedia, currentTargetId: item.id,
                              position: Position(), completionPercent: completionPercent, playbackRate: 1)
        var byId: [String: Interjection] = [:]
        for var margin in margins {
            margin.sessionId = sessionId
            byId[margin.id] = margin
        }
        let repository = InMemorySessionRepository(items: [item.id: item], sessions: [session.id: session], interjections: byId)
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "margin-output", displayName: "Margin output", capabilities: [:]),
            repository: repository
        )
        return try engine.buildExport(options: ExportOptions(
            sessionId: session.id,
            includeFullText: false, includeReference: true, includeListeningMap: false,
            includeInterjections: true, includeTurns: false
        ))
    }
}
