import XCTest
@testable import SessionKit

/// #4683 PR 3a, Design sections 2f, 5 and 6: one list gets one plan whichever of the four entries it came through, and
/// the rules of the arrival (key, links, follows, banner, Undo, retry, offline) hold on the host.
final class LinkListArrivalPlanTests: XCTestCase {
    private let briefJSON = """
    {
      "schemaVersion": "spoken-margins.link-list.v1",
      "title": "Morning brief, November 23",
      "entries": [
        { "url": "https://news.example.org/a", "title": "A" },
        { "url": "https://news.example.org/b" },
        { "url": "https://feeds.example.org/show.xml", "follow": true },
        { "url": "http://not-https.example.org/c" }
      ]
    }
    """

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("arrival-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func recognized(_ json: String) throws -> LinkListFile {
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else {
            XCTFail("not a list")
            throw CocoaError(.fileReadCorruptFile)
        }
        return list
    }

    private func plan(_ list: LinkListFile, followed: Set<String> = [], offline: Bool = false) -> LinkListArrivalPlan {
        LinkListArrivalPlan.make(list: list, followedFeedKeys: followed, isOffline: offline)
    }

    // MARK: The four entries give one plan

    func testQuickFolderFilePastedReplyAndHandoffFileGiveTheSamePlan() throws {
        let direct = plan(try recognized(briefJSON))

        // Quick Folder, tapped or on its own: a file picked up by the same sort `+ > Files` uses.
        let file = directory.appendingPathComponent("brief-2026-11-23.json")
        try Data(briefJSON.utf8).write(to: file)
        let pick = LinkListPick.sort(files: [file])
        XCTAssertEqual(pick.lists.count, 1)
        let fromQuickFolder = plan(try XCTUnwrap(pick.lists.first).list)

        // Paste & go: the reply is prose around a fenced block.
        let reply = "Here is your brief:\n\n```json\n\(briefJSON)\n```\n\nEnjoy."
        guard case .linkList(let pasted) = LinkListText.find(in: reply) else { return XCTFail("reply not found") }
        let fromPaste = plan(pasted)

        // Handoff folder: the Shortcut saved the list re-encoded, and the drain reads it back.
        let folder = LinkListHandoffFolder(baseDirectory: directory)
        let entry = try folder.save(try recognized(briefJSON))
        guard case .linkList(let saved) = folder.read(entry) else { return XCTFail("handoff not read") }
        let fromHandoff = plan(saved)

        for other in [fromQuickFolder, fromPaste] {
            XCTAssertEqual(other, direct)
        }
        // The handoff file keeps usable entries only, so the skipped entry is the one difference.
        XCTAssertEqual(fromHandoff.key, direct.key)
        XCTAssertEqual(fromHandoff.title, direct.title)
        XCTAssertEqual(fromHandoff.links, direct.links)
        XCTAssertEqual(fromHandoff.followURLs, direct.followURLs)
        XCTAssertEqual(direct.links.map(\.url), ["https://news.example.org/a", "https://news.example.org/b"])
        XCTAssertEqual(direct.followURLs, ["https://feeds.example.org/show.xml"])
        XCTAssertEqual(direct.skipped.count, 1)
    }

    // MARK: The key

    func testKeyIsTheSameForTheSameListAndChangesWithTitleOrLinks() throws {
        let base = try recognized(briefJSON)
        XCTAssertEqual(plan(base).key, plan(base).key)
        XCTAssertTrue(plan(base).key.hasPrefix("linklist:"))
        // 64 lowercase hex digits after the prefix.
        let hex = plan(base).key.dropFirst("linklist:".count)
        XCTAssertEqual(hex.count, 64)
        XCTAssertTrue(hex.allSatisfy { "0123456789abcdef".contains($0) })

        var retitled = base
        retitled.title = "Evening brief"
        XCTAssertNotEqual(plan(retitled).key, plan(base).key)

        var extra = base
        extra.entries.append(.init(url: "https://news.example.org/new"))
        XCTAssertNotEqual(plan(extra).key, plan(base).key, "a file saved under one name each day, with new links, is a new collection")

        var untitled = base
        untitled.title = nil
        XCTAssertNotEqual(plan(untitled).key, plan(base).key)
    }

    func testKeyIgnoresWhitespaceAroundTheTitle() throws {
        // The collection takes the trimmed title, so two copies of one list that differ only there are one collection.
        let entries = [LinkListFile.Entry(url: "https://example.org/a")]
        XCTAssertEqual(plan(LinkListFile(title: "Brief", entries: entries)).key, plan(LinkListFile(title: "  Brief \n", entries: entries)).key)
        XCTAssertEqual(plan(LinkListFile(title: nil, entries: entries)).key, plan(LinkListFile(title: "   ", entries: entries)).key)
    }

    func testKeyIgnoresSkippedEntriesAndEntryTitles() throws {
        let base = try recognized(briefJSON)
        var other = base
        other.skipped = []
        other.entries[0].title = "A different display title"
        XCTAssertEqual(plan(other).key, plan(base).key)
    }

    // MARK: Links, follows and titles

    func testFollowEntriesAreNeverLinksToAdd() throws {
        let result = plan(try recognized(briefJSON))
        XCTAssertFalse(result.links.contains { $0.follow })
        XCTAssertEqual(result.itemList.entries, result.links)
        XCTAssertEqual(result.itemList.title, "Morning brief, November 23")
    }

    func testFollowedShowsAreDropped() throws {
        let list = try recognized(briefJSON)
        let followed = Set([FeedURLKey.make("https://feeds.example.org/show.xml")].compactMap { $0 })
        XCTAssertTrue(plan(list, followed: followed).followURLs.isEmpty)
        // Matching is by `FeedURLKey`: scheme, host case and a trailing slash don't hide a followed show.
        var other = list
        other.entries[2].url = "https://FEEDS.example.org/show.xml#top"
        XCTAssertTrue(plan(other, followed: followed).followURLs.isEmpty)
    }

    func testTitleCases() {
        let entries = [LinkListFile.Entry(url: "https://example.org/a")]
        XCTAssertNil(plan(LinkListFile(title: nil, entries: entries)).title)
        XCTAssertNil(plan(LinkListFile(title: "   ", entries: entries)).title)
        XCTAssertEqual(plan(LinkListFile(title: "  Brief  ", entries: entries)).title, "Brief")
        XCTAssertTrue(plan(LinkListFile(title: "Brief", entries: entries)).isTitled)
        XCTAssertFalse(plan(LinkListFile(title: nil, entries: entries)).isTitled)
    }

    func testFollowOnlyListHasNoLinks() {
        let list = LinkListFile(title: "Shows", entries: [.init(url: "https://feeds.example.org/a.xml", follow: true)])
        let result = plan(list)
        XCTAssertFalse(result.hasLinks)
        XCTAssertEqual(result.followURLs, ["https://feeds.example.org/a.xml"])
    }

    // MARK: Offline (network)

    func testOfflineWaitsAndOnlineAttempts() throws {
        let list = try recognized(briefJSON)
        XCTAssertEqual(plan(list, offline: true).attempt, .waitOffline)
        XCTAssertEqual(plan(list, offline: false).attempt, .attempt)
        // Going back online gives the same key, so the retry adds into the same collection.
        XCTAssertEqual(plan(list, offline: true).key, plan(list, offline: false).key)
    }

    // MARK: Pasted text

    func testPastedTextClassification() {
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(""), .notALinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("https://example.com/a"), .notALinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("a link list is a nice idea"), .notALinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("```json\n\(briefJSON)\n```"), .mightBeLinkList)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("Sure!\n\(briefJSON)"), .mightBeLinkList)
    }

    func testTheAssistantPromptItselfIsNeverAList() {
        // The prompt holds the marker and a valid example list with two example.com links. Pasting it must not add them.
        let prompt = AssistantSetupPrompt.make(date: Date(timeIntervalSince1970: 1_800_000_000), locale: Locale(identifier: "en_US"),
                                               timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(LinkListText.mightContain(prompt), "the example is a real list, so the guard is what stops it")
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(prompt), .assistantPrompt)
        // Neighbouring copies of the prompt: leading and trailing lines, notes and a folder filled in, Windows line endings.
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("Copied from Spoken Margins:\n\n" + prompt + "\n"), .assistantPrompt)
        let filled = AssistantSetupPrompt.make(date: Date(timeIntervalSince1970: 1_800_000_000), locale: Locale(identifier: "en_GB"),
                                               timeZone: TimeZone(identifier: "Europe/London")!,
                                               notes: "This month: soil health.", quickFolderName: "Briefs")
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(filled), .assistantPrompt)
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(prompt.replacingOccurrences(of: "\n", with: "\r\n")), .assistantPrompt)
        // A reply from the AI is not the prompt.
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste("```json\n\(briefJSON)\n```"), .mightBeLinkList)
        XCTAssertFalse(AssistantSetupPrompt.isPrompt("I use Spoken Margins."))
        XCTAssertFalse(AssistantSetupPrompt.isPrompt(""))
    }

    // MARK: Banner

    private let madeBrief = LibraryCollectionImport.Summary(message: "Made “Morning brief” with 2 items.", kind: .success)

    func testBannerForATitledListWithItemsAndUndo() {
        let banner = LinkListArrivalPlan.banner(
            base: madeBrief, suggested: 0, madeItems: true, isTitled: true, collectionIsNew: true, mentionsFollowing: false)
        XCTAssertEqual(banner.message, "Made “Morning brief” with 2 items.")
        XCTAssertEqual(banner.kind, .success)
        XCTAssertTrue(banner.offersUndo)
    }

    func testBannerLeavesOffTheFollowingSentenceUntilFollowingCanShowIt() {
        let before = LinkListArrivalPlan.banner(
            base: madeBrief, suggested: 2, madeItems: true, isTitled: true, collectionIsNew: true, mentionsFollowing: false)
        XCTAssertEqual(before.message, "Made “Morning brief” with 2 items.")
        let after = LinkListArrivalPlan.banner(
            base: madeBrief, suggested: 2, madeItems: true, isTitled: true, collectionIsNew: true, mentionsFollowing: true)
        XCTAssertEqual(after.message, "Made “Morning brief” with 2 items. 2 shows to review in Following.")
        let one = LinkListArrivalPlan.banner(
            base: madeBrief, suggested: 1, madeItems: true, isTitled: true, collectionIsNew: true, mentionsFollowing: true)
        XCTAssertEqual(one.message, "Made “Morning brief” with 2 items. 1 show to review in Following.")
    }

    func testUndoIsOfferedOnlyWhenItemsWereMadeAndATitledCollectionIsNew() {
        func offers(titled: Bool, isNew: Bool, made: Bool) -> Bool {
            LinkListArrivalPlan.banner(
                base: madeBrief, suggested: 0, madeItems: made, isTitled: titled, collectionIsNew: isNew, mentionsFollowing: false).offersUndo
        }
        XCTAssertTrue(offers(titled: true, isNew: true, made: true))
        XCTAssertFalse(offers(titled: true, isNew: false, made: true), "a re-pick into an existing collection is not undone with the banner")
        XCTAssertFalse(offers(titled: true, isNew: true, made: false))
        XCTAssertTrue(offers(titled: false, isNew: false, made: true), "an untitled list has no collection; new items are enough")
        XCTAssertFalse(offers(titled: false, isNew: false, made: false))
    }

    func testBannerKeepsTheImportsWarningKind() {
        let warning = LibraryCollectionImport.Summary(message: "Made “X” with 1 item. 1 couldn't be added.", kind: .warning)
        let banner = LinkListArrivalPlan.banner(
            base: warning, suggested: 0, madeItems: true, isTitled: true, collectionIsNew: true, mentionsFollowing: false)
        XCTAssertEqual(banner.kind, .warning)
    }

    func testFollowOnlyBanner() {
        let some = LinkListArrivalPlan.banner(
            base: nil, suggested: 2, madeItems: false, isTitled: true, collectionIsNew: false, mentionsFollowing: false)
        XCTAssertEqual(some.message, "Your AI suggested 2 shows.")
        XCTAssertFalse(some.offersUndo)
        let withRow = LinkListArrivalPlan.banner(
            base: nil, suggested: 1, madeItems: false, isTitled: false, collectionIsNew: false, mentionsFollowing: true)
        XCTAssertEqual(withRow.message, "Your AI suggested 1 show. They're at the top of Following.")
        let none = LinkListArrivalPlan.banner(
            base: nil, suggested: 0, madeItems: false, isTitled: false, collectionIsNew: false, mentionsFollowing: true)
        XCTAssertEqual(none.message, "Those shows are already in Following.")
        XCTAssertFalse(none.offersUndo)
    }

    // MARK: Undo (returning, finished, other-item-playing)

    func testUndoMovesOnlyTheNewItems() {
        // returning: one new item and one already in the Library; only the new one is moved.
        let ids = LinkListArrivalPlan.undoItemIDs(
            added: ["item-existing", "item-new"], libraryBefore: ["item-existing", "item-other"], playing: nil)
        XCTAssertEqual(ids, ["item-new"])
    }

    func testUndoSkipsTheItemNowPlayingAndRepeats() {
        let ids = LinkListArrivalPlan.undoItemIDs(
            added: ["a", "b", "a", "c"], libraryBefore: [], playing: "b")
        XCTAssertEqual(ids, ["a", "c"])
    }

    func testUndoWithNothingNewMovesNothing() {
        XCTAssertEqual(LinkListArrivalPlan.undoItemIDs(added: ["a"], libraryBefore: ["a"], playing: nil), [])
        XCTAssertEqual(LinkListArrivalPlan.undoItemIDs(added: [], libraryBefore: [], playing: nil), [])
        // A finished item that was already in the Library stays, whatever its progress.
        XCTAssertEqual(LinkListArrivalPlan.undoItemIDs(added: ["finished-99-percent"], libraryBefore: ["finished-99-percent"], playing: nil), [])
    }

    // MARK: Retry (network, relaunch)

    func testSettlement() {
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: true, triesAfterThisAttempt: 0), .done)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: 1), .retryLater)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: 2), .retryLater)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: 3), .stayForTap)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: 4), .stayForTap)
        // A list that landed in full on a later try is done, whatever the ledger says.
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: true, triesAfterThisAttempt: 3), .done)
    }

    func testQuickFolderRetryRecordSurvivesANewLedgerOverTheSameDefaults() throws {
        let suite = "arrival-retry-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = "Briefs/brief-2026-11-23.json"

        let first = LinkListRetryLedger(defaults: defaults, key: LinkListRetryLedger.quickFolderKey)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: first.recordFailedTry(for: file)), .retryLater)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: first.recordFailedTry(for: file)), .retryLater)

        // relaunch: a new ledger over the same defaults continues the count and gives up on the third failed try.
        let second = LinkListRetryLedger(defaults: defaults, key: LinkListRetryLedger.quickFolderKey)
        XCTAssertEqual(second.tries(for: file), 2)
        XCTAssertEqual(LinkListArrivalPlan.settlement(allLanded: false, triesAfterThisAttempt: second.recordFailedTry(for: file)), .stayForTap)
        XCTAssertTrue(second.isExhausted(file))
    }

    // MARK: The handoff folder (network, relaunch, unreadable)

    func testHandoffSettlement() {
        // Nothing was tried (offline, or another import running): the file stays, whatever the count says.
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: false, allLanded: false, triesAfterThisAttempt: 0), .keep)
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: false, allLanded: false, triesAfterThisAttempt: 5), .keep)
        // Every link landed: gone.
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: true, triesAfterThisAttempt: 0), .remove)
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: true, triesAfterThisAttempt: 2), .remove)
        // A link failed online: kept for two tries, removed on the third (the banner is the last word).
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: false, triesAfterThisAttempt: 1), .keep)
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: false, triesAfterThisAttempt: 2), .keep)
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: false, triesAfterThisAttempt: 3), .remove)
        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: false, triesAfterThisAttempt: 9), .remove)
    }

    /// The drain's steps over a real folder and a real ledger: a file that waits offline is still there and uncounted, and
    /// the count survives a relaunch (a new ledger over the same defaults) until the third failed try removes it.
    func testAHandoffFileStaysOfflineAndIsRemovedOnTheThirdFailedTryAcrossARelaunch() throws {
        let suite = "arrival-handoff-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = LinkListHandoffFolder(baseDirectory: directory)
        let entry = try folder.save(LinkListFile(title: "Brief", entries: [.init(url: "https://example.com/a")]))

        func drainOnce(attempted: Bool, allLanded: Bool, ledger: LinkListRetryLedger) {
            let tries = (attempted && !allLanded) ? ledger.recordFailedTry(for: entry.id) : 0
            switch LinkListArrivalPlan.handoffSettlement(attempted: attempted, allLanded: allLanded, triesAfterThisAttempt: tries) {
            case .remove: folder.remove(entry); ledger.clear(entry.id)
            case .keep: break
            }
        }

        let first = LinkListRetryLedger(defaults: defaults, key: LinkListRetryLedger.handoffKey)
        drainOnce(attempted: false, allLanded: false, ledger: first) // offline
        drainOnce(attempted: false, allLanded: false, ledger: first) // offline again
        XCTAssertEqual(folder.pending().map(\.id), [entry.id])
        XCTAssertEqual(first.tries(for: entry.id), 0, "offline opens never count")

        drainOnce(attempted: true, allLanded: false, ledger: first)
        drainOnce(attempted: true, allLanded: false, ledger: first)
        XCTAssertEqual(folder.pending().map(\.id), [entry.id])

        // relaunch: the count is read back and the third failed try removes the file and its count.
        let second = LinkListRetryLedger(defaults: defaults, key: LinkListRetryLedger.handoffKey)
        XCTAssertEqual(second.tries(for: entry.id), 2)
        drainOnce(attempted: true, allLanded: false, ledger: second)
        XCTAssertTrue(folder.pending().isEmpty)
        XCTAssertEqual(second.tries(for: entry.id), 0)
    }

    func testAHandoffFileThatLandedInFullIsRemovedAndItsCountForgotten() throws {
        let suite = "arrival-handoff-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = LinkListHandoffFolder(baseDirectory: directory)
        let ledger = LinkListRetryLedger(defaults: defaults, key: LinkListRetryLedger.handoffKey)
        let entry = try folder.save(LinkListFile(title: "Brief", entries: [.init(url: "https://example.com/a")]))
        ledger.recordFailedTry(for: entry.id) // failed once, landed on the second try

        XCTAssertEqual(LinkListArrivalPlan.handoffSettlement(attempted: true, allLanded: true, triesAfterThisAttempt: 0), .remove)
        folder.remove(entry); ledger.clear(entry.id)

        XCTAssertTrue(folder.pending().isEmpty)
        XCTAssertEqual(ledger.tries(for: entry.id), 0)
    }

    /// A file the Shortcut never wrote that way (cut short, edited, not a list) reads as not a list or as rejected; the
    /// drain removes it at once and says so.
    func testAnUnreadableHandoffFileReadsAsNotAListSoTheDrainRemovesItAtOnce() throws {
        let folder = LinkListHandoffFolder(baseDirectory: directory)
        let entry = try folder.save(LinkListFile(title: "Brief", entries: [.init(url: "https://example.com/a")]))
        try Data("{ not json".utf8).write(to: entry.url)

        XCTAssertEqual(folder.read(entry), .notALinkList)
        XCTAssertEqual(LinkListArrivalPlan.unreadableHandoffMessage, "A saved link list couldn't be read, so nothing was added from it.")
        folder.remove(entry)
        XCTAssertTrue(folder.pending().isEmpty)

        let wrongVersion = try folder.save(LinkListFile(title: "Brief", entries: [.init(url: "https://example.com/a")]))
        try Data(#"{"schemaVersion":"spoken-margins.link-list.v9","entries":[{"url":"https://example.com/a"}]}"#.utf8).write(to: wrongVersion.url)
        guard case .rejected = folder.read(wrongVersion) else { return XCTFail("a list of another version is rejected") }
    }

    /// Two files on one foreground arrive oldest first, one after the other.
    func testHandoffFilesComeOutOldestFirst() throws {
        // Saved five seconds apart, so the file names sort by time and not by their random uuid.
        let clock = ClockBox([1_700_000_005, 1_700_000_010])
        let folder = LinkListHandoffFolder(baseDirectory: directory, now: { clock.next() })
        let first = try folder.save(LinkListFile(title: "First", entries: [.init(url: "https://example.com/a")]))
        let second = try folder.save(LinkListFile(title: "Second", entries: [.init(url: "https://example.com/b")]))
        XCTAssertEqual(folder.pending().map(\.id), [first.id, second.id])
    }

    // MARK: The record of the last arrival (relaunch)

    func testLastArrivalRecordSurvivesANewReadOverTheSameDefaults() throws {
        let suite = "arrival-record-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(LinkListArrivalRecord.load(from: defaults))

        let date = Date(timeIntervalSince1970: 1_800_000_000)
        LinkListArrivalRecord(title: "Morning brief", date: date).save(to: defaults)
        XCTAssertEqual(LinkListArrivalRecord.load(from: defaults), LinkListArrivalRecord(title: "Morning brief", date: date))

        LinkListArrivalRecord(title: nil, date: date).save(to: defaults)
        XCTAssertEqual(LinkListArrivalRecord.load(from: defaults)?.title, nil)
        XCTAssertEqual(LinkListArrivalRecord.load(from: defaults)?.date, date)

        defaults.set(Data("not json".utf8), forKey: LinkListArrivalRecord.defaultsKey)
        XCTAssertNil(LinkListArrivalRecord.load(from: defaults), "unreadable data counts as no record")
        XCTAssertEqual(LinkListArrivalRecord.defaultsKey, "lastLinkListArrivalV1")
    }

    func testLastListValueForTheYourAIScreen() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let when: (Date) -> String = { XCTAssertEqual($0, date); return "Today, 6:02 AM" }
        XCTAssertEqual(LinkListArrivalRecord.lastListValue(nil, when: when), "None yet")
        XCTAssertEqual(
            LinkListArrivalRecord.lastListValue(.init(title: "Morning brief, November 23", date: date), when: when),
            "\u{201C}Morning brief, November 23\u{201D} · Today, 6:02 AM")
        XCTAssertEqual(LinkListArrivalRecord.lastListValue(.init(title: nil, date: date), when: when), "Untitled list · Today, 6:02 AM")
        XCTAssertEqual(LinkListArrivalRecord.lastListValue(.init(title: "", date: date), when: when), "Untitled list · Today, 6:02 AM")
        XCTAssertEqual(LinkListArrivalRecord.lastListValue(.init(title: "  \n", date: date), when: when), "Untitled list · Today, 6:02 AM")
        XCTAssertEqual(
            LinkListArrivalRecord.lastListValue(.init(title: " Brief ", date: date), when: when),
            "\u{201C}Brief\u{201D} · Today, 6:02 AM")
    }

    func testDecodeReadsWhatSaveWrote() throws {
        let suite = "arrival-decode-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = LinkListArrivalRecord(title: "Brief", date: Date(timeIntervalSince1970: 1_800_000_000))
        record.save(to: defaults)
        let data = try XCTUnwrap(defaults.data(forKey: LinkListArrivalRecord.defaultsKey))
        XCTAssertEqual(LinkListArrivalRecord.decode(data), record)
        XCTAssertNil(LinkListArrivalRecord.decode(Data("{}".utf8)))
    }

    /// #6373 audit: a pasted reply's "ready to add" line was stored while its Preview was up, and iOS can end the app
    /// with the Preview on screen. No Preview comes back after a relaunch, so a later run reads the "Not added" line.
    func testAReadyToAddLineDoesNotOutliveTheRunThatShowedItsPreview() throws {
        let suite = "arrival-run-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        LinkListArrivalRecord(
            title: "Stops", date: date, summary: "3 stops from Claude for \u{201C}Essay\u{201D}, ready to add.",
            ifThisRunEnds: "Not added: 3 stops from Claude for \u{201C}Essay\u{201D}."
        ).save(to: defaults)
        let stored = try XCTUnwrap(LinkListArrivalRecord.load(from: defaults))

        XCTAssertEqual(LinkListArrivalRecord.resultLine(stored), "3 stops from Claude for \u{201C}Essay\u{201D}, ready to add.")
        XCTAssertEqual(LinkListArrivalRecord.resultLine(stored, run: "a later run"),
                       "Not added: 3 stops from Claude for \u{201C}Essay\u{201D}.")
        let settled = LinkListArrivalRecord(title: "Stops", date: date, summary: "3 stops added to \u{201C}Essay\u{201D}.")
        XCTAssertEqual(LinkListArrivalRecord.resultLine(settled, run: "a later run"), "3 stops added to \u{201C}Essay\u{201D}.",
                       "a record with nothing pending reads the same in every run")
        let older = Data(#"{"title":"Stops","date":"2027-01-15T08:00:00Z","summary":"Added."}"#.utf8)
        XCTAssertEqual(LinkListArrivalRecord.resultLine(LinkListArrivalRecord.decode(older), run: "a later run"), "Added.",
                       "a record from a build before #6373 still reads")
    }

    // MARK: Burst: the same list by two routes is one collection

    func testTheSameListFromPasteAndFromAFileSharesOneKey() throws {
        let file = directory.appendingPathComponent("any-name.json")
        try Data(briefJSON.utf8).write(to: file)
        let fromFile = plan(try XCTUnwrap(LinkListPick.sort(files: [file]).lists.first).list)
        guard case .linkList(let pasted) = LinkListText.find(in: "```\n\(briefJSON)\n```") else { return XCTFail("not found") }
        XCTAssertEqual(plan(pasted).key, fromFile.key)
    }

    func testEveryRouteIsListed() {
        XCTAssertEqual(Set(LinkListArrivalPlan.Route.allCases.map(\.rawValue)),
                       ["quickFolderAutomatic", "quickFolderTapped", "pasteAndGo", "handoffFolder"])
    }

    /// A Files pick carrying follows and stops for brought-in items (#5475): the banner said only the stops, never that
    /// the shows wait in Following. Each line is said, on the collection route and the untitled route alike.
    func testStopsAreSaidBesideTheFollowsLineNotInsteadOfIt() {
        typealias Summary = LibraryCollectionImport.Summary
        let follows = Summary(message: "Your AI suggested 2 shows. They're at the top of Following.", kind: .success)
        let stops = Summary(message: "With 3 stops from Claude for \u{201C}Essay\u{201D}.", kind: .success)
        let unknown = Summary(message: "Couldn't tell which article those stops are for.", kind: .failure)
        XCTAssertEqual(LinkListArrivalPlan.withStops(follows, stops: stops),
                       Summary(message: "Your AI suggested 2 shows. They're at the top of Following. With 3 stops from Claude for \u{201C}Essay\u{201D}.", kind: .success))
        XCTAssertEqual(LinkListArrivalPlan.withStops(follows, stops: unknown)?.kind, .warning, "the shows went in")
        XCTAssertEqual(LinkListArrivalPlan.withStops(Summary(message: "Nope.", kind: .failure), stops: unknown)?.kind, .failure)
        XCTAssertEqual(LinkListArrivalPlan.withStops(Summary(message: "Some.", kind: .warning), stops: stops)?.kind, .warning)
        XCTAssertEqual(LinkListArrivalPlan.withStops(nil, stops: stops), stops)
        XCTAssertEqual(LinkListArrivalPlan.withStops(follows, stops: nil), follows)
        XCTAssertNil(LinkListArrivalPlan.withStops(nil, stops: nil))

        let line = stops.message
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 0, followsLine: follows.message, stopLines: [line], hasProblems: false),
                       follows.message + " " + line)
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 0, followsLine: follows.message, stopLines: [], hasProblems: false), follows.message)
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 2, followsLine: follows.message, stopLines: [line], hasProblems: false),
                       "Added 2 links from your list. " + line)
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 1, followsLine: nil, stopLines: [], hasProblems: false), "Added 1 link from your list.")
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 0, followsLine: follows.message, stopLines: [], hasProblems: true), "",
                       "a failed pick says its problems, as before")
        XCTAssertEqual(LinkListArrivalPlan.filesPickLine(added: 0, followsLine: nil, stopLines: [], hasProblems: false), "")
    }
}

/// A clock that hands out the given times in order (the last one repeats), safe to read from the folder's `@Sendable` closure.
private final class ClockBox: @unchecked Sendable {
    private var times: [TimeInterval]
    private let lock = NSLock()
    init(_ times: [TimeInterval]) { self.times = times }
    func next() -> Date {
        lock.withLock { Date(timeIntervalSince1970: times.count > 1 ? times.removeFirst() : times[0]) }
    }
}
