import SwiftUI
import UIKit
import XCTest
@testable import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

/// App-hosted checks for Collections (#490): the Export Sessions preselection and what deleting a collection leaves.
@MainActor
final class ItemCollectionAppTests: XCTestCase {
    private struct Imported {
        let itemID: String
        let sessionID: String
    }

    private func makeModel() -> Gate1AppModel {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        // Sessions don't depend on persisted first-run voice consent.
        model.declineCurrentTerms()
        return model
    }

    /// Imports a text item and, when `margin` is given, writes one Margin on it.
    private func importItem(_ model: Gate1AppModel, title: String, margin: String?) throws -> Imported {
        model.importTitle = title
        model.importText = "Source text for \(title)."
        model.importTextItem()
        model.pause()
        let sessionID = try XCTUnwrap(model.snapshot.sessionId)
        if let margin {
            model.beginWrittenMargin()
            model.saveWrittenMargin(text: margin)
        }
        return Imported(itemID: model.selectedItem.id, sessionID: sessionID)
    }

    private func save(_ collection: ItemCollection, in model: Gate1AppModel) throws {
        try XCTUnwrap(model.store).saveItemCollection(collection)
    }

    func testExportSessionsPreselectsOnlyTheScopedCollectionsSessions() async throws {
        let model = makeModel()
        let first = try importItem(model, title: "Course Reading One", margin: "Margin on the first reading.")
        let second = try importItem(model, title: "Course Reading Two", margin: "Margin on the second reading.")
        let outside = try importItem(model, title: "Unrelated Article", margin: "Margin outside the course.")
        let quiet = try importItem(model, title: "Course Reading Without Margins", margin: nil)
        let collection = ItemCollection(id: "collection-hist-210", name: "HIST 210",
                                        itemIDs: [first.itemID, second.itemID, quiet.itemID], createdAt: Date())
        try save(collection, in: model)

        await model.openBatchExport(scopedTo: ItemCollectionScope(collection)).value

        XCTAssertEqual(model.screen, .batchExport)
        XCTAssertEqual(model.batchExportFilter, .withInterjections)
        XCTAssertEqual(model.selectedBatchExportSessionIds, [first.sessionID, second.sessionID],
                       "only the collection's sessions the default With Margins list shows start selected")
        XCTAssertFalse(model.selectedBatchExportSessionIds.contains(outside.sessionID))
        XCTAssertFalse(model.selectedBatchExportSessionIds.contains(quiet.sessionID))
        XCTAssertEqual(Set(model.visibleBatchExportRows.map(\.id)), [first.sessionID, second.sessionID, outside.sessionID],
                       "the list still shows every session with Margins; only the selection is scoped")
    }

    func testExportSessionsWithNoCollectionStartsWithNothingSelected() async throws {
        let model = makeModel()
        _ = try importItem(model, title: "Any Article", margin: "A Margin.")

        await model.openBatchExport(scopedTo: nil).value

        XCTAssertEqual(model.screen, .batchExport)
        XCTAssertTrue(model.selectedBatchExportSessionIds.isEmpty)
    }

    func testExportSessionsReopenedWithoutAScopeDropsEarlierSelection() async throws {
        let model = makeModel()
        let first = try importItem(model, title: "Course Reading One", margin: "A Margin.")
        let collection = ItemCollection(id: "collection-a", name: "A", itemIDs: [first.itemID], createdAt: Date())
        try save(collection, in: model)
        await model.openBatchExport(scopedTo: ItemCollectionScope(collection)).value
        XCTAssertEqual(model.selectedBatchExportSessionIds, [first.sessionID])

        await model.openBatchExport(scopedTo: nil).value

        XCTAssertTrue(model.selectedBatchExportSessionIds.isEmpty)
    }

    /// Export Sessions reads its rows off the main actor (#2507): a second tap before the first read comes back
    /// must leave the second's result, not the first's selection.
    func testOpeningExportSessionsTwiceInARowKeepsTheNewestOpen() async throws {
        let model = makeModel()
        let first = try importItem(model, title: "Course Reading One", margin: "A Margin.")
        let collection = ItemCollection(id: "collection-a", name: "A", itemIDs: [first.itemID], createdAt: Date())
        try save(collection, in: model)

        let scoped = model.openBatchExport(scopedTo: ItemCollectionScope(collection))
        let unscoped = model.openBatchExport(scopedTo: nil)
        await scoped.value
        await unscoped.value

        XCTAssertEqual(model.screen, .batchExport)
        XCTAssertTrue(model.selectedBatchExportSessionIds.isEmpty, "the older open was cancelled, so its selection never lands")
        XCTAssertEqual(model.batchExportRows.map(\.id), [first.sessionID])
    }

    /// The Margins scope menu is made from the screen's copy of the collections, which is only as new as its last
    /// `.task` (#4022). Picking a collection must still list an item added to it after the menu was made.
    func testPickingACollectionScopeListsAnItemAddedAfterTheMenuWasMade() throws {
        let model = makeModel()
        let first = try importItem(model, title: "Course Reading One", margin: "Margin on the first reading.")
        let added = try importItem(model, title: "Course Reading Two", margin: "Margin on the added reading.")
        let collection = ItemCollection(id: "collection-hist-210", name: "HIST 210", itemIDs: [first.itemID], createdAt: Date())
        try save(collection, in: model)
        model.refreshMarginRows()
        let selection = ExperienceMarginsScreen.scopeTag(model)

        try save(ItemCollectionEditing.toggling(itemID: added.itemID, in: collection, now: Date()), in: model)
        selection.wrappedValue = MarginCollectionQuery.collectionTagPrefix + collection.id

        XCTAssertEqual(model.marginCollectionQuery.collection?.collectionID, collection.id)
        XCTAssertEqual(Set(model.visiblePrivateMarginRows.map(\.interjection.sessionId)), [first.sessionID, added.sessionID],
                       "the item added after the menu was made is in scope")
    }

    func testDeletingACollectionKeepsItsItemsSessionsAndMargins() throws {
        let model = makeModel()
        let first = try importItem(model, title: "Course Reading One", margin: "Margin on the first reading.")
        let second = try importItem(model, title: "Course Reading Two", margin: "Margin on the second reading.")
        let store = try XCTUnwrap(model.store)
        let other = ItemCollection(id: "collection-other", name: "Other", itemIDs: [first.itemID], createdAt: Date())
        let doomed = ItemCollection(id: "collection-doomed", name: "HIST 210",
                                    itemIDs: [first.itemID, second.itemID], createdAt: Date().addingTimeInterval(1))
        try save(other, in: model)
        try save(doomed, in: model)
        model.refreshMarginRows()
        model.marginCollectionQuery.selectScope(tag: MarginCollectionQuery.collectionTagPrefix + doomed.id,
                                                collections: try store.loadItemCollections())
        XCTAssertEqual(Set(model.visiblePrivateMarginRows.map(\.interjection.sessionId)), [first.sessionID, second.sessionID])
        let itemsBefore = Set(try store.listItems().map(\.id))
        let marginsBefore = Set(try store.loadInterjections(sessionId: first.sessionID).map(\.id)
            + store.loadInterjections(sessionId: second.sessionID).map(\.id))
        XCTAssertEqual(marginsBefore.count, 2)

        try store.deleteItemCollection(id: doomed.id)
        let remaining = try store.loadItemCollections()
        model.marginCollectionQuery.refreshCollection(from: remaining)
        model.refreshMarginRows()

        XCTAssertEqual(remaining.map(\.id), [other.id], "only the deleted collection goes; another keeps its items")
        XCTAssertEqual(remaining.first?.itemIDs, [first.itemID])
        XCTAssertEqual(Set(try store.listItems().map(\.id)), itemsBefore, "items are untouched")
        XCTAssertEqual(Set(try store.loadInterjections(sessionId: first.sessionID).map(\.id)
            + store.loadInterjections(sessionId: second.sessionID).map(\.id)), marginsBefore, "Margins are untouched")
        XCTAssertNil(model.marginCollectionQuery.collection, "a scope on the deleted collection falls back to all items")
        XCTAssertEqual(Set(model.visiblePrivateMarginRows.map(\.interjection.sessionId)), [first.sessionID, second.sessionID],
                       "with the scope gone, every Margin is listed again")
    }
}

/// #6886: at the largest text size the "Keep these together?" tick grew with its check, from 24 pt to about 45 pt, and
/// sat against the file's name. The row is one accessibility element, so the tick and the letters are read from pixels.
@MainActor
final class KeepTogetherSheetLayoutTests: XCTestCase {
    func testAtAX5TheTickKeepsItsSizeAndStaysClearOfTheName() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite"))
        let request = AssignmentKeepTogetherState.Request(
            files: [.init(id: "a", title: "Essay 2 prompt", kind: "Word"), .init(id: "b", title: "Sunday opening", kind: "Word")],
            firstPicked: "a", assignmentID: "a", name: "Essay 2 prompt", play: nil)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: scene.screen.bounds.width, height: 2_000)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = UIHostingController(rootView: AssignmentKeepTogetherSheet(request: request)
            .environmentObject(model)
            .environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge))
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }

        let ticked = try await mounted.waitForNode("the assignment's row") { $0.label == "Essay 2 prompt, Word, assignment" }
        let other = try await mounted.waitForNode("the reading's row") { $0.label == "Sunday opening, Word" }
        let circle = try XCTUnwrap(
            columns(in: window, ticked.frame) { abs($0.r - 20) <= 8 && abs($0.g - 77) <= 8 && abs($0.b - 54) <= 8 },
            "no tick was drawn")
        XCTAssertEqual(circle.upperBound - circle.lowerBound, 24, accuracy: 1.5, "the tick is \(circle) in \(ticked.frame)")
        // Only the name's near-black letters are this dark. At least 8 pt of air from the tick to the first letter; the
        // unticked row's ring is pale, so it is measured from where the 24 pt circle ends, 16 pt into the row.
        for (row, tickEnd) in [(ticked, circle.upperBound), (other, other.frame.minX + 16 + 24)] {
            let letters = try XCTUnwrap(columns(in: window, row.frame) { max($0.r, $0.g, $0.b) < 60 }, "no name was drawn")
            XCTAssertGreaterThanOrEqual(letters.lowerBound - tickEnd, 8, "\(row.label ?? ""): letters at \(letters)")
        }
    }
}

/// #6899: more large-text leftovers on the same sheet, on Your AI and on "Where are your notes?". The symbols are hidden
/// from accessibility, so where they are drawn is read from pixels.
@MainActor
final class LargestTextLeftoverLayoutTests: XCTestCase {
    private var automation: Int32?

    override func setUp() async throws { automation = AccessibilityAutomation.enable() }
    override func tearDown() async throws { if let automation { AccessibilityAutomation.set(automation) } }

    private func mount(_ view: some View, width: CGFloat? = nil) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width ?? scene.screen.bounds.width, height: 2_000)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = UIHostingController(
            rootView: view.environment(\.sizeCategory, .accessibilityExtraExtraExtraLarge))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func model() -> Gate1AppModel {
        Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite"))
    }

    private func font(_ style: UIFont.TextStyle) -> UIFont {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(
            preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
    }

    func testAtAX5TheCollectionNameWraps() async throws {
        let request = AssignmentKeepTogetherState.Request(
            files: [.init(id: "a", title: "Essay 2 prompt", kind: "Word"), .init(id: "b", title: "Sunday opening", kind: "Word")],
            firstPicked: "a", assignmentID: "a", name: "Essay 2 prompt", play: nil)
        let mounted = try mount(AssignmentKeepTogetherSheet(request: request).environmentObject(model()))
        defer { mounted.close() }

        _ = try await mounted.waitForNode("the name field") { $0.identifier == "keepTogether.name" }
        let oneAndAHalf = font(.body).lineHeight * 1.5
        var field = CGRect.zero
        // The sheet fills the name in as it appears, so the field is waited for until it holds the name.
        try await pollUntil {
            field = mounted.nodes().first { $0.identifier == "keepTogether.name" }?.frame ?? .zero
            return field.height > oneAndAHalf
        }
        XCTAssertGreaterThan(field.height, oneAndAHalf, "the name is on one line: \(field)")
    }

    func testAtAX5EachStepLabelKeepsItsWordsWhole() async throws {
        let mounted = try mount(RoundTripStrip(stage: .copied, animates: false), width: 353)
        defer { mounted.close() }

        for label in [AIBriefJob.stepCopied, AIBriefJob.stepAsk, AIBriefJob.stepPaste] {
            let node = try await mounted.waitForNode(label) { $0.label == label }
            let longest = label.split(separator: " ").map {
                (String($0) as NSString).size(withAttributes: [.font: font(.caption1)]).width
            }.max() ?? 0
            XCTAssertGreaterThanOrEqual(node.frame.width, longest.rounded(.down), "\(label) has \(node.frame.width) pt")
        }
    }

    func testAtAX5AJobTilesSymbolStaysInItsCircle() async throws {
        let model = model()
        let mounted = try mount(NavigationStack { YourAISettingsScreen(model: model) }.environmentObject(model))
        defer { mounted.close() }

        for tile in [AIBriefJob.Tile.newShows, .crashCourse] {
            let node = try await mounted.waitForNode(tile.title) { $0.identifier == tile.identifier }
            var drawn: ClosedRange<CGFloat>?
            // The tiles rise in on a first open, so the symbol is waited for.
            try await pollUntil {
                drawn = columns(in: mounted.window, node.frame) { isEvergreen($0) }
                return drawn != nil
            }
            let symbol = try XCTUnwrap(drawn, "no symbol was drawn")
            // The 40 pt circle starts 14 pt into the tile.
            XCTAssertGreaterThanOrEqual(symbol.lowerBound, node.frame.minX + 14, "\(tile.title): \(symbol) in \(node.frame)")
            XCTAssertLessThanOrEqual(symbol.upperBound, node.frame.minX + 54, "\(tile.title): \(symbol) in \(node.frame)")
        }
    }

    func testAtAX5ANotesPlaceSymbolStaysClearOfItsWords() async throws {
        for symbol in ["point.3.connected.trianglepath.dotted", "folder", "books.vertical", "text.book.closed"] {
            let mounted = try mount(GrowNotesPlaceRowLabel(symbol: symbol, title: "Notes", caption: nil, busy: false))
            defer { mounted.close() }

            let row = try await mounted.waitForNode("the \(symbol) row") { $0.label?.contains("Notes") == true }
            let drawn = try XCTUnwrap(columns(in: mounted.window, mounted.window.bounds) { isEvergreen($0) }, "no symbol")
            // The row spans the window, and its words start 54 pt in: 14 of padding, the 26 pt column and 14 of air. The
            // row's own frame can be just its words, so the window's edge is the measure.
            XCTAssertGreaterThanOrEqual(drawn.lowerBound, 6, "\(symbol): \(drawn), words in \(row.frame)")
            XCTAssertLessThanOrEqual(drawn.upperBound, 46, "\(symbol): \(drawn), words in \(row.frame)")
        }
    }

    /// #6918: on an iPhone SE (375 pt, less the screen's 20 pt margins) "Obsidian" broke in two beside the symbol and the
    /// chevron. A row whose title word is whole is as tall as the same row titled with one letter.
    func testAtAX5OnASmallPhoneEveryNotesPlaceTitleWordStaysWhole() {
        func height(_ title: String, _ caption: String?) -> CGFloat {
            UIHostingController(
                rootView: GrowNotesPlaceRowLabel(symbol: "folder", title: title, caption: caption, busy: false)
                    .environment(\.dynamicTypeSize, .accessibility5)
            ).sizeThatFits(in: CGSize(width: 335, height: 10_000)).height
        }
        let rows: [(words: [String], caption: String?)] = [
            (["Obsidian"], GrowNotesQuestionScreen.obsidianCaption),
            (["Another", "folder"], nil),
            (["Readwise"], nil),
            (["Zotero"], nil),
        ]
        for row in rows {
            for word in row.words {
                XCTAssertEqual(height(word, row.caption), height("O", row.caption), accuracy: 1, "\(word) breaks")
            }
        }
    }
}

private func isEvergreen(_ pixel: Pixel) -> Bool {
    abs(pixel.r - 20) <= 8 && abs(pixel.g - 77) <= 8 && abs(pixel.b - 54) <= 8
}

private struct Pixel { let r, g, b: Int }

/// The first and last x, in points, of the pixels in `rect` that match.
@MainActor
private func columns(in window: UIWindow, _ rect: CGRect, matching: (Pixel) -> Bool) -> ClosedRange<CGFloat>? {
    let scale = 2
    let width = Int(rect.width) * scale, height = Int(rect.height) * scale
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let format = UIGraphicsImageRendererFormat()
    format.scale = CGFloat(scale)
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(bounds: rect, format: format).image { _ in
        _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    guard let cgImage = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    var found: ClosedRange<Int>?
    for x in 0..<width where (0..<height).contains(where: { y in
        let i = (y * width + x) * 4
        return matching(Pixel(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2])))
    }) {
        found = (found?.lowerBound ?? x)...x
    }
    return found.map { (rect.minX + CGFloat($0.lowerBound) / CGFloat(scale))...(rect.minX + CGFloat($0.upperBound + 1) / CGFloat(scale)) }
}
