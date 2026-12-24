import Foundation
import SessionKit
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

    @Test func aPdfIsReadWithoutItsTableAndRunningHead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        _ = try #require(try await call("core.open", ["filesDir": root + "/files", "cacheDir": root + "/cache"])["ok"])
        let head = "Journal of Tides 2024", body = "The sea rises twice a day.", table = "Port 4.1 Cove 3.7", after = "It falls again at night."
        let text = [head, body, table, after].joined(separator: "\n")
        var offset = 0
        let segments = [(head, StructuredDocument.Role.pageHeader), (body, .body), (table, .table), (after, .body)].enumerated().map { index, part in
            defer { offset += part.0.count + 1 }
            return StructuredDocument.Segment(id: "s\(index)", role: part.1, range: .init(start: offset, length: part.0.count), pageIndex: 0)
        }
        let id = UUID().uuidString
        let store = try CoreContext.current().store
        try store.saveItem(Item(id: id, title: "Tides", mediaType: "pdf", text: text, externalReference: nil, status: "ready"))
        try store.saveStructuredDocument(StructuredDocument(
            extraction: .init(engine: "test", version: 2, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: text, segments: segments, markers: []), itemId: id)

        func read(_ extra: [String: Any]) async throws -> [[String: Any]] {
            var input: [String: Any] = ["text": text, "charStart": 0, "skip": 0, "limit": 100]
            input.merge(extra) { _, new in new }
            let plan = try #require(try await call("speech.plan", input)["ok"] as? [String: Any])
            return try #require(plan["chunks"] as? [[String: Any]])
        }
        let all = try await read([:]).compactMap { $0["text"] as? String }.joined(separator: " ")
        #expect(all.contains("Cove") && all.contains("Journal"))

        let chunks = try await read(["itemId": id])
        let said = chunks.compactMap { $0["text"] as? String }.joined(separator: " ")
        #expect(said.contains("rises twice") && said.contains("falls again"))
        #expect(!said.contains("Cove") && !said.contains("Journal"))
        // Positions stay in the item's own text, and in order: the player places itself by them.
        let bounds = chunks.flatMap { [$0["charStart"] as? Int ?? -1, $0["charEnd"] as? Int ?? -1] }
        #expect(bounds == bounds.sorted() && bounds.count >= 2)
        let last = try #require(chunks.last)
        #expect(last["charEnd"] as? Int == text.utf16.count)
        #expect((chunks.first?["charStart"] as? Int ?? -1) >= 0)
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
