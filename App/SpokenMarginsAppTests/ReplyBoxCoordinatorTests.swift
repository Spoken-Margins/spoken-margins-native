import XCTest
@testable import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp
import UIKit

/// Card D and sheet E on a real model (#4675, `docs/design/reply-mailbox.md` piece 8): a report hides the answer through
/// the Hide-this-Margin store and, with the toggle on, closes the box; a close that fails doesn't undo the report. The
/// club routes are a stand-in; the store, the record and the hide are real.
@MainActor
final class ReplyBoxCoordinatorTests: XCTestCase {
    private static let layerId = "layer-reply-box-answer"
    private static let marginId = "margin-reply-box-answer"

    final class Routes: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: (Int, String)] = [:]
        private var offline: Set<String> = []
        private(set) var paths: [String] = []

        func answer(_ route: String, _ status: Int, _ body: String = "{}") { lock.withLock { answers[route] = (status, body) } }
        func goOffline(_ route: String) { lock.withLock { _ = offline.insert(route) } }

        var send: ClubClient.Send {
            { [self] request, _ in
                try lock.withLock {
                    paths.append(request.path)
                    let route = request.path.split(separator: "/").suffix(from: 4).joined(separator: "/")
                    if offline.contains(route) { throw URLError(.notConnectedToInternet) }
                    let (status, body) = answers[route] ?? (500, #"{"error":"internal"}"#)
                    return (status, Data(body.utf8))
                }
            }
        }
    }

    private var model: Gate1AppModel!

    override func tearDown() async throws {
        model?.showMargin(Self.marginId) // the hide store lives in Application Support; leave it as found
        model = nil
        try await super.tearDown()
    }

    /// A model with a friend's answer on an item and the reply box it came through.
    private func makeModel(routes: Routes) throws -> (Gate1AppModel, SQLiteSessionStore, ReplyBoxRecord) {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("reply-box-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: database) }
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        self.model = model
        let store = try model.requireStore()
        let date = Date(timeIntervalSince1970: 1_777_000_000)
        try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
            id: Self.layerId, itemId: nil, packageDigest: "digest-answer", packageId: "package-answer",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: "Ana", importedAt: date))
        try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: Self.marginId, layerId: Self.layerId, packageScopedId: "margin-001", createdAt: date,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "quiet mornings"),
            approvedTranscript: "An answer through the link"))
        let record = ReplyBoxRecord(
            box: .random(), linkId: String(repeating: "b", count: 32), itemId: "item-shared", sharedPackageDigest: "sha256:shared",
            createdAt: date, expiresAt: Date().addingTimeInterval(30 * 86_400), cursor: 1,
            answers: [.init(seq: 1, layerId: Self.layerId)])
        try store.saveReplyBox(record)
        model.replyBoxes.send = routes.send
        return (model, store, record)
    }

    /// The sheet's own steps: choose, send, and the completion the sheet closes with.
    private func reportThroughTheSheet(_ model: Gate1AppModel, record: ReplyBoxRecord) async throws -> ReplyReportForm.Completion {
        var form = ReplyReportForm()
        form.category = .harassment
        XCTAssertTrue(form.alsoStop, "on by default")
        XCTAssertNotNil(form.beginSending())
        let result = await model.replyBoxes.report(
            boxId: record.boxId, seq: 1, category: .harassment, reason: form.trimmedReason, alsoStop: form.alsoStop)
        let completion = try XCTUnwrap(form.finishReport(result), "the sheet closes")
        await model.replyBoxes.finishReport(completion, layerId: Self.layerId)
        return completion
    }

    func testCardDFindsOnlyTheAnswerThatCameThroughTheBox() async throws {
        let (model, _, record) = try makeModel(routes: Routes())
        model.replyBoxes.loadRecordsIfNeeded()
        let deadline = ContinuousClock.now + .seconds(5)
        while model.replyBoxes.records.isEmpty, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertEqual(model.replyBoxes.answer(carrying: Self.layerId)?.record.boxId, record.boxId)
        XCTAssertEqual(model.replyBoxes.answer(carrying: Self.layerId)?.seq, 1)
        XCTAssertNil(model.replyBoxes.answer(carrying: "layer-from-a-file"))
    }

    /// #5416: after a relaunch the item is restored before the box records are read, so the friends' cards were worked out
    /// with none and offered "Tell Ana you got it" for an answer that came through the link, until the item changed. The
    /// sharing coordinator reads the records itself and redoes the cards when they land; an answer from a file keeps its
    /// offer on its card.
    func testAnAnswerThroughTheBoxLosesItsReceiptWhenTheRecordsLand() async throws {
        let (model, _, _) = try makeModel(routes: Routes())
        let date = Date(timeIntervalSince1970: 1_777_000_000)
        let mine = MarginPacketIdentity(packageDigest: String(repeating: "a", count: 64), packageScopedId: "a-1")
        let identity = SharedItemIdentity(itemType: .text, title: "Essay")
        func layer(_ id: String, _ label: String, importedAt: Double) -> ImportedCommentaryLayer {
            ImportedCommentaryLayer(
                id: id, packageDigest: "digest-\(id)", packageId: "package-\(id)", itemIdentity: identity, displayLabel: label,
                importedAt: date.addingTimeInterval(importedAt))
        }
        func answer(_ id: String, layer: String) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: id, layerId: layer, packageScopedId: "\(id)-scoped", createdAt: date,
                anchorEvidence: PortableAnchorEvidence(anchorType: .text), approvedTranscript: "Words",
                replyLinks: [MarginReplyLink.replying(to: mine, parentConversationId: nil)])
        }
        var item = ItemDetailState()
        item.id = "item-shared"
        item.title = "Essay"
        item.interjections = [Interjection(
            id: "mine", itemId: item.id, sessionId: "session", targetType: .item, targetId: item.id, createdAt: date,
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 1, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Words", cleanedTranscript: nil,
            displayText: "Words", status: "active", captureKind: .written
        ).recordingShare(as: mine)]
        // Ben answered with a file; Ana's newer answer came through the box.
        item.importedCommentaryLayers = [layer("layer-from-a-file", "Ben", importedAt: 10), layer(Self.layerId, "Ana", importedAt: 20)]
        item.importedCommentaryInterjections = [
            "layer-from-a-file": [answer("b1", layer: "layer-from-a-file")],
            Self.layerId: [answer(Self.marginId, layer: Self.layerId)],
        ]
        model.selectedItem = item
        XCTAssertTrue(model.replyBoxes.records.isEmpty, "a relaunch starts with no records read")

        let coordinator = Build23SharingCoordinator(model: model)
        XCTAssertEqual(coordinator.introReceipt?.title, "Tell Ana you got it", "worked out before the records land")

        try await pollUntil { coordinator.importedLayers.first { $0.id == Self.layerId }?.receipt == nil }
        XCTAssertFalse(model.replyBoxes.records.isEmpty, "read without card D's About on screen")
        XCTAssertNil(coordinator.importedLayers.first { $0.id == Self.layerId }?.receipt, "Ana's page already said it was sent")
        XCTAssertNil(coordinator.introReceipt, "the newest answer came through the box, so the intro offers none (ItemOffers.excluding)")
        XCTAssertEqual(coordinator.importedLayers.first { $0.id == "layer-from-a-file" }?.receipt?.replyCount, 1)
    }

    /// #5402: on the Test Desk an answer was picked up with Share Margins open, and its banner went to the root, under the
    /// sheet, and timed out there unseen. It waits for the sheet and shows once the sheet goes, through the real tracker.
    func testABannerThatLandsUnderASheetShowsWhenTheSheetCloses() async throws {
        let (model, _, _) = try makeModel(routes: Routes())
        let banner = try XCTUnwrap(ReplyArrivalWords.banner(for: [ReplyArrival(
            boxId: "box", seq: 1, layerId: Self.layerId, itemId: "item-shared", itemTitle: "Essay", senderLabel: "Ana",
            newMarginCount: 1)]))
        XCTAssertFalse(PresentationTracker.shared.isShowingAny, "a screen left showing would hold the banner past the sheet")
        let sheet = UUID()
        PresentationTracker.shared.appeared(place: "ReplyBoxCoordinatorTests.sheet", item: nil, instance: sheet)
        model.replyBoxes.frontWindowIsCovered = { true } // the sheet is in the window in front

        model.replyBoxes.show(banner)
        XCTAssertNotEqual(model.feedbackEvent?.message, banner.text, "nothing is drawn under the sheet")

        PresentationTracker.shared.disappeared(instance: sheet)
        try await pollUntil(timeout: .seconds(5)) { model.feedbackEvent?.message == banner.text }
        XCTAssertEqual(model.feedbackEvent?.message, banner.text, "the held banner shows once the sheet is gone")
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "replyBox.arrival.open")
    }

    /// #5402 audit: on an iPad a sheet left open in another window must not hold the banner in the window in front, where
    /// nothing covers it. Before the front-window check it was held until the listener went back and closed that sheet.
    func testASheetInAnotherWindowDoesNotHoldTheBanner() async throws {
        let (model, _, _) = try makeModel(routes: Routes())
        let banner = try XCTUnwrap(ReplyArrivalWords.banner(for: [ReplyArrival(
            boxId: "box", seq: 1, layerId: Self.layerId, itemId: "item-shared", itemTitle: "Essay", senderLabel: "Ana",
            newMarginCount: 1)]))
        let otherWindowSheet = UUID()
        PresentationTracker.shared.appeared(place: "ReplyBoxCoordinatorTests.otherWindow", item: nil, instance: otherWindowSheet)
        defer { PresentationTracker.shared.disappeared(instance: otherWindowSheet) }
        model.replyBoxes.frontWindowIsCovered = { false }

        model.replyBoxes.show(banner)
        XCTAssertEqual(model.feedbackEvent?.message, banner.text, "nothing covers the window in front, so the banner shows")
    }

    /// #5402 audit: a banner held under a sheet in one window shows when the listener moves to a window with nothing over
    /// it, while that sheet stays open.
    func testAHeldBannerShowsWhenTheListenerMovesToAnUncoveredWindow() async throws {
        let (model, _, _) = try makeModel(routes: Routes())
        let banner = try XCTUnwrap(ReplyArrivalWords.banner(for: [ReplyArrival(
            boxId: "box", seq: 1, layerId: Self.layerId, itemId: "item-shared", itemTitle: "Essay", senderLabel: "Ana",
            newMarginCount: 1)]))
        let sheet = UUID()
        PresentationTracker.shared.appeared(place: "ReplyBoxCoordinatorTests.firstWindow", item: nil, instance: sheet)
        defer { PresentationTracker.shared.disappeared(instance: sheet) }
        model.replyBoxes.frontWindowIsCovered = { true }
        model.replyBoxes.show(banner)
        XCTAssertNotEqual(model.feedbackEvent?.message, banner.text, "nothing is drawn under the sheet")

        model.replyBoxes.frontWindowIsCovered = { false }
        NotificationCenter.default.post(name: UIWindow.didBecomeKeyNotification, object: nil)
        try await pollUntil(timeout: .seconds(5)) { model.feedbackEvent?.message == banner.text }
        XCTAssertEqual(model.feedbackEvent?.message, banner.text, "the held banner shows in the uncovered window")
    }

    func testReportWithTheToggleHidesTheAnswerAndClosesTheBox() async throws {
        let routes = Routes()
        routes.answer("report", 200, #"{"filed":true,"reasonOutstanding":false,"ref":"R-1"}"#)
        routes.answer("close", 204)
        let (model, store, record) = try makeModel(routes: routes)

        let completion = try await reportThroughTheSheet(model, record: record)

        XCTAssertEqual(completion.banner, "Report sent. Reference R-1.")
        XCTAssertEqual(routes.paths.map { String($0.split(separator: "/").last!) }, ["report", "close"])
        XCTAssertTrue(model.hiddenSenders.isMarginHidden(Self.marginId), "hidden through the Hide-this-Margin store")
        XCTAssertEqual(try store.loadReplyBox(id: record.boxId)?.closed, true, "answers through the link are stopped")
    }

    func testAFailingCloseStillReports() async throws {
        let routes = Routes()
        routes.answer("report", 200, #"{"filed":true,"reasonOutstanding":false,"ref":"R-2"}"#)
        routes.goOffline("close")
        let (model, store, record) = try makeModel(routes: routes)

        let completion = try await reportThroughTheSheet(model, record: record)

        XCTAssertEqual(completion.banner, "Report sent. Reference R-2. Couldn't stop answers. Try again from the card.")
        XCTAssertTrue(model.hiddenSenders.isMarginHidden(Self.marginId), "the report stands, so the answer is hidden")
        XCTAssertEqual(try store.loadReplyBox(id: record.boxId)?.closed, false, "the box is still open, for a retry from the card")
    }

    /// #1799 audit on b8d4804: reporting a friend's club Margin only marked the post in the club's record, which only the
    /// club screen reads, so the Margin kept playing in the book, showed on every other screen, and came back on the
    /// friend's row after Leave deleted the record. The report now hides every Margin of the layer through the
    /// Hide-this-Margin store too, as a reply box's report does.
    func testReportingAClubMarginHidesItEverywhereNotOnlyOnTheClubScreen() async throws {
        let (model, store, _) = try makeModel(routes: Routes())
        let club = ClubRecord(
            invite: .random(), name: "Thursday Readers", creatorLabel: nil, role: .joined,
            joinedAt: Date(timeIntervalSince1970: 1_777_000_000), cursor: 1,
            posts: [.init(seq: 1, packageDigest: "digest-answer", layerId: Self.layerId, senderId: nil, senderLabel: "Ana",
                          itemId: "item-shared", receivedAt: Date(timeIntervalSince1970: 1_777_000_000))])
        try store.saveClub(club)
        await model.clubs.reloadRecords()
        // A second Margin in the post: the report hides them one at a time, each with its own reload (#5818, burst).
        let second = "margin-club-post-second"
        try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: second, layerId: Self.layerId, packageScopedId: "margin-002", createdAt: Date(timeIntervalSince1970: 1_777_000_001),
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "quiet mornings"), approvedTranscript: "And more"))
        model.showMargin(second) // the hide store lives in Application Support: start clear, and leave it as found
        defer { model.showMargin(second) }
        let coordinator = try openTheItemWithAnasCard(model, store: store)
        XCTAssertEqual(coordinator.importedLayers.first { $0.id == Self.layerId }?.margins.count, 2)
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: Self.layerId))

        await model.clubs.finishMarginReport(
            ReplyReportForm.Completion(banner: "Reported. Reference R-3.", hidesAnswer: true), layer: layer, clubId: club.clubId)

        XCTAssertEqual(model.clubs.record(club.clubId)?.reportedPostNumbers, [1], "skipped on the club screen")
        XCTAssertTrue(model.hiddenSenders.isMarginHidden(Self.marginId), "hidden in the book and on every screen")
        XCTAssertTrue(model.hiddenSenders.isMarginHidden(second), "every Margin of the reported post")
        // #5818: the Test Desk saw Ana's card stay on the item screen with "No Margins here" after this report.
        try await assertAnasCardGoes(model, coordinator: coordinator)
        await model.clubs.leave(club.clubId)
        XCTAssertNil(model.clubs.record(club.clubId), "Leave deleted the record")
        XCTAssertTrue(model.hiddenSenders.isMarginHidden(Self.marginId), "still hidden once Leave deleted the club's record")
    }

    /// #5818: "Hide this Margin" on a card's only Margin takes the card away; Show again brings it back.
    func testHidingACardsLastMarginTakesTheCardAndShowAgainBringsItBack() async throws {
        let (model, store, _) = try makeModel(routes: Routes())
        let coordinator = try openTheItemWithAnasCard(model, store: store)
        try await pollUntil { !model.replyBoxes.records.isEmpty } // the cards are worked out with the box records read

        coordinator.send(.hideMargin(layerID: Self.layerId, marginID: Self.marginId))

        try await assertAnasCardGoes(model, coordinator: coordinator)
        model.showMargin(Self.marginId)
        try await pollUntil { coordinator.importedLayers.contains { $0.id == Self.layerId } }
        XCTAssertEqual(coordinator.importedLayers.first { $0.id == Self.layerId }?.margins.map(\.id), [Self.marginId])
    }

    /// The audits of #6138 on 59125c7 and #6140 on fb64991: an answer through a reply box is its own layer, and its card's
    /// About holds "Report this answer" and "Stop answers through this link". The card goes with its last visible Margin,
    /// as the #5818 Design says, and the item's ⋯ menu keeps offering both controls (`replyAnswerEntries`); once answers
    /// are stopped it still offers the report.
    func testAReplyBoxsAnswerLosesItsCardButTheMenuKeepsStopAndReport() async throws {
        let routes = Routes()
        routes.answer("close", 204)
        let (model, store, record) = try makeModel(routes: routes)
        let coordinator = try openTheItemWithAnasCard(model, store: store)
        try await pollUntil { !model.replyBoxes.records.isEmpty }
        try await pollUntil { !coordinator.replyAnswerEntries.isEmpty }
        XCTAssertEqual(coordinator.replyAnswerEntries.map(\.id), [Self.layerId], "offered while the card shows too")

        coordinator.send(.hideMargin(layerID: Self.layerId, marginID: Self.marginId))

        try await assertAnasCardGoes(model, coordinator: coordinator)
        let entry = try XCTUnwrap(coordinator.replyAnswerEntries.first { $0.id == Self.layerId }, "the menu keeps the answer")
        XCTAssertEqual(entry.boxId, record.boxId)
        XCTAssertTrue(entry.canStop, "Stop answers through this link is offered while the box is open")

        await model.replyBoxes.stopAnswers(boxId: record.boxId)

        XCTAssertEqual(try store.loadReplyBox(id: record.boxId)?.closed, true)
        try await pollUntil { coordinator.replyAnswerEntries.first { $0.id == Self.layerId }?.canStop == false }
        XCTAssertFalse(coordinator.importedLayers.contains { $0.id == Self.layerId }, "still no empty card")
    }

    /// #5818: the last Margin's confirm carries "Hide this sender", since the card that held the sender's own button goes.
    func testHideThisSenderFromTheLastMarginsConfirmTakesTheCard() async throws {
        let (model, store, _) = try makeModel(routes: Routes())
        let ana = "0123456789abcdef0123456789abcdef"
        model.showSender(ana) // the hide store lives in Application Support: start clear, and leave it as found
        defer { model.showSender(ana) }
        let coordinator = try openTheItemWithAnasCard(model, store: store, senderId: ana)
        XCTAssertEqual(coordinator.importedLayers.first { $0.id == Self.layerId }?.senderId, ana, "the confirm offers it")

        coordinator.send(.hideSender(layerID: Self.layerId))

        try await assertAnasCardGoes(model, coordinator: coordinator)
        XCTAssertTrue(model.hiddenSenders.isHidden(ana))
    }

    /// Saves the item Ana's answer is on, opens it, and returns its sharing coordinator showing Ana's card with the Margin.
    private func openTheItemWithAnasCard(
        _ model: Gate1AppModel, store: SQLiteSessionStore, senderId: String? = nil
    ) throws -> Build23SharingCoordinator {
        try store.saveItem(Item(id: "item-shared", title: "Essay", mediaType: "text", text: "Quiet mornings are best.",
            externalReference: nil, status: "ready"))
        var layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: Self.layerId))
        layer.itemId = "item-shared"
        layer.senderId = senderId
        try store.saveImportedCommentaryLayer(layer)
        model.openItem(id: "item-shared")
        XCTAssertEqual(model.activeItemId, "item-shared")
        let coordinator = Build23SharingCoordinator(model: model)
        // `contains`, not `first`: the club-report test adds a second Margin, and the card orders them by place.
        let margins = coordinator.importedLayers.first { $0.id == Self.layerId }?.margins.map(\.id) ?? []
        XCTAssertTrue(margins.contains(Self.marginId), "Ana's card shows her Margin before the hide")
        return coordinator
    }

    /// The item reloads in the background after a hide: wait for Ana's Margin to leave it, then her card must be gone too.
    private func assertAnasCardGoes(_ model: Gate1AppModel, coordinator: Build23SharingCoordinator) async throws {
        try await pollUntil { model.selectedItem.importedCommentaryInterjections[Self.layerId, default: []].isEmpty }
        await model.settleItemReload()
        XCTAssertFalse(coordinator.importedLayers.contains { $0.id == Self.layerId }, "no card from Ana, not an empty one")
    }

    // MARK: Keeping a new link's box (#6185)

    private func newRecord() -> ReplyBoxRecord {
        ReplyBoxRecord(
            box: .random(), linkId: String(repeating: "e", count: 32), itemId: "item-shared", sharedPackageDigest: "sha256:shared",
            createdAt: Date(), expiresAt: Date().addingTimeInterval(30 * 86_400))
    }

    /// The Library can't open (its folder is a file): nothing is kept, and the sender is told so the link isn't offered.
    func testKeepSaysNotKeptWhenTheLibraryCannotOpen() async throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("reply-box-blocker-\(UUID().uuidString)")
        try Data("not a folder".utf8).write(to: blocker)
        addTeardownBlock { try? FileManager.default.removeItem(at: blocker) }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: blocker.appendingPathComponent("library.sqlite"))
        self.model = model

        let kept = await model.replyBoxes.keep(newRecord())

        XCTAssertFalse(kept, "a box whose record isn't saved can never be collected, so its link must not be offered")
        XCTAssertEqual(model.replyBoxes.records, [])
    }

    /// A kept box is saved before `keep` answers, shows in the records, and is still there for a relaunched app.
    func testAKeptBoxIsSavedBeforeKeepAnswersAndSurvivesARelaunch() async throws {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("reply-box-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: database) }
        let record = newRecord()
        do {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
            self.model = model
            let kept = await model.replyBoxes.keep(record)
            XCTAssertTrue(kept)
            XCTAssertEqual(model.replyBoxes.records.map(\.boxId), [record.boxId])
        }
        let relaunched = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        self.model = relaunched
        let saved = try XCTUnwrap(try relaunched.requireStore().loadReplyBox(id: record.boxId))
        XCTAssertEqual(saved.linkId, record.linkId)
        XCTAssertEqual(saved.itemId, "item-shared")
    }
}
