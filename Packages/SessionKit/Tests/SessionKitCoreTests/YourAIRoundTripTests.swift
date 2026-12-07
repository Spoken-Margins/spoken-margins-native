import XCTest
@testable import SessionKit

/// #5472: the Your AI round trip. A reply without its format line is refused rather than read aloud, every paste
/// surface decides through one function, the card's reply label follows the listener's own copy, the arrival record
/// keeps its result line, and a chosen file gets a message for every refusal.
final class YourAIRoundTripTests: XCTestCase {
    private let marked = """
    {
      "schemaVersion": "spoken-margins.link-list.v1",
      "title": "Morning brief, November 29",
      "entries": [
        { "url": "https://news.example.org/a" },
        { "url": "https://news.example.org/b" }
      ]
    }
    """
    private let unmarked = """
    {
      "title": "Morning brief, November 29",
      "entries": [
        { "url": "https://news.example.org/a" },
        { "url": "https://news.example.org/b" }
      ]
    }
    """
    private let unmarkedOneLink = #"{"entries":[{"url":"https://news.example.org/a"}]}"#

    // MARK: looksLikeUnmarkedList: neighbouring inputs (Design 2d)

    func testUnmarkedListTable() {
        let rows: [(String, String, Bool)] = [
            ("bare object", unmarked, true),
            ("one link, short", unmarkedOneLink, true),
            ("json fence", "```json\n\(unmarked)\n```", true),
            ("bare fence", "```\n\(unmarked)\n```", true),
            ("prose around a fence", "Here's your brief!\n\n```json\n\(unmarked)\n```\n\nEnjoy.", true),
            ("prose around a bare object", "Here you go: \(unmarkedOneLink) Enjoy.", true),
            ("CRLF", unmarked.replacingOccurrences(of: "\n", with: "\r\n"), true),
            ("byte order mark", "\u{FEFF}" + unmarked, true),
            ("empty entries array", #"{"entries": []}"#, true),
            ("entries not an array", #"{"entries": "https://news.example.org/a"}"#, false),
            ("entries an object", #"{"entries": {"url": "https://news.example.org/a"}}"#, false),
            ("top-level array", "[\(unmarked)]", false),
            ("top-level array in a fence", "```json\n[\(unmarked)]\n```", false),
            ("Listening Edition shape", #"{"schemaVersion":"spoken-margins.listening-edition.v1","items":[]}"#, false),
            ("no entries key", #"{"links": ["https://news.example.org/a"]}"#, false),
            ("prose only", "The \"entries\" in my diary are short.", false),
            ("prose without quotes", "entries: a, b and c", false),
            ("empty", "", false),
            ("whitespace", "  \n\t", false),
            ("marked list", marked, false),
            ("marked list in a fence", "```json\n\(marked)\n```", false),
            ("over 1 MB", "{\"entries\": [], \"pad\": \"" + String(repeating: "x", count: LinkListFile.maxFileBytes) + "\"}", false),
            ("broken JSON", #"{"entries": [ {"url": "https://a.example.org" }"#, false),
            ("upper-case key", #"{"ENTRIES": []}"#, false),
            // Only the first parseable block used to decide (audit on 4220f7d): a list in a later fence was missed.
            ("other JSON fence, then the list's", "```json\n{\"note\": 1}\n```\nAnd the list:\n```json\n\(unmarked)\n```", true),
            ("other JSON fence, then a top-level array", "```json\n{\"note\": 1}\n```\n```json\n[\(unmarked)]\n```", false),
        ]
        for (label, text, expected) in rows {
            XCTAssertEqual(LinkListText.looksLikeUnmarkedList(text), expected, label)
        }
    }

    func testReadPasteRefusesAnUnmarkedListAndKeepsEverythingElse() {
        XCTAssertEqual(LinkListText.readPaste(unmarked), .rejected(YourAIWords.missingFormatLine))
        XCTAssertEqual(LinkListText.readPaste("```json\n\(unmarkedOneLink)\n```"), .rejected(YourAIWords.missingFormatLine))
        guard case .linkList(let list) = LinkListText.readPaste("Sure!\n```json\n\(marked)\n```") else { return XCTFail("a marked list") }
        XCTAssertEqual(list.entries.count, 2)
        XCTAssertEqual(LinkListText.readPaste("Just some words"), .notALinkList)
        XCTAssertEqual(LinkListText.readPaste("https://news.example.org/a"), .notALinkList)
    }

    func testClassifyPasteSendsEntriesTextOffTheMainActor() {
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(unmarked), .mightBeUnmarkedList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("Here: \(unmarkedOneLink)"), .mightBeUnmarkedList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(marked), .mightBeLinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("words about entries"), .notALinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("https://news.example.org/a"), .notALinkList)
    }

    // MARK: One paste result for the card and Your AI (Design 2c)

    func testPasteResultTableForBothSurfaces() {
        let prompt = AssistantSetupPrompt.make(date: Date(timeIntervalSince1970: 1_795_435_200), locale: Locale(identifier: "en_US"),
                                               timeZone: TimeZone(identifier: "UTC")!)
        let link = URL(string: "https://news.example.org/a")!
        let share = "https://spokenmargins.com/l/abc123#key"
        typealias R = ClipboardLinkOffer.PasteResult
        // (label, pasted, card, yourAI)
        let rows: [(String, String?, R, R)] = [
            ("reply in prose", "Here you go!\n\(marked)\nEnjoy", .linkList("Here you go!\n\(marked)\nEnjoy"), .linkList("Here you go!\n\(marked)\nEnjoy")),
            ("fenced reply", "```json\n\(marked)\n```", .linkList("```json\n\(marked)\n```"), .linkList("```json\n\(marked)\n```")),
            ("the prompt", prompt, .assistantPrompt, .assistantPrompt),
            ("unmarked, long", unmarked, .maybeUnmarkedList(unmarked), .maybeUnmarkedList(unmarked)),
            ("unmarked, one link", unmarkedOneLink, .maybeUnmarkedList(unmarkedOneLink), .maybeUnmarkedList(unmarkedOneLink)),
            ("cut-off reply", "```json\n{\"schemaVersion\": \"spoken-margins.link-list.v1\", \"entries\": [",
             .linkList("```json\n{\"schemaVersion\": \"spoken-margins.link-list.v1\", \"entries\": ["),
             .linkList("```json\n{\"schemaVersion\": \"spoken-margins.link-list.v1\", \"entries\": [")),
            ("single link", link.absoluteString, .link(link), .notALink),
            ("share link", share, .link(URL(string: share)!), .notALink),
            ("plain text", "remember to buy milk", .notALink, .notALink),
            ("JSON without entries", #"{"items": [1, 2], "note": "no links"}"#, .notALink, .notALink),
            ("empty", "", .nothingPasted, .nothingPasted),
            ("nil", nil, .nothingPasted, .nothingPasted),
        ]
        for (label, pasted, card, yourAI) in rows {
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: pasted, surface: .card), card, "card: \(label)")
            XCTAssertEqual(ClipboardLinkOffer.pasteResult(for: pasted, surface: .yourAI), yourAI, "yourAI: \(label)")
        }
    }

    func testMessagesDifferOnlyWhereTheDesignSays() {
        typealias R = ClipboardLinkOffer.PasteResult
        XCTAssertEqual(R.notALink.message(on: .card), "That copy is text, not a link. Use + then Paste to add text.")
        XCTAssertEqual(R.notALink.message(on: .yourAI), YourAIWords.notAList)
        XCTAssertEqual(R.nothingPasted.message(on: .card), "Couldn't read the copied link. Copy it again, then tap Paste.")
        XCTAssertEqual(R.nothingPasted.message(on: .yourAI), YourAIWords.nothingCopied)
        XCTAssertEqual(R.assistantPrompt.message(on: .card), LinkListArrivalPlan.assistantPromptMessage)
        XCTAssertEqual(R.assistantPrompt.message(on: .yourAI), LinkListArrivalPlan.assistantPromptMessage)
        XCTAssertEqual(R.notALink.message, R.notALink.message(on: .card), "the card's old words are unchanged")
    }

    func testReadReplyNeverAddsTextAndTakesLinksOnlyOnTheCard() {
        guard case .list(let list) = ClipboardLinkOffer.readReply("```json\n\(marked)\n```", surface: .yourAI) else {
            return XCTFail("a marked reply is a list on Your AI")
        }
        XCTAssertEqual(list.title, "Morning brief, November 29")
        for surface in [ClipboardLinkOffer.Surface.card, .yourAI] {
            XCTAssertEqual(ClipboardLinkOffer.readReply(unmarked, surface: surface), .refused(YourAIWords.missingFormatLine))
            XCTAssertEqual(ClipboardLinkOffer.readReply(unmarkedOneLink, surface: surface), .refused(YourAIWords.missingFormatLine))
        }
        // The marker only in prose, with no list around it.
        let prose = "Use the spoken-margins.link-list.v1 format, see https://news.example.org/a"
        XCTAssertEqual(ClipboardLinkOffer.readReply(prose, surface: .yourAI), .refused(YourAIWords.notAList))
        XCTAssertEqual(ClipboardLinkOffer.readReply(prose, surface: .card), .link(URL(string: "https://news.example.org/a")!))
        XCTAssertEqual(ClipboardLinkOffer.readReply("spoken-margins.link-list.v1 is the format", surface: .card),
                       .refused("That copy is text, not a link. Use + then Paste to add text."))
        // "entries" that turn out not to be a list.
        XCTAssertEqual(ClipboardLinkOffer.readReply(#"{"entries": "none"}"#, surface: .yourAI), .refused(YourAIWords.notAList))
    }

    // MARK: Expecting a reply (Design 2c)

    private func offer(changeCount: Int, link: Bool = true) -> ClipboardLinkOffer {
        var offer = ClipboardLinkOffer()
        offer.observe(changeCount: changeCount, holdsProbableLink: link)
        return offer
    }

    func testTheReplyLabelNeedsANewCopyThatIOSMatchedAsALink() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let expectation = AIReplyExpectation(startedAt: start, changeCount: 10)
        let soon = start.addingTimeInterval(60)
        XCTAssertFalse(expectation.labelsCard(offer(changeCount: 10), at: soon), "the app's own copy is the prompt")
        XCTAssertTrue(expectation.labelsCard(offer(changeCount: 11), at: soon))
        XCTAssertFalse(expectation.labelsCard(offer(changeCount: 11, link: false), at: soon),
                       "a copy iOS doesn't match as a link is never offered (#1379)")
        var handled = offer(changeCount: 11)
        handled.markHandled()
        XCTAssertFalse(expectation.labelsCard(handled, at: soon), "a copy the listener dealt with")
        XCTAssertFalse(expectation.labelsCard(ClipboardLinkOffer(), at: soon), "before the first check")
    }

    func testTheWindowLastsADay() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let expectation = AIReplyExpectation(startedAt: start, changeCount: 10)
        XCTAssertTrue(expectation.isActive(at: start.addingTimeInterval(23 * 3600)))
        XCTAssertFalse(expectation.isActive(at: start.addingTimeInterval(25 * 3600)))
        XCTAssertFalse(expectation.labelsCard(offer(changeCount: 11), at: start.addingTimeInterval(25 * 3600)))
    }

    func testTheExpectationSurvivesARelaunchUntilItsWindowEnds() throws {
        let suite = "ai-reply-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(AIReplyExpectation.load(from: defaults, now: start))

        AIReplyExpectation.start(changeCount: 10, now: start, defaults: defaults)
        XCTAssertEqual(AIReplyExpectation.load(from: defaults, now: start.addingTimeInterval(23 * 3600))?.changeCount, 10)
        XCTAssertNil(AIReplyExpectation.load(from: defaults, now: start.addingTimeInterval(25 * 3600)))
        XCTAssertNil(defaults.data(forKey: AIReplyExpectation.defaultsKey), "an ended window is removed")
        XCTAssertEqual(AIReplyExpectation.defaultsKey, "aiReplyExpectedV1")
    }

    func testTheShareSheetsChangeCountWinsAndALaterStartWins() throws {
        let suite = "ai-reply-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        AIReplyExpectation.recordChangeCount(99, now: start, defaults: defaults)
        XCTAssertNil(AIReplyExpectation.load(from: defaults, now: start), "no window, nothing to record")

        AIReplyExpectation.start(changeCount: 10, now: start, defaults: defaults)
        AIReplyExpectation.recordChangeCount(12, now: start.addingTimeInterval(5), defaults: defaults)
        let loaded = try XCTUnwrap(AIReplyExpectation.load(from: defaults, now: start.addingTimeInterval(6)))
        XCTAssertEqual(loaded.changeCount, 12, "the sheet's own Copy is still the prompt")
        XCTAssertFalse(loaded.labelsCard(offer(changeCount: 12), at: start.addingTimeInterval(6)))

        AIReplyExpectation.start(changeCount: 20, now: start.addingTimeInterval(3600), defaults: defaults)
        XCTAssertEqual(AIReplyExpectation.load(from: defaults, now: start.addingTimeInterval(3601))?.changeCount, 20)

        AIReplyExpectation.end(defaults: defaults)
        XCTAssertNil(AIReplyExpectation.load(from: defaults, now: start.addingTimeInterval(3602)))
    }

    // MARK: Last list's result line (Design 2a)

    func testARecordWithASummaryRoundTripsAndAnOldRecordStillReads() throws {
        let suite = "arrival-summary-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let record = LinkListArrivalRecord(title: "Brief", date: date, summary: "Added 2 to Brief.")
        record.save(to: defaults)
        XCTAssertEqual(LinkListArrivalRecord.load(from: defaults), record)
        XCTAssertEqual(LinkListArrivalRecord.resultLine(record), "Added 2 to Brief.")

        // What a build before #5472 wrote: no summary field.
        let old = Data(#"{"title":"Brief","date":"2027-01-15T08:00:00Z"}"#.utf8)
        let decoded = try XCTUnwrap(LinkListArrivalRecord.decode(old))
        XCTAssertEqual(decoded.title, "Brief")
        XCTAssertNil(decoded.summary)
        XCTAssertNil(LinkListArrivalRecord.resultLine(decoded))
        XCTAssertNil(LinkListArrivalRecord.resultLine(nil))
        XCTAssertNil(LinkListArrivalRecord.resultLine(.init(title: nil, date: date, summary: "  ")))

        // And the reverse: a record with a summary, read by a type that has no such field, as the previous build does.
        struct PreviousBuildRecord: Codable { var title: String?; var date: Date }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let previous = try decoder.decode(PreviousBuildRecord.self, from: try XCTUnwrap(defaults.data(forKey: LinkListArrivalRecord.defaultsKey)))
        XCTAssertEqual(previous.title, "Brief")
        XCTAssertEqual(previous.date, date)
    }

    // MARK: Choose a File… (Design 2a)

    func testChosenFileTable() {
        func read(_ text: String) -> YourAIWords.FileReading { YourAIWords.readFile(Data(text.utf8)) }
        guard case .list(let list) = read(marked) else { return XCTFail("a marked file is a list") }
        XCTAssertEqual(list.entries.count, 2)
        XCTAssertEqual(read(unmarked), .refused(YourAIWords.missingFormatLine))
        XCTAssertEqual(read(#"{"schemaVersion":"spoken-margins.link-list.v2","entries":[]}"#),
                       .refused("This link list is version \"spoken-margins.link-list.v2\", which this app can't read. Update Spoken Margins, or ask your assistant for a \"spoken-margins.link-list.v1\" list."))
        XCTAssertEqual(read(#"{"schemaVersion":"spoken-margins.listening-edition.v1","items":[]}"#), .refused(YourAIWords.fileNotAList))
        XCTAssertEqual(read("[1, 2, 3]"), .refused(YourAIWords.fileNotAList))
        XCTAssertEqual(read("not json at all"), .refused(YourAIWords.fileUnreadable))
        XCTAssertEqual(read(""), .refused(YourAIWords.fileUnreadable))
        XCTAssertEqual(YourAIWords.readFile(nil), .refused(YourAIWords.fileUnreadable))
        XCTAssertEqual(YourAIWords.readFile(Data([0xFF, 0xFE, 0x00])), .refused(YourAIWords.fileUnreadable))
        XCTAssertEqual(YourAIWords.readFile(Data(count: LinkListFile.maxFileBytes + 1)), .refused(LinkListFile.tooLargeMessage))
    }

    // MARK: Whose read it is (audit on 4220f7d)

    /// Paste & go, the card and Your AI share one arrival. The card's refused list once reached the Add sheet's bar (and
    /// its success closed that sheet), so a read's outcome goes only to the surface that started it.
    func testAReadsOutcomeGoesOnlyToTheSurfaceThatStartedIt() {
        var read = LinkListPasteRead(id: 1, surface: .card)
        XCTAssertNil(read.outcome(for: .card), "still reading")
        read.finish(.refused(LinkListArrivalPlan.nothingAddedMessage))
        XCTAssertEqual(read.outcome(for: .card), .refused(LinkListArrivalPlan.nothingAddedMessage))
        XCTAssertNil(read.outcome(for: .pasteAndGo))
        XCTAssertNil(read.outcome(for: .yourAI))
        read = LinkListPasteRead(id: 2, surface: .yourAI)
        read.finish(.added)
        XCTAssertEqual(read.outcome(for: .yourAI), .added)
        XCTAssertNil(read.outcome(for: .pasteAndGo))
        XCTAssertNil(read.outcome(for: .card))
        XCTAssertEqual(LinkListPasteRead.Surface(.card), .card)
        XCTAssertEqual(LinkListPasteRead.Surface(.yourAI), .yourAI)
    }

    /// Two reads that end the same way are two changes a view sees: a second wrong paste once left Your AI's row on
    /// "Reading…" because the phase went `.refused(x)` to `.reading` to `.refused(x)` before SwiftUI looked.
    func testTwoReadsThatEndTheSameWayAreStillTwoChanges() {
        var first = LinkListPasteRead(id: 1, surface: .yourAI)
        first.finish(.refused(YourAIWords.notAList))
        var second = LinkListPasteRead(id: 2, surface: .yourAI)
        second.finish(.refused(YourAIWords.notAList))
        XCTAssertEqual(first.phase, second.phase)
        XCTAssertNotEqual(first, second)
        // A finished read keeps its first outcome; a late second finish can't overwrite it.
        first.finish(.added)
        XCTAssertEqual(first.phase, .refused(YourAIWords.notAList))
    }

    /// A list whose links all failed to save still suggested shows: Last list says both, so it can't contradict Following.
    func testAFailedImportsSummaryNamesTheShowsItSuggested() {
        XCTAssertEqual(LinkListArrivalPlan.failedImportSummary(suggested: 0), "Nothing was added from that list.")
        XCTAssertEqual(LinkListArrivalPlan.failedImportSummary(suggested: 1),
                       "Nothing was added from that list. 1 show to review in Following.")
        XCTAssertEqual(LinkListArrivalPlan.failedImportSummary(suggested: 3),
                       "Nothing was added from that list. 3 shows to review in Following.")
    }

    /// #5604: the old "Last list" row merged into the Paste row's detail.
    func testThePasteRowSaysWhatCameLast() {
        XCTAssertEqual(YourAIWords.lastDetail(title: "Space news", when: "today"), "Last: Space news · today")
        XCTAssertEqual(YourAIWords.lastDetail(title: "  ", when: "Dec 3"), "Last: your list · Dec 3")
        XCTAssertEqual(YourAIWords.lastDetail(title: nil, when: "yesterday"), "Last: your list · yesterday")
    }

    /// #5608: "Bring the list back" is the Paste row, Choose a File… and one short Quick Folder line, not three paragraphs.
    func testBringBackSectionSaysOneShortLine() {
        XCTAssertEqual(YourAIWords.quickFolderCaption, "If your AI can save files, it can save the list here.")
        XCTAssertLessThanOrEqual(YourAIWords.quickFolderCaption.count, 60)
        XCTAssertEqual(YourAIWords.pasteReply, "Paste your AI's reply")
    }
}
