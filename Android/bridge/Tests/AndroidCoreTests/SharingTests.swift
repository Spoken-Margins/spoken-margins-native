import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import Testing
@testable import AndroidCore

/// Extends the serialized suite, because every test here reopens the one Library the process has.
extension CoreDispatchTests {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/fixtures/web-packets")
    }

    private func reply(_ method: String, _ input: [String: Any]) async throws -> Any {
        let data = await CoreDispatch.call(method, try JSONSerialization.data(withJSONObject: input))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        if let error = object["error"] as? [String: Any] { throw CoreFailure(error["code"] as? String ?? "", error["message"] as? String ?? "") }
        return try #require(object["ok"])
    }

    private func freshLibrary() async throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = try await reply("core.open", ["filesDir": root.appendingPathComponent("files").path, "cacheDir": root.appendingPathComponent("cache").path])
        return root
    }

    private func addItem(_ id: String, text: String) throws {
        var item = Item(id: id, title: "Tides", mediaType: "text", text: text, externalReference: nil, status: "ready")
        item.createdAt = Date()
        try CoreContext.current().store.saveItem(item)
    }

    private func addMargin(_ id: String, item: String, words: String?, voice: URL?, replyTo: MarginReplyLink? = nil) throws {
        try CoreContext.current().store.saveInterjection(Interjection(
            id: id, itemId: item, sessionId: "session-\(item)", targetType: .item, targetId: item, createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 28, anchorBefore: "", anchorAfter: ""),
            audioPath: voice.map(Self.stored), audioStatus: voice == nil ? "none" : "ready", transcriptionStatus: words == nil ? "failed" : "completed",
            transcript: words, cleanedTranscript: nil, displayText: words, status: "active", replyTo: replyTo))
    }

    private func export(_ item: String, margins: [[String: Any]], includeText: Bool = true, record: Bool = true) async throws -> [String: Any] {
        try #require(try await reply("sharing.export", [
            "itemId": item, "margins": margins, "senderName": "Dana", "includeText": includeText, "record": record,
        ]) as? [String: Any])
    }

    /// The way the recording side stores it: relative to the files folder.
    private static func stored(_ voice: URL) -> String {
        let files = (try? CoreContext.current().files.path) ?? ""
        return voice.path.hasPrefix(files + "/") ? String(voice.path.dropFirst(files.count + 1)) : voice.path
    }

    private var sea: String { "The sea was the first clock. Harbours kept their hours by it." }

    @Test func whatAndroidSendsOpensOnAnotherPhoneAndRepliesFindTheirWay() async throws {
        let root = try await freshLibrary()
        let voice = root.appendingPathComponent("files/voice.m4a")
        try Data("\u{0}\u{0}\u{0}\u{18}ftypM4A not really audio, carried byte for byte".utf8).write(to: voice)
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "I don't buy this.", voice: voice)
        try addMargin("m2", item: "mine", words: nil, voice: voice)

        let sent = try await export("mine", margins: [
            ["id": "m1", "sendVoice": true, "durationMs": 1500], ["id": "m2", "sendVoice": true, "durationMs": 900],
        ])
        #expect(sent["marginCount"] as? Int == 2)
        #expect(sent["includesText"] as? Bool == true)
        let path = try #require(sent["path"] as? String)
        let senderStore = try CoreContext.current().store
        #expect(try senderStore.loadInterjections(itemId: "mine").allSatisfy { $0.sharedAs?.isEmpty == false })

        // The friend's phone.
        _ = try await freshLibrary()
        let layer = try #require(try await reply("sharing.accept", ["path": path]) as? [String: Any])
        #expect(layer["senderName"] as? String == "Dana")
        #expect(layer["marginCount"] as? Int == 2)
        #expect(layer["canHide"] as? Bool == true)
        let margins = try #require(try await reply("sharing.margins", ["layerId": layer["id"] as Any]) as? [[String: Any]])
        #expect(margins.compactMap { $0["text"] as? String }.contains("I don't buy this."))
        #expect(margins.contains { ($0["text"] as? String)?.hasPrefix("Voice Margin") == true })
        let kept = try #require(margins.first?["audioPath"] as? String)
        #expect(try Data(contentsOf: URL(fileURLWithPath: kept)) == Data(contentsOf: voice))

        // Hidden, they're gone from the list; shown again, they're back. Nothing was deleted.
        _ = try await reply("sharing.hide", ["layerId": layer["id"] as Any])
        #expect((try await reply("sharing.layers", [:]) as? [Any])?.isEmpty == true)
        let hidden = try #require((try await reply("sharing.hidden", [:]) as? [[String: Any]])?.first)
        #expect(hidden["name"] as? String == "Dana")
        _ = try await reply("sharing.unhide", ["senderId": hidden["senderId"] as Any])
        #expect((try await reply("sharing.layers", [:]) as? [Any])?.count == 1)

        // A layer a club owns shows on the club only.
        let owned = try #require(layer["id"] as? String)
        let club = ClubRecord(
            invite: ClubInvite(key: .random()), name: "Book club", creatorLabel: nil, role: .joined, joinedAt: Date(),
            posts: [.init(seq: 1, packageDigest: "d", layerId: owned, senderId: nil, senderLabel: nil,
                          itemId: try #require(layer["itemId"] as? String), receivedAt: Date())])
        try CoreContext.current().store.saveClub(club)
        #expect((try await reply("sharing.layers", [:]) as? [Any])?.isEmpty == true)
        try CoreContext.current().store.deleteClub(id: club.clubId)

        // Their answer, sent back, lands on the sender's own item.
        let friendStore = try CoreContext.current().store
        let itemId = try #require(layer["itemId"] as? String)
        let link = try #require(try PacketHandlers.replyLink(toImportedMargin: margins[0]["id"] as! String, store: friendStore))
        try addMargin("r1", item: itemId, words: "I do.", voice: nil, replyTo: link)
        let answer = try await export(itemId, margins: [["id": "r1", "sendVoice": false]])
        let back = try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: answer["path"] as! String), extractingAssetsTo: root.appendingPathComponent("back"))
        let digest = try #require(try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: path), extractingAssetsTo: root.appendingPathComponent("first")).manifest.contentDigest)
        #expect(back.conversations.flatMap { $0.replies.map(\.parentPackageDigest) } == [digest])
    }

    @Test func aVoiceThatCannotBeReadFailsTheWholePacket() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Words.", voice: URL(fileURLWithPath: "/nowhere/voice.m4a"))
        await #expect(throws: CoreFailure.self) {
            _ = try await export("mine", margins: [["id": "m1", "sendVoice": true, "durationMs": 1500]])
        }
        #expect(try CoreContext.current().store.loadInterjections(itemId: "mine").allSatisfy { $0.sharedAs == nil })
        // Sent as words only, it goes.
        #expect(try await export("mine", margins: [["id": "m1", "sendVoice": false]])["marginCount"] as? Int == 1)
    }

    @Test func textTravelsOnlyWhenTheListenerSaysSoAndABackupMarksNothing() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Words.", voice: nil)
        let withheld = try await export("mine", margins: [["id": "m1", "sendVoice": false]], includeText: false, record: false)
        #expect(withheld["includesText"] as? Bool == false)
        #expect(try CoreContext.current().store.loadInterjections(itemId: "mine").allSatisfy { $0.sharedAs == nil })
        _ = try await freshLibrary()
        await #expect(throws: CoreFailure.self) { _ = try await reply("sharing.accept", ["path": withheld["path"] as Any]) }
    }

    /// The web listener seals links the same way; a wrong key or a changed byte must not open.
    @Test func aSealedLinkOpensAndATamperedOneDoesNot() async throws {
        let root = try await freshLibrary()
        let packet = try Data(contentsOf: fixtures.appendingPathComponent("web-voice.spokenmargins"))
        let key = ShareLinkSealing.Key.random()
        let sealed = try ShareLinkSealing.seal(packet: packet, preview: Data("{}".utf8), key: key)
        let url = "https://spokenmargins.com/l/0123456789abcdef0123456789abcdef#\(key.fragment)"
        let body = root.appendingPathComponent("sealed")
        try sealed.packet.write(to: body)
        let opened = try #require(try await reply("sharelinks.unseal", [
            "url": url, "status": 200, "bodyPath": body.path, "extractTo": root.appendingPathComponent("out").path,
        ]) as? [String: Any])
        #expect(try Data(contentsOf: URL(fileURLWithPath: opened["path"] as! String)) == packet)

        var broken = sealed.packet
        broken[broken.count - 1] ^= 1
        try broken.write(to: body)
        await #expect(throws: CoreFailure.self) {
            _ = try await reply("sharelinks.unseal", ["url": url, "status": 200, "bodyPath": body.path, "extractTo": root.path])
        }
    }
}

extension CoreDispatchTests {
    private func addEpisode(_ lines: [(Int, String)], chapters: [MediaTimelineChapter] = []) throws {
        var item = Item(id: "episode", title: "Tide hour", mediaType: "podcast", text: nil,
                        externalReference: "https://example.com/tides/42", status: "ready")
        item.media = ItemMedia(sourceType: .remoteStream, url: "https://example.com/tides/42.mp3", durationMs: 600_000)
        item.createdAt = Date()
        try CoreContext.current().store.saveItem(item)
        try CoreContext.current().store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "timeline-\(lines.first?.0 ?? 0)", itemId: "episode", createdAt: Date(),
            timeline: TranscriptTimeline(
                segments: lines.enumerated().map { index, line in
                    MediaTimelineSegment(id: "s\(index)", startMs: line.0, endMs: line.0 + 5_000, text: line.1)
                },
                chapters: chapters, durationMs: 600_000)))
    }

    @Test func aPodcastMarginKeepsItsChapterAndMovesToWhereItsWordsAreSaid() async throws {
        let before = "the harbour master wrote every tide into a ledger bound in green leather"
        let after = "and nobody questioned a single entry until the great storm of that winter arrived"
        _ = try await reply("core.open", ["filesDir": tempPath("a/files"), "cacheDir": tempPath("a/cache")])
        try addEpisode([(20_000, before), (25_000, after)], chapters: [
            MediaTimelineChapter(id: "c1", title: "The ledger", description: nil, startMs: 0, transcriptSegmentId: "s0")])
        try CoreContext.current().store.saveInterjection(Interjection(
            id: "p1", itemId: "episode", sessionId: "s", targetType: .item, targetId: "episode", createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0,
                                            anchorBefore: before, anchorAfter: after, mediaTimeMs: 25_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "completed", transcript: "Green leather.",
            cleanedTranscript: nil, displayText: "Green leather.", status: "active"))
        let sent = try await reply("sharing.export", [
            "itemId": "episode", "margins": [["id": "p1", "sendVoice": false]], "includeText": false, "record": false,
        ]) as? [String: Any]
        let path = try #require(sent?["path"] as? String)
        let read = try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: path), extractingAssetsTo: URL(fileURLWithPath: tempPath("read")))
        #expect(read.commentaryLayers.first?.interjections.first?.anchor.chapterTitle == "The ledger")

        // The friend's copy has a minute of advertising first.
        _ = try await reply("core.open", ["filesDir": tempPath("b/files"), "cacheDir": tempPath("b/cache")])
        try addEpisode([(80_000, before), (85_000, after)])
        let layer = try #require(try await reply("sharing.accept", ["path": path, "itemId": "episode"]) as? [String: Any])
        let margins = try #require(try await reply("sharing.margins", ["layerId": layer["id"] as Any]) as? [[String: Any]])
        let time = try #require(margins.first?["mediaTimeMs"] as? Int)
        #expect((84_000...86_000).contains(time), "placed at \(time)")
    }

    @Test func aSharedListeningMapLandsOnTheListenersOwnArticle() async throws {
        let text = "Harbours once kept their own hours by the water. Ledgers recorded each high tide with care.\n\n"
            + "Then the railway arrived and demanded a single national clock for every station along the line."
        let second = text.distance(from: text.startIndex, to: try #require(text.range(of: "Then the railway")).lowerBound)
        let proposal = try ListeningMapPacketBuilder.proposal(
            id: "map-1", generator: "test", languageCode: "en", createdAt: Date(),
            scenes: [.init(title: "Water hours", summary: "Tides set the time.", startChar: 0, endChar: second - 2),
                     .init(title: "Railway time", summary: "One clock for all.", startChar: second, endChar: text.count)],
            text: text)
        let identity = ListeningMapPacketBuilder.identity(
            itemType: .text, title: "Tides", canonicalURL: "https://example.com/tides", text: text)
        let prepared = try ListeningMapPacketBuilder.prepare(
            packageId: "map-package", createdAt: Date(), item: identity, proposal: proposal, senderDisplayLabel: "Dana")
        let path = tempPath("map.spokenmargins")
        try SpokenMarginsPackageArchive.write(prepared, to: URL(fileURLWithPath: path))

        _ = try await reply("core.open", ["filesDir": tempPath("c/files"), "cacheDir": tempPath("c/cache")])
        var item = Item(id: "article", title: "Tides", mediaType: "text", text: text,
                        externalReference: "https://example.com/tides", status: "ready")
        item.createdAt = Date()
        try CoreContext.current().store.saveItem(item)
        let preview = try #require(try await reply("sharing.preview", ["path": path, "extractTo": tempPath("x")]) as? [String: Any])
        #expect(preview["needs"] as? String == "map")
        #expect(preview["matchingItemId"] as? String == "article")
        let added = try #require(try await reply("sharing.acceptMap", ["path": path]) as? [String: Any])
        #expect(added["itemId"] as? String == "article")
        #expect(try CoreContext.current().store.loadListeningMap(itemId: "article")?.chapters.map(\.title)
            == ["Water hours", "Railway time"])
    }

    private func tempPath(_ name: String) -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("sharing-\(getpid())").appendingPathComponent(name).path
    }
}
