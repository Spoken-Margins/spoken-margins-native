import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitEPUB
import Testing
@testable import AndroidCore

/// Part of `CoreDispatchTests`, so it shares its `.serialized`: the open Library is one per process.
extension CoreDispatchSuites.CoreDispatchTests {
    private func ok(_ method: String, _ input: [String: Any] = [:]) async throws -> Any {
        let reply = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
        let object = try #require(try JSONSerialization.jsonObject(with: reply, options: .fragmentsAllowed) as? [String: Any])
        #expect(object["error"] == nil, "\(method): \(String(describing: object["error"]))")
        return try #require(object["ok"])
    }

    private func dictionary(_ method: String, _ input: [String: Any] = [:]) async throws -> [String: Any] {
        try #require(try await ok(method, input) as? [String: Any])
    }

    /// A fresh Library with one article and one written Margin.
    private func library() async throws -> (root: URL, itemId: String, sessionId: String, marginId: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = try await ok("core.open", ["filesDir": root.path + "/files", "cacheDir": root.path + "/cache"])
        let text = "The sea was the first clock. Harbours kept their hours by it."
        let itemId = try #require(try await dictionary("library.addText", ["title": "Tides", "text": text])["id"] as? String)
        let store = try CoreContext.current().store
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "test", displayName: "Test", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts", "native_media"],
                "interjection": ["record_audio", "capture_media_anchor", "capture_text_anchor"],
            ]),
            repository: store)
        _ = try engine.startSession(itemId: itemId)
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "Clocks came from water.")
        let margin = try #require(try store.loadInterjections(itemId: itemId).first)
        return (root, itemId, margin.sessionId, margin.id)
    }

    @Test func anItemExportsItsMarginAndTheSwitchLeavesItOut() async throws {
        let made = try await library()
        let choices = try await dictionary("notes.export.choices", ["itemId": made.itemId])
        #expect((choices["sessions"] as? [[String: Any]])?.first?["marginCount"] as? Int == 1)
        var options: [String: Any] = [
            "sessionId": made.sessionId, "format": "markdown", "includeMargins": true, "includeReflections": true,
            "includeReference": true, "includeListeningMap": true, "includeSourceText": false,
        ]
        let markdown = try await dictionary("notes.export.session", options)
        #expect((markdown["text"] as? String)?.contains("Clocks came from water.") == true)
        #expect((markdown["fileName"] as? String)?.hasSuffix(".md") == true)
        options["includeMargins"] = false
        options["format"] = "json"
        let json = try await dictionary("notes.export.session", options)
        #expect((json["text"] as? String)?.contains("Clocks came from water.") == false)
        #expect((json["fileName"] as? String)?.hasSuffix(".json") == true)
        let all = try await dictionary("notes.export.all")
        #expect((all["text"] as? String)?.contains("Clocks came from water.") == true)
    }

    @Test func oneMarginIsExportedAsItsNoteAndItsRecording() async throws {
        let made = try await library()
        let marginId = made.sessionId + "::" + made.marginId
        let written = try await dictionary("notes.export.margin", ["marginId": marginId])
        #expect(written["audioPath"] == nil)
        let note = try #require(written["markdownPath"] as? String)
        #expect(try String(contentsOfFile: note, encoding: .utf8).contains("Clocks came from water."))

        // The same Margin as a recording kept by a path as the iPhone stores it.
        let store = try CoreContext.current().store
        var margin = try #require(try store.loadInterjections(sessionId: made.sessionId).first)
        margin.captureKind = .audio
        margin.audioPath = "interjections/recorded.m4a"
        try store.saveInterjection(margin)
        let recordings = try CoreContext.current().files.appendingPathComponent("SpokenMargins/interjections")
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        try Data("sound".utf8).write(to: recordings.appendingPathComponent("recorded.m4a"))
        let spoken = try await dictionary("notes.export.margin", ["marginId": marginId])
        let audio = try #require(spoken["audioPath"] as? String)
        #expect(audio.hasSuffix(".m4a") && audio.contains("/notes-share/"))
        #expect(try String(contentsOfFile: audio, encoding: .utf8) == "sound")

        let missing = await CoreDispatch.call("notes.export.margin", try JSONSerialization.data(withJSONObject: ["marginId": made.sessionId + "::gone"]))
        #expect(String(decoding: missing, as: UTF8.self).contains("isn't in your Library"))
    }

    @Test func aFolderGetsTheNoteOnceAndKeepsTheListenersEdit() async throws {
        let made = try await library()
        _ = try await ok("notes.folder.save", [
            "id": "vault", "name": "Vault", "folder": "content://vault", "starredOnly": false, "includesContext": true,
            "originalTranscript": false, "onePerSource": false, "linksNotes": false, "enabled": true,
        ])
        let folder = made.root.appendingPathComponent("mirror")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try await dictionary("notes.folder.deliver", ["id": "vault", "folder": folder.path])
        #expect(first["saved"] as? Int == 1 && first["failed"] as? Bool == false)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let note = folder.appendingPathComponent(try #require(names.first))
        #expect(try String(contentsOf: note, encoding: .utf8).contains("Clocks came from water."))
        try "My own words".write(to: note, atomically: true, encoding: .utf8)
        let second = try await dictionary("notes.folder.deliver", ["id": "vault", "folder": folder.path])
        #expect(second["keptEdits"] as? Int == 1)
        #expect(try String(contentsOf: note, encoding: .utf8) == "My own words")
    }

    @Test func readwiseGetsEachMarginOnce() async throws {
        _ = try await library()
        final class Server: @unchecked Sendable { var bodies: [String] = []; var status = 200 }
        let server = Server()
        let real = NotesHandlers.transport
        defer { NotesHandlers.transport = real }
        NotesHandlers.transport = { request in
            server.bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            return (Data("[]".utf8), HTTPURLResponse(url: request.url!, statusCode: server.status, httpVersion: nil, headerFields: nil)!)
        }
        server.status = 401
        let refused = try await dictionary("notes.readwise.send", ["token": "wrong"])
        #expect(refused["failed"] as? Bool == true)
        server.status = 200
        let sent = try await dictionary("notes.readwise.send", ["token": "right"])
        #expect(sent["sent"] as? Int == 1)
        #expect(server.bodies.last?.contains("Clocks came from water.") == true)
        let again = try await dictionary("notes.readwise.send", ["token": "right"])
        #expect(again["sent"] as? Int == 0 && server.bodies.count == 2)
    }

    @Test func aPDFMarginIsPlacedOnItsSentenceAndAWrongFileIsRefused() async throws {
        let made = try await library()
        let page: [String: Any] = [
            "text": "🌊 The sea was the\nfirst clock. Harbours kept their hours by it.", "x": 0, "y": 0, "width": 612,
            "height": 792, "rotation": 0,
        ]
        let spots = try #require(try await ok("notes.comments.locate", ["itemId": made.itemId, "pages": [page], "chosen": false]) as? [[String: Any]])
        let spot = try #require(spots.first)
        let text = page["text"] as! String
        let start = try #require(spot["start"] as? Int), end = try #require(spot["end"] as? Int)
        // UTF-16 offsets: the wave before the sentence counts as two.
        #expect(String(decoding: Array(text.utf16)[start..<end], as: UTF16.self).hasPrefix("The sea was the"))
        let other: [String: Any] = ["text": "Nothing alike.", "x": 0, "y": 0, "width": 612, "height": 792, "rotation": 0]
        let reply = await CoreDispatch.call(
            "notes.comments.locate", try JSONSerialization.data(withJSONObject: ["itemId": made.itemId, "pages": [other], "chosen": true]))
        #expect(String(decoding: reply, as: UTF8.self).contains("wrong_file"))
    }

    @Test func aTranscriptBecomesAnItemAndRulesComeBackFromAReply() async throws {
        let made = try await library()
        let file = made.root.appendingPathComponent("standup.vtt")
        try "WEBVTT\n\n00:00.000 --> 00:02.000\n<v Ana>We ship Friday.\n\n00:02.000 --> 00:04.000\n<v Bo>Agreed.\n"
            .write(to: file, atomically: true, encoding: .utf8)
        let imported = try await dictionary("notes.transcript.import", ["path": file.path, "name": "standup.vtt"])
        #expect(imported["outcome"] as? String == "added" && imported["itemId"] is String)

        let paste = """
        {"format":"spokenmargins.rules","version":1,"rules":[{"action":"skip","words":["crypto"],"why":"You leave these."}]}
        """
        let waiting = try await dictionary("notes.ai.paste", ["text": paste])
        let rule = try #require((waiting["rules"] as? [[String: Any]])?.first)
        let after = try await dictionary("notes.ai.turnOn", ["id": rule["id"] as! String])
        #expect((after["rules"] as? [Any])?.isEmpty == true)
        #expect(try CoreContext.current().store.loadListeningRules().count == 1)
    }

    @Test func aTidyBriefLeavesPrivateFeedsOutAndItsNoteSaysSo() async throws {
        _ = try await library()
        let store = try CoreContext.current().store
        for (index, (title, url)) in [
            ("Open Tides", "https://feeds.example.com/tides.xml"), ("Back Room", "https://feeds.example.org/desk?token=abc123"),
        ].enumerated() {
            try store.saveFeedSubscription(FeedSubscription(
                id: "s\(index)",
                source: SourceIdentity(id: "src\(index)", kind: .podcastFeed, canonicalURL: url, host: "feeds.example.com", title: title),
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))))
        }
        let note = try await dictionary("notes.ai.tidyNote")
        #expect(note["text"] as? String == "The brief lists the name and link of 1 of the 2 shows you follow. "
            + "1 private feed is left out: its link works like a password. Left out: Back Room.")
        #expect(note["canCopy"] as? Bool == true)
        let brief = try #require(try await dictionary("notes.ai.brief", [
            "tile": "tidy", "topic": "Science", "name": "", "size": "", "level": "", "pace": "", "friendTime": "",
        ])["text"] as? String)
        #expect(brief.contains("- Open Tides — https://feeds.example.com/tides.xml"))
        #expect(!brief.contains("abc123"))
        #expect(!brief.contains("Back Room"))
    }

    @Test func aBriefNamesTheTopicAndAReplyGivesItsLinks() async throws {
        _ = try await library()
        let prompt = try await dictionary("notes.ai.brief", [
            "tile": "crashCourse", "topic": "Soil", "name": "", "size": "", "level": "basics", "pace": "longDay", "friendTime": "",
        ])
        #expect((prompt["text"] as? String)?.contains("Soil") == true)
        let reply = try await dictionary("notes.ai.reply", ["text": """
        {"schemaVersion":"spoken-margins.link-list.v1","title":"Soil","entries":[{"url":"https://example.com/a","title":"A"}]}
        """])
        #expect((reply["links"] as? [[String: Any]])?.first?["url"] as? String == "https://example.com/a")
    }
}
