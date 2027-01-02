import Foundation
import SessionKitEPUB
import XCTest
import ZIPFoundation

/// What an imported book's text and segment names are, exactly. Margins are anchored to character places in this
/// text and prepared audio names these segments, so a change to the blank line between paragraphs, to a segment's
/// name or to its byte range moves every Margin and strands every prepared chapter of a book imported again.
/// No test pinned them: joining paragraphs with one line break instead of a blank line, or numbering the first spine
/// item 0 instead of 1, passed the whole suite.
final class EPUBTextAndSegmentIdentityTests: XCTestCase {
    func testTwoChaptersJoinWithABlankLineAndEachSegmentNamesItsSpineItemAndBytes() throws {
        let url = try makeEPUB(entries: [
            "mimetype": "application/epub+zip",
            "META-INF/container.xml": """
            <?xml version="1.0"?><container><rootfiles><rootfile full-path="OPS/package.opf"/></rootfiles></container>
            """,
            "OPS/package.opf": """
            <?xml version="1.0"?><package><metadata><title>Two Chapters</title><language>en</language></metadata><manifest><item id="one" href="one.xhtml" media-type="application/xhtml+xml"/><item id="two" href="two.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="one"/><itemref idref="two"/></spine></package>
            """,
            "OPS/one.xhtml": """
            <?xml version="1.0"?><html><body><h1>Café</h1><p>First paragraph.</p></body></html>
            """,
            "OPS/two.xhtml": """
            <?xml version="1.0"?><html><body><p>Second chapter.</p></body></html>
            """,
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try EPUBParser().parse(url: url, itemId: "book", sourceDocumentId: "source")

        XCTAssertEqual(result.text, "Café\n\nFirst paragraph.\n\nSecond chapter.")
        let segments = result.package.segments
        XCTAssertEqual(segments.map(\.id), ["spine-0001-segment-0001", "spine-0001-segment-0002", "spine-0002-segment-0001"])
        XCTAssertEqual(segments.map(\.locator.segmentId), segments.map(\.id))
        XCTAssertEqual(segments.map(\.locator.spineItemId), ["one", "one", "two"])
        // Each segment's byte range cuts its own words out of the book's text.
        let bytes = Array(result.text.utf8)
        for segment in segments {
            let slice = bytes[segment.locator.utf8Start..<segment.locator.utf8End]
            XCTAssertEqual(String(decoding: slice, as: UTF8.self), segment.text, segment.id)
        }
        XCTAssertEqual(segments.map(\.locator.utf8Start), [0, 7, 25])
    }

    private func makeEPUB(entries: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "epub-identity-\(UUID().uuidString).epub")
        let archive = try Archive(url: url, accessMode: .create)
        for path in entries.keys.sorted() {
            let data = Data(entries[path]!.utf8)
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count),
                compressionMethod: path == "mimetype" ? .none : .deflate
            ) { position, size in
                let start = Int(position)
                guard start < data.count else { return Data() }
                return data.subdata(in: start..<min(data.count, start + size))
            }
        }
        return url
    }
}
