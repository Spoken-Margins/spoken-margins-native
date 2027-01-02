import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import SessionKitTestInputs
import XCTest

// #5475 "Find the good parts": stops a listener's AI (or a person) marks on a long article, carried by a link list's
// entries, placed in the item's text and stored as a silent stop layer that Skim goes to stop by stop.

private func listJSON(by: String? = "Claude", madeBy: String? = nil, entries: String) -> Data {
    var head = "\"schemaVersion\": \"spoken-margins.link-list.v1\""
    if let by { head += ", \"by\": \"\(by)\"" }
    if let madeBy { head += ", \"madeBy\": \"\(madeBy)\"" }
    return Data("{ \(head), \"entries\": [\(entries)] }".utf8)
}

private func reply(_ data: Data, file: StaticString = #filePath, line: UInt = #line) -> LinkListFile? {
    guard case .linkList(let list) = LinkListFile.recognize(data) else {
        XCTFail("not read as a link list", file: file, line: line)
        return nil
    }
    return list
}

private let quoteA = "The case for a fast takeoff rests almost entirely on one assumption"

final class StopLayerReplyTests: XCTestCase {
    func testAListWithStopsKeepsThemWithByAndMaker() throws {
        let list = try XCTUnwrap(reply(listJSON(entries: """
            { "url": "https://example.org/a", "title": "A", "stops": [ { "quote": "\(quoteA)", "note": "Why" } ] }
            """)))
        let stops = try XCTUnwrap(list.stopReply)
        XCTAssertEqual(stops.by, "Claude")
        XCTAssertEqual(stops.madeBy, .ai)
        XCTAssertEqual(stops.entries.first?.stops, [StopLayerReply.Stop(quote: quoteA, note: "Why")])
        XCTAssertEqual(list.entries.map(\.url), ["https://example.org/a"], "the entry is still an item to add")
    }

    func testAListWithoutStopsHasNoStopReply() throws {
        let list = try XCTUnwrap(reply(listJSON(entries: "{ \"url\": \"https://example.org/a\" }")))
        XCTAssertNil(list.stopReply)
    }

    /// The table of neighbouring inputs the Design names.
    func testNeighbouringInputs() throws {
        struct Row { let name: String; let stop: String; let kept: Bool; let note: String? }
        let rows: [Row] = [
            Row(name: "straight", stop: "{ \"quote\": \"\(quoteA)\", \"note\": \"n\" }", kept: true, note: "n"),
            Row(name: "curly quotes in the quote", stop: "{ \"quote\": \"The \u{201C}fast takeoff\u{201D} case rests almost entirely on it\", \"note\": \"n\" }", kept: true, note: "n"),
            Row(name: "NFD accents", stop: "{ \"quote\": \"Le re\u{0301}sume\u{0301} de l'argument tient en une phrase\", \"note\": \"n\" }", kept: true, note: "n"),
            Row(name: "extra whitespace", stop: "{ \"quote\": \"   \(quoteA)   \", \"note\": \"  n  \" }", kept: true, note: "n"),
            Row(name: "a 20-character quote", stop: "{ \"quote\": \"Twenty chars exactly\", \"note\": \"n\" }", kept: false, note: "n"),
            Row(name: "CJK with no spaces", stop: "{ \"quote\": \"再帰的自己改善がどれほど近いかについての証拠を検討する本論文の中心的主張\", \"note\": \"n\" }", kept: true, note: "n"),
            Row(name: "an empty note", stop: "{ \"quote\": \"\(quoteA)\", \"note\": \"\" }", kept: false, note: nil),
            Row(name: "no quote", stop: "{ \"note\": \"n\" }", kept: false, note: "n"),
            Row(name: "not an object", stop: "\"just a string\"", kept: false, note: nil),
        ]
        for row in rows {
            let list = try XCTUnwrap(reply(listJSON(entries: "{ \"url\": \"https://example.org/a\", \"stops\": [\(row.stop)] }")), row.name)
            let entry = try XCTUnwrap(list.stopReply?.entries.first, row.name)
            XCTAssertEqual(entry.stops.count, row.kept ? 1 : 0, row.name)
            if row.kept {
                XCTAssertEqual(entry.stops.first?.note, row.note, row.name)
                XCTAssertEqual(entry.stops.first?.quote, entry.stops.first?.quote.precomposedStringWithCanonicalMapping, "\(row.name): NFC")
            } else {
                XCTAssertEqual(entry.dropped.count, 1, row.name)
                XCTAssertEqual(entry.dropped.first?.note, row.note, row.name)
            }
        }
    }

    func testThirteenStopsKeepTheFirstTwelve() throws {
        let stops = (1...13).map { "{ \"quote\": \"\(quoteA) number \($0)\", \"note\": \"n\($0)\" }" }.joined(separator: ",")
        let list = try XCTUnwrap(reply(listJSON(entries: "{ \"url\": \"https://example.org/a\", \"stops\": [\(stops)] }")))
        let entry = try XCTUnwrap(list.stopReply?.entries.first)
        XCTAssertEqual(entry.stops.count, 12)
        XCTAssertEqual(entry.stops.last?.note, "n12")
    }

    func testALongNoteIsCutAtAWordAndAQuoteAtAThousand() throws {
        let note = String(repeating: "word ", count: 80) // 400 characters
        let quote = String(repeating: "a", count: 1_500)
        let list = try XCTUnwrap(reply(listJSON(entries: "{ \"url\": \"https://example.org/a\", \"stops\": [ { \"quote\": \"\(quote)\", \"note\": \"\(note)\" } ] }")))
        let stop = try XCTUnwrap(list.stopReply?.entries.first?.stops.first)
        XCTAssertLessThanOrEqual(stop.note.count, StopLayerReply.maxNoteCharacters)
        XCTAssertTrue(stop.note.hasSuffix("word…"), stop.note)
        XCTAssertEqual(stop.quote.count, StopLayerReply.maxQuoteCharacters)
    }

    func testAURLLessEntryNeedsATitleAndIsNeverAnItemOrASkip() throws {
        let titled = try XCTUnwrap(reply(listJSON(entries: """
            { "url": "https://example.org/b" }, { "title": "My PDF", "stops": [ { "quote": "\(quoteA)", "note": "n" } ] }
            """)))
        XCTAssertEqual(titled.entries.map(\.url), ["https://example.org/b"])
        XCTAssertTrue(titled.skipped.isEmpty, "a brought-in item's stops are not a broken entry")
        XCTAssertEqual(titled.stopReply?.entries.first?.title, "My PDF")
        XCTAssertNil(titled.stopReply?.entries.first?.url)

        // Only that entry: still a list (its stops are for a Library item), with nothing to add.
        let only = try XCTUnwrap(reply(listJSON(entries: "{ \"title\": \"My PDF\", \"stops\": [ { \"quote\": \"\(quoteA)\", \"note\": \"n\" } ] }")))
        XCTAssertTrue(only.entries.isEmpty)
        XCTAssertNotNil(only.stopReply)

        // Without a title it is skipped as before, and a list of only that is refused as before.
        guard case .rejected = LinkListFile.recognize(listJSON(entries: "{ \"stops\": [ { \"quote\": \"\(quoteA)\", \"note\": \"n\" } ] }")) else {
            return XCTFail("an untitled URL-less entry is no item")
        }
    }

    func testByMissingMadeByPersonAndUnknownFields() throws {
        let list = try XCTUnwrap(reply(listJSON(by: nil, madeBy: "person", entries: """
            { "url": "https://example.org/a", "colour": "plum", "stops": [ { "quote": "\(quoteA)", "note": "n", "extra": 1 } ] }
            """)))
        let stops = try XCTUnwrap(list.stopReply)
        XCTAssertNil(stops.by)
        XCTAssertEqual(stops.madeBy, .person)
        XCTAssertEqual(stops.contributorName, "a friend")
        XCTAssertEqual(stops.entries.first?.stops.count, 1)
    }

    func testByIsTrimmedAndCut() throws {
        let long = String(repeating: "x", count: 60)
        let list = try XCTUnwrap(reply(listJSON(by: "  \(long)  ", entries: "{ \"url\": \"https://example.org/a\", \"stops\": [] }")))
        XCTAssertEqual(list.stopReply?.by?.count, StopLayerReply.maxByCharacters)
    }

    func testAPerItemReplyIsOneUntitledEntryWithStops() throws {
        let perItem = try XCTUnwrap(reply(listJSON(entries: "{ \"url\": \"https://example.org/a\", \"stops\": [ { \"quote\": \"\(quoteA)\", \"note\": \"n\" } ] }")))
        XCTAssertTrue(try XCTUnwrap(perItem.stopReply).isPerItemReply(listTitle: perItem.title, listEntryCount: perItem.entries.count))
        let brief = try XCTUnwrap(reply(Data("""
            { "schemaVersion": "spoken-margins.link-list.v1", "title": "Brief", "entries": [
              { "url": "https://example.org/a", "stops": [ { "quote": "\(quoteA)", "note": "n" } ] } ] }
            """.utf8)))
        XCTAssertFalse(try XCTUnwrap(brief.stopReply).isPerItemReply(listTitle: brief.title, listEntryCount: brief.entries.count))
    }

    /// An older build's reader ignores unknown fields, so a brief with stops reads as a plain brief: the links are the same.
    func testABriefWithStopsHasTheSameLinksAsWithout() throws {
        let data = try TestInputs.data(.contracts, "fixtures/link-list/brief-with-stops.json")
        let list = try XCTUnwrap(reply(data))
        XCTAssertEqual(list.entries.count, 8)
        XCTAssertEqual(list.entries.filter(\.follow).count, 1)
        XCTAssertEqual(list.stopReply?.entries.count, 1)
        XCTAssertEqual(list.stopReply?.entries.first?.stops.count, 5)
    }
}

/// The JSON inside a prompt's ```json fence.
private func fence(_ prompt: String) -> String? {
    let parts = prompt.components(separatedBy: "```")
    guard parts.count >= 3 else { return nil }
    return parts[1].hasPrefix("json") ? String(parts[1].dropFirst(4)) : parts[1]
}

final class GoodPartsPromptTests: XCTestCase {
    func testTheLinkPromptOpensWithTheRecognitionSentenceAndTeachesAReadableBlock() throws {
        let prompt = GoodPartsPrompt.make(title: "How Close Is \"RSI\"?", source: .link("https://example.org/rsi-review"))
        XCTAssertTrue(prompt.hasPrefix("I use Spoken Margins, an iPhone app that reads articles aloud and plays podcasts."))
        XCTAssertTrue(AssistantSetupPrompt.isPrompt(prompt), "pasting the prompt back is told it is the prompt")
        XCTAssertTrue(prompt.contains("https://example.org/rsi-review"))
        XCTAssertTrue(prompt.contains(AssistantSetupPrompt.handBackLine))
        let fence = try XCTUnwrap(fence(prompt))
        guard case .linkList(let list) = LinkListFile.recognize(Data(fence.utf8)) else { return XCTFail("the example block must be readable") }
        XCTAssertEqual(list.entries.first?.url, "https://example.org/rsi-review")
        XCTAssertEqual(list.stopReply?.by, "Claude")
        XCTAssertEqual(list.stopReply?.entries.first?.title, "How Close Is 'RSI'?")
        XCTAssertEqual(list.stopReply?.entries.first?.stops.count, 1)
    }

    func testABroughtInItemSendsItsTextAndNoLink() throws {
        let prompt = GoodPartsPrompt.make(title: "Field notes", source: .attachedText(noun: "PDF"))
        XCTAssertTrue(prompt.contains("long PDF"))
        XCTAssertTrue(prompt.contains("the attached text file is the app's copy of it"))
        let fence = try XCTUnwrap(fence(prompt))
        guard case .linkList(let list) = LinkListFile.recognize(Data(fence.utf8)) else { return XCTFail("URL-less example must be readable") }
        XCTAssertTrue(list.entries.isEmpty)
        XCTAssertEqual(list.stopReply?.entries.first?.title, "Field notes")
    }

    func testTheBriefParagraphOnlyWithLabsOn() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let off = AssistantSetupPrompt.make(date: date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        let on = AssistantSetupPrompt.make(date: date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!, offersStops: true)
        XCTAssertFalse(off.contains("\"stops\""))
        XCTAssertFalse(off.contains("\"by\""))
        XCTAssertTrue(on.contains(GoodPartsPrompt.briefParagraph))
        XCTAssertTrue(on.contains("\"by\": \"Claude\""))
        guard case .linkList = LinkListText.find(in: on) else { return XCTFail("the brief's example block stays readable with by") }
    }

    func testAnAskIsRememberedForADayPerItem() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "good-parts-\(UUID().uuidString)"))
        let asked = Date(timeIntervalSince1970: 1_790_000_000)
        GoodPartsAsk.record(itemId: "a", at: asked, defaults: defaults)
        XCTAssertNotNil(GoodPartsAsk.recent(itemId: "a", now: asked.addingTimeInterval(23 * 3600), defaults: defaults))
        XCTAssertNil(GoodPartsAsk.recent(itemId: "a", now: asked.addingTimeInterval(25 * 3600), defaults: defaults))
        XCTAssertNil(GoodPartsAsk.recent(itemId: "b", now: asked, defaults: defaults))
        GoodPartsAsk.clear(itemId: "a", defaults: defaults)
        XCTAssertNil(GoodPartsAsk.recent(itemId: "a", now: asked, defaults: defaults))
    }
}

/// The long essay fixture: 11 sections (four appendices), about 77,000 characters.
enum LongEssay {
    static func text() throws -> String {
        try TestInputs.text(.contracts, "fixtures/link-list/long-essay-with-appendices.txt")
    }

    static func chapters(_ text: String) -> [Chapter] {
        var starts: [(String, Int)] = []
        var offset = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## ") { starts.append((String(line.dropFirst(3)), offset)) }
            offset += line.count + 1
        }
        let total = text.count
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1].1 : total
            return Chapter(id: "ch-\(index)", title: start.0, startChar: start.1, endChar: end, percent: start.1 * 100 / max(1, total))
        }
    }

    static func item(id: String = "essay") throws -> StopLayerPlan.ItemText {
        let text = try text()
        return StopLayerPlan.ItemText(id: id, title: "How Close Is Recursive Self-Improvement?", text: text, chapters: chapters(text))
    }

    static func briefReply() throws -> StopLayerReply {
        let data = try TestInputs.data(.contracts, "fixtures/link-list/brief-with-stops.json")
        guard case .linkList(let list) = LinkListFile.recognize(data), let stops = list.stopReply else {
            throw XCTSkip("fixture unreadable")
        }
        return stops
    }
}

final class StopLayerPlanTests: XCTestCase {
    func testPlacedAppendixAmbiguousAndMissing() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let entry = try XCTUnwrap(reply.entries.first)
        let preview = StopLayerPlan.preview(reply: reply, entry: entry, item: item, existing: [])
        XCTAssertEqual(preview.rows.count, 3)
        XCTAssertEqual(preview.title, "3 stops from Claude")
        XCTAssertEqual(preview.addTitle, "Add 3 stops")
        XCTAssertEqual(preview.rows.map(\.chapterTitle), ["Summary", "4. Researcher productivity", "Appendix B: Data tables"])
        XCTAssertEqual(preview.rows.map(\.number), [1, 2, 3])
        XCTAssertEqual(preview.rows.map(\.offset), preview.rows.map(\.offset).sorted())
        // Each placed stop starts where its quote does.
        for row in preview.rows {
            let start = item.text.index(item.text.startIndex, offsetBy: row.offset)
            XCTAssertTrue(item.text[start...].hasPrefix(row.quote), row.note)
        }
        XCTAssertEqual(preview.unplaced.map(\.reason), [StopLayerPlan.ambiguousReason, StopLayerPlan.notFoundReason])
        XCTAssertEqual(preview.variant, .new)
        let appendix = try XCTUnwrap(preview.rows.last)
        XCTAssertGreaterThan(appendix.minutesIn, 50)
        XCTAssertTrue(appendix.footnote.hasSuffix("· Appendix B: Data tables"))
        XCTAssertTrue(appendix.accessibilityLabel.hasPrefix("Stop 3, "))
    }

    /// #6373: a pasted reply that opened Preview says what it holds, then what Add stored, never "Nothing was added".
    func testPastedReplySummariesNameTheStopsAndTheItem() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertTrue(preview.hasStopsToAdd)
        XCTAssertEqual(preview.reviewSummary(itemTitle: "Great work"), "3 stops from Claude for \u{201C}Great work\u{201D}, ready to add.")
        XCTAssertEqual(preview.addedSummary(itemTitle: "Great work"), "3 stops added to \u{201C}Great work\u{201D}.")
        XCTAssertEqual(preview.declinedSummary(itemTitle: "Great work"), "Not added: 3 stops from Claude for \u{201C}Great work\u{201D}.")
        XCTAssertEqual(preview.addedSummary(itemTitle: item.title), "3 stops added to \u{201C}How Close Is Recursive Self-Improvement?\u{201D}.")

        let missing = StopLayerReply(by: nil, entries: [StopLayerReply.Entry(url: nil, title: "x", stops: [
            StopLayerReply.Stop(quote: "Words that are nowhere in this essay at all, none of them", note: "n")])])
        let none = StopLayerPlan.preview(reply: missing, entry: missing.entries[0], item: item, existing: [])
        XCTAssertFalse(none.hasStopsToAdd)
        XCTAssertEqual(none.reviewSummary(itemTitle: "Great work"), "None of the passages were found in \u{201C}Great work\u{201D}.")

        var already = preview
        already.variant = .alreadyThere(layerId: "L")
        XCTAssertFalse(already.hasStopsToAdd)
        XCTAssertEqual(already.reviewSummary(itemTitle: "Great work"), "These stops are already on \u{201C}Great work\u{201D}.")
    }

    func testNothingFound() throws {
        let item = try LongEssay.item()
        let reply = StopLayerReply(by: nil, entries: [StopLayerReply.Entry(url: nil, title: "x", stops: [
            StopLayerReply.Stop(quote: "Words that are nowhere in this essay at all, none of them", note: "n")])])
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertTrue(preview.nothingFound)
        XCTAssertEqual(preview.title, "None of the passages were found")
        XCTAssertEqual(preview.contributorName, "your AI")
    }

    func testPendingThenPlacedAndAChangedEditionReplaces() throws {
        let store = InMemorySessionRepository()
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/rsi-review", title: item.title)
        XCTAssertTrue(try StopLayerPlan.attachPending(reply: reply, entry: reply.entries[0], itemId: item.id, identity: identity, store: store, now: Date(), newLayerId: "L"))
        let waiting = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "L"))
        XCTAssertTrue(waiting.isStopLayer)
        XCTAssertEqual(waiting.sourceResolutionStatus, .pending)
        let managedWaiting = StopLayerPlan.managed(layer: waiting, records: try store.loadImportedCommentaryInterjections(layerId: "L"), item: nil)
        XCTAssertEqual(managedWaiting.rows.count, 0)
        XCTAssertEqual(Set(managedWaiting.unplaced.map(\.reason)), [StopLayerPlan.pendingReason])

        XCTAssertEqual(try StopLayerPlan.placePending(itemId: item.id, item: item, store: store), 1)
        let placed = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "L"))
        XCTAssertEqual(placed.sourceResolutionStatus, .resolved)
        let managed = StopLayerPlan.managed(layer: placed, records: try store.loadImportedCommentaryInterjections(layerId: "L"), item: item)
        XCTAssertEqual(managed.rows.count, 3)
        XCTAssertEqual(managed.unplaced.count, 2)
        XCTAssertEqual(try StopLayerPlan.placePending(itemId: item.id, item: item, store: store), 0, "nothing left to place")

        // The text changed (a re-fetch): the stops are re-resolved against the new edition.
        var edited = item
        edited.text = "A new preface of a few words.\n\n" + item.text
        XCTAssertEqual(try StopLayerPlan.placePending(itemId: item.id, item: edited, store: store), 1)
        let moved = try store.loadImportedCommentaryInterjections(layerId: "L").compactMap(\.resolution.localStartChar).sorted()
        let before = try store.loadImportedCommentaryInterjections(layerId: "L").count
        XCTAssertEqual(before, 5)
        XCTAssertEqual(moved.first, try XCTUnwrap(managed.rows.first?.offset) + 31)
    }

    /// A podcast taster's stop is placed by time (#6491). When the episode's transcript later becomes its text, the text
    /// pass must leave it alone: re-placing it by characters would drop its time and the player could no longer land.
    func testAPodcastTastersTimePlacedStopIsNeverReplacedByText() throws {
        let store = InMemorySessionRepository()
        let item = try LongEssay.item(id: "episode")
        let taster = SourceCatalogTaster(
            url: "https://show.example.com/42", title: "Episode 42", source: "Show", quote: "A passage long enough to be a quote here.",
            note: "Why this moment.", minutes: 40, startPercent: 50,
            episode: SourceCatalogTasterEpisode(feedURL: "https://show.example.com/feed.xml", guid: "42"))
        let made = PodcastTasterStops.records(
            itemId: item.id, identity: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://show.example.com/feed.xml", title: "Episode 42"),
            taster: taster, resolution: PodcastTasterPlacement.resolution(transcriptMs: 1_200_000, adsShiftTimes: false, durationMs: nil, startPercent: 50),
            layerId: "T", now: Date())
        _ = try store.importCommentaryLayer(made.layer, interjections: made.stops)
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "T"))
        XCTAssertFalse(StopLayerPlan.needsPlacement(layer, textEditionSHA256: "any-edition"))
        XCTAssertEqual(try StopLayerPlan.placePending(itemId: item.id, item: item, store: store), 0)
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "T").first?.resolution.localMediaTimeMs, 1_200_000)
    }

    /// A set waiting for its article's text is titled by its stops, on the item screen's card and in Manage: it read
    /// "0 stops from Claude", as if the AI had found nothing.
    func testAWaitingSetIsTitledByItsStops() throws {
        let store = InMemorySessionRepository()
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let identity = SharedItemIdentity(itemType: .text, title: item.title)
        _ = try StopLayerPlan.attachPending(reply: reply, entry: reply.entries[0], itemId: item.id, identity: identity, store: store, now: Date(), newLayerId: "L")
        let waiting = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "L"))
        let records = try store.loadImportedCommentaryInterjections(layerId: "L")
        XCTAssertEqual(StopLayerPlan.setTitle(layer: waiting, records: records), "5 stops from Claude")
        XCTAssertEqual(StopLayerPlan.managed(layer: waiting, records: records, item: nil).title, "5 stops from Claude")

        _ = try StopLayerPlan.placePending(itemId: item.id, item: item, store: store)
        let placed = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "L"))
        let placedRecords = try store.loadImportedCommentaryInterjections(layerId: "L")
        XCTAssertEqual(StopLayerPlan.setTitle(layer: placed, records: placedRecords), "3 stops from Claude", "once placed, the placed ones")
        XCTAssertEqual(StopLayerPlan.managed(layer: placed, records: placedRecords, item: item).title, "3 stops from Claude")
    }

    func testTheBriefPathKeepsALiveSetFromTheSameContributor() throws {
        let store = InMemorySessionRepository()
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let identity = SharedItemIdentity(itemType: .text, title: item.title)
        XCTAssertTrue(try StopLayerPlan.attachPending(reply: reply, entry: reply.entries[0], itemId: item.id, identity: identity, store: store, now: Date(), newLayerId: "L1"))
        var other = reply.entries[0]
        other.stops.removeLast()
        XCTAssertFalse(try StopLayerPlan.attachPending(reply: reply, entry: other, itemId: item.id, identity: identity, store: store, now: Date(), newLayerId: "L2"))
        XCTAssertNil(try store.loadImportedCommentaryLayer(id: "L2"))
    }

    func testTheSheetFindsItsEntryOrRefuses() throws {
        let item = StopLayerPlan.Candidate(id: "a", title: "Article A", urls: ["https://Example.org/a/"])
        let other = StopLayerPlan.Candidate(id: "b", title: "Article B", urls: ["https://example.org/b"])
        let stop = "{ \"quote\": \"\(quoteA)\", \"note\": \"n\" }"
        func paste(_ entries: String) -> StopLayerPlan.SheetPaste {
            StopLayerPlan.readSheetPaste(String(decoding: listJSON(entries: entries), as: UTF8.self), item: item, library: [item, other])
        }
        guard case .stops(_, let own) = paste("{ \"url\": \"https://example.org/b\", \"stops\": [\(stop)] }, { \"url\": \"https://example.org/a\", \"stops\": [\(stop)] }") else {
            return XCTFail("the entry with this item's link wins")
        }
        XCTAssertEqual(own.url, "https://example.org/a")
        guard case .stops = paste("{ \"url\": \"https://example.org/elsewhere\", \"stops\": [\(stop)] }") else {
            return XCTFail("a single entry is this item's")
        }
        XCTAssertEqual(paste("{ \"url\": \"https://example.org/b\", \"stops\": [\(stop)] }"), .refused(StopLayerPlan.otherItemMessage(title: "Article B")))
        XCTAssertEqual(paste("{ \"url\": \"https://example.org/c\", \"stops\": [\(stop)] }, { \"url\": \"https://example.org/d\", \"stops\": [\(stop)] }"),
                       .refused(StopLayerPlan.severalArticlesMessage))
        XCTAssertEqual(paste("{ \"url\": \"https://example.org/a\" }"), .refused(StopLayerPlan.noStopsMessage))
        XCTAssertEqual(StopLayerPlan.readSheetPaste("  ", item: item, library: []), .refused(StopLayerPlan.nothingCopiedMessage))
        XCTAssertEqual(StopLayerPlan.readSheetPaste(GoodPartsPrompt.make(title: "A", source: .link("https://example.org/a")), item: item, library: []),
                       .refused(LinkListArrivalPlan.assistantPromptMessage))
        XCTAssertEqual(StopLayerPlan.readSheetPaste("Here you go: { \"entries\": [ { \"url\": \"https://example.org/a\" } ] }", item: item, library: []),
                       .refused(YourAIWords.missingFormatLine))
        XCTAssertEqual(StopLayerPlan.readSheetPaste("Just some words", item: item, library: []), .refused(StopLayerPlan.noStopsMessage))
    }

    /// Two copies of one essay (a brought-in PDF and its pasted text) share a title. Asked from either, a link-less reply
    /// is for the sheet's own copy, not refused as "for another article".
    func testTheSheetTakesALinkLessEntryWithItsOwnTitleWhenAnotherCopyHasItToo() throws {
        let item = StopLayerPlan.Candidate(id: "pdf", title: "Essay", urls: [])
        let copy = StopLayerPlan.Candidate(id: "text", title: "Essay", urls: [])
        let titled = StopLayerPlan.Candidate(id: "long", title: "Essay: a study", urls: [])
        let reply = StopLayerReply(by: "Claude", entries: [StopLayerReply.Entry(url: nil, title: "\u{201C}Essay.\u{201D}", stops: [StopLayerReply.Stop(quote: quoteA, note: "n")])])
        guard case .stops(_, let own) = StopLayerPlan.sheetEntry(reply, item: item, library: [item, copy]) else {
            return XCTFail("the sheet's own title is the sheet's")
        }
        XCTAssertEqual(own.title, "\u{201C}Essay.\u{201D}")
        // The sheet's title only before a subtitle, and another item has the whole title: that other item's.
        XCTAssertEqual(StopLayerPlan.sheetEntry(reply, item: titled, library: [titled, copy]), .refused(StopLayerPlan.otherItemMessage(title: "Essay")))
    }

    func testAURLLessEntryMatchesByTitleOnlyWhenOneItemHasIt() {
        let entry = StopLayerReply.Entry(url: nil, title: "  field   NOTES ", stops: [])
        let one = StopLayerPlan.Candidate(id: "1", title: "Field notes", urls: [])
        let two = StopLayerPlan.Candidate(id: "2", title: "field notes", urls: [])
        XCTAssertEqual(StopLayerPlan.matchItem(entry, in: [one])?.id, "1")
        // An item titled by its address is named to the AI as its site, and the reply still finds it.
        let byAddress = StopLayerPlan.Candidate(id: "a", title: "https://example.org/members/essay", urls: [])
        let said = StopLayerReply.Entry(url: nil, title: "example.org", stops: entry.stops)
        XCTAssertEqual(StopLayerPlan.matchItem(said, in: [byAddress])?.id, "a")
        XCTAssertNil(StopLayerPlan.matchItem(entry, in: [one, two]))
    }

    /// A brought-in item's title goes to the AI through the prompt, which swaps `"` for `'` and folds newlines, and comes
    /// back however the AI writes it. Paste & go, the file route and a brief find the item by that title.
    func testAURLLessEntryFindsItsItemByTheTitleTheAIWasGiven() throws {
        let library = StopLayerPlan.Candidate(id: "q", title: "The \"Bitter Lesson\"\nrevisited", urls: [])
        let prompt = GoodPartsPrompt.make(title: library.title, source: .attachedText(noun: "PDF"))
        guard case .linkList(let list) = LinkListFile.recognize(Data(try XCTUnwrap(fence(prompt)).utf8)),
              let echoed = list.stopReply?.entries.first else { return XCTFail("the example block must be readable") }
        XCTAssertEqual(StopLayerPlan.matchItem(echoed, in: [library])?.id, "q", "the title exactly as the prompt gave it")

        // Neighbouring inputs: what the AI says → the Library's titles → the item it is for (nil: none or can't tell).
        let rows: [(said: String, library: [String], expected: Int?, line: UInt)] = [
            ("The 'Bitter Lesson' revisited", ["The \"Bitter Lesson\" revisited"], 0, #line),
            ("The \u{201C}Bitter Lesson\u{201D} revisited", ["The \"Bitter Lesson\" revisited"], 0, #line),
            ("Rich Sutton\u{2019}s essay", ["Rich Sutton's essay"], 0, #line),
            ("  rich   SUTTON's\tessay ", ["Rich Sutton's essay"], 0, #line),
            ("Wait for it...", ["Wait for it\u{2026}"], 0, #line),
            ("Field notes.", ["Field notes"], 0, #line),
            ("Field notes", ["Field notes!"], 0, #line),
            ("Self-improvement - a review", ["Self-improvement \u{2013} a review"], 0, #line),
            ("Cafe\u{301} notes", ["Caf\u{E9} notes"], 0, #line),
            ("Cafe notes", ["Caf\u{E9} notes"], 0, #line),
            ("Line one line two", ["Line one\nline two"], 0, #line),
            (String(repeating: "Long title ", count: 50), [String(repeating: "Long title ", count: 50)], 0, #line),
            // The AI dropped the subtitle.
            ("The Bitter Lesson", ["The Bitter Lesson: a revisit"], 0, #line),
            ("The Bitter Lesson", ["The Bitter Lesson \u{2014} a revisit"], 0, #line),
            ("The Bitter Lesson", ["The Bitter Lesson", "The Bitter Lesson: a revisit"], 0, #line),
            ("The Bitter Lesson", ["The Bitter Lesson \u{B7} Example Site"], 0, #line),
            // The AI added a subtitle the Library's title lacks.
            ("The Bitter Lesson: a revisit", ["The Bitter Lesson"], 0, #line),
            ("The Bitter Lesson \u{2014} Rich Sutton", ["The Bitter Lesson"], 0, #line),
            ("Notes: Part 1", ["Notes", "notes."], nil, #line),
            // "&" and "and".
            ("Tom & Jerry", ["Tom and Jerry"], 0, #line),
            ("Q&A night", ["Q & A night"], 0, #line),
            ("Rock & roll", ["Rock n roll"], nil, #line),
            // Lookalikes and nothing to go on.
            ("Notes", ["Notes: Part 1", "Notes: Part 2"], nil, #line),
            ("Notes: Part 1", ["Notes: Part 2"], nil, #line),
            ("Field notes 2", ["Field notes"], nil, #line),
            ("Field notes", ["Field notes", "field  NOTES."], nil, #line),
            ("", [""], nil, #line),
            ("...", ["\u{2026}"], nil, #line),
        ]
        for row in rows {
            let candidates = row.library.enumerated().map { StopLayerPlan.Candidate(id: "\($0.offset)", title: $0.element, urls: []) }
            let entry = StopLayerReply.Entry(url: nil, title: row.said, stops: [])
            XCTAssertEqual(StopLayerPlan.matchItem(entry, in: candidates)?.id, row.expected.map { "\($0)" }, "\(row.said)", line: row.line)
        }
    }

    func testTheArrivalLineSaysWithNotMarked() throws {
        let reply = try LongEssay.briefReply()
        XCTAssertEqual(StopLayerPlan.arrivalSuffix(reply: reply, attached: [("Short title", 5)]), " With 5 stops from Claude for \u{201C}Short title\u{201D}.")
        XCTAssertEqual(StopLayerPlan.arrivalSuffix(reply: reply, attached: [("a", 2), ("b", 3)]), " With stops from Claude for 2 articles.")
        XCTAssertNil(StopLayerPlan.arrivalSuffix(reply: reply, attached: []))
    }
}

/// Add, Not now, duplicates, Remove and replace, on a real SQLite Library.
final class StopLayerImportTests: XCTestCase {
    private var folder: URL!
    private var store: SQLiteSessionStore!
    private let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/rsi-review", title: "Essay")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("stops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func friendLayer(itemId: String) throws {
        let layer = ImportedCommentaryLayer(
            id: "friend", itemId: itemId, packageDigest: "sha256:friend", packageId: "p", itemIdentity: identity,
            displayLabel: "Sam", importedAt: now, isEnabled: true)
        let margin = ImportedCommentaryInterjection(
            id: "friend-1", layerId: "friend", packageScopedId: "m1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: "Hi",
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 10, localEndChar: 20))
        _ = try store.importCommentaryLayer(layer, interjections: [margin])
    }

    private func existing(_ itemId: String) throws -> [(layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection])] {
        try store.loadImportedCommentaryLayers(itemId: itemId).map { ($0, try store.loadImportedCommentaryInterjections(layerId: $0.id)) }
    }

    func testAddStoresOneSilentLayerAndLeavesTheFriendsAlone() throws {
        let item = try LongEssay.item()
        try friendLayer(itemId: item.id)
        let friendBefore = try existing(item.id).map { "\($0.layer)\($0.records)" }
        let reply = try LongEssay.briefReply()
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: try existing(item.id))
        // Previewing (and then Not now) writes nothing.
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: item.id).count, 1)

        XCTAssertEqual(try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1"), .added(layerId: "S1"))
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S1"))
        XCTAssertTrue(layer.isLiveStopLayer)
        XCTAssertEqual(layer.stopContributorName, "Claude")
        let stops = try store.loadImportedCommentaryInterjections(layerId: "S1")
        XCTAssertEqual(stops.count, 5)
        XCTAssertTrue(stops.allSatisfy { !SharedMarginAudio.canOffer($0) }, "stops are silent")
        XCTAssertTrue(stops.allSatisfy { !$0.isNewToListener }, "stops are never new")
        XCTAssertEqual(stops.filter { SharedMarginListPlay.isSilentSkimStop($0, in: layer) }.count, 3, "only placed stops are Skim stops")
        XCTAssertEqual(try existing(item.id).filter { !$0.layer.isStopLayer }.map { "\($0.layer)\($0.records)" }, friendBefore)

        // A second tap on Add, or the same paste again, is one layer.
        XCTAssertEqual(try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S2"), .alreadyThere(layerId: "S1"))
        let again = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: try existing(item.id))
        XCTAssertEqual(again.variant, .alreadyThere(layerId: "S1"))
        XCTAssertEqual(again.title, "Already added")
    }

    func testRemoveThenAddRestoresAndANewSetReplaces() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")
        try StopLayerPlan.remove(layerId: "S1", store: store, now: now)
        XCTAssertFalse(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S1")).isLiveStopLayer)
        let back = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: try existing(item.id))
        XCTAssertEqual(back.variant, .restore(layerId: "S1"))
        XCTAssertEqual(try StopLayerPlan.add(back, identity: identity, store: store, now: now), .restored(layerId: "S1"))
        XCTAssertTrue(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S1")).isLiveStopLayer)

        var fewer = reply.entries[0]
        fewer.stops = Array(fewer.stops.prefix(2))
        let replacing = StopLayerPlan.preview(reply: reply, entry: fewer, item: item, existing: try existing(item.id))
        XCTAssertEqual(replacing.variant, .replacing(count: 3, layerId: "S1"))
        XCTAssertEqual(replacing.replacingLine, "Replaces the 3 stops from Claude.")
        XCTAssertEqual(try StopLayerPlan.add(replacing, identity: identity, store: store, now: now, newLayerId: "S2"), .added(layerId: "S2"))
        XCTAssertFalse(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S1")).isLiveStopLayer)
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer).map(\.id), ["S2"])

        // Undo of a Remove.
        try StopLayerPlan.remove(layerId: "S2", store: store, now: now)
        try StopLayerPlan.restore(layerId: "S2", store: store)
        XCTAssertTrue(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S2")).isLiveStopLayer)
    }

    func testAnotherContributorsSetIsKept() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        try StopLayerPlan.add(StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: []),
                              identity: identity, store: store, now: now, newLayerId: "S1")
        var person = reply
        person.by = "Dana"
        person.madeBy = .person
        let preview = StopLayerPlan.preview(reply: person, entry: person.entries[0], item: item, existing: try existing(item.id))
        XCTAssertEqual(preview.variant, .new)
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S2")
        XCTAssertEqual(Set(try store.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer).map(\.id)), ["S1", "S2"])
        XCTAssertEqual(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S2")).stopMaker, .person)
    }

    /// #6376 audit: a quote link's kept notes share the AI's maker and `by` with a list's stop set, but they are their
    /// own set. A brief's stops are not skipped because of them, and Find the good parts' Add does not remove them.
    func testAQuoteLinksKeptNotesAreNotTheSameContributorsSet() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let by = try XCTUnwrap(reply.by)
        guard case .success(let link) = QuoteLink.parse(fragment: "episode=https%3A%2F%2Fa.example%2Fep.mp3&at=90&note=Why&by="
            + by.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!) else { return XCTFail("parse refused") }
        _ = try QuoteLinkStops.keep(link: link, itemId: item.id, identity: identity, first: .init(mediaTimeMs: 90_000, heard: false),
                                    store: store, now: now, newLayerId: "Q")
        XCTAssertEqual(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "Q")).stopMaker, reply.madeBy, "the case this guards")

        XCTAssertTrue(try StopLayerPlan.attachPending(reply: reply, entry: reply.entries[0], itemId: item.id, identity: identity,
                                                      store: store, now: now, newLayerId: "L1"), "the brief's stops are not skipped")
        try StopLayerPlan.remove(layerId: "L1", store: store, now: now)
        var fewer = reply.entries[0]
        fewer.stops = Array(fewer.stops.prefix(2))
        let preview = StopLayerPlan.preview(reply: reply, entry: fewer, item: item, existing: try existing(item.id))
        XCTAssertEqual(preview.variant, .new, "nothing to replace")
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")
        XCTAssertEqual(Set(try store.loadImportedCommentaryLayers(itemId: item.id).filter(\.isLiveStopLayer).map(\.id)), ["Q", "S1"])
    }

    /// The Library's grouped reads count friends' Margins in SQL, not through `friendLayers`: a stop set adds nothing to
    /// the row's count, its senders or its Recently Added date, alone or beside a friend's layer.
    func testTheLibraryReadsCountNoStops() throws {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        try StopLayerPlan.add(StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: []),
                              identity: identity, store: store, now: now, newLayerId: "S1")
        XCTAssertNil(try store.loadSharedMarginTallies()[item.id], "a stop set alone is no friend's Margins")
        XCTAssertNil(try store.loadFriendMarginsArrivals()[item.id], "a stop set doesn't move the item up Recently Added")

        try friendLayer(itemId: item.id)
        let tally = try XCTUnwrap(try store.loadSharedMarginTallies()[item.id])
        XCTAssertEqual(tally.total, 1)
        XCTAssertEqual(tally.senders.map(\.name), ["Sam"])
        XCTAssertEqual(try store.loadFriendMarginsArrivals()[item.id], now)
    }
}

/// A stop layer is no friend: no reply offer, silent, and the card names a stop.
final class StopLayerIsNotAFriendTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private func layer(_ digest: String, label: String? = "Claude") -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: digest, itemId: "item", packageDigest: digest, packageId: digest,
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: label,
            importedAt: now, isEnabled: true)
    }

    func testNoReplyIsOfferedToAStop() {
        let mine = Interjection(
            id: "m", itemId: "item", sessionId: "session", targetType: .item, targetId: "item", createdAt: now.addingTimeInterval(60),
            roughPercent: 10, anchor: Anchor(anchorType: .text, startChar: 5, endChar: 5, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "ready", transcriptionStatus: "complete",
            transcript: "Words", cleanedTranscript: nil, displayText: "Words", status: "active", captureKind: .written)
        XCTAssertNil(ReplyBackOffer.make(localMargins: [mine], layers: [layer("ai-stops:abc")]))
        XCTAssertNotNil(ReplyBackOffer.make(localMargins: [mine], layers: [layer("sha256:friend")]))
        XCTAssertEqual([layer("ai-stops:abc"), layer("sha256:friend")].friendLayers.map(\.packageDigest), ["sha256:friend"])
    }

    /// The item screen's heading over its imported layers: an item whose only layer is a stop set has none (it read
    /// "From a friend", the empty-label title, above "5 stops from Claude"); a friend beside the stops keeps theirs.
    func testAStopSetAloneGetsNoFriendHeading() {
        XCTAssertNil(FriendArrivalWords.sectionTitle(senderLabels: [], stopSets: 1))
        XCTAssertNil(FriendArrivalWords.sectionTitle(senderLabels: [], stopSets: 2))
        XCTAssertEqual(FriendArrivalWords.sectionTitle(senderLabels: ["Sam"], stopSets: 1), "From Sam")
        XCTAssertEqual(FriendArrivalWords.sectionTitle(senderLabels: ["Sam", "Ada"], stopSets: 1), "From friends")
        XCTAssertEqual(FriendArrivalWords.sectionTitle(senderLabels: [""], stopSets: 1), "From a friend")
        XCTAssertEqual(FriendArrivalWords.sectionTitle(senderLabels: [], stopSets: 0), "From a friend", "the empty state")
    }

    /// Two live sets on one item (a brief's "Claude" and the sheet's "your AI"): the card tapped is the set Manage shows,
    /// so its Remove removes that set. With no card (the ⋯ row) or a tapped set gone since, the newest live set.
    func testManageOpensTheStopSetWhoseCardWasTapped() {
        func set(_ id: String, minutes: Double, enabled: Bool = true, deleted: Bool = false) -> ImportedCommentaryLayer {
            let digest = "ai-stops:\(id)"
            return ImportedCommentaryLayer(
                id: digest, itemId: "item", packageDigest: digest, packageId: digest,
                itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: "Claude",
                importedAt: now.addingTimeInterval(minutes * 60), isEnabled: enabled, deletedAt: deleted ? now : nil)
        }
        let older = set("older", minutes: 1), newer = set("newer", minutes: 2)
        let friend = layer("sha256:friend")
        let layers = [older, newer, friend]
        XCTAssertEqual(ImportedCommentaryLayer.stopSetToManage(in: layers, layerId: older.id)?.id, older.id)
        XCTAssertEqual(ImportedCommentaryLayer.stopSetToManage(in: layers, layerId: newer.id)?.id, newer.id)
        XCTAssertEqual(ImportedCommentaryLayer.stopSetToManage(in: layers, layerId: nil)?.id, newer.id)
        XCTAssertEqual(ImportedCommentaryLayer.stopSetToManage(in: layers, layerId: friend.id)?.id, newer.id, "a friend's layer is never managed")
        XCTAssertEqual(ImportedCommentaryLayer.stopSetToManage(in: [set("gone", minutes: 3, deleted: true), older], layerId: "ai-stops:gone")?.id, older.id)
        XCTAssertNil(ImportedCommentaryLayer.stopSetToManage(in: [set("off", minutes: 1, enabled: false), friend], layerId: "ai-stops:off"))
    }

    func testTheCardSaysStopFromItsContributor() {
        let ai = SilentMarginLanding.subject(for: layer("ai-stops:abc"))
        XCTAssertEqual(ai.title, "Stop from Claude")
        XCTAssertTrue(ai.isStop)
        XCTAssertEqual(SilentMarginLanding.subject(for: layer("ai-stops:abc", label: nil)).title, "Stop from your AI")
        XCTAssertEqual(SilentMarginLanding.subject(for: layer("person-stops:abc", label: nil)).title, "Stop from a friend")
        XCTAssertEqual(SilentMarginLanding.subject(for: layer("sha256:x", label: "Sam")).title, "Margin from Sam")
        var landing = SilentMarginLanding(itemId: "item", marginId: "m", subject: ai, words: "Why it matters", isApproximate: false, position: 10, unit: .characters(perSecond: 14))
        landing.stopPosition = "3 of 5"
        let card = landing.card(noun: .article)
        XCTAssertEqual(card.headline, "Stop from Claude is here")
        XCTAssertEqual(card.position, "3 of 5")
    }

    /// The prefix is read in one place: every other "ai-stops:" or "person-stops:" literal in the sources is a second
    /// reader that could disagree.
    func testTheDigestPrefixHasOneReader() throws {
        let sources = TestInputs.packageURL("Sources")
        let app = try TestInputs.directory(.appSources)
        var offenders: [String] = []
        for root in [sources, app] {
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where file.pathExtension == "swift" && file.lastPathComponent != "ImportedCommentaryLayer+StopLayer.swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                if text.contains("\"ai-stops:") || text.contains("\"person-stops:") { offenders.append(file.lastPathComponent) }
            }
        }
        XCTAssertEqual(offenders, [])
    }
}

/// Design's end-to-end host test: an 8-item brief with stops arrives, the essay's text comes in, the stops are placed,
/// and from 1% Skim goes stop to stop, skipping the chapters between, then falls back to the next chapter.
final class BriefWithStopsEndToEndTests: XCTestCase {
    func testABriefArrivesTheTextComesInAndSkimGoesStopToStop() throws {
        let data = try TestInputs.data(.contracts, "fixtures/link-list/brief-with-stops.json")
        guard case .linkList(let list) = LinkListFile.recognize(data), let reply = list.stopReply else { return XCTFail("brief unreadable") }
        let plan = LinkListArrivalPlan.make(list: list, isOffline: false)
        XCTAssertEqual(plan.links.count, 7, "every item arrives as today")
        let store = InMemorySessionRepository()
        let item = try LongEssay.item()
        let library = [StopLayerPlan.Candidate(id: item.id, title: item.title, urls: ["https://example.org/rsi-review"])]
        let entry = try XCTUnwrap(reply.entries.first)
        XCTAssertEqual(StopLayerPlan.matchItem(entry, in: library)?.id, item.id)
        try StopLayerPlan.attachPending(
            reply: reply, entry: entry, itemId: item.id, identity: SharedItemIdentity(itemType: .text, title: item.title),
            store: store, now: Date(), newLayerId: "S")
        try StopLayerPlan.placePending(itemId: item.id, item: item, store: store)

        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "S"))
        let silent = try store.loadImportedCommentaryInterjections(layerId: "S").filter { SharedMarginListPlay.isSilentSkimStop($0, in: layer) }
        let unit = SkimStops.PositionUnit.characters(perSecond: ListeningTimeEstimator.defaultCharactersPerSecond)
        let skim = SkimStopRouting.stops(
            textChapters: item.chapters, mediaChapters: [], ownMargins: [], sharedMargins: [], silentSharedMargins: silent,
            unit: unit, prefersMarginStops: true)
        let offsets = silent.compactMap(\.resolution.localStartChar).sorted()
        XCTAssertEqual(offsets.count, 3)

        let onePercent = item.text.count / 100
        let first = try XCTUnwrap(skim.next(playhead: onePercent))
        XCTAssertEqual(first.stop.position, offsets[0] < onePercent ? offsets[1] : offsets[0])
        XCTAssertTrue(first.stop.isSilent)
        var playhead = offsets[1]
        let next = try XCTUnwrap(skim.next(playhead: playhead, current: SkimStop(kind: .margin, id: "x", position: playhead)))
        XCTAssertEqual(next.stop.position, offsets[2], "chapters 5 to Appendix A are skipped")
        playhead = offsets[2]
        let after = try XCTUnwrap(skim.next(playhead: playhead))
        XCTAssertEqual(after.stop.kind, .chapter, "past the last stop Skim goes to the next chapter")
        XCTAssertEqual(after.stop.position, item.chapters.first { $0.title.hasPrefix("Appendix C") }?.startChar)
        let back = try XCTUnwrap(skim.previous(playhead: playhead))
        XCTAssertEqual(back.stop.position, offsets[1], "back goes to the stop before, not to a chapter")

        // Without a stop layer, Skim is exactly as today: the next chapter.
        let plain = SkimStopRouting.stops(textChapters: item.chapters, mediaChapters: [], ownMargins: [], sharedMargins: [], silentSharedMargins: silent, unit: unit)
        XCTAssertEqual(try XCTUnwrap(plain.next(playhead: offsets[1])).stop.kind, .chapter)
    }
}

final class GoodPartsLabsTests: XCTestCase {
    func testTheRowShowsOnlyForLongTextWithLabsOn() {
        let twentyMinutes = Int(ListeningTimeEstimator.defaultCharactersPerSecond * 20 * 60)
        XCTAssertTrue(GoodPartsLabs.offers(labsOn: true, isNativeAudio: false, textCharacterCount: twentyMinutes))
        XCTAssertFalse(GoodPartsLabs.offers(labsOn: true, isNativeAudio: false, textCharacterCount: twentyMinutes - 100))
        XCTAssertFalse(GoodPartsLabs.offers(labsOn: false, isNativeAudio: false, textCharacterCount: twentyMinutes))
        XCTAssertFalse(GoodPartsLabs.offers(labsOn: true, isNativeAudio: true, textCharacterCount: twentyMinutes))
    }
}

final class StopLayerArrivalTests: XCTestCase {
    func testABriefsStopsLandOnTheirItemAndWaitWithoutText() throws {
        let store = InMemorySessionRepository()
        let reply = try LongEssay.briefReply()
        let item = try LongEssay.item()
        let library = [StopLayerPlan.Candidate(id: item.id, title: item.title, urls: ["https://example.org/rsi-review/"])]
        let identity = SharedItemIdentity(itemType: .text, title: item.title)
        // No text yet: attached, waiting.
        let attached = try StopLayerPlan.attachArrival(
            reply: reply, library: library, identity: { _ in identity }, text: { _ in nil }, store: store, now: Date())
        XCTAssertEqual(attached.map(\.title), [item.title])
        XCTAssertEqual(attached.map(\.count), [5])
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayers(itemId: item.id).first)
        XCTAssertEqual(layer.sourceResolutionStatus, .pending)
        // At launch, with the text in: placed.
        XCTAssertEqual(try StopLayerPlan.placeAllPending(layers: [layer], text: { _ in item }, store: store), [item.id])
        XCTAssertEqual(try store.loadImportedCommentaryLayer(id: layer.id)?.sourceResolutionStatus, .resolved)
        XCTAssertEqual(try StopLayerPlan.placeAllPending(layers: [layer], text: { _ in item }, store: store), [])
        // An entry whose item is not in the Library attaches nothing.
        XCTAssertTrue(try StopLayerPlan.attachArrival(
            reply: reply, library: [], identity: { _ in identity }, text: { _ in item }, store: store, now: Date()).isEmpty)
    }
}

final class GoodPartsSheetWordsTests: XCTestCase {
    func testTheSheetSaysWhatTheAIGets() {
        let link = GoodPartsSheetWords.source(originalSourceURL: URL(string: "https://example.org/a"), externalReference: "https://example.org/a")
        XCTAssertEqual(link, .link("https://example.org/a"))
        XCTAssertEqual(GoodPartsSheetWords.sourceLine(source: link), "Your AI gets this article's link")
        XCTAssertEqual(GoodPartsSheetWords.kindLine(source: link, textCharacterCount: 77_280), "Article · 1 h 32 min")
        let pdf = GoodPartsSheetWords.source(originalSourceURL: nil, externalReference: "file:///x/Paper.PDF")
        XCTAssertEqual(pdf, .attachedText(noun: "PDF"))
        XCTAssertEqual(GoodPartsSheetWords.sourceLine(source: pdf), "Your AI gets this PDF's text")
        XCTAssertEqual(GoodPartsSheetWords.kindLine(source: pdf, textCharacterCount: 21_000), "PDF · 25 min")
        XCTAssertEqual(GoodPartsSheetWords.sourceLine(source: GoodPartsSheetWords.source(originalSourceURL: nil, externalReference: "b.epub")), "Your AI gets this book's text")
        XCTAssertEqual(GoodPartsSheetWords.sourceLine(source: GoodPartsSheetWords.source(originalSourceURL: nil, externalReference: "")), "Your AI gets this text")
        XCTAssertEqual(GoodPartsSheetWords.kindLine(source: .attachedText(noun: "book"), textCharacterCount: 840), "Book · 1 min")
    }

    func testAPrivateAddressSendsTheTextInstead() {
        let secret = "https://example.org/members/essay?token=abc123"
        XCTAssertEqual(GoodPartsSheetWords.source(originalSourceURL: URL(string: secret), externalReference: secret), .attachedText(noun: "text"))
        XCTAssertEqual(GoodPartsSheetWords.source(itemLinks: [secret, "https://example.org/feed.xml"]), .attachedText(noun: "text"),
                       "the item's page is first; its feed never stands in for it")
        XCTAssertEqual(GoodPartsSheetWords.source(itemLinks: ["https://example.org/a"]), .link("https://example.org/a"))
        XCTAssertEqual(GoodPartsSheetWords.source(itemLinks: []), .attachedText(noun: "text"))
        XCTAssertFalse(GoodPartsPrompt.make(title: "Essay", source: GoodPartsSheetWords.source(itemLinks: [secret])).contains("abc123"))
        XCTAssertFalse(GoodPartsPrompt.make(title: secret, source: GoodPartsSheetWords.source(itemLinks: [secret])).contains("abc123"))
        XCTAssertFalse(GoodPartsSheetWords.textFileName(title: secret).contains("abc123"))
    }

    func testTheAskedLineAndTheFileName() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            GoodPartsSheetWords.askedLine(at: date, locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!),
            "Asked your AI at 00:00")
        XCTAssertEqual(GoodPartsSheetWords.textFileName(title: "A/B: \"C\"\n"), "A-B- -C- (text).txt")
        XCTAssertEqual(GoodPartsSheetWords.textFileName(title: "  "), "Article (text).txt")
        XCTAssertEqual(GoodPartsSheetWords.textFileName(title: String(repeating: "x", count: 200)).count, 91)
    }

    func testTheRowReadsTheStoredLengthNotTheText() {
        var item = ItemDetailState()
        item.text = String(repeating: "a", count: 10)
        item.lengthTextCharacterCount = 20 * 60 * 14
        XCTAssertTrue(GoodPartsLabs.offers(labsOn: true, item: item))
        item.isNativeAudio = true
        XCTAssertFalse(GoodPartsLabs.offers(labsOn: true, item: item))
    }
}

final class StopLayerRoutesTests: XCTestCase {
    func testTheConversationPasteFindsAStopsBlockAndNothingElse() throws {
        let block = String(decoding: listJSON(entries: """
            { "url": "https://example.org/a", "stops": [{ "quote": "The opening words of the passage, copied exactly", "note": "Why" }] }
            """), as: UTF8.self)
        XCTAssertEqual(LinkListText.stopReply(in: "Here you go:\n```json\n\(block)\n```\nThanks")?.stopCount, 1)
        let plain = String(decoding: listJSON(entries: "{ \"url\": \"https://example.org/a\" }"), as: UTF8.self)
        XCTAssertNil(LinkListText.stopReply(in: plain))
        XCTAssertNil(LinkListText.stopReply(in: "Just a thought about the article."))
    }

    func testStopsAreTicksNotDiamondsOnTheTextBar() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        func record(_ id: String, start: Int?) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: id, layerId: "S", packageScopedId: id, createdAt: now,
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: "Why",
                resolution: start.map { ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: $0, localEndChar: $0 + 5) }
                    ?? ImportedAnchorResolution(evidenceClass: .unresolved))
        }
        let bar = PlaybackBarContent.text(
            length: 1_000, chapterStartChars: [0], own: [], shared: [], stops: [record("b", start: 700), record("a", start: 100), record("c", start: nil)])
        XCTAssertEqual(bar?.stopTicks, [100, 700])
        XCTAssertEqual(bar?.marks, [])
        XCTAssertEqual(PlaybackBarContent.text(length: 1_000, chapterStartChars: [], own: [], shared: [])?.stopTicks, [])
    }

    func testTheMarginsRowsMarkAStop() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let identity = SharedItemIdentity(itemType: .text, title: "Essay")
        let stops = ImportedCommentaryLayer(
            id: "S", itemId: "item", packageDigest: "ai-stops:abc", packageId: "ai-stops:abc", itemIdentity: identity,
            displayLabel: "Claude", importedAt: now, isEnabled: true)
        let friend = ImportedCommentaryLayer(
            id: "F", itemId: "item", packageDigest: "sha256:f", packageId: "p", itemIdentity: identity,
            displayLabel: "Sam", importedAt: now, isEnabled: true)
        func margin(_ id: String, layer: String, at start: Int) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: id, layerId: layer, packageScopedId: id, createdAt: now,
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: "Words \(id)",
                resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: start, localEndChar: start + 5),
                firstHeardAt: now)
        }
        let rows = MarginsControlCenter.rows(
            itemId: "item", localMargins: [], layers: [stops, friend],
            importedMargins: [margin("s1", layer: "S", at: 10), margin("f1", layer: "F", at: 20)])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.isStop) }), ["imported-s1": true, "imported-f1": false])
    }

    func testFriendCardsNeverCountAStopSet() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let stops = ImportedCommentaryLayer(
            id: "S", itemId: "item", packageDigest: "ai-stops:abc", packageId: "ai-stops:abc",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: "Claude", importedAt: now, isEnabled: true)
        XCTAssertFalse(FirstLaunchFriendLinkCard.libraryHoldsFriendPacket(layers: [stops]))
        XCTAssertNil(PinnedMarginCard.friendsLast(now: now, heardAMargin: true, localMargins: [], layers: [stops]))
    }

    func testTheStoreReadsGiveTheTextTheChaptersAndTheLiveSet() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        let essay = try LongEssay.item()
        try store.saveItem(Item(id: essay.id, title: essay.title, mediaType: "text", text: essay.text, externalReference: nil, status: "ready"))
        try store.saveItem(Item(id: "empty", title: "Empty", mediaType: "text", text: nil, externalReference: nil, status: "ready"))
        XCTAssertEqual(StopLayerPlan.itemText(id: essay.id, store: store)?.text, essay.text)
        XCTAssertNil(StopLayerPlan.itemText(id: "empty", store: store))
        XCTAssertNil(StopLayerPlan.itemText(id: "missing", store: store))
        let identity = try XCTUnwrap(StopLayerPlan.identity(id: essay.id, store: store))
        XCTAssertNil(try StopLayerPlan.liveSet(itemId: essay.id, store: store))

        let reply = try LongEssay.briefReply()
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: essay, existing: [])
        try StopLayerPlan.add(preview, identity: identity, store: store, now: Date(), newLayerId: "S1")
        XCTAssertEqual(try StopLayerPlan.liveSet(itemId: essay.id, store: store)?.layer.id, "S1")
        XCTAssertEqual(try StopLayerPlan.existingSets(itemId: essay.id, store: store).first?.records.count, 5)
        try StopLayerPlan.remove(layerId: "S1", store: store, now: Date())
        XCTAssertNil(try StopLayerPlan.liveSet(itemId: essay.id, store: store))
        XCTAssertEqual(try StopLayerPlan.existingSets(itemId: essay.id, store: store).count, 1)
    }
}

final class StopLayerReviewFindingsTests: XCTestCase {
    func testALinkToAStopIsKnownSoNoPacketCarriesIt() {
        XCTAssertTrue(MarginReplyLink(conversationId: "c", parentPackageDigest: "ai-stops:abc", parentPackageScopedId: "stop-1").namesAStop)
        XCTAssertTrue(MarginReplyLink(conversationId: "c", parentPackageDigest: "person-stops:abc", parentPackageScopedId: "stop-1").namesAStop)
        XCTAssertFalse(MarginReplyLink(conversationId: "c", parentPackageDigest: String(repeating: "a", count: 64), parentPackageScopedId: "m").namesAStop)
    }

    func testAStopSetIsNotAFriendsMarginsBeforeAPacket() {
        let stops = ImportedCommentaryLayer(
            id: "S", itemId: "item", packageDigest: "ai-stops:abc", packageId: "ai-stops:abc",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: "Claude",
            importedAt: Date(timeIntervalSince1970: 1_790_000_000), isEnabled: true)
        XCTAssertFalse(SharedPacketArrival.hadFriendMargins(layers: [stops], records: [:], ownMargins: []))
    }

    func testPlacingKeepsARemoveSavedMeanwhile() throws {
        let store = InMemorySessionRepository()
        let essay = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let identity = SharedItemIdentity(itemType: .text, title: essay.title)
        XCTAssertTrue(try StopLayerPlan.attachPending(
            reply: reply, entry: reply.entries[0], itemId: essay.id, identity: identity, store: store, now: Date(), newLayerId: "P"))
        try StopLayerPlan.remove(layerId: "P", store: store, now: Date())
        XCTAssertEqual(try StopLayerPlan.placePending(itemId: essay.id, item: essay, store: store), 0) // removed: not placed
        XCTAssertNotNil(try store.loadImportedCommentaryLayer(id: "P")?.deletedAt)
    }
}
