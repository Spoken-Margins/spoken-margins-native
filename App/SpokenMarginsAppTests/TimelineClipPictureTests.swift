import SwiftUI
import XCTest
import UIKit
import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

/// The table and figure pictures on the Timeline (#3895): which rows get one, what is read for them, and what a row
/// without one is.
@MainActor
final class TimelineClipPictureTests: XCTestCase {
    /// A folder of this test's own, removed when it ends.
    private lazy var base: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "timeline-clips-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    private func jpeg(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private func document(floatIds: [String]) -> StructuredDocument {
        StructuredDocument(
            extraction: .init(engine: "test", version: 2, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: "Group | Mean", segments: [], markers: [],
            floats: floatIds.map {
                .init(id: $0, kind: .table, label: "Table 1", pageIndex: 0,
                      bounds: PDFNormalizedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2),
                      captionSegmentId: nil, textSegmentId: "s1")
            })
    }

    /// A Timeline row of a table whose segment names `floatId`.
    private func tableRow(floatId: String?) throws -> TimelineRailEntry {
        let text = "Group | Mean"
        var document = document(floatIds: floatId.map { [$0] } ?? [])
        document.text = text
        document.segments = [.init(id: "s1", role: .table, range: .init(start: 0, length: text.count), pageIndex: 0, floatId: floatId)]
        let content = TimelineSourceContent(text: text, document: document)
        let entry = try XCTUnwrap(content.entries.first)
        return TimelineRailEntry(id: entry.id, position: 0, rank: 0, provenance: .source, title: "Table 1",
                                 detail: text, action: .sourceText(entry))
    }

    private func source(clips: [String: Data], floatIds: [String], itemId: String = "item-1") throws -> TimelineClipSource {
        let store = PDFClipStore(directory: base.appending(path: "PDFClips", directoryHint: .isDirectory))
        try store.replaceClips(clips, forItem: itemId, document: document(floatIds: floatIds))
        return TimelineClipSource(store: store, itemId: itemId, available: store.available(forItem: itemId))
    }

    func testARowGetsAPictureOnlyWhenItsFloatHasOneSaved() throws {
        let clips = try source(clips: ["float-p1-1": jpeg(width: 300, height: 100)], floatIds: ["float-p1-1", "float-p1-2"])

        let withClip = try XCTUnwrap(TimelineRowClip(entry: tableRow(floatId: "float-p1-1"), in: clips))
        XCTAssertEqual(withClip.floatId, "float-p1-1")
        XCTAssertEqual(withClip.spokenLabel, "Table 1, clip of the table, page 1")

        XCTAssertNil(TimelineRowClip(entry: try tableRow(floatId: "float-p1-2"), in: clips), "located, but no picture was cut")
        XCTAssertNil(TimelineRowClip(entry: try tableRow(floatId: nil), in: clips), "no float: the row is its text, as it was")
        XCTAssertNil(TimelineRowClip(entry: try tableRow(floatId: "float-p1-1"), in: .none), "an item with no clips")
    }

    func testTheRowPictureAndTheViewerReadTheSavedFileAndNeverMoreThanTheirSize() async throws {
        let clips = try source(clips: ["float-p1-1": jpeg(width: 1_400, height: 700)], floatIds: ["float-p1-1"])

        let rowImage = await clips.rowImage(forFloat: "float-p1-1")
        let row = try XCTUnwrap(rowImage)
        XCTAssertLessThanOrEqual(max(row.size.width * row.scale, row.size.height * row.scale), 900, "a row decodes no more than it draws")
        XCTAssertEqual(row.size.width / row.size.height, 2, accuracy: 0.05, "the shape is kept")

        let fullImage = await clips.fullImage(forFloat: "float-p1-1")
        let full = try XCTUnwrap(fullImage)
        XCTAssertGreaterThan(max(full.size.width * full.scale, full.size.height * full.scale), 900, "the viewer has the saved size")
    }

    func testAMissingPictureIsNilNotAnError() async throws {
        let clips = try source(clips: ["float-p1-1": jpeg(width: 100, height: 100)], floatIds: ["float-p1-1"])
        let gone = await clips.rowImage(forFloat: "float-p9-9")
        XCTAssertNil(gone)
        let none = await TimelineClipSource.none.rowImage(forFloat: "float-p1-1")
        XCTAssertNil(none)

        // The file removed after the Timeline listed it (a delete, a re-import): the viewer says so, the row shows text.
        try clips.store?.removeClips(forItem: "item-1")
        let removed = await clips.fullImage(forFloat: "float-p1-1")
        XCTAssertNil(removed)
    }

    func testTheViewerSelectionNamesTheRowsOwnWords() throws {
        let clips = try source(clips: ["float-p1-1": jpeg(width: 100, height: 100)], floatIds: ["float-p1-1"])
        let row = try tableRow(floatId: "float-p1-1")
        guard case .sourceText(let entry) = row.action else { return XCTFail("a source text row") }
        let selection = try XCTUnwrap(TimelineClipSelection(entry: entry, source: clips))
        XCTAssertEqual(selection.id, clips.pictureKey(forFloat: "float-p1-1"))
        XCTAssertEqual(selection.title, "Table 1")
        XCTAssertEqual(selection.spokenLabel, "Table 1, clip of the table, page 1")

        guard case .sourceText(let plain) = try tableRow(floatId: nil).action else { return XCTFail("a source text row") }
        XCTAssertNil(TimelineClipSelection(entry: plain, source: clips), "no float, no picture")
        XCTAssertNil(TimelineClipSelection(entry: entry, source: .none), "a source that has no such picture")
    }

    /// Clip ids come from page and position, so two PDFs both have a `float-p1-1`. A picture is the item's, the
    /// folder's version and the float, never the float alone (the audit of #4599).
    func testTwoItemsWithTheSameFloatIdAreTwoPictures() async throws {
        let a = try source(clips: ["float-p1-1": jpeg(width: 400, height: 100)], floatIds: ["float-p1-1"], itemId: "paper-a")
        let b = try source(clips: ["float-p1-1": jpeg(width: 100, height: 400)], floatIds: ["float-p1-1"], itemId: "paper-b")

        XCTAssertNotEqual(a.pictureKey(forFloat: "float-p1-1"), b.pictureKey(forFloat: "float-p1-1"))
        let row = try tableRow(floatId: "float-p1-1")
        let rowA = try XCTUnwrap(TimelineRowClip(entry: row, in: a))
        let rowB = try XCTUnwrap(TimelineRowClip(entry: row, in: b))
        XCTAssertNotEqual(rowA, rowB, "the same row against another item's source is another row, so it redraws")
        XCTAssertNotEqual(rowA.key, rowB.key, "and its picture reloads")

        let pictureA = await rowA.source.rowImage(forFloat: rowA.floatId)
        let pictureB = await rowB.source.rowImage(forFloat: rowB.floatId)
        XCTAssertGreaterThan(try XCTUnwrap(pictureA).size.width, try XCTUnwrap(pictureA).size.height, "A is wide")
        XCTAssertGreaterThan(try XCTUnwrap(pictureB).size.height, try XCTUnwrap(pictureB).size.width, "B is tall")

        // Opened from A, the viewer stays A's even after the Timeline moves to B.
        guard case .sourceText(let entry) = row.action else { return XCTFail("a source text row") }
        let selection = try XCTUnwrap(TimelineClipSelection(entry: entry, source: a))
        XCTAssertEqual(selection.source.itemId, "paper-a")
        XCTAssertNotEqual(selection, TimelineClipSelection(entry: entry, source: b))
    }

    /// The row's picture comes once the row is drawn (#6255). Its `.task` used to hang on a `Group` whose only child was
    /// the hidden picture, so it never ran and no Timeline row ever showed its table or figure. The row's card reads it now.
    ///
    /// Drawn means on screen (#6988): the rail builds its rows far below too, and one the listener hasn't reached reads
    /// nothing. Once read, the picture stays, so the row comes back at the height it had.
    func testARowReadsItsPictureOnceItIsOnScreenAndKeepsIt() async throws {
        let floats = ["float-p1-1", "float-p1-2"]
        let clips = try source(clips: ["float-p1-1": jpeg(width: 300, height: 100), "float-p1-2": jpeg(width: 900, height: 700)], floatIds: floats)
        let entries = try floats.map { try tableRow(floatId: $0) }
        let rowClips = try entries.map { try XCTUnwrap(TimelineRowClip(entry: $0, in: clips)) }
        let near = Heights(), far = Heights()
        let controller = try mount(ScrollView {
            VStack(spacing: 0) {
                TimelineRailRow(entry: entries[0], isCurrent: false, isFirst: true, isLast: false, clip: rowClips[0], action: {})
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { near.all.append($0) }
                Color.clear.frame(height: 3_000)
                TimelineRailRow(entry: entries[1], isCurrent: false, isFirst: false, isLast: true, clip: rowClips[1], action: {})
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { far.all.append($0) }
            }
        })
        try await pollUntil { near.grew(by: 40) }
        XCTAssertTrue(near.grew(by: 40), "the 300 × 100 table is drawn in its row, under the label: \(near.all)")
        // Read after the near row's, had it been asked for: both are started by the same first layout.
        _ = await clips.rowImage(forFloat: "float-p1-2")
        controller.view.layoutIfNeeded()
        XCTAssertFalse(far.grew(by: 40), "a row the listener hasn't reached reads nothing: \(far.all)")

        let scroll = try XCTUnwrap(Self.scrollView(in: controller.view))
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        try await pollUntil { far.grew(by: 40) }
        XCTAssertTrue(far.grew(by: 40), "the far row reads its picture once it is on screen: \(far.all)")
        let withPicture = far.all.count

        let offset = scroll.contentOffset
        for _ in 0..<2 {
            scroll.setContentOffset(.zero, animated: false)
            controller.view.layoutIfNeeded()
            _ = await clips.rowImage(forFloat: "float-p1-2")
            scroll.setContentOffset(offset, animated: false)
            controller.view.layoutIfNeeded()
            _ = await clips.rowImage(forFloat: "float-p1-2")
        }
        XCTAssertEqual(far.all.count, withPicture, "the row keeps its height when it leaves and comes back: \(far.all)")
    }

    /// A page's picture is fetched only once the listener has reached it on the Timeline, never for a row built far below
    /// (the maintainer's call, 2026-11-17, #4411; the rail builds every row since #6988).
    func testAPagesPictureIsFetchedOnlyOnceItIsOnScreen() async throws {
        let picture = jpeg(width: 300, height: 100)
        let asked = Asked()
        let loader = SourcePictureLoader(diskDirectory: base.appending(path: "Pictures", directoryHint: .isDirectory)) { url in
            asked.add(url.lastPathComponent)
            return picture
        }
        let near = try XCTUnwrap(URL(string: "https://example.com/near.jpg")), far = try XCTUnwrap(URL(string: "https://example.com/far.jpg"))
        let controller = try mount(ScrollView {
            VStack(spacing: 0) {
                SourcePictureView(url: near, accessibilityText: "Near", waitsForScreen: true, loader: loader)
                Color.clear.frame(height: 3_000)
                SourcePictureView(url: far, accessibilityText: "Far", waitsForScreen: true, loader: loader)
            }
        })
        try await pollUntil { asked.names.contains("near.jpg") }
        XCTAssertEqual(asked.names, ["near.jpg"], "the picture on screen, and no other")

        let scroll = try XCTUnwrap(Self.scrollView(in: controller.view))
        try await pollUntil { scroll.contentSize.height > 3_000 }
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        try await pollUntil { asked.names.contains("far.jpg") }
        XCTAssertEqual(asked.names, ["near.jpg", "far.jpg"], "reached, the far picture is fetched")
    }

    @MainActor
    private final class Heights {
        var all: [CGFloat] = []
        func grew(by points: CGFloat) -> Bool { (all.last ?? 0) > (all.first ?? 0) + points }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        func add(_ name: String) { lock.withLock { asked.append(name) } }
        var names: [String] { lock.withLock { asked } }
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    private func mount<Content: View>(_ row: Content) throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let controller = UIHostingController(rootView: row)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        return controller
    }
}
