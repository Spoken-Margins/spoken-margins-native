import Foundation
import XCTest
@testable import SessionKit

/// Names, people and the folder index for linked notes (#4727).
final class VaultNoteNamesTests: XCTestCase {
    // MARK: - Names: a table of neighbouring inputs

    func testStemsAreFileSafeAndLinkSafe() {
        let rows: [(String, String)] = [
            ("Why the Fed waited", "Why the Fed waited"),
            ("  Why   the Fed\twaited \n", "Why the Fed waited"),
            ("C# in Depth", "C in Depth"),
            ("Notes [draft] ^1 | v2", "Notes draft 1 v2"),
            ("Why: \"now\"?", "Why now"),
            ("a/b\\c", "a b c"),
            ("...", ""),
            ("", ""),
            ("Caf\u{0065}\u{0301}", "Caf\u{00E9}"),
            ("Episode 12 🎧", "Episode 12 🎧"),
        ]
        for (input, expected) in rows {
            XCTAssertEqual(VaultNoteNames.stem(input), expected, "stem(\(input.debugDescription))")
        }
        let long = String(repeating: "word ", count: 200)
        XCTAssertLessThanOrEqual(VaultNoteNames.stem(long).utf8.count, 180)
        XCTAssertLessThanOrEqual(VaultNoteNames.stem(String(repeating: "語", count: 200)).utf8.count, 180)
    }

    func testClashAndMatchKeys() {
        XCTAssertEqual(VaultNoteNames.fileKey("Ezra Klein"), VaultNoteNames.fileKey("ezra klein"))
        XCTAssertEqual(VaultNoteNames.fileKey("Caf\u{0065}\u{0301}"), VaultNoteNames.fileKey("Caf\u{00E9}"))
        XCTAssertNotEqual(VaultNoteNames.fileKey("Zizek"), VaultNoteNames.fileKey("Žižek"), "different files on disk")
        XCTAssertEqual(VaultNoteNames.matchKey("Zizek"), VaultNoteNames.matchKey("Žižek"), "but the same person to match")
        XCTAssertEqual(VaultNoteNames.matchKey("Ezra  Klein"), VaultNoteNames.matchKey("ezra klein"))
    }

    func testCutStopsAtAWordEnd() {
        XCTAssertEqual(VaultNoteNames.cut("one two three", limit: 9), "one two")
        XCTAssertEqual(VaultNoteNames.cut("supercalifragilistic", limit: 5), "super", "a first word longer than the limit is cut hard")
        XCTAssertEqual(VaultNoteNames.cut("", limit: 5), "")
    }

    func testMarginTitles() {
        func title(_ text: String?, place: Bool = true, ms: Int? = 754_000, percent: Int = 40) -> (String, Bool) {
            let t = VaultNoteNames.marginTitle(text: text, hasPlace: place, mediaTimeMs: ms, roughPercent: percent)
            return (t.title, t.fromWords)
        }
        XCTAssertTrue(title("Interesting point about rates.") == ("Interesting point about rates", true))
        XCTAssertTrue(title("Why now?!") == ("Why now", true))
        XCTAssertTrue(title(nil) == ("Margin at 12m34s", false))
        XCTAssertTrue(title("   ") == ("Margin at 12m34s", false))
        XCTAssertTrue(title("!!! ...") == ("Margin at 12m34s", false), "punctuation alone names nothing")
        XCTAssertTrue(title("🎧") == ("🎧", true), "an emoji is something the listener said")
        XCTAssertTrue(title(nil, ms: nil) == ("Margin at 40%", false))
        XCTAssertTrue(title(nil, ms: 3_725_000) == ("Margin at 1h02m05s", false))
        XCTAssertTrue(title(nil, place: false) == ("Margin, no place saved", false))
        let long = title(String(repeating: "alpha ", count: 30)).0
        XCTAssertLessThanOrEqual(long.count, VaultNoteNames.maxPartCharacters)
    }

    func testMarginStemJoinsACutSourceTitle() {
        let stem = VaultNoteNames.marginStem(sourceStem: String(repeating: "Long ", count: 30), marginTitle: "Why now")
        XCTAssertTrue(stem.hasSuffix(" – Why now"))
        XCTAssertLessThanOrEqual(stem.utf8.count, 180)
    }

    func testPublisherIsTheShowOrTheSiteNeverAnAddressOrAnAuthor() {
        XCTAssertEqual(VaultNoteNames.publisher(showTitle: "Hard Fork", sourceTitle: nil, externalReference: "https://x.com/a"), "Hard Fork")
        XCTAssertEqual(VaultNoteNames.publisher(showTitle: nil, sourceTitle: "The Atlantic", externalReference: nil), "The Atlantic")
        XCTAssertEqual(VaultNoteNames.publisher(showTitle: nil, sourceTitle: nil, externalReference: "https://www.nytimes.com/2026/a.html"), "nytimes.com")
        XCTAssertNil(VaultNoteNames.publisher(showTitle: nil, sourceTitle: nil, externalReference: "note://abc"))
        XCTAssertNil(VaultNoteNames.publisher(showTitle: nil, sourceTitle: nil, externalReference: "file:///x.pdf"))
        XCTAssertNil(VaultNoteNames.publisher(showTitle: "  ", sourceTitle: nil, externalReference: nil))
        XCTAssertEqual(VaultNoteNames.publisher(showTitle: "#1 Show", sourceTitle: nil, externalReference: nil), "1 Show")
    }

    func testBlockIDIsStableAndObsidianSafe() {
        let id = VaultNoteNames.blockID(marginID: "margin-1")
        XCTAssertEqual(id, VaultNoteNames.blockID(marginID: "margin-1"))
        XCTAssertTrue(id.range(of: "^m-[0-9a-f]{8}$", options: .regularExpression) != nil, id)
    }

    // MARK: - Hub names

    private func item(_ id: String, _ title: String, publisher: String? = nil, at seconds: TimeInterval = 0) -> VaultHubNames.Source {
        VaultHubNames.Source(id: id, title: title, publisher: publisher, createdAt: Date(timeIntervalSince1970: seconds))
    }

    private func allocate(
        _ items: [VaultHubNames.Source], people: [VaultPeople.Entry] = [], existing: VaultNoteIndex = VaultNoteIndex(),
        pinned: [String: String] = [:], reserved: Set<String> = [], holdsMargins: Bool = false
    ) -> VaultHubNames {
        VaultHubNames.allocate(
            items: items, people: people, existing: existing, pinned: { pinned[$0] }, reserved: reserved, itemNotesHoldMargins: holdsMargins
        )
    }

    func testTwoSourcesWithOneTitleTheOlderKeepsIt() {
        let names = allocate([item("b", "Introduction", publisher: "Show B", at: 20), item("a", "Introduction", publisher: "Show A", at: 10)])
        XCTAssertEqual(names.items["a"]?.stem, "Introduction")
        XCTAssertEqual(names.items["b"]?.stem, "Introduction (Show B)")
        let three = allocate([item("a", "Intro", at: 1), item("b", "Intro", at: 2), item("c", "intro", at: 3)])
        XCTAssertEqual(three.items["b"]?.stem, "Intro (source)")
        XCTAssertEqual(three.items["c"]?.stem, "intro (source) 2", "case only is the same name on disk")
    }

    func testASourceTitledLikeItsPublisherGetsASuffix() {
        let names = allocate([item("a", "Hard Fork", publisher: "Hard Fork")])
        XCTAssertEqual(names.publishers[VaultNoteNames.matchKey("Hard Fork")]?.stem, "Hard Fork")
        XCTAssertEqual(names.items["a"]?.stem, "Hard Fork (source)")
    }

    func testEmptyTitleIsUntitled() {
        XCTAssertEqual(allocate([item("a", "???")]).items["a"]?.stem, "Untitled")
    }

    func testAPinnedNameWinsOverEverything() {
        let names = allocate(
            [item("a", "New title", publisher: "Pub")], pinned: [VaultHubNames.itemNoteID("a"): "Old title.md"]
        )
        XCTAssertEqual(names.items["a"]?.stem, "Old title")
    }

    func testAnExistingNoteIsLinkedNotWritten() {
        let existing = VaultNoteIndex(notes: [(stem: "The Ezra Klein Show", aliases: []), (stem: "Ezra Klein", aliases: ["EK"])])
        let names = allocate(
            [item("a", "Episode 1", publisher: "the ezra klein show")],
            people: [VaultPeople.Entry(name: "Ezra K", kind: .person, aliases: ["EK"], marginCount: 4)],
            existing: existing
        )
        let publisher = names.publishers[VaultNoteNames.matchKey("the ezra klein show")]
        XCTAssertEqual(publisher?.stem, "The Ezra Klein Show", "linked by the note's real name")
        XCTAssertEqual(publisher?.writes, false)
        XCTAssertEqual(names.people[VaultNoteNames.matchKey("Ezra K")]?.stem, "Ezra Klein", "found by alias")
    }

    func testANoteHoldingMarginsNeverPointsAtTheListenersNote() {
        let existing = VaultNoteIndex(notes: [(stem: "Episode 1", aliases: [])])
        let names = allocate([item("a", "Episode 1")], existing: existing, holdsMargins: true)
        XCTAssertEqual(names.items["a"]?.writes, true)
        XCTAssertEqual(names.items["a"]?.stem, "Episode 1 (source)")
    }

    func testTwoSourcesWithOneTitleAreNeverJoinedToTheListenersNote() {
        let existing = VaultNoteIndex(notes: [(stem: "Introduction", aliases: []), (stem: "Notes", aliases: ["chapter 1"])])
        let names = allocate(
            [item("a", "Introduction", publisher: "Show A"), item("b", "Introduction", publisher: "Show B", at: 1),
             item("c", "Chapter 1", publisher: "Show A", at: 2)],
            existing: existing
        )
        for id in ["a", "b", "c"] { XCTAssertEqual(names.items[id]?.writes, true, "\(id) gets its own source note") }
        XCTAssertEqual(Set(["a", "b", "c"].compactMap { names.items[$0]?.stem }).count, 3, "three sources, three notes")
        XCTAssertFalse(["a", "b", "c"].contains { names.items[$0]?.stem == "Introduction" || names.items[$0]?.stem == "Notes" })
    }

    func testANoteFoundByAliasWhoseNameBreaksALinkIsNotLinked() {
        let existing = VaultNoteIndex(notes: [(stem: "Ezra #podcast", aliases: ["Ezra Klein"])])
        let names = allocate(
            [item("a", "Ep")], people: [VaultPeople.Entry(name: "Ezra Klein", kind: .person, aliases: [], marginCount: 4)],
            existing: existing
        )
        let person = names.people[VaultNoteNames.matchKey("Ezra Klein")]
        XCTAssertEqual(person?.writes, true)
        XCTAssertEqual(person?.stem, "Ezra Klein")
    }

    func testInlineAliasesKeepCommasInsideQuotes() {
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "---\naliases: [\"Smith, John\", 'A, B', plain]\n---\n"), ["Smith, John", "A, B", "plain"])
    }

    func testTheScanReadsAnUndownloadedNoteAsTheListenersAndSkipsHiddenFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: ".obsidian"), withIntermediateDirectories: true)
        try "".write(to: dir.appending(path: ".Ezra Klein.md.icloud"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appending(path: ".obsidian/Hidden.md"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appending(path: ".DS_Store"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appending(path: ".A.md.icloud"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appending(path: "Mine.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appending(path: "People"), withIntermediateDirectories: true)
        try "".write(to: dir.appending(path: "People/.Zadie Smith.md.icloud"), atomically: true, encoding: .utf8)
        let index = VaultNoteIndex.scan(folder: dir, excluding: [])
        XCTAssertEqual(Set(index.stems), ["A", "Ezra Klein", "Mine", "Zadie Smith"])
    }

    func testAHubNeverTakesANameTheWriterAlreadyUsed() {
        let names = allocate([item("a", "Intro")], reserved: ["intro.md"])
        XCTAssertEqual(names.items["a"]?.stem, "Intro (source)")
    }

    func testAPersonNamedLikeAPublisherLinksToThePublisher() {
        let names = allocate(
            [item("a", "Ep", publisher: "Lex Fridman")],
            people: [VaultPeople.Entry(name: "Lex Fridman", kind: .person, aliases: [], marginCount: 5)]
        )
        let person = names.people[VaultNoteNames.matchKey("Lex Fridman")]
        XCTAssertEqual(person?.stem, "Lex Fridman")
        XCTAssertEqual(person?.writes, false, "one note, not two")
    }

    // MARK: - People

    private func mentions(_ rows: [[String]], kind: VaultName.Kind = .person) -> [[VaultName]] {
        rows.map { $0.map { VaultName($0, kind) } }
    }

    func testFirstNamesJoinTheOneFullName() {
        let people = VaultPeople.build(mentions: mentions([["Ezra Klein"], ["Ezra"], ["Klein's"], ["Ezra Klein"]]))
        XCTAssertEqual(people.entries.count, 1)
        XCTAssertEqual(people.entries[0].name, "Ezra Klein")
        XCTAssertEqual(people.entries[0].marginCount, 4)
        XCTAssertEqual(Set(people.entries[0].aliases), ["Ezra", "Klein"])
    }

    func testAFirstNameSharedByTwoFullNamesStaysApart() {
        let people = VaultPeople.build(mentions: mentions([["Ezra Klein"], ["Ezra Pound"], ["Ezra"]]))
        XCTAssertEqual(people.entries.count, 3)
    }

    func testNearSpellingsJoinTheMoreUsedOne() {
        let people = VaultPeople.build(mentions: mentions([["Kahneman"], ["Kahneman"], ["Kahnemann"], ["Mann"], ["Menn"]]))
        let kahneman = people.entry(for: VaultName("Kahnemann", .person))
        XCTAssertEqual(kahneman?.name, "Kahneman")
        XCTAssertEqual(kahneman?.marginCount, 3)
        XCTAssertEqual(people.entry(for: VaultName("Menn", .person))?.name, "Menn", "names under five letters never join")
    }

    func testOrganizationsJoinOnlyOnAnExactMatch() {
        let people = VaultPeople.build(mentions: mentions([["Paris"], ["The Paris Review"], ["The paris review"]], kind: .organization))
        XCTAssertEqual(people.entries.count, 2)
        XCTAssertEqual(people.entry(for: VaultName("THE PARIS REVIEW", .organization))?.marginCount, 2)
    }

    func testOrdinaryWordsAreDropped() {
        let people = VaultPeople.build(mentions: mentions([["think"], ["A"], ["'s"], ["Ok"]]))
        XCTAssertEqual(people.entries.map(\.name), ["Ok"])
    }

    func testCountIsMarginsNotMentions() {
        let people = VaultPeople.build(mentions: mentions([["Ada Lovelace", "Ada Lovelace", "Ada"], ["Ada Lovelace"]]))
        XCTAssertEqual(people.entries.first?.marginCount, 2)
        XCTAssertEqual(people.noteworthy(minimum: 3).count, 0)
        XCTAssertEqual(people.noteworthy(minimum: 2).count, 1)
    }

    // MARK: - The folder index

    func testAliasesInEveryForm() {
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "---\naliases: [EK, \"Ezra K.\"]\n---\n"), ["EK", "Ezra K."])
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "---\ntitle: x\naliases:\n  - EK\n  - 'Ezra K.'\ntags: [a]\n---\n"), ["EK", "Ezra K."])
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "---\nalias: EK\n---\n"), ["EK"])
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "\u{FEFF}---\naliases: [\"[[EK]]\"]\n---\n"), ["EK"])
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "# No properties\naliases: [EK]\n"), [])
        XCTAssertEqual(VaultNoteIndex.aliases(inNote: "---\ntitle: x\n---\naliases: [EK]\n"), [], "only the leading block")
    }

    func testScanReadsSubfoldersSkipsHiddenOnesAndTheAppsOwnFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appending(path: "People"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: ".trash"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appending(path: ".obsidian"), withIntermediateDirectories: true)
        try "---\naliases: [EK]\n---\n".write(to: folder.appending(path: "People/Ezra Klein.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appending(path: ".trash/Deleted.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appending(path: ".obsidian/Config.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appending(path: "Mine.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appending(path: "Written by app.md"), atomically: true, encoding: .utf8)
        try "x".write(to: folder.appending(path: "image.png"), atomically: true, encoding: .utf8)
        let index = VaultNoteIndex.scan(folder: folder, excluding: ["written by app.md"])
        XCTAssertEqual(Set(index.stems), ["Ezra Klein", "Mine"])
        XCTAssertEqual(index.stem(matching: "ek"), "Ezra Klein")
        XCTAssertNil(index.stem(matching: "Deleted"))
    }

    func testANameBeatsAnotherNotesAlias() {
        let index = VaultNoteIndex(notes: [(stem: "Ezra Klein", aliases: ["Klein"]), (stem: "Klein", aliases: [])])
        XCTAssertEqual(index.stem(matching: "klein"), "Klein")
    }

    func testABigFolderIsBounded() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "big-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 0..<300 { try "x".write(to: folder.appending(path: "Note \(n).md"), atomically: false, encoding: .utf8) }
        let index = VaultNoteIndex.scan(folder: folder, excluding: [])
        XCTAssertEqual(index.stems.count, 300)
        XCTAssertLessThanOrEqual(VaultNoteIndex.maxFiles, 20_000)
    }

    // MARK: - Destination settings

    func testLinkingIsOffForAStoredDestinationWithoutIt() throws {
        let json = #"{"id":"d","name":"Vault","bookmark":"AAAA","isEnabled":true}"#
        let destination = try JSONDecoder().decode(MarginOutputDestination.self, from: Data(json.utf8))
        XCTAssertFalse(destination.linksNotes)
        XCTAssertFalse(destination.createsPersonNotes)
        XCTAssertTrue(destination.isEnabled)
        XCTAssertEqual(destination.content, .standard, "a destination left alone writes exactly what it always did")
    }

    func testPersonNotesNeedLinking() {
        var destination = MarginOutputDestination(name: "Vault", bookmark: Data([1]), createsPersonNotes: true)
        XCTAssertFalse(destination.content.createsPersonNotes)
        destination.linksNotes = true
        XCTAssertTrue(destination.content.createsPersonNotes)
    }
}
