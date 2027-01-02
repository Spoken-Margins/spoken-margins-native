import Foundation
import SessionKit
import SessionKitPersistence
import Testing
@testable import AndroidCore

extension CoreDispatchSuites {
    @Suite struct MarginHandlerTests {
        private func call(_ method: String, _ input: [String: Any]) async throws -> Any {
            let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
            let object = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
            if let error = object["error"] { Issue.record("\(method) failed: \(error)") }
            return try #require(object["ok"])
        }

        private func open() async throws -> SQLiteSessionStore {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
            _ = try await call("core.open", ["filesDir": root + "/files", "cacheDir": root + "/cache"])
            return try CoreContext.current().store
        }

        private func rows() async throws -> [[String: Any]] {
            try #require(try await call("margins.list", [:]) as? [[String: Any]])
        }

        @Test func aMarginDoesNotMoveWhereTheListenerIs() async throws {
            let store = try await open()
            var item = Item(id: "item-1", title: "Tides", mediaType: "text", text: "One. Two. Three.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            let session = Session(
                id: "session-1", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
                status: "completed", phase: .finished, currentTargetType: .itemTextTTS, currentTargetId: item.id,
                position: Position(charOffset: 16, chapterId: nil), completionPercent: 100, playbackRate: 1.5)
            try store.saveSession(session)
            _ = try await call("margins.addWritten", ["itemId": item.id, "place": ["charStart": 5], "text": "Here"])
            #expect(try store.loadSession(id: session.id) == session)
            let row = try #require(try await rows().first)
            #expect((row["place"] as? [String: Any])?["charStart"] as? Int == 5)
        }

        @Test func aRecordingKeepsItsTimeAndAStoredPathTheIPhoneUses() async throws {
            let store = try await open()
            var item = Item(id: "item-2", title: "Salt", mediaType: "transcript_backed_media", text: nil, externalReference: nil,
                            status: "ready", media: ItemMedia(sourceType: .remoteStream, url: "https://example.com/salt.mp3"))
            item.createdAt = Date()
            try store.saveItem(item)
            let audio = try CoreContext.current().files.appendingPathComponent("SpokenMargins/interjections/x.m4a")
            try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("audio".utf8).write(to: audio)
            _ = try await call("margins.addSpoken", ["itemId": item.id, "place": ["mediaTimeMs": 754_000], "audioPath": audio.path])
            let stored = try #require(try store.loadSessions(itemId: item.id).first.map { try store.loadInterjections(sessionId: $0.id) }?.first)
            #expect(stored.anchor.mediaTimeMs == 754_000)
            #expect(stored.audioPath == "SpokenMargins/interjections/x.m4a")
            #expect(stored.transcriptionStatus == "pending")
        }

        @Test func aReplyToAFriendsMarginIsLinkedBothWays() async throws {
            let store = try await open()
            var item = Item(id: "item-3", title: "Tides", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            let layer = ImportedCommentaryLayer(
                id: "layer-1", itemId: item.id, packageDigest: "digest", packageId: "package",
                itemIdentity: SharedItemIdentity(itemType: .text, title: "Tides"), displayLabel: "Sam", importedAt: Date())
            try store.saveImportedCommentaryLayer(layer)
            try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                id: "friend-1", layerId: layer.id, packageScopedId: "m1", createdAt: Date(timeIntervalSince1970: 100),
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 0, endChar: 4, exactText: "One."),
                approvedTranscript: "What do you think?",
                resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 0, localEndChar: 4)))
            let parent = "shared::layer-1::friend-1"
            _ = try await call("margins.addWritten", ["itemId": item.id, "place": ["charStart": 0], "text": "Yes", "replyToId": parent])
            let all = try await rows()
            let mine = try #require(all.first { $0["senderName"] == nil })
            #expect(mine["replyToId"] as? String == parent)
            let friend = try #require(all.first { $0["senderName"] as? String == "Sam" })
            #expect(friend["heard"] as? Bool == false)
            _ = try await call("margins.markHeard", ["id": parent])
            _ = try await call("margins.setReadAloud", ["id": parent, "on": false])
            let after = try #require(try await rows().first { $0["id"] as? String == parent })
            #expect(after["heard"] as? Bool == true)
            #expect(after["readAloud"] as? Bool == false)
        }

        @Test func aFriendsMarginCanBeHiddenAndAHiddenSendersDoesNotShow() async throws {
            let store = try await open()
            var item = Item(id: "item-5", title: "Tides", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            for (layerId, senderId) in [("layer-a", nil), ("layer-b", SenderID.generate())] as [(String, String?)] {
                var layer = ImportedCommentaryLayer(
                    id: layerId, itemId: item.id, packageDigest: layerId, packageId: layerId,
                    itemIdentity: SharedItemIdentity(itemType: .text, title: "Tides"), displayLabel: "Sam", importedAt: Date())
                layer.senderId = senderId
                try store.saveImportedCommentaryLayer(layer)
                try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                    id: "friend-" + layerId, layerId: layerId, packageScopedId: "m1", createdAt: Date(),
                    anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 0, endChar: 4, exactText: "One."),
                    approvedTranscript: "Look",
                    resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 0, localEndChar: 4)))
                if let senderId {
                    var keeper = HiddenSendersKeeper(
                        directory: try CoreContext.current().files.appendingPathComponent("SpokenMargins/Senders"))
                    let hid = keeper.hide(senderId, displayLabel: "Sam")
                    #expect(hid)
                }
            }
            let shown = "shared::layer-a::friend-layer-a"
            #expect(try await rows().compactMap { $0["id"] as? String } == [shown])
            _ = try await call("margins.delete", ["id": shown])
            #expect(try await rows().isEmpty)
            #expect(try store.loadImportedCommentaryInterjections(layerId: "layer-a").count == 1)
            _ = try await call("margins.undoDelete", ["id": shown])
            #expect(try await rows().count == 1)
        }

        @Test func aReplyWhoseParentIsNotThereIsStillSaved() async throws {
            let store = try await open()
            var item = Item(id: "item-6", title: "Tides", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            for (index, parent) in ["m1", "shared::gone::gone", "session-x::gone"].enumerated() {
                _ = try await call(
                    "margins.addWritten", ["itemId": item.id, "place": ["charStart": 0], "text": "Still \(index)", "replyToId": parent])
            }
            #expect(try await rows().count == 3)
        }

        @Test func aMarkIsSavedOnceAndWritingAnswersIt() async throws {
            let store = try await open()
            var item = Item(id: "item-4", title: "Tides", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            let place: [String: Any] = ["itemId": item.id, "place": ["charStart": 0]]
            _ = try await call("margins.mark", place)
            _ = try await call("margins.mark", place)
            let marked = try #require(try await rows().first)
            #expect(try await rows().count == 1)
            #expect(marked["mark"] as? Bool == true)
            _ = try await call("margins.editText", ["id": try #require(marked["id"]), "text": "Why one?"])
            let answered = try #require(try await rows().first)
            #expect(answered["mark"] as? Bool == false)
            #expect(answered["text"] as? String == "Why one?")
        }

        /// #7241: a wanted Retry still replaces the words, and a first job that lands after a correction changes nothing.
        @Test func aRetryReplacesTheWordsButALateAnswerKeepsACorrection() async throws {
            let store = try await open()
            var item = Item(id: "item-late", title: "Tides", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            item.createdAt = Date()
            try store.saveItem(item)
            let id = "session-late::margin-late"
            try store.saveSession(Session(
                id: "session-late", itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1))
            try store.saveInterjection(Interjection(
                id: "margin-late", itemId: item.id, sessionId: "session-late", targetType: .item, targetId: item.id,
                createdAt: Date(), roughPercent: 10,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 1, anchorBefore: "", anchorAfter: "One."),
                audioPath: "margin.m4a", audioStatus: "saved", transcriptionStatus: "pending", transcript: nil,
                cleanedTranscript: nil, displayText: nil, status: "active"))
            func land(_ text: String) async throws {
                _ = try await call("margins.transcribed", ["id": id, "text": text, "words": [[String: Any]](), "endedByPhrase": false])
            }
            func stored() throws -> Interjection {
                try #require(try store.loadInterjection(id: "margin-late", sessionId: "session-late"))
            }
            try await land("the orthur")
            _ = try await call("margins.useTidy", ["id": id])
            _ = try await call("margins.retryTranscription", ["id": id])
            try await land("a better reading")
            #expect(try stored().displayText == "a better reading")

            _ = try await call("margins.retryTranscription", ["id": id])
            _ = try await call("margins.editText", ["id": id, "text": "the author"])
            try await land("the orthur")
            #expect(try stored().displayText == "the author")
            #expect(try stored().transcriptionStatus == "transcribed")
        }

        @Test func theCaptureRulesAreTheIPhones() async throws {
            _ = try await call("margins.capture.begin", ["nowMs": 0])
            let quiet = try #require(try await call("margins.capture.observe", ["nowMs": 2_500, "running": true, "capturedMs": 0]) as? [String: Any])
            #expect(quiet["health"] as? String == "notCapturing")
            #expect(quiet["restart"] as? Bool == true)
            #expect(try await call("margins.capture.verdict", ["nowMs": 3_000, "capturedMs": 0, "running": true, "interrupted": false]) as? String == "discard_empty")
        }

        @Test func onlyThePhraseEndsAMargin() async throws {
            #expect(try await call("margins.phrase.begin", ["switchedOn": true, "speechAvailable": true, "languageCode": "en", "thermalSerious": false]) as? Bool == true)
            func hear(_ words: [(String, Int)], at: Int) async throws -> String {
                let spoken = words.map { ["text": $0.0, "startMs": $0.1, "endMs": $0.1 + 300] as [String: Any] }
                return try #require(try await call("margins.phrase.hear", ["words": spoken, "isFinal": false, "sinceStartMs": at]) as? String)
            }
            #expect(try await hear([("salt", 1_500)], at: 2_000) == "unchanged")
            #expect(try await hear([], at: 60_000) == "unchanged") // any amount of quiet
            #expect(try await hear([("salt", 1_500), ("stop", 60_500), ("margin", 60_900)], at: 62_200) == "finishing")
            #expect(try await hear([], at: 63_500) == "end")
        }
    }
}
