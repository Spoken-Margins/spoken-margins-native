import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit
@testable import SessionKitFeeds

/// #5474: a named collection of shows from the listener's own AI. The format field, the arrival plan, the waiting store,
/// the New shows prompt and questions, and the follow preview's words.
final class AIFollowListFormatTests: XCTestCase {
    private struct NotAList: Error {}

    private func list(_ json: String) throws -> LinkListFile {
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else { throw NotAList() }
        return list
    }

    private func recognize(_ json: String) -> LinkListFile.Recognition { LinkListFile.recognize(Data(json.utf8)) }

    private func json(followList: String, entries: String? = nil) -> String {
        let body = entries ?? #"{ "url": "https://a.example/feed", "title": "A", "follow": true }"#
        return #"{ "schemaVersion": "spoken-margins.link-list.v1", "title": "Space news", "followList": \#(followList), "entries": [\#(body)] }"#
    }

    // Done when 1 and the fixture: the field is read with the entries' titles.
    func testTheFixtureNamesItsCollectionAndKeepsEachShowsTitle() throws {
        let data = try TestInputs.data(.contracts, "fixtures/link-list/follow-list-v1.json")
        guard case .linkList(let list) = LinkListFile.recognize(data) else { return XCTFail("the fixture is a link list") }
        XCTAssertEqual(list.followList, "Space news")
        XCTAssertEqual(list.entries.map(\.title), ["NASASpaceflight", "Ars Technica Science"])
        XCTAssertTrue(list.entries.allSatisfy(\.follow))
    }

    // Done when 3: an older build ignores the field. Without it the same list reads the same entries and title.
    func testTheListWithoutTheFieldReadsTheSameEntries() throws {
        let data = try TestInputs.data(.contracts, "fixtures/link-list/follow-list-v1.json")
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "followList")
        let without = try JSONSerialization.data(withJSONObject: object)
        guard case .linkList(let with) = LinkListFile.recognize(data),
              case .linkList(let plain) = LinkListFile.recognize(without) else { return XCTFail("both are link lists") }
        XCTAssertEqual(with.entries, plain.entries)
        XCTAssertEqual(with.title, plain.title)
        XCTAssertNil(plain.followList)
        // And the plan for the plain list suggests them as before.
        let plan = LinkListArrivalPlan.make(list: plain, isOffline: false)
        XCTAssertNil(plan.followList)
        XCTAssertEqual(plan.followURLs, with.entries.map(\.url))
    }

    /// The neighbouring values: only a string that leaves something after cleaning names a collection.
    func testFollowListValuesCleanOrAreIgnored() throws {
        let rows: [(String, String?)] = [
            (#""Space news""#, "Space news"),
            (#""  Space   news  ""#, "Space news"),
            (#""Space\nnews""#, "Space news"),
            (#""Space, news""#, "Space news"),
            (#""Feeds""#, "Feeds"),
            (#""Playlists""#, "Playlists"),
            (#""Work/Reading""#, "Work/Reading"),
            (#""​""#, nil),
            (#""""#, nil),
            (#""   ""#, nil),
            ("42", nil),
            ("true", nil),
            ("null", nil),
            (#"["Space news"]"#, nil),
            (#"{"name": "Space news"}"#, nil),
            ("\"" + String(repeating: "a", count: 60) + "\"", String(repeating: "a", count: 40)),
        ]
        for (value, expected) in rows {
            let parsed = try list(json(followList: value))
            XCTAssertEqual(parsed.followList, expected, "followList: \(value)")
        }
    }

    func testAListWithNoFollowEntriesNamesNoCollection() throws {
        let parsed = try list(json(followList: #""Space news""#, entries: #"{ "url": "https://a.example/article" }"#))
        XCTAssertNil(parsed.followList)
    }

    // Done when 4: more than the follow limit is refused whole, name or not.
    func testElevenFollowsWithANameAreRefused() {
        let entries = (1...11).map { #"{ "url": "https://a.example/feed\#($0)", "follow": true }"# }.joined(separator: ",")
        XCTAssertEqual(recognize(json(followList: #""Space news""#, entries: entries)),
                       .rejected("This list suggests more than 10 shows to follow. Ask for 10 or fewer."))
    }

    func testASkippedFollowEntryIsMarkedAsAFollow() throws {
        let parsed = try list(json(followList: #""Space news""#, entries: """
        { "url": "https://a.example/feed", "follow": true }, { "url": "http://b.example/feed", "follow": true }, { "url": "http://c.example/page" }
        """))
        XCTAssertEqual(parsed.skipped.map(\.follow), [true, false])
    }

    func testImportedNameMatchesTheOPMLCut() {
        for raw in ["Space news", " a,b ", "x\u{200B}y", String(repeating: "é", count: 45), "\u{200D}", "Tech/AI"] {
            XCTAssertEqual(FollowListName.importedName(raw) ?? "", OPMLListPlanner.cut(raw), raw)
        }
        XCTAssertNil(FollowListName.importedName(" \u{200B} "))
    }
}

final class AIFollowListArrivalTests: XCTestCase {
    private let followed = "https://a.example/followed"
    private let fresh = "https://a.example/fresh"

    private func namedList(name: String? = "Space news", extra: [LinkListFile.Entry] = []) -> LinkListFile {
        LinkListFile(
            title: "Space news",
            entries: [LinkListFile.Entry(url: followed, title: "Old", follow: true), LinkListFile.Entry(url: fresh, title: "New", follow: true)] + extra,
            skipped: [LinkListFile.SkippedEntry(position: 3, text: "http://b.example/feed", reason: "is not an https link", follow: true),
                      LinkListFile.SkippedEntry(position: 4, text: nil, reason: "has no \"url\"", follow: false)],
            followList: name)
    }

    func testANamedListWaitsWithEveryShowAlreadyFollowedIncluded() throws {
        let plan = LinkListArrivalPlan.make(list: namedList(), followedFeedKeys: [try XCTUnwrap(FeedURLKey.make(followed))], isOffline: false)
        let waiting = try XCTUnwrap(plan.followList)
        XCTAssertEqual(waiting.name, "Space news")
        XCTAssertEqual(waiting.shows, [AIFollowLists.Show(url: followed, title: "Old"), AIFollowLists.Show(url: fresh, title: "New")])
        XCTAssertEqual(waiting.skipped, [AIFollowLists.Skipped(text: "http://b.example/feed", reason: "is not an https link")])
        XCTAssertEqual(waiting.key, plan.key)
        XCTAssertEqual(plan.followURLs, [], "a named list's follows are not loose suggestions")
        XCTAssertFalse(plan.hasLinks)
    }

    func testTheKeyChangesOnlyForANamedList() {
        // A list without a name hashes exactly as before #5474: the title and the links, joined by newlines.
        let plain = LinkListFile(title: "T", entries: [LinkListFile.Entry(url: fresh)])
        XCTAssertEqual(LinkListArrivalPlan.key(for: plain), "linklist:c1435e6d42fd85631adaef0bb0dedaade7ad3c10b33224f3e093efd98e35986d")
        XCTAssertNotEqual(LinkListArrivalPlan.key(for: namedList(name: nil)), LinkListArrivalPlan.key(for: namedList()))
        XCTAssertNotEqual(LinkListArrivalPlan.key(for: namedList(name: "Birds")), LinkListArrivalPlan.key(for: namedList()))
        XCTAssertEqual(LinkListArrivalPlan.key(for: namedList()), LinkListArrivalPlan.key(for: namedList()))
    }

    func testBanners() throws {
        let waiting = try XCTUnwrap(LinkListArrivalPlan.make(list: namedList(), isOffline: false).followList)
        let alone = LinkListArrivalPlan.banner(waiting: waiting, itemsBanner: nil)
        XCTAssertEqual(alone.message, "Your AI made a collection: \u{201C}Space news\u{201D}, 2 shows. It's waiting in Following.")
        XCTAssertEqual(alone.reviewKey, waiting.key)
        XCTAssertFalse(alone.offersUndo)
        let items = LinkListArrivalPlan.Banner(message: "Added “Brief”.", kind: .success, offersUndo: true)
        let both = LinkListArrivalPlan.banner(waiting: waiting, itemsBanner: items)
        XCTAssertEqual(both.message, "Added “Brief”. \u{201C}Space news\u{201D} is waiting in Following.")
        XCTAssertTrue(both.offersUndo)
        XCTAssertNil(both.reviewKey)
    }

    func testAPasteReadCarriesTheWaitingKeyOnlyWhenAdded() {
        var read = LinkListPasteRead(id: 1, surface: .yourAI)
        read.finish(.refused("no"), aiListKey: "k")
        XCTAssertNil(read.aiListKey)
        var added = LinkListPasteRead(id: 2, surface: .card)
        added.finish(.added, aiListKey: "k")
        XCTAssertEqual(added.aiListKey, "k")
    }
}

final class AIFollowListsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "AIFollowListsStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func waiting(_ key: String, _ name: String, at seconds: TimeInterval, shows: Int = 2) -> AIFollowLists.WaitingList {
        AIFollowLists.WaitingList(
            key: key, name: name, shows: (0..<shows).map { AIFollowLists.Show(url: "https://\(key).example/\($0)") },
            arrivedAt: Date(timeIntervalSince1970: seconds))
    }

    func testAtMostFiveWaitNewestFirst() {
        let store = AIFollowLists(defaults: defaults)
        for index in 0..<7 { store.merge(waiting("k\(index)", "List \(index)", at: TimeInterval(index))) }
        XCTAssertEqual(store.all().map(\.key), ["k6", "k5", "k4", "k3", "k2"])
    }

    // Done when 4, repeated name: a collection of the same name replaces the one waiting; the same paste twice is one.
    func testTheSameKeyOrNameReplacesTheOneWaiting() {
        let store = AIFollowLists(defaults: defaults)
        store.merge(waiting("a", "Space news", at: 1))
        store.merge(waiting("a", "Space news", at: 2))
        XCTAssertEqual(store.all().count, 1)
        store.merge(waiting("b", "space NEWS", at: 3, shows: 3))
        XCTAssertEqual(store.all().map(\.key), ["b"])
        store.merge(waiting("c", "Birds", at: 4))
        XCTAssertEqual(store.all().map(\.key), ["c", "b"])
    }

    func testRemoveAndRestoreForUndo() throws {
        let store = AIFollowLists(defaults: defaults)
        store.merge(waiting("a", "Space news", at: 1))
        store.merge(waiting("b", "Birds", at: 2))
        let removed = try XCTUnwrap(store.remove(key: "a"))
        XCTAssertEqual(store.all().map(\.key), ["b"])
        store.restore(removed)
        XCTAssertEqual(store.all().map(\.key), ["b", "a"])
        XCTAssertNil(store.remove(key: "missing"))
        // A newer one of the same name that arrived in between wins over the Undo.
        let birds = try XCTUnwrap(store.remove(key: "b"))
        store.merge(waiting("b2", "Birds", at: 5))
        store.restore(birds)
        XCTAssertEqual(store.all().map(\.key), ["b2", "a"])
    }

    // Device conditions, network: every follow failed, so the collection keeps waiting; one followed show settles it.
    func testSettleKeepsACollectionWhoseFollowsAllFailed() {
        let store = AIFollowLists(defaults: defaults)
        store.merge(waiting("a", "Space news", at: 1))
        XCTAssertFalse(store.settle(key: "a", followedAny: false, savedList: false))
        XCTAssertEqual(store.all().count, 1)
        XCTAssertTrue(store.settle(key: "a", followedAny: false, savedList: true))
        XCTAssertTrue(store.all().isEmpty)
        store.merge(waiting("b", "Birds", at: 2))
        XCTAssertTrue(store.settle(key: "b", followedAny: true, savedList: false))
        XCTAssertNil(defaults.data(forKey: AIFollowLists.defaultsKey), "an empty store leaves nothing behind")
    }

    // Device conditions, relaunch: a waiting collection reads back on a fresh instance; unreadable data reads as empty.
    func testAWaitingCollectionSurvivesARelaunchAndCorruptDataReadsEmpty() {
        AIFollowLists(defaults: defaults).merge(waiting("a", "Space news", at: 1))
        XCTAssertEqual(AIFollowLists(defaults: defaults).all().map(\.name), ["Space news"])
        defaults.set(Data("not json".utf8), forKey: AIFollowLists.defaultsKey)
        XCTAssertTrue(AIFollowLists(defaults: defaults).all().isEmpty)
    }

    func testRowWords() {
        let list = waiting("a", "Space news", at: 1, shows: 6)
        XCTAssertEqual(AIFollowListRow.detail(list), "From your AI · 6 shows to choose from")
        XCTAssertEqual(AIFollowListRow.accessibilityLabel(list), "Space news, from your AI, 6 shows to choose from")
        XCTAssertEqual(AIFollowListRow.detail(waiting("b", "Birds", at: 1, shows: 1)), "From your AI · 1 show to choose from")
        XCTAssertEqual(AIFollowListRow.identifier(list), "sources.aiList.a")
    }
}

final class AIBriefJobTests: XCTestCase {
    func testTheTopicMustBeTypedAndIsCutTo40() {
        var answers = AIBriefAnswers()
        XCTAssertFalse(answers.canAdvance)
        answers.topic = "   "
        XCTAssertFalse(answers.canAdvance)
        answers.advance()
        XCTAssertEqual(answers.step, .topic, "Next does nothing while the topic is blank")
        XCTAssertEqual(AIBriefAnswers.limitedTopic(String(repeating: "x", count: 41)).count, 40)
        answers.topic = "Space news"
        answers.advance()
        XCTAssertEqual(answers.step, .kinds)
        XCTAssertTrue(answers.canAdvance, "no kind picked means any mix")
        answers.advance()
        XCTAssertEqual(answers.step, .count)
        answers.goBack()
        XCTAssertEqual(answers.step, .kinds)
        answers.advance()
        answers.advance()
        XCTAssertEqual(answers.step, .brief)
        XCTAssertNil(answers.questionNumber)
        XCTAssertTrue(answers.hasBack)
        answers.goBack()
        XCTAssertEqual(answers.step, .count, "Back from the brief changes an answer without losing the others")
        XCTAssertEqual(answers.topic, "Space news")
        answers.step = .paste
        answers.goBack()
        XCTAssertEqual(answers.step, .count)
        XCTAssertFalse(AIBriefAnswers().hasBack)
    }

    func testDefaultsAndTheJob() {
        var answers = AIBriefAnswers(topic: " Space news ")
        XCTAssertEqual(answers.size, .handful)
        XCTAssertEqual(answers.size.count, 5)
        XCTAssertEqual(AIBriefJob.Size.fullShelf.count, LinkListFile.maxFollows)
        XCTAssertEqual(answers.job, .newShows(topic: "Space news", kinds: [], count: 5))
        answers.toggle(.podcasts)
        answers.toggle(.news)
        answers.toggle(.analysis)
        answers.toggle(.analysis)
        XCTAssertEqual(answers.job, .newShows(topic: "Space news", kinds: [.news, .podcasts], count: 5), "kinds in their own order")
    }

    // Device conditions, background: the flow's answers and step come back from one stored string.
    func testAnswersRoundTripThroughTheirStoredString() {
        let answers = AIBriefAnswers(step: .paste, topic: "Birds", kinds: [.newsletters], size: .fullShelf, shared: true)
        XCTAssertEqual(AIBriefAnswers(stored: answers.stored), answers)
        XCTAssertEqual(AIBriefAnswers(stored: ""), AIBriefAnswers())
        XCTAssertEqual(AIBriefAnswers(stored: "{broken"), AIBriefAnswers())
    }

    func testResultWords() {
        XCTAssertEqual(AIBriefJob.resultTitle(followed: 4, savedCollection: true), "Following 4 new shows")
        XCTAssertEqual(AIBriefJob.resultTitle(followed: 1, savedCollection: true), "Following 1 new show")
        XCTAssertEqual(AIBriefJob.resultTitle(followed: 0, savedCollection: true), "Collection added")
        XCTAssertEqual(AIBriefJob.resultTitle(followed: 0, savedCollection: false), "Nothing followed")
        XCTAssertEqual(AIBriefJob.collectionDetail(showCount: 5), "5 shows · on Following")
        XCTAssertEqual(AIBriefJob.briefFootnote(.fullShelf), "Up to 10 shows · a collection on Following")
        XCTAssertEqual(AIBriefJob.progressLabel(2), "Question 2 of 3")
    }
}

final class AssistantSetupPromptNewShowsTests: XCTestCase {
    private func prompt(topic: String = "Space news", kinds: [AIBriefJob.Kind] = [], count: Int = 5) -> String {
        AssistantSetupPrompt.make(job: .newShows(topic: topic, kinds: kinds, count: count), date: Date(timeIntervalSince1970: 0))
    }

    func testTheExampleBlockIsANamedCollectionTheAppReads() {
        let text = prompt()
        guard case .linkList(let list) = LinkListText.find(in: text) else { return XCTFail("the example must be a list the app reads") }
        XCTAssertEqual(list.followList, "Space news")
        XCTAssertEqual(list.title, "Space news")
        XCTAssertEqual(list.entries.filter(\.follow).count, 2)
        XCTAssertTrue(AssistantSetupPrompt.isPrompt(text), "Paste & go must not add the prompt's own example")
        XCTAssertEqual(LinkListArrivalPlan.classifyPaste(text), .assistantPrompt)
    }

    func testItCarriesTheAnswersAndTheHandBackLine() {
        let text = prompt(kinds: [.podcasts, .news], count: 10)
        XCTAssertTrue(text.contains("What I want: a collection called \"Space news\". Kinds: News, Podcasts. How many: up to 10 feeds."))
        XCTAssertTrue(text.contains("Ask me at most two short questions"))
        XCTAssertTrue(text.contains("\"make the collection\""))
        XCTAssertTrue(text.contains(AssistantSetupPrompt.handBackLine))
        XCTAssertTrue(prompt().contains("Kinds: any mix."))
        XCTAssertTrue(text.contains("never a podcasts.apple.com link"))
    }

    /// A topic with quotes, backslashes, backticks, commas or newlines still leaves a valid example block, named as the
    /// app would keep the name.
    func testAwkwardTopicsStillMakeAValidBlock() {
        for topic in [#"Say "hi""#, #"back\slash"#, "tick`s", "a, b", "two\nlines", String(repeating: "z", count: 60), "   "] {
            guard case .linkList(let list) = LinkListText.find(in: prompt(topic: topic)) else {
                XCTFail("not a list for topic \(topic.debugDescription)")
                continue
            }
            XCTAssertEqual(list.followList, AssistantSetupPrompt.cleanedTopic(topic), topic.debugDescription)
            XCTAssertLessThanOrEqual(list.followList?.count ?? 0, FollowListName.maxLength)
        }
        XCTAssertEqual(AssistantSetupPrompt.cleanedTopic("   "), "Collection")
    }

    func testTheCountStaysWithinTheFollowLimit() {
        XCTAssertTrue(prompt(count: 50).contains("up to 10 feeds"))
        XCTAssertTrue(prompt(count: 0).contains("up to 1 feeds"))
    }

    func testTheDailyBriefJobIsTheDailyBriefPrompt() {
        let date = Date(timeIntervalSince1970: 1_795_435_200)
        let utc = TimeZone(identifier: "UTC")!
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(
            AssistantSetupPrompt.make(job: .dailyBrief(notes: "soil", quickFolderName: "Briefs"), date: date, locale: english, timeZone: utc),
            AssistantSetupPrompt.make(date: date, locale: english, timeZone: utc, notes: "soil", quickFolderName: "Briefs"))
    }
}

final class AIFollowListPreviewTests: XCTestCase {
    private func waiting(_ name: String = "Space news") -> AIFollowLists.WaitingList {
        AIFollowLists.WaitingList(
            key: "k", name: name,
            shows: [AIFollowLists.Show(url: "https://a.example/one", title: "One"), AIFollowLists.Show(url: "https://a.example/two")],
            skipped: [AIFollowLists.Skipped(text: "http://b.example/feed", reason: "is not an https link")],
            arrivedAt: Date(timeIntervalSince1970: 1))
    }

    private func subscription(_ url: String) -> FeedSubscription {
        FeedSubscription(
            id: "s", source: SourceIdentity(id: "src", kind: .podcastFeed, canonicalURL: url, host: "a.example", title: "One"),
            createdAt: Date(timeIntervalSince1970: 1))
    }

    // First run: every show is new, one planned collection holds both, and the skipped entry is named.
    func testAFirstRunPreviewPlansOneNewCollection() throws {
        let document = AIFollowListDocument.make(waiting(), existingLists: [])
        let preview = OPMLImportPlanner.preview(document, existing: [])
        XCTAssertEqual(preview.toFollow.map(\.title), ["One", "https://a.example/two"])
        let planned = try XCTUnwrap(preview.lists.first)
        XCTAssertEqual(preview.lists.count, 1)
        XCTAssertEqual(planned.name, "Space news")
        XCTAssertEqual(planned.showCount, 2)
        XCTAssertFalse(planned.isMerge)
        XCTAssertEqual(preview.unusableNameList().names, ["http://b.example/feed is not an https link"])
        let row = OPMLImportPreviewWords.collectionRow(planned, existing: [])
        XCTAssertEqual(row.title, "New collection \u{201C}Space news\u{201D}")
        XCTAssertEqual(row.detail, "2 shows · on Following")
    }

    // Returning: the listener's own "Space news" is merged into, and a followed show sits under Already followed.
    func testARepeatedNameAddsToTheListenersCollection() throws {
        let own = FollowList(id: "mine", name: "space news", members: [])
        let preview = OPMLImportPlanner.preview(
            AIFollowListDocument.make(waiting(), existingLists: [own]),
            existing: [subscription("https://a.example/one")], existingLists: [own])
        let planned = try XCTUnwrap(preview.lists.first)
        XCTAssertEqual(planned.mergesIntoListId, "mine")
        XCTAssertEqual(preview.alreadyFollowed.map(\.feedURL), ["https://a.example/one"])
        XCTAssertEqual(OPMLImportPreviewWords.collectionRow(planned, existing: [own]).title, "Adds to your collection \u{201C}space news\u{201D}")
        // Nothing new ticked, but the collection holds a followed show: "Add collection", singular for this source.
        let button = OPMLImportListWords.primaryButton(ticked: 0, preview: preview, listsOn: [planned.id], source: .assistantList(name: "Space news"))
        XCTAssertEqual(button.title, "Add collection")
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(OPMLImportListWords.primaryButton(ticked: 0, preview: preview, listsOn: [planned.id]).title, "Add collections")
    }

    func testACollectionFromAWebAddressIsNeverMergedInto() throws {
        let linked = FollowList(id: "linked", name: "Space news", members: [])
        let document = AIFollowListDocument.make(waiting(), existingLists: [linked], linkedListIDs: ["linked"])
        let planned = try XCTUnwrap(OPMLImportPlanner.preview(document, existing: [], existingLists: [linked]).lists.first)
        XCTAssertEqual(planned.name, "Space news (2)")
        XCTAssertNil(planned.mergesIntoListId)
    }

    /// Overcast's folder names are dropped only as folders; a collection is a category, so "Feeds" survives.
    func testCollectionsNamedFeedsOrPlaylistsSurvive() throws {
        for name in ["Feeds", "Playlists"] {
            let planned = try XCTUnwrap(OPMLImportPlanner.preview(AIFollowListDocument.make(waiting(name), existingLists: []), existing: []).lists.first)
            XCTAssertEqual(planned.name, name)
        }
    }

    // Unreadable feed: a follow that failed is never in the collection; the one that landed is.
    func testAFailedFollowIsLeftOutOfTheCollection() throws {
        let preview = OPMLImportPlanner.preview(AIFollowListDocument.make(waiting(), existingLists: []), existing: [])
        let planned = try XCTUnwrap(preview.lists.first)
        let one = try XCTUnwrap(preview.toFollow.first { $0.feed?.url == "https://a.example/one" })
        let two = try XCTUnwrap(preview.toFollow.first { $0.feed?.url == "https://a.example/two" })
        let result = OPMLImportResult(followed: [one], failed: [OPMLImportResult.Failure(candidate: two, reason: "This feed couldn't be read.")])
        let applied = OPMLListImporter.apply(
            preview.lists, switchedOn: [planned.id],
            followedFeedKeys: OPMLListImporter.followedFeedKeys(preview: preview, result: result), existing: [], makeId: { "new" })
        XCTAssertEqual(applied.lists.first?.members.map(\.feedKey), ["https://a.example/one"])
        XCTAssertEqual(applied.createdCount, 1)
        // Every follow failed: no collection is saved, so the waiting one stays (settle gets savedList false).
        let none = OPMLListImporter.apply(
            preview.lists, switchedOn: [planned.id],
            followedFeedKeys: OPMLListImporter.followedFeedKeys(preview: preview, result: OPMLImportResult(failed: [])), existing: [])
        XCTAssertTrue(none.lists.isEmpty)
        XCTAssertNil(OPMLImportListWords.resultLine(none))
    }
}
