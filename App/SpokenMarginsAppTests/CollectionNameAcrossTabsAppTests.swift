import XCTest
@testable import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

/// Taken means taken in either tab (#4343), on the model function every Library New collection goes through: Select's
/// typed name, the item sheet's Create and a friend's collection offer. Following is left unread in memory, as on a
/// cold launch where the listener opens a friend's item before Following, so the check has to read the store.
@MainActor
final class CollectionNameAcrossTabsAppTests: XCTestCase {
    override func tearDown() async throws {
        FollowListsState.shared.publish([])
        try await super.tearDown()
    }

    private func makeModel() throws -> (Gate1AppModel, SQLiteSessionStore) {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.declineCurrentTerms()
        return (model, try XCTUnwrap(model.store))
    }

    func testANewLibraryCollectionCannotTakeAFollowingCollectionsNameBeforeFollowingWasRead() async throws {
        let (model, store) = try makeModel()
        let made = try await FollowListsStore(store: store).create(name: "Commute")
        XCTAssertNil(made.problem)
        FollowListsState.shared.publish([])

        let refused = await model.createLibraryCollection(named: "commute", itemIDs: [], store: store)
        guard case .nameTaken = refused.outcome else { return XCTFail("a friend's offer named like Following's Commute must be refused, got \(refused.outcome)") }
        let selectLine = await model.addItems([], toNewCollectionNamed: "COMMUTE")
        XCTAssertEqual(selectLine, ItemCollectionEditing.Wording.nameTaken)
        XCTAssertFalse(model.libraryCollections.collections.contains { CollectionNames.key($0.name) == CollectionNames.key("Commute") },
                       "no Library part was made, so the two tabs stay apart")

        let saved = await model.createLibraryCollection(named: "Gym", itemIDs: [], store: store)
        guard case .saved = saved.outcome else { return XCTFail("a free name saves, got \(saved.outcome)") }
        XCTAssertEqual(saved.collection?.name, "Gym")
    }
}
