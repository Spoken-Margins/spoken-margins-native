import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// #4341, slice 3: what Connect accepts in Settings › Zotero, and the line it shows once connected. Since #4342 Connect
/// takes the key alone (`testValidateKeyAloneTable`); the user ID comes from the key check.
final class ZoteroConnectionTests: XCTestCase {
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

/// #4342: a replacement key whose Keychain write doesn't read back never wipes the key that worked before it.
final class ZoteroKeySwapTests: XCTestCase {
    /// An in-memory Keychain whose writes of the listed key values are dropped (an empty value deletes, as in the app).
    private final class Keychain {
        var entries: [String: String] = [:]
        var dropped: Set<String> = []
        func load(_ account: String) -> String? { entries[account] }
        func save(_ value: String, _ account: String) {
            if account == "apiKey", dropped.contains(value) { return }
            entries[account] = value.isEmpty ? nil : value
        }
    }

    private let old = ZoteroKeptCredentials(userID: 1, apiKey: "oldkey", libraryName: "mara")
    private let new = ZoteroKeptCredentials(userID: 2, apiKey: "newkey", libraryName: "lena")

    private func swap(_ keychain: Keychain, previous: ZoteroKeptCredentials?) -> ZoteroKeySwap.Outcome {
        ZoteroKeySwap.keep(new, replacing: previous, load: keychain.load, save: keychain.save)
    }

    func testANewKeyThatReadsBackIsKept() {
        let keychain = Keychain()
        ZoteroKeySwap.write(old, save: keychain.save)
        XCTAssertEqual(swap(keychain, previous: old), .kept)
        XCTAssertEqual(keychain.entries, ["userID": "2", "apiKey": "newkey", "libraryName": "lena"])
    }

    func testAFailedWriteOfTheNewKeyPutsTheOldOneBack() {
        let keychain = Keychain()
        ZoteroKeySwap.write(old, save: keychain.save)
        keychain.dropped = ["newkey"]
        XCTAssertEqual(swap(keychain, previous: old), .restoredPrevious)
        XCTAssertEqual(keychain.entries, ["userID": "1", "apiKey": "oldkey", "libraryName": "mara"], "user ID and name match the old key")
    }

    func testWhenTheOldKeyWontGoBackEitherEverythingIsCleared() {
        let keychain = Keychain()
        ZoteroKeySwap.write(old, save: keychain.save)
        keychain.dropped = ["newkey", "oldkey"]
        // The old key's own entry stays from before, so it would still read back: drop it as a failing Keychain would.
        keychain.entries["apiKey"] = "stale"
        XCTAssertEqual(swap(keychain, previous: old), .cleared)
        XCTAssertEqual(keychain.entries, [:])
    }

    func testAFailedFirstConnectLeavesNothing() {
        let keychain = Keychain()
        keychain.dropped = ["newkey"]
        XCTAssertEqual(swap(keychain, previous: nil), .cleared)
        XCTAssertEqual(keychain.entries, [:])
    }
}
