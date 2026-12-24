import Foundation
import XCTest
@testable import SessionKit

/// The one rule for which paths the club transport sends (#6341). Making a club posts to the bare root,
/// `/api/v1/clubs`, and a check that wanted a slash after the root refused it before it left the phone, so starting a
/// book club always failed while every host test passed. These run on Linux too; the transport itself, with the
/// network replaced, is tested in `ClubTransportTests` (SessionKitTests, Mac only).
final class ClubRouteTests: XCTestCase {
    private func admits(_ path: String) -> Bool {
        ClubClient.Request(method: "GET", path: path, bearer: nil, body: nil, contentType: nil).isClubRoute
    }

    func testEveryRealClubPathIsAdmitted() {
        let id = String(repeating: "a1", count: 16)
        for path in [
            "/api/v1/clubs",
            "/api/v1/clubs?x=1",
            "/api/v1/clubs/\(id)/posts",
            "/api/v1/clubs/\(id)/posts?after=0",
            "/api/v1/clubs/\(id)/posts?after=37",
            "/api/v1/clubs/\(id)/posts/0",
            "/api/v1/clubs/\(id)/posts/12",
            "/api/v1/clubs/\(id)/close",
            "/api/v1/clubs/\(id)/report",
            "/api/v1/clubs/\(id)/report/reason",
        ] {
            XCTAssertTrue(admits(path), path)
        }
    }

    func testPathsOutsideTheClubRoutesAreRefused() {
        for path in [
            "",
            "/",
            "/api/v1/club",
            "/api/v1/clubsX",
            "/api/v1/clubs-other/abc",
            "/api/v1/clubs/",
            "/api/v1/clubs//posts",
            "/api/v1/clubs/abc//posts",
            "/api/v1/clubs/..",
            "/api/v1/clubs/../links",
            "/api/v1/clubs/abc/../../links",
            "/api/v1/clubs/./abc",
            "/api/v1/clubs/%2e%2e/links",
            "/api/v1/clubs/abc%2Fposts",
            "/api/v1/clubs\\..\\links",
            "/api/v1/clubs/abc\\..\\links",
            "/api/v1/clubs/abc/",
            "/api/v1/clubs/abc?after=0#x",
            "/api/v1/clubs/abc#fragment",
            "/API/V1/CLUBS",
            " /api/v1/clubs",
            "api/v1/clubs",
            "/api/v1/links",
            "/api/v2/clubs",
            "//elsewhere.example.org/api/v1/clubs",
        ] {
            XCTAssertFalse(admits(path), path)
        }
    }

    /// Every request the club calls and the report requests actually build is one the transport sends, so a new call
    /// or a renamed route can't be refused on the phone with the host tests green again.
    func testEveryRequestTheClubCallsBuildIsAdmitted() async throws {
        let server = FakeClubServer()
        let club = ClubInvite.random()
        try await server.client.create(club, header: ClubHeader(name: "A club")!)
        _ = try await server.client.header(of: club)
        let number = try await server.client.post(Data("one".utf8), to: club)
        _ = try await server.client.fetchNew(for: club, after: .init())
        _ = try await server.client.listNew(for: club, after: .init())
        _ = try await server.client.fetchPost(number, of: club)
        XCTAssertTrue(server.requests.contains { $0.method == "POST" && $0.path == "/api/v1/clubs" },
                      "the create request is among them: \(server.requests)")

        let built = server.requests + [
            try ReplyBoxRequests.report(invite: club, post: number, category: .other, reason: "why", host: "spokenmargins.com"),
            try ReplyBoxRequests.report(invite: club, post: nil, category: .other, reason: nil, host: "spokenmargins.com"),
            ReplyBoxRequests.reportReason(invite: club, reference: "r", reason: "why", sendsReadProof: true),
        ]
        for request in built {
            XCTAssertTrue(request.isClubRoute, request.description)
        }
    }
}
