import Foundation
import XCTest
@testable import SessionKit

/// The club wire (#1799, #6341): every club call goes through the real `ClubTransport.send`, a real URLSession
/// request with only the network replaced, and the test reads the URL that reached the network. Before #6341 the
/// transport refused the create call's bare `/api/v1/clubs` before sending, so starting a club always failed and no
/// test noticed, because every club test used a stand-in transport.
final class ClubTransportTests: XCTestCase {
    private let host = ProductServer.host

    override func setUp() {
        super.setUp()
        BridgeResponseProtocol.reset()
    }

    private func stubbedConfiguration() -> URLSessionConfiguration {
        let configuration = BridgePublicTransport.configuration(resourceTimeout: 180)
        configuration.protocolClasses = [BridgeResponseProtocol.self]
        return configuration
    }

    private func client() -> ClubClient {
        let configuration = stubbedConfiguration()
        let host = self.host
        return ClubClient(send: { request, maximumBytes in
            try await ClubTransport.send(request, maximumBytes, host: host, configuration: configuration)
        })
    }

    private func url(_ path: String) -> URL { URL(string: "https://\(host)\(path)")! }

    func testMakingAClubSendsItsPostToThePinnedHostWithNoIdentity() async throws {
        let club = ClubInvite.random()
        BridgeResponseProtocol.reply(.answer(status: 201, body: Data("{}".utf8), declaredLength: nil))

        try await client().create(club, header: XCTUnwrap(ClubHeader(name: "Tuesday Night Book Club")))

        let request = try XCTUnwrap(BridgeResponseProtocol.requests.first)
        XCTAssertEqual(BridgeResponseProtocol.requests.count, 1)
        XCTAssertEqual(request.url, url("/api/v1/clubs"))
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.contentType, "application/json")
        XCTAssertNil(request.authorization)
        XCTAssertNil(request.cookie)
        XCTAssertFalse(request.body.isEmpty)
    }

    /// Header, post and list each reach the network at their own address. The server here answers 404 to each, so
    /// each call ends in `notFound`, the answer read from the server, never in the refusal before sending.
    func testReadingTheHeaderPostingAndListingEachReachTheNetwork() async throws {
        let club = ClubInvite.random()
        let calls: [(name: String, path: String, method: String, run: (ClubClient) async throws -> Void)] = [
            ("header", "/api/v1/clubs/\(club.id)/posts/0", "GET", { _ = try await $0.header(of: club) }),
            ("post", "/api/v1/clubs/\(club.id)/posts", "POST", { _ = try await $0.post(Data("one".utf8), to: club) }),
            ("list", "/api/v1/clubs/\(club.id)/posts?after=0", "GET", { _ = try await $0.listNew(for: club, after: .init()) }),
        ]
        for call in calls {
            BridgeResponseProtocol.reset()
            BridgeResponseProtocol.reply(.answer(status: 404, body: Data(), declaredLength: nil))
            do {
                try await call.run(client())
                XCTFail("\(call.name): a 404 must not be a success")
            } catch {
                XCTAssertEqual(error as? ClubClient.Failure, .notFound, call.name)
            }
            XCTAssertEqual(BridgeResponseProtocol.requests.map(\.url), [url(call.path)], call.name)
            XCTAssertEqual(BridgeResponseProtocol.requests.first?.method, call.method, call.name)
            XCTAssertNil(BridgeResponseProtocol.requests.first?.cookie, call.name)
        }
    }

    func testAPathOutsideTheClubRoutesIsRefusedBeforeNetworking() async {
        for path in ["/api/v1/links", "/api/v1/clubs/", "/api/v1/clubsX", "/api/v1/clubs/../links", "/api/v1/clubs/%2e%2e/links"] {
            let request = ClubClient.Request(method: "GET", path: path, bearer: nil, body: nil, contentType: nil)
            do {
                _ = try await ClubTransport.send(request, 100, host: host, configuration: stubbedConfiguration())
                XCTFail("\(path) must be refused")
            } catch {
                XCTAssertEqual(error as? BridgeRefreshError, .untrustedURL, path)
            }
        }
        XCTAssertTrue(BridgeResponseProtocol.requests.isEmpty, "the refusal must come before any request")
    }

    func testAnotherHostIsRefusedBeforeNetworking() async {
        let request = ClubClient.Request(method: "POST", path: "/api/v1/clubs", bearer: nil, body: Data(), contentType: nil)
        do {
            _ = try await ClubTransport.send(request, 100, host: "elsewhere.example.org", configuration: stubbedConfiguration())
            XCTFail("another host must be refused")
        } catch {
            XCTAssertEqual(error as? BridgeRefreshError, .untrustedURL)
        }
        XCTAssertTrue(BridgeResponseProtocol.requests.isEmpty, "the refusal must come before any request")
    }
}
