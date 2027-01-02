import SwiftUI
import XCTest
import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

/// Margin Output with more than one destination (#492), against a real Library, real folders and the real writer.
/// The one thing faked is a folder the app has lost access to, since a test can't revoke a real bookmark.
@MainActor
final class MarginOutputCoordinatorTests: XCTestCase {
    /// Bookmarks the fake treats as revoked.
    private final class Revoked: @unchecked Sendable {
        private let lock = NSLock()
        private var bookmarks: Set<Data> = []
        private var refreshes: [Data: Data] = [:]
        func revoke(_ bookmark: Data) { lock.lock(); bookmarks.insert(bookmark); lock.unlock() }
        /// The next resolve of `old` reports it stale and hands back `new`, as iOS does for a moved or renamed folder.
        func refresh(_ old: Data, to new: Data) { lock.lock(); refreshes[old] = new; lock.unlock() }
        func refreshed(_ bookmark: Data) -> Data? { lock.lock(); defer { lock.unlock() }; return refreshes[bookmark] }
        func contains(_ bookmark: Data) -> Bool { lock.lock(); defer { lock.unlock() }; return bookmarks.contains(bookmark) }
    }

    /// A temp Library with one article and session, temp folders, and a coordinator over them. It cleans up after itself.
    @MainActor
    private final class Fixture {
        let root: URL
        let store: SQLiteSessionStore
        let revoked = Revoked()

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("margin-output-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
            try store.saveItem(Item(id: "item-1", title: "An article", mediaType: "text", text: "Opening. Middle. End.",
                                    externalReference: "https://example.com/article", status: "ready"))
            try store.saveSession(Session(id: "session-1", itemId: "item-1", status: "active", phase: .itemPlayback,
                                          currentTargetType: .itemTextTTS, currentTargetId: "item-1",
                                          position: Position(charOffset: 5), completionPercent: 10, playbackRate: 1))
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func addMargin(_ id: String, text: String, starred: Bool = false) throws {
            try store.saveInterjection(Interjection(
                id: id, itemId: "item-1", sessionId: "session-1", targetType: .item, targetId: "item-1",
                createdAt: Date(timeIntervalSince1970: 1_777_000_100), roughPercent: 10,
                anchor: Anchor(anchorType: .text, startChar: 9, endChar: 15, anchorBefore: "Opening.", anchorAfter: "End."),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: text, cleanedTranscript: nil,
                displayText: text, status: "active", isStarredForSharing: starred ? true : nil, captureKind: .written
            ))
        }

        func complete(_ itemId: String, at date: Date) throws {
            var item = try store.loadItem(id: itemId)
            item.sourceCompletedAt = date
            try store.saveItem(item)
        }

        func access() -> MarginOutputCoordinator.FolderAccess {
            var access = MarginOutputCoordinator.FolderAccess.live
            let live = access.resolve
            let revoked = revoked
            access.resolve = { bookmark in
                if revoked.contains(bookmark) { throw CocoaError(.fileReadNoPermission) }
                let resolved = try live(bookmark)
                return (resolved.url, revoked.refreshed(bookmark) ?? resolved.refreshedBookmark)
            }
            return access
        }

        func bookmark(_ folder: URL) throws -> Data { try MarginOutputCoordinator.FolderAccess.live.makeBookmark(folder) }

        /// A coordinator over the given destinations, saved to a destinations file under the temp root; nil destinations
        /// open whatever file is already there, as a relaunch does.
        func makeCoordinator(_ destinations: [MarginOutputDestination]? = nil, legacy: (() -> MarginOutputMigration.LegacySettings)? = nil) throws -> MarginOutputCoordinator {
            let destinationStore = MarginOutputDestinationStore(fileURL: root.appendingPathComponent("destinations.json"))
            if let destinations { try destinationStore.save(destinations) }
            let store = store
            let journal = root.appendingPathComponent("journal.json")
            return MarginOutputCoordinator(
                store: { store },
                isRecording: { false },
                destinationStore: destinationStore,
                legacy: legacy ?? { MarginOutputMigration.LegacySettings(bookmark: nil, destinationID: nil, isEnabled: false) },
                folders: access(),
                journalURL: { journal }
            )
        }

        func notes(in folder: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "md" }
                .map { try String(contentsOf: $0, encoding: .utf8) }
        }
    }

    // MARK: - Tests

    func testEachDestinationReceivesOnlyItsScope() async throws {
        let f = try Fixture()
        try f.addMargin("m-plain", text: "A plain thought.")
        try f.addMargin("m-star", text: "A starred thought.", starred: true)
        let everything = try f.folder("Obsidian vault"), starred = try f.folder("Work notes")
        let coordinator = try f.makeCoordinator([
            MarginOutputDestination(id: "all", name: "Obsidian vault", bookmark: try f.bookmark(everything)),
            MarginOutputDestination(id: "star", name: "Work notes", bookmark: try f.bookmark(starred), scope: .starred),
        ])

        await coordinator.pass()

        let all = try f.notes(in: everything), onlyStarred = try f.notes(in: starred)
        XCTAssertEqual(all.count, 2, coordinator.statuses.values.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(onlyStarred.count, 1)
        XCTAssertTrue(onlyStarred[0].contains("A starred thought."))
        XCTAssertFalse(onlyStarred[0].contains("A plain thought."))
        XCTAssertTrue(coordinator.rows.allSatisfy { !$0.needsAccess })
    }

    func testARevokedFolderMarksOnlyThatDestinationAndTheOthersKeepDelivering() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let healthy = try f.folder("Healthy"), lost = try f.folder("Lost")
        let lostBookmark = try f.bookmark(lost)
        let coordinator = try f.makeCoordinator([
            MarginOutputDestination(id: "lost", name: "Lost notes", bookmark: lostBookmark),
            MarginOutputDestination(id: "healthy", name: "Healthy notes", bookmark: try f.bookmark(healthy)),
        ])
        f.revoked.revoke(lostBookmark)

        await coordinator.pass()

        let rows = Dictionary(uniqueKeysWithValues: coordinator.rows.map { ($0.id, $0) })
        XCTAssertEqual(rows["lost"]?.needsAccess, true)
        XCTAssertTrue(rows["lost"]?.status.message.hasPrefix("Reselect it") == true, rows["lost"]?.status.message ?? "")
        XCTAssertTrue(rows["lost"]?.status.isFailure == true)
        XCTAssertEqual(rows["healthy"]?.needsAccess, false)
        XCTAssertEqual(try f.notes(in: healthy).count, 1, "the other destination must keep delivering")
        XCTAssertEqual(try f.notes(in: lost).count, 0)

        // Reselecting the folder (here the same one, access restored) brings it back with the same id.
        let regained = try f.folder("Regained")
        coordinator.replaceFolder(of: "lost", with: regained)
        XCTAssertEqual(coordinator.destinations.map(\.id), ["lost", "healthy"])
        XCTAssertFalse(coordinator.accessLost.contains("lost"))
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: regained).count, 1)
        XCTAssertEqual(coordinator.rows.first { $0.id == "lost" }?.needsAccess, false)
    }

    func testAStaleBookmarkIsRefreshedAndTheSamePassStillWritesItsNotes() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "Saved just before switching apps.")
        let folder = try f.folder("Vault")
        let old = try f.bookmark(folder)
        // Distinct bytes, so the saved destination visibly changes; only this one pass resolves it.
        let real = Data("refreshed-bookmark".utf8)
        f.revoked.refresh(old, to: real)
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "vault", name: "Vault", bookmark: old)])

        await coordinator.pass()

        XCTAssertEqual(try f.notes(in: folder).count, 1, coordinator.statuses.values.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(coordinator.destinations.first?.bookmark, real, "the refreshed bookmark is saved")
        XCTAssertEqual(coordinator.rows.first?.status.isFailure, false, coordinator.rows.first?.status.message ?? "")
    }

    func testAFolderThatIsGoneNeedsAccessToo() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let gone = try f.folder("Gone")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "gone", name: "Gone", bookmark: try f.bookmark(gone))])
        try FileManager.default.removeItem(at: gone)

        await coordinator.pass()

        XCTAssertEqual(coordinator.rows.first?.needsAccess, true, coordinator.rows.first?.status.message ?? "")
    }

    func testPausingStopsDeliveryAndRemovingKeepsTheFilesAlreadyWritten() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let kept = try f.folder("Kept"), other = try f.folder("Other")
        let coordinator = try f.makeCoordinator([
            MarginOutputDestination(id: "kept", name: "Kept", bookmark: try f.bookmark(kept)),
            MarginOutputDestination(id: "other", name: "Other", bookmark: try f.bookmark(other)),
        ])
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: kept).count, 1)

        coordinator.setEnabled("kept", false)
        try f.addMargin("m-2", text: "Second.")
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: kept).count, 1, "a paused destination writes nothing new")
        XCTAssertEqual(try f.notes(in: other).count, 2)
        XCTAssertEqual(coordinator.rows.first { $0.id == "kept" }?.destination.isEnabled, false)

        coordinator.remove("kept")
        XCTAssertEqual(coordinator.destinations.map(\.id), ["other"])
        XCTAssertEqual(try f.notes(in: kept).count, 1, "removing a destination never deletes written notes")
        let relaunched = try f.makeCoordinator(nil)
        XCTAssertEqual(relaunched.destinations.map(\.id), ["other"], "the removal is saved")
    }

    func testATestNoteGoesToAPausedDestinationWithoutStartingDelivery() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let target = try f.folder("Target")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "new", name: "New", bookmark: try f.bookmark(target), isEnabled: false)])

        await coordinator.sendTestNote(to: "new")

        let written = try f.notes(in: target)
        XCTAssertEqual(written.count, 1)
        XCTAssertTrue(written[0].contains("Spoken Margins test"))
        XCTAssertTrue(coordinator.statuses["new"]?.message.hasPrefix("Test note saved") == true, coordinator.statuses["new"]?.message ?? "")
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: target).count, 1, "the Margin isn't delivered until delivery starts")
    }

    /// #2137: the note is written off the main actor, so a pause, a folder change or a Retry Delivery can say
    /// something newer while it is still writing. Its late "Test note saved" must not replace that.
    func testALateTestNoteDoesNotReplaceANewerStatus() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let target = try f.folder("Target")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "new", name: "New", bookmark: try f.bookmark(target), isEnabled: false)])

        let note = Task { await coordinator.sendTestNote(to: "new") }
        await Task.yield() // the note is now waiting on the writer actor
        coordinator.setEnabled("new", false)
        let paused = coordinator.statuses["new"]?.message
        // The pause's own line since #5553; "Paused" itself is now the destination's state label.
        XCTAssertTrue(paused?.hasPrefix("Margins stay in your Library") == true, paused ?? "no status")
        await note.value

        XCTAssertEqual(coordinator.statuses["new"]?.message, paused, "the late test note kept the newer status")
    }

    func testAddingADestinationStartsPausedAndKeepsTheFolderName() throws {
        let f = try Fixture()
        let vault = try f.folder("Vault")
        let coordinator = try f.makeCoordinator()

        let first = try XCTUnwrap(coordinator.addDestination(folder: vault))
        let second = try XCTUnwrap(coordinator.addDestination(folder: try f.folder("Vault copy")))

        XCTAssertFalse(first.isEnabled)
        XCTAssertEqual(first.name, "Vault")
        XCTAssertEqual(coordinator.rows.first?.folderName, "Vault")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(try f.makeCoordinator(nil).destinations.map(\.id), [first.id, second.id], "both are saved")
        let sameName = try XCTUnwrap(coordinator.addDestination(folder: try f.folder("Elsewhere/Vault")))
        XCTAssertEqual(sameName.name, "Vault 2", "a second folder with the same name stays distinguishable")
    }

    /// #5641: the Test Desk picked the folder of an existing destination "Margins" again and got "Margins 2" for the same
    /// folder, so every Margin would have been written twice. The same folder, however it is spelled, adds nothing.
    func testTheSameFolderPickedAgainAddsNothing() throws {
        let f = try Fixture()
        let margins = try f.folder("Margins")
        let coordinator = try f.makeCoordinator()
        let first = try XCTUnwrap(coordinator.addDestination(folder: margins))
        coordinator.setEnabled(first.id, true)
        coordinator.stop()

        let spellings = [
            margins,
            URL(fileURLWithPath: margins.path + "/"),
            margins.appendingPathComponent("..").appendingPathComponent("Margins"),
            margins.resolvingSymlinksInPath(),
        ]
        for spelling in spellings {
            let again = try XCTUnwrap(coordinator.addDestination(folder: spelling), spelling.path)
            XCTAssertEqual(again.id, first.id, spelling.path)
        }
        XCTAssertEqual(coordinator.destinations.map(\.id), [first.id], "nothing was added")
        XCTAssertEqual(coordinator.destinations.first?.isEnabled, true, "the existing destination keeps delivering")
        XCTAssertEqual(try f.makeCoordinator(nil).destinations.map(\.id), [first.id], "nothing extra was saved")
    }

    /// Settings' top card read only the old destinations, so a folder set up from the first-Margin sheet (#6004) showed as
    /// "Margins go out to: No folder yet" while it delivered (#5550). The card's folders are `outgoingFolders`.
    func testSettingsCardListsGrownFoldersAfterOldOnes() async throws {
        let f = try Fixture()
        let notes = try f.folder("Notes5550")
        let grown = GrownNotesDestination(
            name: "Notes5550", bookmark: try f.bookmark(notes), notesSubfolder: nil, linksNotes: false
        )
        try GrownNotesDestinationStore(fileURL: f.root.appendingPathComponent("destinations.json").appendingPathExtension("grown-notes.json"))
            .save([grown])

        let grownOnly = try f.makeCoordinator([])
        defer { grownOnly.stop() }
        try await pollUntil { grownOnly.grownDestinations.count == 1 }
        XCTAssertEqual(grownOnly.outgoingFolders, [SettingsNotesFlow.Folder(name: "Notes5550")])
        let flow = SettingsNotesFlow(incoming: [], outgoing: grownOnly.outgoingFolders)
        XCTAssertEqual(flow.outTitle, "Notes5550", "never \(SettingsNotesFlow.noOutFolder) while a grown folder takes Margins")
        XCTAssertEqual(flow.outSideLabel, SettingsNotesFlow.outLabel)
        grownOnly.stop()

        let both = try f.makeCoordinator([
            MarginOutputDestination(id: "old", name: "Work notes", bookmark: try f.bookmark(try f.folder("Vault"))),
        ])
        defer { both.stop() }
        try await pollUntil { both.grownDestinations.count == 1 }
        XCTAssertEqual(both.outgoingFolders, [
            SettingsNotesFlow.Folder(name: "Vault", location: "Work notes"),
            SettingsNotesFlow.Folder(name: "Notes5550"),
        ], "old first, then grown")
    }

    /// A project (#6061) takes only the Margins the listener filed in it, so it is never a notes folder for every Margin
    /// (audit on 6b28604): it doesn't count as a connected folder, a folder pick refuses it rather than say
    /// "Margins already go to House", and the first-Margin sheet's first note ("Show in Files") never writes the item's
    /// unfiled Margins into it, which no later pass would take back (Design rule 8).
    func testAProjectIsNeverWhereEveryMarginGoes() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "An unfiled thought.")
        let folder = try f.folder("House")
        var project = GrownNotesDestination(name: "House", bookmark: try f.bookmark(folder), notesSubfolder: nil, linksNotes: false)
        project.filedOnly = true
        try GrownNotesDestinationStore(fileURL: f.root.appendingPathComponent("destinations.json").appendingPathExtension("grown-notes.json"))
            .save([project])
        let coordinator = try f.makeCoordinator([])
        defer { coordinator.stop() }
        try await pollUntil { coordinator.grownDestinations.count == 1 }

        XCTAssertEqual(coordinator.projects.map(\.id), [project.id])
        XCTAssertTrue(coordinator.everyMarginFolders.isEmpty, "a project is not where every Margin goes")
        XCTAssertFalse(coordinator.hasNotesFolder, "with only a project, unfiled Margins are kept in the app")

        // Grow your notes' folder pick (rule 3, off the main thread since #5641) and Settings' older Add Destination
        // both refuse it.
        let repick = await coordinator.pickGrownFolder(folder, route: .anotherFolder)
        XCTAssertEqual(repick, .failed(MarginFilingWords.folderTaken(by: "House")), "Grow your notes refuses a project's folder")
        XCTAssertNil(coordinator.addDestination(folder: folder), "Add Destination refuses it too")
        XCTAssertEqual(coordinator.notice?.message, MarginFilingWords.folderTaken(by: "House"))
        XCTAssertTrue(coordinator.destinations.isEmpty, "no every-Margin destination added beside the project")
        XCTAssertEqual(coordinator.grownDestinations.map(\.id), [project.id], "and nothing grown beside it")

        let pick = MarginOutputCoordinator.GrownPick(
            destinationID: project.id, created: false, name: "House", notesFolderName: "House", alreadyWriting: true)
        let first = await coordinator.writeFirstGrownNote(pick, itemID: "item-1", marginKey: "session-1::m-1")
        XCTAssertEqual(first, .success(nil))
        _ = await coordinator.finishGrown(project.id, shape: .margin, firstWrite: true, itemID: "item-1", marginKey: "session-1::m-1")
        XCTAssertEqual(try f.notes(in: folder), [], "nothing unfiled is written into the project's folder")
    }

    /// A switched notes folder's page asks for its older notes' count, so "Rename N Notes" can come (#6255). The count was
    /// asked for by a `.task` on a `Group` whose children were all hidden until it came, so it never was; the Destination
    /// row, which is always on the page, asks now, and the card is drawn. The count is the test's own: the renamer's is
    /// `OlderNotesRenamerTests`.
    func testAGrownFolderPageAsksForItsOlderNotesAndShowsTheCard() async throws {
        let f = try Fixture()
        let vault = try f.folder("Vault")
        let grown = GrownNotesDestination(
            name: "Vault", bookmark: try f.bookmark(vault), notesSubfolder: "Spoken Margins", linksNotes: false
        )
        try GrownNotesDestinationStore(fileURL: f.root.appendingPathComponent("destinations.json").appendingPathExtension("grown-notes.json"))
            .save([grown])
        let coordinator = try f.makeCoordinator([])
        defer { coordinator.stop() }
        try await pollUntil { coordinator.grownRows.first?.needsAccess == false }

        let asked = AskedForCount()
        let none = try mountPage(GrownNotesDestinationSections(coordinator: coordinator, id: grown.id, countOlderNotes: { nil }))
        let counted = try mountPage(GrownNotesDestinationSections(coordinator: coordinator, id: grown.id, countOlderNotes: {
            asked.value = true
            return OlderNotesCount(renamable: 3)
        }))

        // The card is a section of its own above Destination: the page with it is taller by the card.
        try await pollUntil { asked.value && self.contentHeight(counted) > self.contentHeight(none) + 60 }
        XCTAssertTrue(asked.value, "the page asked how many older notes can be renamed")
        XCTAssertGreaterThan(contentHeight(counted), contentHeight(none) + 60, "\"Rename 3 Notes\" is drawn on the page")
    }

    /// #6356: "Link notes for Obsidian" on a grown folder's page. Turning it on saves the switch and finds the vault the
    /// notes folder sits in, without moving where the notes go; turning it off keeps the vault for a later on.
    func testTurningGrownLinksOnFindsTheVaultAndNeverMovesTheNotes() async throws {
        let f = try Fixture()
        let vault = try f.folder("Vault")
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let picked = vault.appendingPathComponent("Reading", isDirectory: true)
        try FileManager.default.createDirectory(at: picked, withIntermediateDirectories: true)
        let grown = GrownNotesDestination(
            name: "Reading", bookmark: try f.bookmark(picked), notesSubfolder: "Spoken Margins", linksNotes: false
        )
        let storeURL = f.root.appendingPathComponent("destinations.json").appendingPathExtension("grown-notes.json")
        try GrownNotesDestinationStore(fileURL: storeURL).save([grown])
        let coordinator = try f.makeCoordinator([])
        defer { coordinator.stop() }
        try await pollUntil { coordinator.grownRows.first?.needsAccess == false }

        coordinator.setGrownLinks(of: grown.id, linksNotes: true)
        XCTAssertEqual(coordinator.grownDestination(grown.id)?.linksNotes, true, "the switch moves at once")
        try await pollUntil { coordinator.grownDestination(grown.id)?.vaultName == "Vault" }
        let on = try XCTUnwrap(coordinator.grownDestination(grown.id))
        XCTAssertEqual(on.pathInVault, "Reading/Spoken Margins")
        XCTAssertEqual(on.notesSubfolder, "Spoken Margins", "where the notes go never moves")
        try await pollUntil { (try? GrownNotesDestinationStore(fileURL: storeURL).load().first?.vaultName) == "Vault" }
        let saved = try XCTUnwrap(try GrownNotesDestinationStore(fileURL: storeURL).load().first)
        XCTAssertEqual(saved.vaultName, "Vault", "the vault found is saved")
        XCTAssertEqual(saved.linksNotes, true)
        XCTAssertEqual(saved.notesSubfolder, "Spoken Margins")

        coordinator.setGrownLinks(of: grown.id, linksNotes: false)
        let off = try XCTUnwrap(coordinator.grownDestination(grown.id))
        XCTAssertFalse(off.linksNotes)
        XCTAssertEqual(off.vaultName, "Vault")
        XCTAssertEqual(off.notesSubfolder, "Spoken Margins")
        try await pollUntil { (try? GrownNotesDestinationStore(fileURL: storeURL).load().first?.linksNotes) == false }
        let savedOff = try XCTUnwrap(try GrownNotesDestinationStore(fileURL: storeURL).load().first)
        XCTAssertFalse(savedOff.linksNotes, "the switch off is saved")
        XCTAssertEqual(savedOff.vaultName, "Vault")
    }

    /// The folder page in a Form, as `MarginOutputDestinationScreen` holds it, in a window of its own.
    private func mountPage(_ sections: GrownNotesDestinationSections) throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let controller = UIHostingController(rootView: Form { sections })
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        return controller
    }

    /// How tall the Form's rows are: the content size of the scroll view SwiftUI draws it with.
    private func contentHeight(_ controller: UIViewController) -> CGFloat {
        func scrollView(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            return view.subviews.lazy.compactMap(scrollView(in:)).first
        }
        controller.view.layoutIfNeeded()
        return scrollView(in: controller.view)?.contentSize.height ?? 0
    }

    private final class AskedForCount {
        var value = false
    }

    // MARK: - The same notes folder picked again (#5641)

    /// Grown folders saved where the coordinator reads them, and a coordinator that has loaded them.
    private func grownCoordinator(_ f: Fixture, _ grown: [GrownNotesDestination], old: [MarginOutputDestination] = []) async throws -> MarginOutputCoordinator {
        try GrownNotesDestinationStore(fileURL: f.root.appendingPathComponent("destinations.json").appendingPathExtension("grown-notes.json"))
            .save(grown)
        let coordinator = try f.makeCoordinator(old)
        // Wait for the load itself, never for the count: with no grown folders the count is right at once, and a pick
        // made before the load ends is refused ("Your notes folders couldn't be read"), as it was on main-t3 (#6685).
        try await pollUntil { coordinator.canSaveGrown }
        XCTAssertEqual(coordinator.grownDestinations.count, grown.count)
        return coordinator
    }

    private func pickAgain(_ coordinator: MarginOutputCoordinator, _ folder: URL, route: NotesPlace.Route = .anotherFolder,
                           file: StaticString = #filePath, line: UInt = #line) async throws -> MarginOutputCoordinator.GrownPick {
        // From Settings the flow passes "from now on"; a folder picked again must not take it.
        let outcome = await coordinator.pickGrownFolder(folder, route: route, marginsSince: Date())
        guard case .picked(let pick) = outcome else {
            XCTFail("expected a pick, got \(outcome)", file: file, line: line)
            throw CancellationError()
        }
        return pick
    }

    /// Rule 1: Done or a swipe down on a folder picked again from Settings ran `finishGrown`, which switched a paused
    /// folder back on and rewrote which Margins it covers from the "Send earlier" tick. Leaving now changes nothing.
    func testAFolderPickedAgainAndLeftKeepsItsStateAndTheMarginsItCovers() async throws {
        let f = try Fixture()
        let pausedFolder = try f.folder("Paused"), everyFolder = try f.folder("Every")
        let since = Date(timeIntervalSince1970: 1_777_000_000)
        var paused = GrownNotesDestination(name: "Paused", bookmark: try f.bookmark(pausedFolder), notesSubfolder: nil,
                                           linksNotes: false, marginsSince: since, isEnabled: false)
        paused.earlierMargins = ["m-0"]
        let every = GrownNotesDestination(name: "Every", bookmark: try f.bookmark(everyFolder), notesSubfolder: nil,
                                          linksNotes: false, marginsSince: nil, isEnabled: true)
        let coordinator = try await grownCoordinator(f, [paused, every])
        defer { coordinator.stop() }
        // The paused folder's line: the delivering one's changes with every pass, which this test doesn't drive.
        let pausedStatus = coordinator.grownRows.first { $0.id == paused.id }?.status.message

        for (folder, id) in [(pausedFolder, paused.id), (everyFolder, every.id)] {
            let pick = try await pickAgain(coordinator, folder)
            XCTAssertEqual(pick.destinationID, id)
            XCTAssertFalse(pick.created)
            XCTAssertTrue(pick.isAlreadySetUp(connectedFirst: true), "Screen 2 shows the already variant")
            XCTAssertEqual(coordinator.pickedFolderDelivers(id), id == every.id)
            coordinator.keepGrown(id, shape: nil)
            coordinator.keepGrown(id, shape: .item) // the saved choice tapped again changes nothing either
        }

        XCTAssertEqual(coordinator.grownDestinations.map(\.id), [paused.id, every.id], "nothing was added")
        let keptPaused = try XCTUnwrap(coordinator.grownDestination(paused.id))
        XCTAssertFalse(keptPaused.isEnabled, "a paused folder stays paused")
        XCTAssertEqual(keptPaused.marginsSince, since)
        XCTAssertEqual(keptPaused.earlierMargins, ["m-0"])
        XCTAssertFalse(keptPaused.awaitingFirstNote)
        let keptEvery = try XCTUnwrap(coordinator.grownDestination(every.id))
        XCTAssertTrue(keptEvery.isEnabled)
        XCTAssertNil(keptEvery.marginsSince, "a folder that took every Margin still does")
        XCTAssertEqual(coordinator.grownRows.first { $0.id == paused.id }?.status.message, pausedStatus, "the status line stays")

        // A different picture applies to later Margins, and still starts nothing.
        coordinator.keepGrown(paused.id, shape: .margin)
        XCTAssertEqual(coordinator.grownDestination(paused.id)?.shape, .margin)
        XCTAssertEqual(coordinator.grownDestination(paused.id)?.isEnabled, false)
    }

    /// Rules 2 and 3: a picture tapped on a paused folder writes no file; Start Delivery starts it and clears a set-up
    /// that was left before its first note.
    func testAPictureOnAPausedFolderWritesNothingAndStartDeliveryStartsIt() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let pausedFolder = try f.folder("Paused"), otherFolder = try f.folder("Other")
        let paused = GrownNotesDestination(name: "Paused", bookmark: try f.bookmark(pausedFolder), notesSubfolder: nil,
                                           linksNotes: false, isEnabled: false)
        // Another folder delivers, so passes do run.
        let other = GrownNotesDestination(name: "Other", bookmark: try f.bookmark(otherFolder), notesSubfolder: nil, linksNotes: false)
        let coordinator = try await grownCoordinator(f, [paused, other])
        defer { coordinator.stop() }

        let pick = try await pickAgain(coordinator, pausedFolder)
        coordinator.keepGrown(pick.destinationID, shape: .margin)
        await coordinator.pass()
        try await pollUntil { try f.notes(in: otherFolder).count > 0 }
        await coordinator.pass()
        XCTAssertGreaterThan(try f.notes(in: otherFolder).count, 0, "the passes ran")
        XCTAssertEqual(try f.notes(in: pausedFolder).count, 0, "a paused folder got a file")

        coordinator.startPickedAgain(pick.destinationID, shape: nil)
        let started = try XCTUnwrap(coordinator.grownDestination(paused.id))
        XCTAssertTrue(started.isEnabled)
        XCTAssertFalse(started.awaitingFirstNote)
        XCTAssertEqual(started.shape, .margin)
        try await pollUntil { try f.notes(in: pausedFolder).count > 0 }
        XCTAssertGreaterThan(try f.notes(in: pausedFolder).count, 0, coordinator.statuses.values.map(\.message).joined(separator: "\n"))

        // A set-up left before its first note (paused, awaiting it), picked again: Start Delivery clears the wait.
        let fresh = try f.folder("Fresh")
        let first = try await pickAgain(coordinator, fresh)
        XCTAssertTrue(first.created)
        XCTAssertEqual(coordinator.grownDestination(first.destinationID)?.awaitingFirstNote, true)
        let again = try await pickAgain(coordinator, fresh)
        XCTAssertEqual(again.destinationID, first.destinationID)
        XCTAssertFalse(again.created)
        coordinator.keepGrown(again.destinationID, shape: nil)
        XCTAssertEqual(coordinator.grownDestination(again.destinationID)?.isEnabled, false, "leaving it starts nothing")
        coordinator.startPickedAgain(again.destinationID, shape: nil)
        XCTAssertEqual(coordinator.grownDestination(again.destinationID)?.isEnabled, true)
        XCTAssertEqual(coordinator.grownDestination(again.destinationID)?.awaitingFirstNote, false)
    }

    /// Rule 3's sibling for an older folder: Start Delivery switches it on before a tapped picture switches it over.
    func testStartDeliveryOnAnOlderFolderPickedAgainSwitchesItOn() async throws {
        let f = try Fixture()
        let notes = try f.folder("Notes")
        let coordinator = try await grownCoordinator(f, [], old: [
            MarginOutputDestination(id: "older", name: "Notes", bookmark: try f.bookmark(notes), isEnabled: false),
        ])
        defer { coordinator.stop() }
        let pick = try await pickAgain(coordinator, notes)
        XCTAssertEqual(pick.destinationID, "older")
        XCTAssertEqual(coordinator.pickedFolderDelivers("older"), false)
        XCTAssertTrue(coordinator.leaveOldFolder("older", shape: nil), "leaving an older folder changes nothing")
        XCTAssertEqual(coordinator.destination("older")?.isEnabled, false)

        coordinator.startPickedAgain("older", shape: nil)
        XCTAssertEqual(coordinator.destination("older")?.isEnabled, true)
        XCTAssertTrue(coordinator.grownDestinations.isEmpty)
    }

    /// The same folder twice adds nothing, on either route and after notes arrived in it (an empty "Another folder"
    /// takes notes directly; once it holds them the same pick resolves to a "Spoken Margins" folder inside it). A
    /// different folder adds one.
    func testTheSameGrownFolderPickedTwiceAddsNothingAndADifferentOneAddsOne() async throws {
        let f = try Fixture()
        let notes = try f.folder("Notes"), different = try f.folder("Different")
        let grown = GrownNotesDestination(name: "Notes", bookmark: try f.bookmark(notes), notesSubfolder: nil, linksNotes: false)
        let coordinator = try await grownCoordinator(f, [grown])
        defer { coordinator.stop() }
        try "A note".write(to: notes.appendingPathComponent("An article.md"), atomically: true, encoding: .utf8)

        for (spelling, route) in [(notes, NotesPlace.Route.anotherFolder), (URL(fileURLWithPath: notes.path + "/"), .anotherFolder),
                                  (notes, .obsidian), (notes.resolvingSymlinksInPath(), .anotherFolder)] {
            let pick = try await pickAgain(coordinator, spelling, route: route)
            XCTAssertEqual(pick.destinationID, grown.id, spelling.path)
            XCTAssertFalse(pick.created, spelling.path)
        }
        XCTAssertEqual(coordinator.grownDestinations.map(\.id), [grown.id], "nothing was added")

        let added = try await pickAgain(coordinator, different)
        XCTAssertTrue(added.created)
        XCTAssertEqual(coordinator.grownDestinations.count, 2)
    }

    /// Two picks of one new folder that overlap (rule 3 compares off the main thread) still make one destination.
    func testTwoOverlappingPicksOfOneNewFolderAddOne() async throws {
        let f = try Fixture()
        let fresh = try f.folder("Fresh")
        let coordinator = try await grownCoordinator(f, [])
        defer { coordinator.stop() }
        async let first = coordinator.pickGrownFolder(fresh, route: .anotherFolder, marginsSince: Date())
        async let second = coordinator.pickGrownFolder(fresh, route: .anotherFolder, marginsSince: Date())
        _ = await (first, second)
        XCTAssertEqual(coordinator.grownDestinations.count, 1, "one folder, one destination")
    }

    /// Moved here from the deleted sheet step's tests: a grown folder and an older folder never get a second destination
    /// from the other kind's pick.
    func testAGrownFolderAndAnOlderFolderPickedAcrossAddNothing() async throws {
        let f = try Fixture()
        let vault = try f.folder("Vault"), other = try f.folder("Other")
        let grown = GrownNotesDestination(name: "Vault", bookmark: try f.bookmark(vault), notesSubfolder: "Spoken Margins", linksNotes: false)
        let coordinator = try await grownCoordinator(f, [grown], old: [
            MarginOutputDestination(id: "older", name: "Other", bookmark: try f.bookmark(other), isEnabled: true),
        ])
        defer { coordinator.stop() }

        for picked in [vault, vault.appendingPathComponent("Spoken Margins", isDirectory: true)] {
            XCTAssertNil(coordinator.addDestination(folder: picked), picked.path)
            let pick = try await pickAgain(coordinator, picked)
            XCTAssertEqual(pick.destinationID, grown.id, picked.path)
        }
        let olderPick = try await pickAgain(coordinator, other)
        XCTAssertEqual(olderPick.destinationID, "older")
        XCTAssertFalse(olderPick.created)
        XCTAssertEqual(coordinator.destinations.map(\.id), ["older"])
        XCTAssertEqual(coordinator.grownDestinations.map(\.id), [grown.id])
    }

    /// Moved here from the deleted #5550 sheet test: a new folder picked from Settings writes nothing and stays paused
    /// until Screen 2 is left; then its Margins arrive.
    func testANewFolderPickedFromSettingsWritesNothingUntilLeft() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let fresh = try f.folder("Fresh"), otherFolder = try f.folder("Other")
        let other = GrownNotesDestination(name: "Other", bookmark: try f.bookmark(otherFolder), notesSubfolder: nil, linksNotes: false)
        let coordinator = try await grownCoordinator(f, [other])
        defer { coordinator.stop() }

        let pick = try await pickAgain(coordinator, fresh)
        XCTAssertTrue(pick.created)
        XCTAssertFalse(pick.isAlreadySetUp(connectedFirst: true), "a new folder shows \"is ready\"")
        XCTAssertEqual(coordinator.grownDestination(pick.destinationID)?.isEnabled, false)
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: fresh).count, 0, "the pick alone wrote a note")

        await coordinator.finishGrown(pick.destinationID, shape: nil, firstWrite: false, sendEarlier: true)
        XCTAssertEqual(coordinator.grownDestination(pick.destinationID)?.isEnabled, true)
        try await pollUntil { try f.notes(in: fresh).count > 0 }
        XCTAssertGreaterThan(try f.notes(in: fresh).count, 0, coordinator.statuses.values.map(\.message).joined(separator: "\n"))
    }

    /// Rule 5: rule 3 skipped a folder whose bookmark no longer resolves, so picking that same folder added a second
    /// destination for it. It is matched by the path its bookmark stored and reused, and the pick's bookmark clears
    /// "Needs folder access".
    func testAFolderThatLostAccessIsReusedByItsPathAndItsBookmarkReplaced() async throws {
        let f = try Fixture()
        let lost = try f.folder("Lost")
        let stale = try f.bookmark(lost)
        f.revoked.revoke(stale)
        let grown = GrownNotesDestination(name: "Lost", bookmark: stale, notesSubfolder: nil, linksNotes: false, isEnabled: false)
        let coordinator = try await grownCoordinator(f, [grown])
        defer { coordinator.stop() }
        XCTAssertThrowsError(try coordinator.resolveGrownFolder(of: grown))
        XCTAssertEqual(coordinator.grownRows.first?.needsAccess, true)

        let pick = try await pickAgain(coordinator, lost)
        XCTAssertEqual(pick.destinationID, grown.id)
        XCTAssertFalse(pick.created)
        XCTAssertEqual(coordinator.grownDestinations.map(\.id), [grown.id], "no second destination for one folder")
        // The fake revokes by bytes, and a fresh bookmark of the same folder may have the same bytes, so what is shown is
        // the listener's side: the warning is gone and nothing else changed.
        XCTAssertEqual(coordinator.grownRows.first?.needsAccess, false, "\"Needs folder access\" is gone")
        XCTAssertEqual(coordinator.grownDestination(grown.id)?.isEnabled, false, "and it stays paused")

        // An older folder too.
        let older = try f.folder("Older")
        let olderStale = try f.bookmark(older)
        f.revoked.revoke(olderStale)
        let both = try await grownCoordinator(f, [], old: [MarginOutputDestination(id: "older", name: "Older", bookmark: olderStale, isEnabled: false)])
        defer { both.stop() }
        let olderPick = try await pickAgain(both, older)
        XCTAssertEqual(olderPick.destinationID, "older")
        XCTAssertEqual(both.addDestination(folder: older)?.id, "older", "Settings' older Add Destination reuses it too")
        XCTAssertEqual(both.destinations.map(\.id), ["older"])
    }

    /// Rule 4: from a first Margin onto a paused folder that is already set up, the asked-for note is written and the
    /// folder stays paused; before, the first write and its 10-second watchdog switched it on.
    func testAFirstMarginOntoAPausedFolderWritesItsNoteAndLeavesItPaused() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let notes = try f.folder("Notes")
        let paused = GrownNotesDestination(name: "Notes", bookmark: try f.bookmark(notes), notesSubfolder: nil,
                                           linksNotes: false, isEnabled: false)
        let coordinator = try await grownCoordinator(f, [paused])
        defer { coordinator.stop() }

        let outcome = await coordinator.pickGrownFolder(notes, route: .anotherFolder)
        guard case .picked(let pick) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertFalse(pick.created)
        XCTAssertFalse(pick.isAlreadySetUp(connectedFirst: false), "the first-Margin route keeps \"It's in\"")
        let written = await coordinator.writeFirstGrownNote(pick, itemID: "item-1", marginKey: "session-1::m-1")
        guard case .success = written else { return XCTFail("\(written)") }
        XCTAssertEqual(try f.notes(in: notes).count, 1, "the note the listener asked for")
        XCTAssertEqual(coordinator.grownDestination(paused.id)?.isEnabled, false, "a paused folder stays paused")
        coordinator.keepGrown(pick.destinationID, shape: nil)
        XCTAssertEqual(coordinator.grownDestination(paused.id)?.isEnabled, false)
        let target = await coordinator.grownOpenTarget(pick.destinationID, marginKey: "session-1::m-1")
        XCTAssertNotNil(target.file, "Show in Files finds the note")
    }

    /// #5550: "Retry Delivery" showed under "Delivering" with nothing failed. It shows only after a delivering
    /// destination's attempt failed, and goes again once delivery works.
    func testRetryDeliveryIsOfferedOnlyAfterAFailedDelivery() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let target = try f.folder("Target")
        let bookmark = try f.bookmark(target)
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "d", name: "Notes", bookmark: bookmark)])

        XCTAssertFalse(coordinator.offersRetry, "before any pass: delivering, nothing failed")
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: target).count, 1)
        XCTAssertFalse(coordinator.offersRetry, coordinator.statuses["d"]?.message ?? "")

        f.revoked.revoke(bookmark)
        await coordinator.pass()
        XCTAssertTrue(coordinator.offersRetry, "the last attempt failed")

        coordinator.setEnabled("d", false)
        coordinator.stop()
        XCTAssertFalse(coordinator.offersRetry, "paused: nothing to retry")

        // Reselecting a folder (a new bookmark the fake doesn't revoke) and starting again: delivery works, no retry.
        let regained = try f.folder("Regained")
        coordinator.replaceFolder(of: "d", with: regained)
        coordinator.setEnabled("d", true)
        coordinator.stop() // this test runs its own passes
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: regained).count, 1)
        XCTAssertFalse(coordinator.offersRetry, coordinator.statuses["d"]?.message ?? "")
    }

    func testTodaysSingleFolderIsMigratedWithoutRewritingOrDuplicatingAnyNote() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "Before the update.")
        try f.addMargin("m-2", text: "Also before.")
        let vault = try f.folder("Vault")
        // What the previous build wrote under its one destination id.
        let writer = AutomaticMarginWriter(journalURL: f.root.appendingPathComponent("journal.json"))
        let legacyNotes = try await AutomaticMarginNoteGatherer.gather(store: f.store).notes
        _ = try await writer.deliver(legacyNotes, to: vault, destinationID: "legacy-id")
        let files = try FileManager.default.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        let longAgo = Date(timeIntervalSince1970: 1_600_000_000)
        for file in files { try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: file.path) }
        let before = try files.map { try Data(contentsOf: $0) }
        // One Margin's words changed after that write. Its note is the app's own, so migration must rewrite it in
        // place; under a lost journal id it would be mistaken for a listener edit and kept.
        try f.addMargin("m-1", text: "Reworded after the update.")

        let coordinator = try f.makeCoordinator(nil, legacy: {
            MarginOutputMigration.LegacySettings(bookmark: try? MarginOutputCoordinator.FolderAccess.live.makeBookmark(vault), destinationID: "legacy-id", isEnabled: true)
        })
        XCTAssertEqual(coordinator.destinations.map(\.name), ["Notes folder"])
        XCTAssertEqual(coordinator.destinations.first?.id, "legacy-id")
        await coordinator.pass()

        let after = try FileManager.default.contentsOfDirectory(at: vault, includingPropertiesForKeys: [.contentModificationDateKey])
        XCTAssertEqual(after.count, 2, "no duplicate files")
        let texts = try after.map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(texts.filter { $0.contains("Reworded after the update.") }.count, 1, "the changed note is rewritten in place")
        XCTAssertFalse(texts.contains { $0.contains("Before the update.") })
        let untouched = try XCTUnwrap(after.first { (try? String(contentsOf: $0, encoding: .utf8))?.contains("Also before.") == true })
        XCTAssertEqual(try Data(contentsOf: untouched), before.first { String(decoding: $0, as: UTF8.self).contains("Also before.") })
        XCTAssertEqual(try untouched.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, longAgo, "an unchanged note was rewritten")
        XCTAssertTrue(coordinator.statuses["legacy-id"]?.message.hasPrefix("2 Margins saved.") == true, coordinator.statuses["legacy-id"]?.message ?? "")
    }

    func testChangingWhatNotesHoldRewritesTheNotesThisAppWroteButNotOnesYouEdited() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "Untouched.")
        try f.addMargin("m-2", text: "Edited by me.")
        let vault = try f.folder("Vault")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "v", name: "Vault", bookmark: try f.bookmark(vault))])
        // A pass re-reads what was saved in the 2 seconds before the previous one, so let the Margins age out of that
        // window: then only the destination's changed choice can make the next pass rebuild their notes.
        try await Task.sleep(for: .milliseconds(2_200))
        await coordinator.pass()
        let written = try FileManager.default.contentsOfDirectory(at: vault, includingPropertiesForKeys: nil)
        XCTAssertEqual(written.count, 2)
        XCTAssertTrue(try f.notes(in: vault).allSatisfy { $0.contains("## Context before") })
        let edited = try XCTUnwrap(written.first { (try? String(contentsOf: $0, encoding: .utf8))?.contains("Edited by me.") == true })
        try Data("My own words".utf8).write(to: edited)

        coordinator.setContent(of: "v", includesContext: false)
        await coordinator.pass()

        XCTAssertEqual(try String(contentsOf: edited, encoding: .utf8), "My own words")
        let other = try XCTUnwrap(written.first { $0 != edited })
        let rewritten = try String(contentsOf: other, encoding: .utf8)
        XCTAssertTrue(rewritten.contains("Untouched."))
        XCTAssertFalse(rewritten.contains("## Context before"), "the next pass applies the new choice at once, not after the 30 minute repair")
        XCTAssertTrue(coordinator.statuses["v"]?.message.contains("1 note you edited was left as is") == true, coordinator.statuses["v"]?.message ?? "")
    }

    /// #587: one note per item, written when the listener marks it complete. Completing writes no Margin row, so only
    /// the coordinator's hint makes the next pass look at the item.
    func testOneNotePerItemIsWrittenOnCompletionAndRewrittenInPlaceWhenCompletedAgain() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First thought.")
        try f.addMargin("m-2", text: "Second thought.")
        let vault = try f.folder("Vault")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(
            id: "items", name: "Items", bookmark: try f.bookmark(vault),
            shape: .itemOnCompletion, itemNotesSince: Date(timeIntervalSince1970: 1_700_000_000)
        )])
        try await Task.sleep(for: .milliseconds(2_200)) // Let the Margins age out of the 2 second re-read window.
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: vault).count, 0, "an item that isn't complete gets no note")

        try f.complete("item-1", at: Date(timeIntervalSince1970: 1_800_000_000))
        coordinator.noteCompletion(ofItem: "item-1")
        await coordinator.pass()
        let first = try f.notes(in: vault)
        XCTAssertEqual(first.count, 1, coordinator.statuses["items"]?.message ?? "")
        let firstNote = try XCTUnwrap(first.first)
        XCTAssertTrue(firstNote.contains("First thought.") && firstNote.contains("Second thought."), "one note holds every Margin")
        XCTAssertTrue(coordinator.statuses["items"]?.message.hasPrefix("1 source note saved.") == true, coordinator.statuses["items"]?.message ?? "")

        // Marked unfinished, then complete again later: the same file is rewritten, never a second one.
        try f.complete("item-1", at: Date(timeIntervalSince1970: 1_800_090_000))
        coordinator.noteCompletion(ofItem: "item-1")
        await coordinator.pass()
        let second = try f.notes(in: vault)
        XCTAssertEqual(second.count, 1, "no duplicate")
        XCTAssertNotEqual(second.first, firstNote, "the completion date moved")
    }

    func testChoosingOneNotePerItemSkipsItemsAlreadyFinishedAndEachMarginIsStillTheDefault() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "An old thought.")
        try f.complete("item-1", at: Date(timeIntervalSince1970: 1_700_000_000))
        let vault = try f.folder("Vault")
        let coordinator = try f.makeCoordinator([MarginOutputDestination(id: "d", name: "Vault", bookmark: try f.bookmark(vault))])
        XCTAssertEqual(coordinator.destinations.first?.shape, .eachMargin)

        coordinator.setShape(of: "d", .itemOnCompletion)

        XCTAssertEqual(coordinator.destinations.first?.shape, .itemOnCompletion)
        XCTAssertNotNil(coordinator.destinations.first?.itemNotesSince)
        await coordinator.pass()
        XCTAssertEqual(try f.notes(in: vault).count, 0, "an item finished before the mode was chosen gets no note")
        XCTAssertEqual(try f.makeCoordinator(nil).destinations.first?.shape, .itemOnCompletion, "the choice is saved")
    }

    func testTwoDestinationsOnOneFolderDoNotOverwriteEachOther() async throws {
        let f = try Fixture()
        try f.addMargin("m-1", text: "First.")
        let shared = try f.folder("Shared")
        let coordinator = try f.makeCoordinator([
            MarginOutputDestination(id: "a", name: "Everything", bookmark: try f.bookmark(shared)),
            MarginOutputDestination(id: "b", name: "Context-free", bookmark: try f.bookmark(shared), includesContext: false),
        ])

        await coordinator.pass()

        XCTAssertEqual(try f.notes(in: shared).count, 1)
        XCTAssertTrue(try f.notes(in: shared)[0].contains("## Context before"), "the first destination in the list wins")
        XCTAssertTrue(coordinator.statuses["b"]?.isFailure == true)
        XCTAssertTrue(coordinator.statuses["b"]?.message.contains("Everything already delivers to this folder") == true, coordinator.statuses["b"]?.message ?? "")
    }

    func testAnUnreadableSavedListIsLeftAloneInsteadOfBeingReplaced() throws {
        let f = try Fixture()
        let file = f.root.appendingPathComponent("destinations.json")
        try Data("{ not json".utf8).write(to: file)
        let coordinator = try f.makeCoordinator()

        XCTAssertTrue(coordinator.destinations.isEmpty)
        XCTAssertTrue(coordinator.notice?.isFailure == true)
        XCTAssertNil(coordinator.addDestination(folder: try f.folder("Vault")), "adding must not overwrite a list that couldn't be read")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{ not json")
    }
}
