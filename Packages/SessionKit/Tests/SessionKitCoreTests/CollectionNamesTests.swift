import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #4343: one noun on both tabs. A Library collection and a Following collection with the same name key are one
/// collection; the offers, the two-tab name check, the rename plan and the order of saves across both parts.
final class CollectionNamesTests: XCTestCase {
    private func date(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + n) }
    private func collection(_ id: String, _ name: String, items: [String] = []) -> ItemCollection {
        ItemCollection(id: id, name: name, itemIDs: items, createdAt: date(0))
    }
    private func list(_ id: String, _ name: String, members: Int = 0) -> FollowList {
        FollowList(id: id, name: name, createdAt: date(0), members: (0..<members).map { ListMember(feedKey: "https://\(id)\($0).example/feed") })
    }

    // MARK: The name key

    func testTheKeyTable() {
        let same: [(String, String, String)] = [
            ("HIST 210", "hist 210", "case"),
            ("Café", "Cafe", "accents"),
            ("Cafe\u{0301}", "Café", "NFD against NFC"),
            ("  HIST 210 ", "HIST 210", "leading and trailing whitespace"),
            ("HIST   210", "HIST 210", "inner whitespace"),
            ("HIST\u{0007}210", "HIST 210", "a control character is a space"),
            ("HIST\n210", "HIST 210", "a line break is a space"),
            ("📚 Reading", "📚 reading", "an emoji keeps its place"),
        ]
        for (a, b, why) in same {
            XCTAssertEqual(CollectionNames.key(a), CollectionNames.key(b), why)
        }
        let different: [(String, String, String)] = [
            ("HIST 210", "HIST 211", "a different number"),
            ("HIST 210", "HIST210", "a space is not nothing"),
            ("Reading, week 1", "Reading week 1", "a comma counts"),
            ("A/B", "A B", "a slash counts"),
            ("📚 Reading", "📖 Reading", "a different emoji"),
        ]
        for (a, b, why) in different {
            XCTAssertNotEqual(CollectionNames.key(a), CollectionNames.key(b), why)
        }
        XCTAssertEqual(CollectionNames.key(""), "")
        XCTAssertEqual(CollectionNames.key(" \n "), "")
    }

    // MARK: Pairs

    func testPartsWithTheSameKeyAreOneCollection() {
        let pairs = CollectionNames.pairs(
            collections: [collection("c1", "HIST 210"), collection("c2", "Papers")],
            lists: [list("l1", "hist 210"), list("l2", "Commute")])
        XCTAssertEqual(pairs.map(\.name), ["Commute", "HIST 210", "Papers"], "alphabetical, the Library part's name first")
        XCTAssertEqual(pairs[1].collection?.id, "c1")
        XCTAssertEqual(pairs[1].list?.id, "l1")
        XCTAssertTrue(pairs[1].hasBothParts)
        XCTAssertNil(pairs[0].collection, "Commute is Following only")
        XCTAssertNil(pairs[2].list, "Papers is Library only")
    }

    func testTwoLibraryNamesWithOneKeyPairOnlyTheLowestID() {
        let pairs = CollectionNames.pairs(
            collections: [collection("c2", "HIST\u{0007}210"), collection("c1", "HIST 210")],
            lists: [list("l1", "HIST 210")])
        XCTAssertEqual(pairs.filter(\.hasBothParts).map(\.collection?.id), ["c1"])
        XCTAssertEqual(pairs.filter { $0.list == nil }.map(\.collection?.id), ["c2"], "the other stays a collection of its own")
        XCTAssertEqual(CollectionNames.list(pairedWith: "c1", collections: [collection("c2", "HIST\u{0007}210"), collection("c1", "HIST 210")], lists: [list("l1", "HIST 210")])?.id, "l1")
    }

    func testEmptySetsHaveNoPairs() {
        XCTAssertEqual(CollectionNames.pairs(collections: [], lists: []), [])
        XCTAssertEqual(CollectionNames.offersForShowSheet(collections: [], lists: [], libraryRead: true), [])
        XCTAssertEqual(CollectionNames.offersForCollectionSheet(collections: [], lists: [], followingRead: true, showCount: { _ in 0 }), [])
    }

    func testTwoHundredOnEachSideJoin() {
        let collections = (0..<200).map { collection("c\($0)", "Course \($0)") }
        let lists = (0..<200).map { list("l\($0)", "course \($0)") }
        let pairs = CollectionNames.pairs(collections: collections, lists: lists)
        XCTAssertEqual(pairs.count, 200)
        XCTAssertTrue(pairs.allSatisfy(\.hasBothParts))
        XCTAssertTrue(pairs.allSatisfy { $0.collection?.id.dropFirst() == $0.list?.id.dropFirst() })
    }

    // MARK: Offers

    func testTheShowSheetListsLibraryOnlyCollectionsOnceTheLibraryIsRead() {
        let collections = [collection("c1", "HIST 210"), collection("c2", "Claude test"), collection("c3", "Weeks 1/2"),
                           collection("c4", String(repeating: "x", count: 41))]
        let lists = [list("l1", "HIST 210"), list("l2", "Commute")]
        let rows = CollectionNames.offersForShowSheet(collections: collections, lists: lists, libraryRead: true)
        XCTAssertEqual(rows.map(\.name), ["Claude test", "Commute", "HIST 210", "Weeks 1/2", String(repeating: "x", count: 41)])
        XCTAssertEqual(rows[0], .libraryOnly(collections[1], refusal: nil))
        XCTAssertEqual(rows[1], .following(lists[1], alsoInLibrary: false))
        XCTAssertEqual(rows[2], .following(lists[0], alsoInLibrary: true))
        XCTAssertEqual(rows[3], .libraryOnly(collections[2], refusal: "Rename it without a comma or slash to add shows"))
        XCTAssertEqual(rows[4], .libraryOnly(collections[3], refusal: "Rename it to 40 characters or fewer to add shows"))

        let early = CollectionNames.offersForShowSheet(collections: collections, lists: lists, libraryRead: false)
        XCTAssertEqual(early.map(\.name), ["Commute", "HIST 210"], "before the Library is read only Following parts show")
        XCTAssertEqual(early[1], .following(lists[0], alsoInLibrary: false))
    }

    func testAFortyCharacterLibraryNameCanHoldShows() {
        XCTAssertNil(CollectionNames.followingRefusal(forName: String(repeating: "x", count: 40)))
        XCTAssertNotNil(CollectionNames.followingRefusal(forName: String(repeating: "x", count: 41)))
        XCTAssertNotNil(CollectionNames.followingRefusal(forName: "A, B"))
    }

    func testTheCollectionSheetsListFollowingOnlyCollectionsOnceFollowingIsRead() {
        let collections = [collection("c1", "HIST 210"), collection("c2", "Papers")]
        let lists = [list("l1", "hist 210", members: 1), list("l2", "Commute", members: 3)]
        let rows = CollectionNames.offersForCollectionSheet(
            collections: collections, lists: lists, followingRead: true, showCount: { $0.members.count })
        XCTAssertEqual(rows, [.followingOnly(lists[1], showCount: 3), .library(collections[0]), .library(collections[1])])
        let early = CollectionNames.offersForCollectionSheet(
            collections: collections, lists: lists, followingRead: false, showCount: { $0.members.count })
        XCTAssertEqual(early, [.library(collections[0]), .library(collections[1])], "no Following-only offer before the read")
    }

    // MARK: Taken in either tab

    func testANameIsTakenInEitherTab() {
        let collections = [collection("c1", "HIST 210")]
        let lists = [list("l1", "Commute")]
        XCTAssertTrue(CollectionNames.isTaken("hist 210", collections: collections, lists: lists))
        XCTAssertTrue(CollectionNames.isTaken("COMMUTE", collections: collections, lists: lists))
        XCTAssertFalse(CollectionNames.isTaken("News", collections: collections, lists: lists))
        XCTAssertFalse(CollectionNames.isTaken("HIST 210", collections: collections, lists: lists, excludingCollection: "c1"))

        // The Library's New Collection refuses a Following name, and Following's New collection a Library name.
        XCTAssertNil(ItemCollectionEditing.creating(name: "commute", itemID: nil, id: "x", now: date(1), in: collections,
                                                    otherNames: lists.map(\.name)))
        XCTAssertEqual(FollowListName.validate("hist 210", existing: lists, otherNames: collections.map(\.name)),
                       .invalid(.duplicate(existingName: "HIST 210")))
        XCTAssertEqual(FollowListEditing.creating(name: "HIST 210", existing: lists, otherNames: collections.map(\.name)),
                       .invalid(.duplicate(existingName: "HIST 210")))
        XCTAssertEqual(FollowListName.Problem.duplicate(existingName: "HIST 210").message, "You already have a collection with that name.")
    }

    func testTheOtherTabsNamesLeaveOutTheCollectionsOwnPair() {
        let collections = [collection("c1", "HIST 210"), collection("c2", "Papers")]
        let lists = [list("l1", "HIST 210"), list("l2", "Commute")]
        XCTAssertEqual(CollectionNames.followingNames(exceptPairOf: "c1", collections: collections, lists: lists), ["Commute"])
        XCTAssertEqual(CollectionNames.followingNames(exceptPairOf: nil, collections: collections, lists: lists), ["HIST 210", "Commute"])
        XCTAssertEqual(CollectionNames.libraryNames(exceptPairOf: "l1", collections: collections, lists: lists), ["Papers"])
        // Making the Library part of a Following-only collection: its own name is not a clash.
        let followingOnly = [list("l3", "Reading")]
        XCTAssertNotNil(ItemCollectionEditing.creating(
            name: "Reading", itemIDs: ["i"], id: "c3", now: date(1), in: collections,
            otherNames: CollectionNames.followingNames(exceptPairOf: nil, collections: collections, lists: followingOnly)
                .filter { CollectionNames.key($0) != CollectionNames.key("Reading") }))
    }

    func testALinkAddGetsANumberWhenALibraryCollectionHasTheTitle() {
        XCTAssertEqual(ListLinkNaming.name(forTitle: "HIST 210", existing: [], otherNames: ["hist 210"]), "HIST 210 (2)")
        XCTAssertEqual(ListLinkNaming.name(forTitle: "HIST 210", existing: [list("l1", "HIST 210 (2)")], otherNames: ["HIST 210"]), "HIST 210 (3)")
        XCTAssertEqual(ListLinkNaming.name(forTitle: "News", existing: [], otherNames: ["HIST 210"]), "News")
    }

    func testAnOPMLImportMergesIntoALibraryOnlyCollectionByNamingItsFollowingPart() {
        // The import saves a Following part with the file's name; pairing by name makes it the Library collection's.
        let collections = [collection("c1", "HIST 210")]
        let imported = list("l9", "hist 210", members: 2)
        let pairs = CollectionNames.pairs(collections: collections, lists: [imported])
        XCTAssertEqual(pairs.count, 1)
        XCTAssertTrue(pairs[0].hasBothParts)
    }

    // MARK: Rename plan

    func testTheRenamePlanTable() {
        let both = (collection("c1", "HIST 210"), list("l1", "HIST 210"))
        let collections = [both.0, collection("c2", "Papers"), collection("c3", "Long")]
        let lists = [both.1, list("l2", "Commute")]
        func plan(_ name: String, _ c: ItemCollection?, _ l: FollowList?) -> CollectionNames.RenamePlan {
            CollectionNames.renamePlan(name, collection: c, list: l, collections: collections, lists: lists)
        }
        XCTAssertEqual(plan("  ", both.0, both.1), .refused("Type a name for the collection."))
        XCTAssertEqual(plan("papers", both.0, both.1), .refused("You already have a collection with that name."), "taken in the Library")
        XCTAssertEqual(plan("commute", both.0, both.1), .refused("You already have a collection with that name."), "taken on Following")
        XCTAssertEqual(plan("A, B", both.0, both.1), .refused("A collection that holds shows can’t have a comma or a slash in its name."))
        XCTAssertEqual(plan(String(repeating: "y", count: 41), both.0, both.1),
                       .refused("A collection that holds shows can have at most 40 characters in its name."))
        XCTAssertEqual(plan("hist 210", both.0, both.1), .rename("hist 210"), "a case-only change of its own name")
        XCTAssertEqual(plan("HIST  211", both.0, both.1), .rename("HIST 211"), "two parts, cleaned")
        XCTAssertEqual(plan("commute", nil, lists[1]), .rename("commute"), "Following only, its own name")
        XCTAssertEqual(plan(String(repeating: "z", count: 55), collections[2], nil), .rename(String(repeating: "z", count: 55)),
                       "a Library-only rename keeps its 60-character rule")
        XCTAssertEqual(plan("Weeks 1/2", collections[2], nil), .rename("Weeks 1/2"), "a Library-only name may hold a slash")
        XCTAssertEqual(plan("Commute", collections[2], nil), .refused("You already have a collection with that name."))
        XCTAssertNil(CollectionNames.renameMessage(hasBothParts: false))
        XCTAssertEqual(CollectionNames.renameMessage(hasBothParts: true), "Renames it in your Library and in Following.")
    }

    // MARK: Order of saves

    private actor Log {
        var steps: [String] = []
        func add(_ step: String) { steps.append(step) }
    }
    private struct Failure: Error {}

    func testRenameSavesFollowingFirstAndPutsItBackWhenTheLibraryFails() async {
        let log = Log()
        let ok = await CollectionPairSteps.rename(
            following: (rename: { await log.add("following") }, restore: { await log.add("restore") }),
            library: { await log.add("library") })
        XCTAssertEqual(ok, .done)
        let okSteps = await log.steps
        XCTAssertEqual(okSteps, ["following", "library"])

        let followingFails = Log()
        let first = await CollectionPairSteps.rename(
            following: (rename: { throw Failure() }, restore: { await followingFails.add("restore") }),
            library: { await followingFails.add("library") })
        XCTAssertEqual(first, .failed("Couldn't save the collection. Try again."))
        let firstSteps = await followingFails.steps
        XCTAssertEqual(firstSteps, [], "nothing changes when Following fails")

        let libraryFails = Log()
        let second = await CollectionPairSteps.rename(
            following: (rename: { await libraryFails.add("following") }, restore: { await libraryFails.add("restore") }),
            library: { throw Failure() })
        XCTAssertEqual(second, .failed("Couldn't save the collection. Try again."))
        let secondSteps = await libraryFails.steps
        XCTAssertEqual(secondSteps, ["following", "restore"], "Following's old name goes back")

        let restoreFails = await CollectionPairSteps.rename(
            following: (rename: {}, restore: { throw Failure() }),
            library: { throw Failure() })
        XCTAssertEqual(restoreFails, .failed("Renamed in Following, but not in your Library. Try again in the Library."))

        let refused = await CollectionPairSteps.rename(
            following: (rename: { throw CollectionPairRefusal("You already have a collection with that name.") }, restore: {}),
            library: {})
        XCTAssertEqual(refused, .failed("You already have a collection with that name."))

        let libraryOnly = await CollectionPairSteps.rename(following: nil, library: { throw Failure() })
        XCTAssertEqual(libraryOnly, .failed("Couldn't save the collection. Try again."))
    }

    func testDeleteGoesFollowingFirstAndSaysWhenTheLibraryPartStayed() async {
        let log = Log()
        let ok = await CollectionPairSteps.delete(following: { await log.add("following") }, library: { await log.add("library") })
        XCTAssertEqual(ok, .done)
        let steps = await log.steps
        XCTAssertEqual(steps, ["following", "library"])

        let libraryLog = Log()
        let followingFails = await CollectionPairSteps.delete(following: { throw Failure() }, library: { await libraryLog.add("library") })
        XCTAssertEqual(followingFails, .failed("Couldn't save the collection. Try again."))
        let libraryNotRun = await libraryLog.steps
        XCTAssertEqual(libraryNotRun, [], "the Library part is left when Following's delete fails")

        let partial = await CollectionPairSteps.delete(following: {}, library: { throw Failure() })
        XCTAssertEqual(partial, .failed("Deleted in Following, but not in your Library. Try again in the Library."))
        let libraryOnly = await CollectionPairSteps.delete(following: nil, library: { throw Failure() })
        XCTAssertEqual(libraryOnly, .failed("Couldn't save the collection. Try again."))
    }

    // MARK: Words

    func testTheWords() {
        XCTAssertEqual(CollectionNamesWords.inFollowing(showCount: 0), "In Following · No shows yet")
        XCTAssertEqual(CollectionNamesWords.inFollowing(showCount: 1), "In Following · 1 show")
        XCTAssertEqual(CollectionNamesWords.inFollowing(showCount: 3), "In Following · 3 shows")
        XCTAssertEqual(CollectionNamesWords.inLibrary(savedCount: 0), "In your Library · Nothing saved yet")
        XCTAssertEqual(CollectionNamesWords.inLibrary(savedCount: 1), "In your Library · 1 saved")
        XCTAssertEqual(CollectionNamesWords.inLibrary(savedCount: 12), "In your Library · 12 saved")
        XCTAssertEqual(CollectionNamesWords.libraryLinkAccessibilityLabel(name: "HIST 210", savedCount: 12),
                       "HIST 210 in your Library, 12 saved. Opens the Library.")
        XCTAssertEqual(CollectionNamesWords.followingLinkAccessibilityLabel(name: "HIST 210", showCount: 1),
                       "HIST 210 in Following, 1 show. Opens Following.")
        XCTAssertEqual(CollectionNamesWords.showSheetRowAccessibilityLabel(name: "HIST 210", isMember: true, alsoInLibrary: true),
                       "HIST 210, in this collection, also in your Library")
        XCTAssertEqual(CollectionNamesWords.showSheetRowAccessibilityLabel(name: "News", isMember: false, alsoInLibrary: false),
                       "News, not in this collection")
        XCTAssertEqual(CollectionNamesWords.followingOnlyRowAccessibilityLabel(name: "Commute", showCount: 3), "Commute, in Following, 3 shows")
        XCTAssertEqual(CollectionNamesWords.followingDeleteBody(alsoInLibrary: false), "Its shows stay followed.")
        XCTAssertEqual(CollectionNamesWords.followingDeleteBody(alsoInLibrary: true),
                       "Its shows stay followed, and everything in your Library stays.")
        XCTAssertEqual(ItemCollectionEditing.Wording.deleteBody(alsoInFollowing: false),
                       "Deleting a collection keeps everything in it, and all Margins.")
        XCTAssertEqual(ItemCollectionEditing.Wording.deleteBody(alsoInFollowing: true),
                       "Deleting a collection keeps everything in it, and all Margins. Its shows stay followed.")
    }

    // MARK: Relaunch, over a real store

    func testBothPartsSurviveARelaunchAndStillPair() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "collection-names-\(UUID().uuidString).sqlite").path
        do {
            let store = try SQLiteSessionStore(path: path)
            try store.saveItemCollection(collection("c1", "Café 210", items: ["i1"]))
            let service = FollowListsStore(store: store)
            let refused = try await service.create(name: "cafe 210", otherNames: try store.loadItemCollections().map(\.name))
            XCTAssertEqual(refused.problem, .duplicate(existingName: "Café 210"), "Following's New collection refuses a Library name")
            // The pairing path makes the Following part under the Library part's exact name, leaving that name out.
            let paired = try await service.create(name: "Café 210", otherNames: [], id: "l1", now: date(1))
            XCTAssertNil(paired.problem)
        }
        let store = try SQLiteSessionStore(path: path)
        let pairs = CollectionNames.pairs(collections: try store.loadItemCollections(), lists: try store.loadFollowLists())
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs.first?.collection?.id, "c1")
        XCTAssertEqual(pairs.first?.list?.id, "l1")
        XCTAssertEqual(pairs.first?.list?.name, "Café 210", "the name round-trips unchanged")
    }

    func testARenameOfAFollowingPartRefusesALibraryNameButNotItsOwnPair() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "collection-rename-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        try store.saveItemCollection(collection("c1", "HIST 210"))
        try store.saveItemCollection(collection("c2", "Papers"))
        let service = FollowListsStore(store: store)
        _ = try await service.create(name: "HIST 210", id: "l1", now: date(1))
        let lists = try await service.lists()
        let other = CollectionNames.libraryNames(exceptPairOf: "l1", collections: try store.loadItemCollections(), lists: lists)
        let taken = try await service.rename(id: "l1", to: "papers", otherNames: other)
        XCTAssertEqual(taken.problem, .duplicate(existingName: "Papers"))
        let caseOnly = try await service.rename(id: "l1", to: "hist 210", otherNames: other)
        XCTAssertNil(caseOnly.problem, "its own pair's name is not a clash")
    }
}
