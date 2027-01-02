import Foundation
import XCTest
@testable import SessionKit

/// Vault notes tidy and tagged (#5552, #6062): reading the vault, the tags line, the item note's list, one copy per vault.
final class VaultTagsTests: XCTestCase {
    var root: URL!
    var journal: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-tags-" + UUID().uuidString)
            .resolvingSymlinksInPath()
        journal = root.appendingPathComponent("support/GrownNotesJournal.json")
        try make("Vault/.obsidian")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    var vault: URL { root.appendingPathComponent("Vault", isDirectory: true) }

    func make(_ path: String) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }

    func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Reading the vault

    func testTagsComeFromThePropertyAndTheTextOutsideCode() {
        let note = """
        ---
        tags: [alpha, "#beta/one"]
        aliases: [Laws]
        ---
        # A heading is no tag
        Text #gamma and #Über-tag, not#this, not #123, https://example.com/page#frag
        `#code` and
        ```
        #fenced
        ```
        ends with #delta.
        """
        XCTAssertEqual(VaultVocabulary.tags(inNote: note), ["alpha", "beta/one", "gamma", "Über-tag", "delta"])
        XCTAssertEqual(VaultVocabulary.tags(inNote: "---\ntags:\n  - one\n  - two words\n---\n"), ["one"])
        XCTAssertEqual(VaultVocabulary.tags(inNote: "---\ntags: one, two\n---\n"), ["one", "two"])
        XCTAssertEqual(VaultVocabulary.tags(inNote: "---\r\ntag: solo\r\n---\r\n"), ["solo"])
    }

    func testScanSkipsHiddenAndTheAppsOwnNotesAndCountsUndownloadedByName() throws {
        try write("Vault/AI/Scaling laws.md", "#ai-evals")
        try write("Vault/.trash/Old.md", "#gone")
        try write("Vault/.Cloud note.md.icloud", "placeholder")
        try write("Vault/Spoken Margins/Mine.md", "---\nspoken_margins_note: \"x\"\n---\n#mine")
        try write("Vault/Long.md", "#whole " + String(repeating: "a ", count: 8_185) + "#cutinhalf")
        let first = VaultVocabulary.scan(root: vault)
        XCTAssertTrue(first.finished)
        XCTAssertEqual(first.files.keys.sorted(), ["AI/Scaling laws.md", "Cloud note.md", "Long.md"])
        XCTAssertEqual(first.files["Long.md"]?.t, ["whole"])
        // A second read keeps what it has for an unchanged note.
        var previous = first.files
        previous["AI/Scaling laws.md"]?.t = ["kept"]
        XCTAssertEqual(VaultVocabulary.scan(root: vault, previous: previous).files["AI/Scaling laws.md"]?.t, ["kept"])
        // Stopped part-way, it says so and keeps the earlier records.
        var calls = 0
        let stopped = VaultVocabulary.scan(root: vault, previous: previous, shouldStop: { calls += 1; return calls > 6 })
        XCTAssertFalse(stopped.finished)
        XCTAssertEqual(stopped.files["Long.md"]?.t, ["whole"])
    }

    func testIndexMergesCaseAndSpellsLinksAsTheVaultNeeds() {
        let index = VaultVocabularyIndex(vaults: ["/v": .init(name: "My Vault", files: [
            "Laws.md": .init(m: 1, t: ["AI"]),
            "Research/Laws.md": .init(m: 1, t: ["AI"], a: ["Scaling"]),
            "Other.md": .init(m: 1, t: ["ai"]),
            "Bad [x].md": .init(m: 1),
        ])])
        XCTAssertEqual(index.tags.map(\.name), ["AI"])
        XCTAssertEqual(index.tags.first?.count, 3)
        XCTAssertEqual(index.notes.map(\.target).sorted(), ["Laws", "Other", "Research/Laws"])
        let alias = index.search("scal").first?.pick
        XCTAssertEqual(alias?.text, "[[Research/Laws|Scaling]]")
        XCTAssertEqual(index.search("#ai").first?.pick.text, "#AI")
    }

    // MARK: The stores

    func testStoreRoundTripsAndNeverSavesOverAFileItCannotRead() async throws {
        let url = root.appendingPathComponent("support/MarginVaultTags.json")
        let pick = VaultPick(kind: .tag, text: "#ai", name: "ai", vaultKeys: ["/v"])
        let store = MarginVaultTagsStore(fileURL: url)
        try await store.update { $0.add([pick], to: "s1::m1") }
        let again = try await MarginVaultTagsStore(fileURL: url).load()
        XCTAssertEqual(again.picks("s1::m1"), [pick])
        XCTAssertEqual(again.lines(folderKey: "/v/inbox"), ["s1::m1": "#ai"])
        XCTAssertEqual(again.lines(folderKey: "/other"), [:], "a tag never lands in a vault that doesn't have it")
        try Data("not json".utf8).write(to: url)
        do {
            try await MarginVaultTagsStore(fileURL: url).update { $0.add([pick], to: "s1::m2") }
            XCTFail("saved over a file it couldn't read")
        } catch {}
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "not json")
    }

    func testSuggestionsAreNumbersFromTheListAndAskedOnce() {
        let index = VaultVocabularyIndex(vaults: ["/v": .init(name: "V", files: [
            "Scaling laws.md": .init(m: 1, t: ["benchmarks"]), "Cooking.md": .init(m: 1),
        ])])
        let candidates = MarginTagSuggestion.candidates(
            words: "the scaling laws piece", itemTitle: "Benchmarks", index: index, mostPicked: [])
        XCTAssertEqual(candidates.map(\.name).sorted(), ["Scaling laws", "benchmarks"])
        XCTAssertEqual(MarginTagSuggestion.parse("2, 9, 2", candidates: candidates), [candidates[1]])
        XCTAssertEqual(MarginTagSuggestion.parse("none", candidates: candidates), [])
        var book = MarginVaultTags()
        book.record(suggestions: [], for: "a")
        book.record(suggestions: candidates, for: "a")
        XCTAssertEqual(book.chipState("a"), .none)
        book.record(suggestions: candidates, for: "b")
        XCTAssertEqual(book.chipState("b"), .suggested(candidates))
        book.notThese("b")
        XCTAssertFalse(book.neverAsked("b"))
        XCTAssertEqual(book.chipState("b"), .none)
    }

    // MARK: The notes

    func margin(_ id: String, _ words: String?, tags: String? = nil, filed: [GrownFiledLink] = []) -> GrownMargin {
        GrownMargin(id: id, sessionId: "s1", words: words, mediaTimeMs: 754_000, tagsLine: tags, filedIn: filed)
    }

    func item(_ margins: [GrownMargin]) -> GrownItem {
        GrownItem(id: "item-1", title: "Engine", source: nil, publisher: nil, margins: margins)
    }

    func destination(_ shape: GrownNotesShape, id: String = "dest") -> GrownNotesDestination {
        GrownNotesDestination(
            id: id, name: "Vault", bookmark: Data(), notesSubfolder: "Spoken Margins", linksNotes: true,
            vaultName: "Vault", pathInVault: "Spoken Margins", shape: shape
        )
    }

    func deliver(_ margins: [GrownMargin], _ shape: GrownNotesShape, id: String = "dest", folder: String = "Spoken Margins") async throws {
        _ = try await GrownNotesWriter(journalURL: journal).deliver(
            items: [item(margins)], destination: destination(shape, id: id), access: vault,
            notesFolder: vault.appendingPathComponent(folder))
    }

    func testTheTagsLineSitsBetweenTheWordsAndThePlace() throws {
        let tagged = margin("m1", "Idle time", tags: "#ai [[Scaling laws]]")
        let link = MarginDeepLink(sessionId: "s1", marginId: "m1").url.absoluteString
        XCTAssertTrue(GrownNote.itemNote(item: item([tagged]), margins: [tagged], linksNotes: false)
            .contains("Idle time\n#ai [[Scaling laws]]\n[12:34](\(link))"))
        XCTAssertTrue(GrownNote.marginNote(item: item([tagged]), margin: tagged, linksNotes: false, includesContext: false)
            .contains("Idle time\n#ai [[Scaling laws]]\nFrom Engine at [12:34](\(link))"))
    }

    func testItemNoteListsItsMarginNotesByTheirRealNames() async throws {
        let long = String(repeating: "word ", count: 30)
        try await deliver([margin("m1", nil), margin("m2", long)], .margin)
        var source = try read("Vault/Spoken Margins/Engine.md")
        XCTAssertTrue(source.contains("- [[Engine – Margin at 12m34s|Margin at 12:34]]\n"))
        XCTAssertTrue(source.contains("|" + String(repeating: "word ", count: 15) + "word]] · 12:34"), source)
        // The place-named note is renamed when its words arrive, and the list follows.
        try await deliver([margin("m1", "Idle time"), margin("m2", long)], .margin)
        source = try read("Vault/Spoken Margins/Engine.md")
        XCTAssertTrue(source.contains("- [[Engine – Idle time|Idle time]] · 12:34"))
        XCTAssertFalse(source.contains("Margin at"))
        // Edited, the item note is the listener's: the list stops and the Margin notes still come.
        try write("Vault/Spoken Margins/Engine.md", source + "mine\n")
        try await deliver([margin("m1", "Idle time"), margin("m2", long), margin("m3", "Third")], .margin)
        XCTAssertEqual(try read("Vault/Spoken Margins/Engine.md"), source + "mine\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.appendingPathComponent("Spoken Margins/Engine – Third.md").path))
    }

    func testAFiledMarginIsKeptOnceAndComesBackWhenUnfiled() async throws {
        let house = [GrownFiledLink(label: "House", path: "House/Engine")]
        try await deliver([margin("m1", "Fix the roof"), margin("m2", "Stays")], .item)
        try await deliver([margin("m1", "Fix the roof", filed: house), margin("m2", "Stays")], .item)
        var note = try read("Vault/Spoken Margins/Engine.md")
        XCTAssertFalse(note.contains("Fix the roof"))
        XCTAssertTrue(note.contains("Filed in [[House/Engine|House]]\n\nStays"), note)
        try await deliver([margin("m1", "Fix the roof"), margin("m2", "Stays")], .item)
        note = try read("Vault/Spoken Margins/Engine.md")
        XCTAssertTrue(note.contains("Fix the roof"))
        XCTAssertFalse(note.contains("Filed in"))
    }

    func testAFiledMarginNoteSaysWhereAtItsPlace() async throws {
        let house = [GrownFiledLink(label: "House", path: "House/Engine")]
        try await deliver([margin("m1", "Fix the roof")], .margin)
        try await deliver([margin("m1", "Fix the roof", filed: house)], .margin)
        let note = try read("Vault/Spoken Margins/Engine – Fix the roof.md")
        XCTAssertFalse(note.contains("\nFix the roof"))
        XCTAssertTrue(note.contains("Filed in [[House/Engine|House]] at [12:34]("), note)
        XCTAssertTrue(try read("Vault/Spoken Margins/Engine.md").contains("- [[Engine – Fix the roof|Fix the roof]]"))
    }

    func testWordsStayUntilTheProjectsNoteReallyHasThem() async throws {
        try await deliver([margin("m1", "Fix the roof"), margin("m2", nil)], .item, id: "house", folder: "House")
        let writer = GrownNotesWriter(journalURL: journal)
        let folder = vault.appendingPathComponent("House")
        var held = try await writer.held(destinationID: "house", notesFolder: folder, access: vault)
        XCTAssertEqual(held.map(\.marginID), ["s1::m1", "s1::m2"])
        XCTAssertEqual(held.map(\.holdsWords), [true, false])
        // The listener adds a line: the Margin is still there. Takes the paragraph out: it isn't.
        try write("Vault/House/Engine.md", try read("Vault/House/Engine.md") + "mine\n")
        held = try await writer.held(destinationID: "house", notesFolder: folder, access: vault)
        XCTAssertEqual(held.map(\.marginID), ["s1::m1", "s1::m2"])
        try write("Vault/House/Engine.md", "only mine now\n")
        held = try await writer.held(destinationID: "house", notesFolder: folder, access: vault)
        XCTAssertEqual(held, [])
    }

    func testAVaultKeepsItsTagsWhenIOSGivesItsContainerANewID() {
        let old = "/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Documents/Vault"
        let new = "/var/mobile/Containers/Data/Application/AAAAAAAA-2222-3333-4444-555555555555/Documents/Vault"
        XCTAssertTrue(VaultVocabulary.related(old, new))
        XCTAssertFalse(VaultVocabulary.related(old, new + "2"))
    }

    // MARK: Which vault

    func testAProjectInTheSameVaultIsFoundAndOneOutsideIsNot() async throws {
        try make("Vault/House")
        try make("Elsewhere")
        try make("Vault/Spoken Margins")
        var every = destination(.item)
        every.id = "every"
        func project(_ id: String) -> GrownNotesDestination {
            var project = GrownNotesDestination(id: id, name: "House", bookmark: Data(), notesSubfolder: nil, linksNotes: false)
            project.filedOnly = true
            return project
        }
        let house = vault.appendingPathComponent("House")
        let elsewhere = root.appendingPathComponent("Elsewhere")
        let places = GrownVaultPlace.places([
            .init(destination: every, access: vault, notesFolder: vault.appendingPathComponent("Spoken Margins")),
            .init(destination: project("in"), access: house, notesFolder: house),
            .init(destination: project("out"), access: elsewhere, notesFolder: elsewhere),
        ], vocabularyKeys: [])
        let everyPlace = try XCTUnwrap(places["every"])
        XCTAssertEqual(everyPlace.key, VaultVocabulary.key(for: vault))
        XCTAssertEqual(places["in"]?.key, everyPlace.key)
        XCTAssertNil(places["out"]?.key)
        XCTAssertEqual(places["in"]?.linkPath(to: "Engine.md", notesFolder: house, from: everyPlace), "House/Engine")
        XCTAssertNil(places["out"]?.linkPath(to: "Engine.md", notesFolder: elsewhere, from: everyPlace))

        var filings = MarginFilingBook()
        filings.file(marginID: "s1::m1", sessionID: "s1", itemID: "item-1", in: "in")
        let held = [GrownNotesWriter.Held(itemID: "item-1", marginID: "s1::m1", fileName: "Engine.md")]
        let projects = [(id: "in", name: "House", place: places["in"]!, notesFolder: house, held: held)]
        XCTAssertEqual(
            GrownVaultPlace.filedElsewhere(for: everyPlace, filings: filings, projects: projects),
            ["s1::m1": [GrownFiledLink(label: "House", path: "House/Engine")]])
        // Not yet in the project's note: the words stay where they are.
        XCTAssertEqual(GrownVaultPlace.filedElsewhere(for: everyPlace, filings: filings, projects: [
            (id: "in", name: "House", place: places["in"]!, notesFolder: house, held: [])
        ]), [:])
    }

    func testALongFirstReadHandsOverWhatItHasSoFar() throws {
        for index in 0..<60 { try write("Vault/n\(index).md", "#t\(index)") }
        var sizes: [Int] = []
        let result = VaultVocabulary.scan(root: vault, soFar: { sizes.append($0.count) })
        XCTAssertEqual(sizes, [25, 50])
        XCTAssertEqual(result.files.count, 60)
    }

    func testAProjectPathALinkCannotHoldLeavesTheWordsInBothNotes() {
        var filings = MarginFilingBook()
        filings.file(marginID: "s1::m1", sessionID: "s1", itemID: "item-1", in: "in")
        let held = [GrownNotesWriter.Held(itemID: "item-1", marginID: "s1::m1", fileName: "Engine.md")]
        for folder in ["C# notes", "A|B", "x^y", "[old]"] {
            let every = GrownVaultPlace(key: "/v", root: "/v")
            let projects = [(
                id: "in", name: "House", place: every,
                notesFolder: URL(fileURLWithPath: "/v/" + folder, isDirectory: true), held: held)]
            XCTAssertEqual(
                GrownVaultPlace.filedElsewhere(for: every, filings: filings, projects: projects), [:], folder)
        }
    }

    func testARewriteKeepsTheTagsLineWhenThePicksFileIsGone() async throws {
        let writer = GrownNotesWriter(journalURL: journal)
        let notes = vault.appendingPathComponent("Spoken Margins", isDirectory: true)
        for shape in [GrownNotesShape.item, .margin] {
            var destination = GrownNotesDestination(
                id: "d-\(shape.rawValue)", name: "My Vault", bookmark: Data(), notesSubfolder: "Spoken Margins", linksNotes: true)
            destination.shape = shape
            let folder = notes.appendingPathComponent(shape.rawValue, isDirectory: true)
            var margin = GrownMargin(id: "m1", sessionId: "s1", words: "Idle time is useful", mediaTimeMs: 1_000)
            var spoken = GrownMargin(id: "m2", sessionId: "s1", words: nil, mediaTimeMs: 2_000)
            margin.tagsLine = "#ai/evals [[Scaling laws|laws]]"
            spoken.tagsLine = "#later"
            // A hashtag the listener typed is words, not a tags line, also after they take it out.
            var typed = GrownMargin(id: "m3", sessionId: "s1", words: "Read later\n#toread", mediaTimeMs: 3_000)
            var item = GrownItem(
                id: "item-1", title: "The Quiet Engine", source: nil, publisher: nil, margins: [margin, spoken, typed])
            _ = try await writer.deliver(items: [item], destination: destination, access: vault, notesFolder: folder)

            // Restored: the picks file is gone, so the Margins come back without their lines.
            typed.words = "Read later"
            item.margins = [margin, spoken, typed].map { var copy = $0; copy.tagsLine = nil; return copy }
            let found = try await writer.tagLines(of: item.margins, destinationID: destination.id, notesFolder: folder, access: vault)
            XCTAssertEqual(found, [
                Interjection.sessionScopedId(sessionId: "s1", id: "m1"): "#ai/evals [[Scaling laws|laws]]",
                Interjection.sessionScopedId(sessionId: "s1", id: "m2"): "#later",
            ], shape.rawValue)
        }
    }

    func testAReadOfTheWholeVaultReplacesThePartRead() async throws {
        let store = VaultVocabularyStore(fileURL: root.appendingPathComponent("support/VaultVocabulary.json"))
        try await store.set(.init(name: "Inbox", partOf: "My Vault"), key: "/v/Inbox")
        try await store.set(.init(name: "My Vault"), key: "/v")
        var keys = await store.vaults().keys.sorted()
        XCTAssertEqual(keys, ["/v"])
        try await store.set(.init(name: "Old", partOf: "Other"), key: "/o/Old")
        try await store.dropPartial(except: ["/v"])
        keys = await store.vaults().keys.sorted()
        XCTAssertEqual(keys, ["/v"])
    }

    func testANotesTagsAreTakenBackUnlessTheListenerDecided() throws {
        let picks = try XCTUnwrap(VaultPick.picks(fromLine: "#ai/evals [[Folder/Scaling laws]] [[Laws|my laws]]", vaultKeys: ["/v"]))
        XCTAssertEqual(picks.map(\.text), ["#ai/evals", "[[Folder/Scaling laws]]", "[[Laws|my laws]]"])
        XCTAssertEqual(picks.map(\.name), ["ai/evals", "Scaling laws", "my laws"])
        for line in ["words and #tag", "#123", "[[open", "#a[[b]]", "", "[[a]]b"] {
            XCTAssertNil(VaultPick.picks(fromLine: line, vaultKeys: []), line)
        }
        var tags = MarginVaultTags()
        tags.record(suggestions: [], for: "asked") // the phone's answer is no choice of the listener's
        tags.takeBack(picks, for: "asked")
        XCTAssertEqual(tags.picks("asked"), picks)
        tags.remove(picks[0].id, from: "asked")
        tags.remove(picks[1].id, from: "asked")
        tags.remove(picks[2].id, from: "asked")
        tags.takeBack(picks, for: "asked")
        XCTAssertEqual(tags.picks("asked"), [])
        tags.add([picks[0]], to: "undone")
        tags.restore(nil, for: "undone")
        tags.takeBack(picks, for: "undone")
        XCTAssertEqual(tags.picks("undone"), [])
    }
}
