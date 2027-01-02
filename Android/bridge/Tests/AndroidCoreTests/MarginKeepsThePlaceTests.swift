import Foundation
import SessionKit
import SessionKitPersistence
import Testing
@testable import AndroidCore

extension CoreDispatchSuites {
    /// A Margin made away from where the listener is (a reply at its parent's place, a Margin from the item page)
    /// leaves a listen that is under way where it was (audit 2027-01-02). The existing test covers only a finished
    /// listen, which is never the one a Margin is saved on.
    @Suite struct MarginKeepsThePlaceTests {
        private func call(_ method: String, _ input: [String: Any]) async throws -> Any {
            let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
            let object = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
            if let error = object["error"] { Issue.record("\(method) failed: \(error)") }
            return try #require(object["ok"])
        }

        @Test func aMarginDoesNotMoveAListenThatIsUnderWay() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            _ = try await call("core.open", ["filesDir": root + "/files", "cacheDir": root + "/cache"])
            let store = try CoreContext.current().store
            var item = Item(id: "item-under-way", title: "Tides", mediaType: "text", text: "One. Two. Three.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            let session = Session(
                id: "session-under-way", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
                status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: item.id,
                position: Position(charOffset: 12, chapterId: nil), completionPercent: 75, playbackRate: 1.5)
            try store.saveSession(session)
            _ = try await call("margins.addWritten", ["itemId": item.id, "place": ["charStart": 5], "text": "Here"])
            #expect(try store.loadSession(id: session.id)?.position.charOffset == 12)
            #expect(try ListeningHandlers.place(itemId: item.id, store: store).charStart == 12)
        }
    }
}
