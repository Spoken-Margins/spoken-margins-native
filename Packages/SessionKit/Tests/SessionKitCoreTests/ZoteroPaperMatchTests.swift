import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// #4342: matching a paper to its entry in My Library (the Design's DOI table), through the index built from the fake.
final class ZoteroPaperMatchTests: XCTestCase {
    private func index(_ server: FakeZoteroServer) async throws -> ZoteroLibraryIndex {
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        return try await ZoteroPaperMatch.refresh(nil, api: api).index
    }

    private func match(paperDOI: String?, arxiv: String? = nil, library: (FakeZoteroServer) -> Void) async throws -> ZoteroMatchResult {
        let server = FakeZoteroServer()
        library(server)
        return ZoteroPaperMatch.match(doi: paperDOI, arxivId: arxiv, in: try await index(server))
    }

    func testDOITable() async throws {
        let doi = "10.1038/s41593-019-0001"
        let singleRows: [(String, (FakeZoteroServer) -> Void)] = [
            ("another case", { $0.addPaper(doi: "10.1038/S41593-019-0001") }),
            ("https://doi.org/", { $0.addPaper(doi: "https://doi.org/10.1038/s41593-019-0001") }),
            ("https://www.doi.org/", { $0.addPaper(doi: "https://www.doi.org/10.1038/s41593-019-0001") }),
            ("http://dx.doi.org/", { $0.addPaper(doi: "http://dx.doi.org/10.1038/s41593-019-0001") }),
            ("doi:", { $0.addPaper(doi: "doi:10.1038/s41593-019-0001") }),
            ("urn:doi:", { $0.addPaper(doi: "urn:doi:10.1038/s41593-019-0001") }),
            ("percent-encoded", { $0.addPaper(doi: "https://doi.org/10.1038%2Fs41593-019-0001") }),
            ("spaces", { $0.addPaper(doi: "  10.1038/s41593-019-0001 ") }),
            ("trailing period", { $0.addPaper(doi: "10.1038/s41593-019-0001.") }),
            ("only in Extra", { $0.addPaper(doi: nil, extra: "tex.key: x\nDOI: 10.1038/s41593-019-0001\nPMID: 1") }),
            ("empty DOI field, Extra has it", { $0.addPaper(doi: "", extra: "doi:10.1038/S41593-019-0001") }),
        ]
        for (name, library) in singleRows {
            let result = try await match(paperDOI: doi, library: library)
            guard case .single = result else { return XCTFail("\(name): \(result)") }
        }
        let sici = "10.1002/(SICI)1097-4571(199806)49:8<693::AID-ASI4>3.0.CO;2-0"
        let siciResult = try await match(paperDOI: sici.lowercased()) { $0.addPaper(doi: sici) }
        guard case .single = siciResult else { return XCTFail("SICI: \(siciResult)") }

        let several = try await match(paperDOI: doi) { server in
            server.addPaper(doi: doi, title: "Gut feelings")
            server.addPaper(doi: "https://doi.org/" + doi.uppercased(), title: "Gut feelings (copy)")
        }
        XCTAssertEqual(several, .several(2))

        let noneRows: [(String, (FakeZoteroServer) -> Void)] = [
            ("same title, another DOI", { $0.addPaper(doi: "10.1038/other", title: "Paper pdf") }),
            ("same title, no DOI", { $0.addPaper(doi: nil, title: "Paper pdf") }),
            ("the DOI only in the full text", { $0.addPaper(doi: nil, title: "Review", abstract: "As shown in 10.1038/s41593-019-0001, …") }),
            ("a note holding the DOI", { server in
                let parent = server.addPaper(doi: nil)
                server.addNote(parent: parent, html: "<p>10.1038/s41593-019-0001</p>", tags: [])
            }),
            ("an empty library", { _ in }),
        ]
        for (name, library) in noneRows {
            let result = try await match(paperDOI: doi, library: library)
            XCTAssertEqual(result, .none, name)
        }
    }

    func testArXivMatchesEachWay() async throws {
        let rows: [(String, (FakeZoteroServer) -> Void)] = [
            ("arXiv DOI", { $0.addPaper(doi: "10.48550/arXiv.2011.01808", itemType: "preprint") }),
            ("Extra arXiv line", { $0.addPaper(extra: "arXiv: 2011.01808v2", itemType: "preprint") }),
            ("archiveID", { $0.addPaper(archiveID: "arXiv:2011.01808", itemType: "preprint") }),
        ]
        for (name, library) in rows {
            let result = try await match(paperDOI: nil, arxiv: "2011.01808", library: library)
            guard case .single = result else { return XCTFail("\(name): \(result)") }
        }
        let other = try await match(paperDOI: nil, arxiv: "2011.01808") { $0.addPaper(archiveID: "arXiv:2011.01809") }
        XCTAssertEqual(other, .none)
    }

    func testOnlyMyLibraryIsRead() async throws {
        let server = FakeZoteroServer()
        server.addPaper(doi: "10.1/x")
        _ = try await index(server)
        XCTAssertFalse(server.requests.isEmpty)
        XCTAssertTrue(server.requests.allSatisfy { $0.path.hasPrefix("/users/\(server.userID)/") }, "never a group's library")
    }

    func testTheIndexKeepsUpWithChangesAndDeletions() async throws {
        let server = FakeZoteroServer()
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        let first = server.addPaper(doi: "10.1/first")
        var index = try await ZoteroPaperMatch.refresh(nil, api: api).index
        XCTAssertTrue(index.isComplete)
        XCTAssertEqual(ZoteroPaperMatch.match(doi: "10.1/first", arxivId: nil, in: index), .single(first))

        server.resetRequests()
        index = try await ZoteroPaperMatch.refresh(index, api: api).index
        XCTAssertEqual(server.requests.count, 1, "an unchanged library answers one 304")

        let second = server.addPaper(doi: "10.1/second")
        server.deleteItem(first)
        let refreshed = try await ZoteroPaperMatch.refresh(index, api: api)
        XCTAssertEqual(refreshed.deleted, [first])
        XCTAssertEqual(ZoteroPaperMatch.match(doi: "10.1/first", arxivId: nil, in: refreshed.index), .none)
        XCTAssertEqual(ZoteroPaperMatch.match(doi: "10.1/second", arxivId: nil, in: refreshed.index), .single(second))
        XCTAssertTrue(server.requests.contains { $0.query["since"] != nil }, "only what changed is read")
    }

    func testAFirstBuildOfALargeLibraryGoesOnAtTheNextRefresh() async throws {
        let server = FakeZoteroServer()
        for number in 0..<(ZoteroPaperMatch.maximumPagesPerRefresh * 100 + 30) { server.addPaper(doi: "10.9/\(number)") }
        let api = ZoteroNotesAPI(transport: server.transport, apiKey: FakeZoteroServer.writeKey, userID: server.userID)
        let partial = try await ZoteroPaperMatch.refresh(nil, api: api).index
        XCTAssertFalse(partial.isComplete)
        XCTAssertEqual(partial.buildStart, ZoteroPaperMatch.maximumPagesPerRefresh * 100)
        let done = try await ZoteroPaperMatch.refresh(partial, api: api).index
        XCTAssertTrue(done.isComplete)
        XCTAssertEqual(done.entries.count, ZoteroPaperMatch.maximumPagesPerRefresh * 100 + 30)
    }
}
