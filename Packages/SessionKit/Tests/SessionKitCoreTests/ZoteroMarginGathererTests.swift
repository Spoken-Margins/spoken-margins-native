import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
@testable import SessionKitFeeds

/// #4342: which Margins become notes, read from a real SQLite Library (the Design's Margin table).
final class ZoteroMarginGathererTests: XCTestCase {
    func testMarginTable() throws {
        let f = try ZoteroLibraryFixture()
        try f.addPDF(id: "pdf", title: "Gut feelings", doi: "10.1038/s41593-019-0001")
        try f.addMargin(itemId: "pdf", id: "written", words: " Ask Lena. ")
        try f.addMargin(itemId: "pdf", id: "empty-written", words: "  \n ")
        try f.addMargin(itemId: "pdf", id: "empty-transcript", words: "", kind: .audio)
        try f.addMargin(itemId: "pdf", id: "pending-transcript", words: nil, kind: .audio)
        try f.addMargin(itemId: "pdf", id: "spoken", words: "Spoken words.", kind: .audio)
        try f.addMargin(itemId: "pdf", id: "long", words: String(repeating: "x", count: 60_000))
        try f.addMargin(itemId: "pdf", id: "markup", words: "a < b & c\nd")
        try f.addMargin(itemId: "pdf", id: "deleted", words: "Gone before sending.", status: "deleted")
        try f.addMargin(itemId: "pdf", id: "reply", words: "My reply to Ana.",
                        replyTo: MarginReplyLink(conversationId: "c", parentPackageDigest: "d", parentPackageScopedId: "margin-001"))
        // A friend's Margin lives in an imported layer, never in the listener's sessions.
        try f.store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
            id: "ana", itemId: "pdf", packageDigest: "d-ana", packageId: "p-ana",
            itemIdentity: SharedItemIdentity(itemType: .pdf, title: "Gut feelings"),
            displayLabel: "Ana", importedAt: f.created, isEnabled: true))
        try f.store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: "friend", layerId: "ana", packageScopedId: "margin-001", createdAt: f.created,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000),
            approvedTranscript: "Ana's words", resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 0)))
        // A deleted item's Margins.
        var gone = try f.addPDF(id: "deleted-item", doi: "10.1000/deleted")
        try f.addMargin(itemId: "deleted-item", id: "on-deleted", words: "On a deleted item.")
        gone.deletedAt = f.created
        try f.store.saveItem(gone)
        // A non-PDF article: not a paper. A doi.org link item: a paper.
        try f.addArticle(id: "article")
        try f.addMargin(itemId: "article", id: "on-article", words: "On an essay.")
        try f.addArticle(id: "abstract", title: "Abstract item", link: "https://doi.org/10.1016/J.NEURON.2021.03.012")
        try f.addMargin(itemId: "abstract", id: "on-abstract", words: "On an abstract.")
        // A pre-#206 PDF: DOI from its stored pages 1–2. An arXiv-only PDF. A PDF with no identifier.
        try f.addPDF(id: "pre206", bibliography: false,
                     document: ZoteroLibraryFixture.document(pageOne: "A title\ndoi:10.5555/pre206.", pageTwo: "Body text."))
        try f.addMargin(itemId: "pre206", id: "on-pre206", words: "Old import.")
        try f.addPDF(id: "arxiv", arxiv: "2011.01808")
        try f.addMargin(itemId: "arxiv", id: "on-arxiv", words: "Workflow.")
        try f.addPDF(id: "lecture", title: "Week 6 lecture", bibliography: false)
        try f.addMargin(itemId: "lecture", id: "on-lecture", words: "Lecture note.")

        let gathering = try f.gather()
        let keys = Set(gathering.margins.map(\.key))
        XCTAssertEqual(keys, Set([
            "session-pdf:written", "session-pdf:spoken", "session-pdf:long", "session-pdf:markup", "session-pdf:reply",
            "session-abstract:on-abstract", "session-pre206:on-pre206", "session-arxiv:on-arxiv", "session-lecture:on-lecture",
        ]))
        XCTAssertEqual(gathering.margins.first { $0.key == "session-pdf:written" }?.words, "Ask Lena.")
        XCTAssertEqual(gathering.margins.first { $0.key == "session-pdf:written" }?.passage,
                       "The vagus route is the strongest evidence here.")
        XCTAssertEqual(gathering.margins.first { $0.key == "session-pdf:written" }?.isWritten, true)
        XCTAssertEqual(gathering.margins.first { $0.key == "session-pdf:spoken" }?.isWritten, false)
        XCTAssertEqual(gathering.papers["pdf"]?.doi, "10.1038/s41593-019-0001")
        XCTAssertEqual(gathering.papers["abstract"]?.doi, "10.1016/j.neuron.2021.03.012")
        XCTAssertEqual(gathering.papers["abstract"]?.isPDF, false)
        XCTAssertEqual(gathering.papers["pre206"]?.doi, "10.5555/pre206")
        XCTAssertEqual(gathering.papers["arxiv"]?.arxivId, "2011.01808")
        XCTAssertNil(gathering.papers["arxiv"]?.doi)
        XCTAssertEqual(gathering.papers["lecture"]?.hasIdentifier, false)
        XCTAssertEqual(gathering.papers["lecture"]?.isPDF, true)
        XCTAssertNil(gathering.papers["article"])
        XCTAssertNil(gathering.papers["deleted-item"])
        XCTAssertEqual(gathering.papers["pdf"]?.authors, ["John F. Cryan", "Ted Dinan"])
    }

    /// #5603: a paper the listener marked as someone else's ("Their paper") never goes to Zotero.
    func testAPaperMarkedAsSomeoneElsesIsLeftOut() throws {
        let f = try ZoteroLibraryFixture()
        var paper = try f.addPDF(id: "pdf", title: "Gut feelings", doi: "10.1038/s41593-019-0001")
        try f.addMargin(itemId: "pdf", id: "written", words: "Ask Lena.")
        XCTAssertEqual(try f.gather().margins.map(\.key), ["session-pdf:written"])
        paper.feedbackPaper = true
        try f.store.saveItem(paper)
        XCTAssertEqual(try f.gather().margins.map(\.key), [])
    }

    func testPageComesFromTheDocument() throws {
        let f = try ZoteroLibraryFixture()
        let pageOne = "Gut feelings\ndoi:10.5555/paged"
        let pageTwo = "The mouse result on page two."
        try f.addPDF(id: "paged", doi: "10.5555/paged", document: ZoteroLibraryFixture.document(pageOne: pageOne, pageTwo: pageTwo))
        try f.addMargin(itemId: "paged", id: "p2", words: "On page two.", startChar: pageOne.count + 5)
        XCTAssertEqual(try f.gather().margins.first?.page, 2)
    }

    func testArXivIdTable() {
        let rows: [(String?, String?)] = [
            ("2011.01808", "2011.01808"), ("arXiv:2011.01808v3", "2011.01808"), ("ARXIV: 2011.01808", "2011.01808"),
            ("https://arxiv.org/abs/2011.01808v1", "2011.01808"), ("hep-th/9901001", "hep-th/9901001"),
            ("math.GT/0309136", "math.gt/0309136"), ("", nil), (nil, nil), ("2011.018", nil), ("10.48550/arXiv.2011.01808", nil),
        ]
        for (raw, expected) in rows { XCTAssertEqual(ZoteroMarginGatherer.normalizedArXivId(raw), expected, raw ?? "nil") }
    }

    /// The Design's long-source budget: 1,000 Margins on 100 papers gathered in under 2 s on the host.
    func testGatheringAThousandMarginsIsQuick() throws {
        let f = try ZoteroLibraryFixture()
        for paper in 0..<100 {
            try f.addPDF(id: "p\(paper)", doi: "10.5555/long.\(paper)")
            for margin in 0..<10 { try f.addMargin(itemId: "p\(paper)", id: "m\(margin)", words: "Margin \(margin) on \(paper).") }
        }
        let started = Date()
        let gathering = try f.gather()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(gathering.margins.count, 1_000)
        XCTAssertEqual(gathering.papers.count, 100)
        XCTAssertLessThan(elapsed, 2, "gathering took \(elapsed) s")
    }
}
