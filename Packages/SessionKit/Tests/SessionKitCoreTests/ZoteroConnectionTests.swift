import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// #4341, slice 3: what Connect accepts in Settings › Zotero, and the line it shows once connected.
final class ZoteroConnectionTests: XCTestCase {
    private func accepted(_ id: String, _ key: String) -> (Int, String)? {
        if case .success(let value) = ZoteroConnectionInput.validate(userID: id, apiKey: key) { return (value.userID, value.apiKey) }
        return nil
    }

    private func problem(_ id: String, _ key: String) -> ZoteroConnectionInput.Problem? {
        if case .failure(let problem) = ZoteroConnectionInput.validate(userID: id, apiKey: key) { return problem }
        return nil
    }

    func testUserIDTable() {
        let key = "P9NiFoyLeZu2bZNvvuQPDWsd"
        XCTAssertEqual(accepted("1234567", key)?.0, 1234567)
        XCTAssertEqual(accepted("  1234567\n", key)?.0, 1234567, "spaces around")
        XCTAssertEqual(accepted("userID: 1234567", key)?.0, 1234567, "copied with its label")
        XCTAssertEqual(accepted("１２３", key)?.0, nil, "full-width digits are not Zotero's")
        XCTAssertEqual(problem("", key), .userIDMissing)
        XCTAssertEqual(problem("abc", key), .userIDMissing)
        XCTAssertEqual(problem("0", key), .userIDMissing)
        XCTAssertEqual(problem("12 34", key), .userIDMissing, "two numbers: which one?")
        XCTAssertEqual(problem("-5", key), nil, "the dash is a label character; 5 is the number")
        XCTAssertEqual(problem(String(repeating: "9", count: 13), key), .userIDMissing, "too long to be an ID")
    }

    func testKeyTable() {
        XCTAssertEqual(accepted("1", " P9NiFoyLeZu2bZNvvuQPDWsd ")?.1, "P9NiFoyLeZu2bZNvvuQPDWsd", "trimmed")
        XCTAssertEqual(problem("1", ""), .keyMissing)
        XCTAssertEqual(problem("1", "   "), .keyMissing)
        XCTAssertEqual(problem("1", "P9Ni FoyLe"), .keyMissing, "one word")
        XCTAssertEqual(problem("1", "P9Ni-FoyLe"), .keyMissing, "letters and digits only")
        XCTAssertEqual(problem("1", "Ключ123"), .keyMissing, "ASCII only")
        XCTAssertEqual(problem("1", String(repeating: "a", count: 65)), .keyMissing)
    }

    func testWords() {
        XCTAssertEqual(ZoteroConnection(userID: 1, libraryName: "listener").statusLine, "Connected as listener")
        XCTAssertEqual(ZoteroConnection(userID: 1, libraryName: nil).statusLine, "Connected to Zotero")
        XCTAssertEqual(ZoteroConnection(userID: 1, libraryName: "").statusLine, "Connected to Zotero")
        XCTAssertEqual(ZoteroConnectionInput.Problem.keyMissing.message, "Enter your Zotero API key.")
        XCTAssertEqual(ZoteroConnectionInput.keysPage.host, "www.zotero.org")
    }

    // MARK: #4342: one-field Connect and the key check

    func testValidateKeyAloneTable() {
        let key = "P9NiFoyLeZu2bZNvvuQPDWsd"
        let cases: [(String, Result<String, ZoteroConnectionInput.Problem>)] = [
            (key, .success(key)),
            ("  \(key)\n", .success(key)),
            ("\t\(key) ", .success(key)),
            ("", .failure(.keyMissing)),
            ("   \n", .failure(.keyMissing)),
            ("P9Ni FoyLeZu2", .failure(.keyMalformed)),
            ("P9Ni-FoyLeZu2", .failure(.keyMalformed)),
            ("P9NiFoyLeZu2!", .failure(.keyMalformed)),
            ("Ключ123", .failure(.keyMalformed)),
            ("ＰＱ１２", .failure(.keyMalformed)),
            (String(repeating: "a", count: 64), .success(String(repeating: "a", count: 64))),
            (String(repeating: "a", count: 65), .failure(.keyMalformed)),
        ]
        for (typed, expected) in cases {
            XCTAssertEqual(ZoteroConnectionInput.validate(apiKey: typed), expected, typed.debugDescription)
        }
        XCTAssertEqual(
            ZoteroConnectionInput.Problem.keyMalformed.message,
            "That doesn\u{2019}t look like a Zotero key. Check that you copied all of it."
        )
        XCTAssertEqual(ZoteroConnectionInput.newKeyPage.absoluteString, "https://www.zotero.org/settings/keys/new")
    }

    /// `GET /keys/current` as Zotero answers it (its `key` field is the key itself and is never kept).
    private func keyReply(user: String, extra: String = "") -> Data {
        Data(#"{"key":"ZTEST-KEY-7f3a","userID":1234567,"username":"mara.okafor","displayName":"Mara","access":{"user":\#(user),"groups":{"all":{"library":true,"write":false}}}\#(extra)}"#.utf8)
    }

    func testKeyAccessFromFixtures() throws {
        let full = try ZoteroKeyAccess(keyResponse: keyReply(user: #"{"library":true,"files":true,"notes":true,"write":true}"#))
        XCTAssertEqual(full, ZoteroKeyAccess(userID: 1234567, username: "mara.okafor", library: true, notes: true, write: true))
        XCTAssertTrue(full.canSendNotes)

        let rows: [(String, String)] = [
            (#"{"files":true,"notes":true,"write":true}"#, "no library access"),
            (#"{"library":true,"files":true,"write":true}"#, "no notes access"),
            (#"{"library":true,"files":true,"notes":true}"#, "no write access"),
            (#"{"library":true,"files":true,"notes":false,"write":false}"#, "a #4341 read-only key"),
            (#"{"library":1,"notes":1,"write":1}"#, "numbers are not true"),
            (#"{"library":"true","notes":true,"write":true}"#, "a string is not true"),
            (#"{}"#, "nothing granted"),
        ]
        for (user, name) in rows {
            let access = try ZoteroKeyAccess(keyResponse: keyReply(user: user))
            XCTAssertFalse(access.canSendNotes, name)
            XCTAssertEqual(access.userID, 1234567, name)
        }
        let noAccess = try ZoteroKeyAccess(keyResponse: Data(#"{"userID":"42","username":"  "}"#.utf8))
        XCTAssertEqual(noAccess, ZoteroKeyAccess(userID: 42, username: nil, library: false, notes: false, write: false))

        for bad in [#"{"username":"x"}"#, #"{"userID":0}"#, #"{"userID":-3}"#, "Invalid key", "", "[]"] {
            XCTAssertThrowsError(try ZoteroKeyAccess(keyResponse: Data(bad.utf8)), bad)
        }
    }

    func testKeyAccessIsStoredWithoutTheKey() throws {
        let access = try ZoteroKeyAccess(keyResponse: keyReply(user: #"{"library":true,"notes":true,"write":true}"#))
        let stored = try JSONEncoder().encode(access)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("ZTEST-KEY-7f3a"))
        XCTAssertEqual(try JSONDecoder().decode(ZoteroKeyAccess.self, from: stored), access)
    }

    func testKeyCheckAgainstTheFake() async throws {
        let server = FakeZoteroServer()
        let write = try await ZoteroNotesAPI.checkKey(FakeZoteroServer.writeKey, transport: server.transport)
        XCTAssertTrue(write.canSendNotes)
        XCTAssertEqual(write.userID, server.userID)
        XCTAssertEqual(write.username, "fake-listener")
        let read = try await ZoteroNotesAPI.checkKey(FakeZoteroServer.readKey, transport: server.transport)
        XCTAssertEqual(read, ZoteroKeyAccess(userID: server.userID, username: "fake-listener", library: true, notes: false, write: false))
        do {
            _ = try await ZoteroNotesAPI.checkKey("ZTEST-KEY-7f3a", transport: server.transport)
            XCTFail("a key Zotero doesn't know is refused")
        } catch {
            XCTAssertEqual(error as? ZoteroAPIError, .keyRefused)
        }
        server.offline = true
        do {
            _ = try await ZoteroNotesAPI.checkKey(FakeZoteroServer.writeKey, transport: server.transport)
            XCTFail("offline")
        } catch {
            XCTAssertEqual(error as? ZoteroAPIError, .offline)
        }
        server.offline = false
        server.serverError = 503
        do {
            _ = try await ZoteroNotesAPI.checkKey(FakeZoteroServer.writeKey, transport: server.transport)
            XCTFail("503")
        } catch {
            XCTAssertEqual(error as? ZoteroAPIError, .http(503))
        }
        let sent = server.requests.first
        XCTAssertEqual(sent?.path, "/keys/current")
        XCTAssertEqual(sent?.header("Zotero-API-Version"), "3")
        XCTAssertNil(sent?.header("Zotero-API-Key"), "the fake leaves the key out of its log")
    }
}
