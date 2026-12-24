import Foundation
import Testing
@testable import AndroidCore

/// The core holds one open Library, so every suite that opens one runs in here, one at a time.
@Suite(.serialized) enum CoreDispatchSuites {}

extension CoreDispatchSuites {
@Suite struct CoreDispatchTests {
    private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func call(_ method: String, _ input: [String: Any]) async throws -> [String: Any] {
        let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
        return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    @Test func anUnknownMethodIsAnErrorReply() async throws {
        let error = try #require(try await call("nope", [:])["error"] as? [String: Any])
        #expect(error["code"] as? String == "unknown_method")
    }

    @Test func aRealPacketReads() async throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let packet = repository.appendingPathComponent("Contracts/fixtures/web-packets/web-voice.spokenmargins").path
        let ok = try #require(try await call("packets.read", ["path": packet, "extractTo": out])["ok"] as? [String: Any])
        #expect((ok["layers"] as? [Any])?.isEmpty == false)
        let assets = try #require(ok["assets"] as? [String: String])
        #expect(!assets.isEmpty && assets.values.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    @Test func addedTextIsInTheLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        _ = try #require(try await call("core.open", ["filesDir": root + "/files", "cacheDir": root + "/cache"])["ok"])
        let id = try #require((try await call("library.addText", ["title": "Tides", "text": "The sea."])["ok"] as? [String: Any])?["id"] as? String)
        let rows = try #require(try await call("library.list", [:])["ok"] as? [[String: Any]])
        #expect(rows.contains { $0["id"] as? String == id && $0["title"] as? String == "Tides" })
    }
}
}
