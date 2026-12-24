import Foundation
import SessionKit
import UniformTypeIdentifiers
import XCTest

/// The share extension's own routing (#6531), compiled into this test target from `App/ShareRouting`, driven with real
/// item providers and real files. A read-only folder stands in for a full phone.
final class ShareSheetRoutingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareSheetRoutingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for folder in [root.appendingPathComponent("destination"), root.appendingPathComponent("full")] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: A file whose copy fails

    func testPDFCopiedIntoTheDestination() throws {
        let destination = try folder("destination")
        let result = try route([try fileProvider("paper.pdf", contents: Self.pdfBytes)], into: destination)

        guard case .success(.localPDF(let address, let sourceAddress)) = result else { return XCTFail("expected a copied PDF, got \(result)") }
        let copied = try XCTUnwrap(URL(string: address))
        XCTAssertTrue(copied.path.hasPrefix(destination.path), "copied outside the destination: \(copied.path)")
        XCTAssertEqual(try Data(contentsOf: copied), Self.pdfBytes)
        XCTAssertNil(sourceAddress, "a file from Files has no page address")
    }

    /// A folder that refuses the copy: the share says the PDF couldn't be copied (#6562), never "Sent PDF" nor the
    /// generic "could not read this share", and writes nothing.
    func testPDFThatCannotBeCopiedIsNotSent() throws {
        let full = try readOnlyFolder("full")
        let result = try route([try fileProvider("paper.pdf", contents: Self.pdfBytes)], into: full)

        assertCopyFailed(result, kind: .pdf)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: full.path), [])
    }

    /// Safari's PDF viewer shares the PDF and its address. When the copy fails, the address goes instead (#271).
    func testPDFThatCannotBeCopiedFallsBackToItsLink() throws {
        let full = try readOnlyFolder("full")
        let result = try route([
            try fileProvider("paper.pdf", contents: Self.pdfBytes),
            linkProvider("https://example.com/paper.pdf")
        ], into: full)

        guard case .success(.remotePDF(let link)) = result else { return XCTFail("expected the PDF's link, got \(result)") }
        XCTAssertEqual(link.url.absoluteString, "https://example.com/paper.pdf")
    }

    // MARK: An audiobook whose copy fails

    func testAudiobookCopiedIntoTheDestination() throws {
        let destination = try folder("destination")
        let result = try route([try fileProvider("Book.m4b", contents: Data(repeating: 7, count: 4_096))], into: destination)

        guard case .success(.audioFile(let name)) = result else { return XCTFail("expected the audiobook, got \(result)") }
        XCTAssertEqual(name, "Book.m4b")
        XCTAssertTrue(files(under: destination).contains { $0.lastPathComponent == "Book.m4b" })
    }

    /// An `.m4b` that can't be copied is not reported as sent, the card says why (#6562), and no part of it is left
    /// behind.
    func testAudiobookThatCannotBeCopiedIsNotSent() throws {
        let full = try readOnlyFolder("full")
        let result = try route([try fileProvider("Book.m4b", contents: Data(repeating: 7, count: 4_096))], into: full)

        assertCopyFailed(result, kind: .audio)
        XCTAssertEqual(files(under: full), [])
    }

    // MARK: A text file

    /// A full phone: the sharing app can't hand the file over, and the card says so, not "could not read this share".
    func testTextFileTheSharingAppCouldNotHandOverForAFullDisk() throws {
        let provider = NSItemProvider()
        provider.suggestedName = "Notes.txt"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(nil, false, NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOSPC.rawValue)))
            return nil
        }
        let result = try route([provider], into: try folder("destination"))

        guard case .failure(let error) = result else { return XCTFail("expected nothing sent, got \(result)") }
        XCTAssertEqual(error as? ShareAttemptFailure,
                       ShareAttemptFailure(kind: .textFile, reason: .noSpace, fileName: "Notes.txt"))
    }

    func testEmptyTextFileSaysItIsEmpty() throws {
        let result = try route([try fileProvider("Notes.txt", contents: Data(" \n".utf8))], into: try folder("destination"))

        guard case .failure(let error) = result else { return XCTFail("expected nothing sent, got \(result)") }
        XCTAssertEqual(error as? TranscriptImportMessage, TranscriptImportMessage(.empty, fileName: "Notes.txt"))
    }

    func testTextFileHandoffThatCannotBeWrittenNamesTheFile() {
        let payload = ShareSheetRouting.BrowserTextSharePayload(
            id: "a", captureMode: "plain_text_file", contentFormat: "plain_text",
            source: .init(url: "shared-file://share-sheet/My%20notes.txt", title: "My notes"), text: "hello")

        let failure = ShareSheetRouting.textHandoffFailure(CocoaError(.fileWriteOutOfSpace), payload: payload)

        XCTAssertEqual(failure as? ShareAttemptFailure,
                       ShareAttemptFailure(kind: .textFile, reason: .noSpace, fileName: "My notes.txt"))
    }

    // MARK: Links

    func testHTTPSLinkIsSent() throws {
        let result = try route([linkProvider("https://example.com/story")], into: try folder("destination"))

        assertLink(result, "https://example.com/story", safari: nil)
    }

    /// The app fetches only https: an http link is handed off as its https address (#6533), with the page as shared.
    func testHTTPLinkIsSentAsHTTPS() throws {
        let result = try route([linkProvider("http://example.com/story")], into: try folder("destination"))

        assertLink(result, "https://example.com/story", safari: "http://example.com/story")
    }

    func testFeedLinkIsSentAsHTTPS() throws {
        let result = try route([linkProvider("feed://example.com/show.rss")], into: try folder("destination"))

        assertLink(result, "https://example.com/show.rss", safari: nil)
    }

    func testALoneHTTPLinkSharedAsTextIsSentAsHTTPS() throws {
        let result = try route([textProvider("http://example.com/story")], into: try folder("destination"))

        assertLink(result, "https://example.com/story", safari: "http://example.com/story")
    }

    /// A feed link in text must be alone, and two links are the listener's own words: neither is cut down to one link.
    func testAFeedLinkInANoteAndTwoLinksStayText() throws {
        for shared in ["Listen: feed://example.com/f.rss", "http://a.co/x http://b.co/y"] {
            let result = try route([textProvider(shared)], into: try folder("destination"))

            guard case .success(.sharedText(let payload)) = result else { return XCTFail("expected text for \(shared), got \(result)") }
            XCTAssertEqual(payload.text, shared)
        }
    }

    func testALinkWithNoSpaceAfterAShortLabelIsStillALink() throws {
        for address in ["https://example.com/episode/12", "https://example.com/http-basics"] {
            let result = try route([textProvider("Listen:" + address)], into: try folder("destination"))

            assertLink(result, address, safari: nil)
        }
    }

    func testAnHTTPPDFLinkIsSentAsHTTPS() throws {
        let result = try route([linkProvider("http://example.com/paper.pdf")], into: try folder("destination"))

        guard case .success(.remotePDF(let link)) = result else { return XCTFail("expected the PDF's link, got \(result)") }
        XCTAssertEqual(link.url.absoluteString, "https://example.com/paper.pdf")
    }

    // MARK: A page with no text (#6756)

    func testAnEmptyHTTPPageSaysSoAndItsLinkIsNotFetched() throws {
        let page = pageProvider(["title": "Blank", "url": "http://127.0.0.1:59999/", "text": ""])
        let result = try route([page, linkProvider("http://127.0.0.1:59999/")], into: try folder("destination"))

        assertEmptyPage(result)
    }

    func testABlankTabSaysSo() throws {
        let result = try route([pageProvider(["title": "", "url": "about:blank", "text": ""])], into: try folder("destination"))

        assertEmptyPage(result)
    }

    func testAnEmptyHTTPSPageIsSentAsItsLink() throws {
        let page = pageProvider(["title": "Blank", "url": "https://example.com/blank", "text": ""])
        let result = try route([page], into: try folder("destination"))

        assertLink(result, "https://example.com/blank", safari: nil)
    }

    func testAnHTTPPageWithTextIsStillItsText() throws {
        let page = pageProvider(["title": "Story", "url": "http://example.com/story", "text": "Some words to hear."])
        let result = try route([page], into: try folder("destination"))

        guard case .success(.browserText(let payload)) = result else { return XCTFail("expected the page, got \(result)") }
        XCTAssertEqual(payload.text, "Some words to hear.")
    }

    /// Safari's results never arrived (#5338): that isn't an empty page, so the link beside them is made secure.
    func testAPageWithNoResultsFallsBackToItsLink() throws {
        let broken = NSItemProvider(item: ["other": "thing"] as NSDictionary, typeIdentifier: UTType.propertyList.identifier)
        let result = try route([broken, linkProvider("http://example.com/story")], into: try folder("destination"))

        assertLink(result, "https://example.com/story", safari: "http://example.com/story")
    }

    func testAnHTTPPDFPageWhoseBytesDidNotComeIsSentAsItsLink() throws {
        let page = pageProvider(["url": "http://example.com/paper.pdf", "isPDFDocument": true])
        let result = try route([page], into: try folder("destination"))

        guard case .success(.remotePDF(let link)) = result else { return XCTFail("expected the PDF's link, got \(result)") }
        XCTAssertEqual(link.url.absoluteString, "https://example.com/paper.pdf")
    }

    private func textProvider(_ text: String) -> NSItemProvider {
        NSItemProvider(item: text as NSString, typeIdentifier: UTType.plainText.identifier)
    }

    private func pageProvider(_ results: [String: Any]) -> NSItemProvider {
        NSItemProvider(item: [NSExtensionJavaScriptPreprocessingResultsKey: results] as NSDictionary,
                       typeIdentifier: UTType.propertyList.identifier)
    }

    private func assertLink(
        _ result: Result<ShareSheetRouting.SharedImport, Error>, _ address: String, safari: String?, line: UInt = #line
    ) {
        guard case .success(.sourceLink(let link)) = result else { return XCTFail("expected the link, got \(result)", line: line) }
        XCTAssertEqual(link.url.absoluteString, address, line: line)
        XCTAssertEqual(link.safariAddress, safari, line: line)
    }

    private func assertEmptyPage(_ result: Result<ShareSheetRouting.SharedImport, Error>, line: UInt = #line) {
        guard case .failure(let error) = result else { return XCTFail("expected a refusal, got \(result)", line: line) }
        XCTAssertEqual(error.localizedDescription, PageNothingToHear.shareCard, line: line)
    }

    // MARK: Helpers

    private static let pdfBytes = Data("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n".utf8)

    private func route(_ providers: [NSItemProvider], into destination: URL) throws -> Result<ShareSheetRouting.SharedImport, Error> {
        let routing = ShareSheetRouting(destination: .folder(destination))
        let finished = expectation(description: "share routed")
        let box = ResultBox()
        routing.route(providers) { result in
            box.set(result)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 30)
        return try XCTUnwrap(box.result)
    }

    private func assertCopyFailed(
        _ result: Result<ShareSheetRouting.SharedImport, Error>, kind: ShareAttemptFailure.Kind, line: UInt = #line
    ) {
        guard case .failure(let error) = result else { return XCTFail("expected nothing sent, got \(result)", line: line) }
        guard let failure = error as? ShareAttemptFailure else {
            return XCTFail("expected the failed-copy sentence, got \(error)", line: line)
        }
        XCTAssertEqual(failure.kind, kind, line: line)
        XCTAssertEqual(failure.reason, .copyFailed, line: line)
    }

    private func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A folder nothing can be written into, standing in for a full phone.
    private func readOnlyFolder(_ name: String) throws -> URL {
        let url = try folder(name)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
        let probe = url.appendingPathComponent("probe")
        XCTAssertFalse(FileManager.default.createFile(atPath: probe.path, contents: Data()), "the read-only folder took a write")
        return url
    }

    /// A file shared from Files or Mail: the provider offers the file under its type, with its name. Files sets the name;
    /// `NSItemProvider(contentsOf:)` alone names an `.m4b` "protected MPEG-4 audio", so the test sets it the same way.
    private func fileProvider(_ name: String, contents: Data) throws -> NSItemProvider {
        let source = try folder("source-\(UUID().uuidString)").appendingPathComponent(name)
        try contents.write(to: source)
        let provider = try XCTUnwrap(NSItemProvider(contentsOf: source))
        provider.suggestedName = name
        return provider
    }

    /// A link shared as `public.url` alone.
    private func linkProvider(_ address: String) -> NSItemProvider {
        NSItemProvider(item: URL(string: address)! as NSURL, typeIdentifier: UTType.url.identifier)
    }

    private func files(under folder: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<ShareSheetRouting.SharedImport, Error>?

    func set(_ result: Result<ShareSheetRouting.SharedImport, Error>) {
        lock.lock(); defer { lock.unlock() }
        if stored == nil { stored = result }
    }

    var result: Result<ShareSheetRouting.SharedImport, Error>? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}
