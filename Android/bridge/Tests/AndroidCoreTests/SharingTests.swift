import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import Testing
@testable import AndroidCore

/// Extends the serialized suite, because every test here reopens the one Library the process has.
extension CoreDispatchSuites.CoreDispatchTests {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/fixtures/web-packets")
    }

    /// Real audio: a Mac decodes every voice file while reading a packet, so made-up bytes pass on Linux only (#6989).
    private var recordedVoice: URL { fixtures.appendingPathComponent("audio/voice-apple.m4a") }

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

    /// A link that never reached the server must leave no Margin marked as shared, or a later reply names a packet
    /// no friend has.
    @Test func onlyALinkTheServerTookMarksItsMarginsShared() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "I don't buy this.", voice: nil)
        _ = try await reply("links.agree", [:])
        defer { ClubTransportConfiguration.shared.testStub = nil }
        let input: [String: Any] = ["permit": "permit", "export": [
            "itemId": "mine", "margins": [["id": "session-mine::m1", "sendVoice": false]], "senderName": "Dana",
            "includeText": true, "record": false,
        ] as [String: Any]]
        func shared() throws -> Bool {
            try CoreContext.current().store.loadInterjections(itemId: "mine").contains { $0.sharedAs?.isEmpty == false }
        }

        ClubTransportConfiguration.shared.testStub = { _, _, _, _ in (503, Data(#"{"error":"full"}"#.utf8)) }
        let refused = try #require(try await reply("links.make", input) as? [String: Any])
        #expect(refused["url"] == nil)
        #expect(try !shared())

        let id = String(repeating: "a", count: 32)
        ClubTransportConfiguration.shared.testStub = { _, _, _, _ in
            (201, Data(#"{"id":"\#(id)","path":"/l/\#(id)","expiresAt":"2099-01-01T00:00:00Z"}"#.utf8))
        }
        let made = try #require(try await reply("links.make", input) as? [String: Any])
        #expect(made["url"] as? String != nil)
        #expect(try shared())
    }

    private var sea: String { "The sea was the first clock. Harbours kept their hours by it." }

    @Test func whatAndroidSendsOpensOnAnotherPhoneAndRepliesFindTheirWay() async throws {
        let root = try await freshLibrary()
        let voice = root.appendingPathComponent("files/voice.m4a")
        try FileManager.default.copyItem(at: recordedVoice, to: voice)
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "I don't buy this.", voice: voice)
        try addMargin("m2", item: "mine", words: nil, voice: voice)

        let sent = try await export("mine", margins: [
            ["id": "session-mine::m1", "sendVoice": true, "durationMs": 1500], ["id": "session-mine::m2", "sendVoice": true, "durationMs": 900],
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

        // Their answer, saved through the real Margin handlers with the id this list gave, and sent back.
        let itemId = try #require(layer["itemId"] as? String)
        let parent = try #require(margins.first?["id"] as? String)
        #expect(parent.hasPrefix("shared::"))
        let written = try #require(try await reply("margins.addWritten", [
            "itemId": itemId, "place": ["charStart": 0, "charEnd": 28], "text": "I do.",
            "replyToId": parent,
        ]) as? [String: Any])
        let answer = try await export(itemId, margins: [["id": try #require(written["id"] as? String), "sendVoice": false]])
        let back = try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: answer["path"] as! String), extractingAssetsTo: root.appendingPathComponent("back"))
        let digest = try #require(try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: path), extractingAssetsTo: root.appendingPathComponent("first")).manifest.contentDigest)
        #expect(back.conversations.flatMap { $0.replies.map(\.parentPackageDigest) } == [digest])
    }

    /// #6969 audit on 1e28300: a browser answer to a Margin on pasted text names no work, only a title. The preview
    /// offered the item holding the answered Margin, and Accept then refused it as not matching the Library. Accept now
    /// takes it, by the rule the preview and iOS's import use.
    @Test func aBrowserAnswerOnPastedTextIsTakenByTheItemThePreviewOffers() async throws {
        _ = try await freshLibrary()
        try addItem("pasted", text: sea)
        try addItem("other", text: sea)
        try CoreContext.current().store.saveInterjection(Interjection(
            id: "mine", itemId: "pasted", sessionId: "session-pasted", targetType: .item, targetId: "pasted", createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 28, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "completed", transcript: "Mine", cleanedTranscript: nil,
            displayText: "Mine", status: "active",
            sharedAs: [MarginPacketIdentity(packageDigest: String(repeating: "6969", count: 16), packageScopedId: "a-1")]))
        let path = fixtures.appendingPathComponent("web-answer-no-address.spokenmargins").path
        let preview = try #require(try await reply("sharing.preview", ["path": path, "extractTo": tempPath("answer")]) as? [String: Any])
        #expect(preview["matchingItemId"] as? String == "pasted")
        let layer = try #require(try await reply("sharing.accept", ["path": path]) as? [String: Any])
        #expect(layer["itemId"] as? String == "pasted")
        #expect(layer["marginCount"] as? Int == 1)
    }

    @Test func aVoiceThatCannotBeReadFailsTheWholePacket() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Words.", voice: URL(fileURLWithPath: "/nowhere/voice.m4a"))
        await #expect(throws: CoreFailure.self) {
            _ = try await export("mine", margins: [["id": "session-mine::m1", "sendVoice": true, "durationMs": 1500]])
        }
        #expect(try CoreContext.current().store.loadInterjections(itemId: "mine").allSatisfy { $0.sharedAs == nil })
        // Sent as words only, it goes.
        #expect(try await export("mine", margins: [["id": "session-mine::m1", "sendVoice": false]])["marginCount"] as? Int == 1)
    }

    @Test func textTravelsOnlyWhenTheListenerSaysSoAndABackupMarksNothing() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Words.", voice: nil)
        let withheld = try await export("mine", margins: [["id": "session-mine::m1", "sendVoice": false]], includeText: false, record: false)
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

extension CoreDispatchSuites.CoreDispatchTests {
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
            "itemId": "episode", "margins": [["id": "s::p1", "sendVoice": false]], "includeText": false, "record": false,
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

extension CoreDispatchSuites.CoreDispatchTests {
    private func save(_ id: String, session: String = "s1", item: String, status: String = "active", words: String?,
                      sharedAs: [MarginPacketIdentity]? = nil) throws {
        var margin = Interjection(
            id: id, itemId: item, sessionId: session, targetType: .item, targetId: item, createdAt: Date(),
            roughPercent: 0, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 8, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: words == nil ? "pending" : "completed",
            transcript: words, cleanedTranscript: nil, displayText: words, status: status)
        margin.sharedAs = sharedAs
        try CoreContext.current().store.saveInterjection(margin)
    }

    private func shareable(_ item: String) async throws -> [[String: Any]] {
        let info = try #require(try await reply("sharing.shareable", ["itemId": item]) as? [String: Any])
        return try #require(info["margins"] as? [[String: Any]])
    }

    @Test func anUnansweredMarkIsNeverListedAndRepeatedIdsStayApart() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try save("mark", item: "mine", status: Interjection.markStatus, words: nil)
        try save("ij-001", session: "s1", item: "mine", words: "First listen.")
        try save("ij-001", session: "s2", item: "mine", words: "Second listen.")
        let listed = try await shareable("mine")
        #expect(Set(listed.compactMap { $0["id"] as? String }) == ["s1::ij-001", "s2::ij-001"])
        let sent = try #require(try await reply("sharing.export", [
            "itemId": "mine", "margins": [["id": "s2::ij-001", "sendVoice": false]], "includeText": false, "record": false,
        ]) as? [String: Any])
        let read = try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: sent["path"] as! String), extractingAssetsTo: URL(fileURLWithPath: tempPath(UUID().uuidString)))
        #expect(read.commentaryLayers.first?.interjections.map { $0.defaultRepresentation?.approvedTranscript } == ["Second listen."])
    }

    @Test func aPodcastsTextNeverTravelsEvenWhenAskedFor() async throws {
        _ = try await freshLibrary()
        // A private feed's episode: no link that can be sent, and notes held as its text.
        var item = Item(id: "private", title: "Members only", mediaType: "podcast", text: sea,
                        externalReference: nil, status: "ready")
        item.media = ItemMedia(sourceType: .remoteStream, url: "https://example.com/feed/secret.mp3?token=abc", durationMs: 600_000)
        item.createdAt = Date()
        try CoreContext.current().store.saveItem(item)
        try save("p1", item: "private", words: "Mine.")
        let info = try #require(try await reply("sharing.shareable", ["itemId": "private"]) as? [String: Any])
        #expect(info["canIncludeText"] as? Bool == false)
        let sent = try #require(try await reply("sharing.export", [
            "itemId": "private", "margins": [["id": "s1::p1", "sendVoice": false]], "includeText": true, "record": false,
        ]) as? [String: Any])
        #expect(sent["includesText"] as? Bool == false)
        let read = try SpokenMarginsPackageArchive.read(
            from: URL(fileURLWithPath: sent["path"] as! String), extractingAssetsTo: URL(fileURLWithPath: tempPath(UUID().uuidString)))
        #expect(read.embeddedTextItems.isEmpty)
    }

    @Test func aFileCarryingTheListenersOwnMarginsDoesNotListThemAsAFriends() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try save("m1", item: "mine", words: "Mine, sent before.")
        let sent = try #require(try await reply("sharing.export", [
            "itemId": "mine", "margins": [["id": "s1::m1", "sendVoice": false]], "includeText": true, "record": true,
        ]) as? [String: Any])
        // The file comes back to the phone that made it.
        let layer = try #require(try await reply("sharing.accept", ["path": sent["path"] as Any, "itemId": "mine"]) as? [String: Any])
        #expect(layer["ownCopies"] as? Int == 1)
        #expect((try await reply("sharing.margins", ["layerId": layer["id"] as Any]) as? [Any])?.isEmpty == true)
    }

    @Test func aBackupListsWhatItCanAndCountsWhatItCannot() async throws {
        _ = try await freshLibrary()
        try addItem("kept", text: sea)
        try addItem("onlyMarks", text: sea)
        try addItem("trashed", text: sea)
        try save("a", item: "kept", words: "Kept.")
        try save("b", item: "onlyMarks", status: Interjection.markStatus, words: nil)
        try save("c", item: "trashed", words: "On a deleted item.")
        var gone = try CoreContext.current().store.loadItem(id: "trashed")
        gone.deletedAt = Date()
        try CoreContext.current().store.saveItem(gone)
        let found = try #require(try await reply("sharing.itemsWithMargins", [:]) as? [String: Any])
        #expect((found["items"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["kept"])
        #expect(found["deleted"] as? Int == 1)
    }

    /// #7010: a backup used to come back as a friend's Margins, which no later backup holds.
    @Test func aBackupComesBackAsTheListenersOwn() async throws {
        let root = try await freshLibrary()
        let voice = root.appendingPathComponent("files/voice.m4a")
        try FileManager.default.copyItem(at: recordedVoice, to: voice)
        let text = "🌊🌊 " + sea
        try addItem("mine", text: text)
        let start = try #require(text.range(of: "sea", options: .caseInsensitive)).lowerBound.utf16Offset(in: text)
        let written = try #require(try await reply("margins.addWritten", [
            "itemId": "mine", "place": ["charStart": start], "text": "I don't buy this.",
        ]) as? [String: Any])
        let spoken = try #require(try await reply("margins.addSpoken", [
            "itemId": "mine", "place": ["charStart": start], "audioPath": voice.path,
        ]) as? [String: Any])
        let ids = try [written, spoken].map { try #require($0["id"] as? String) }
        _ = try await reply("margins.transcribed", ["id": ids[1], "text": "Said out loud.", "words": [], "endedByPhrase": false])
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        for id in ids {
            let key = try MarginHandlers.ownKey(id)
            _ = try CoreContext.current().store.updateInterjection(id: key.margin, sessionId: key.session) { $0.createdAt = made }
        }
        let sent = try #require(try await reply("sharing.export", [
            "itemId": "mine", "includeText": true, "record": false, "isBackup": true,
            "margins": [["id": ids[0], "sendVoice": false], ["id": ids[1], "sendVoice": true, "durationMs": 1500]],
        ]) as? [String: Any])
        let path = try #require(sent["path"] as? String)
        func restore() async throws -> [Int?] {
            let put = try #require(try await reply("sharing.restoreOwn", ["path": path]) as? [String: Any])
            return [put["added"] as? Int, put["kept"] as? Int]
        }
        func check() async throws {
            #expect((try await reply("sharing.layers", [:]) as? [Any])?.isEmpty == true)
            let rows = try #require(try await reply("margins.list", [:]) as? [[String: Any]])
            #expect(Set(rows.compactMap { $0["text"] as? String }) == ["I don't buy this.", "Said out loud."])
            #expect(rows.count == 2 && rows.allSatisfy { $0["senderName"] == nil && $0["layerId"] == nil })
            #expect(rows.allSatisfy { ($0["place"] as? [String: Any])?["charStart"] as? Int == start })
            let kept = try #require(rows.compactMap { $0["audioPath"] as? String }.first)
            #expect(try Data(contentsOf: URL(fileURLWithPath: kept)) == Data(contentsOf: voice))
            let own = try CoreContext.current().store.loadInterjections(itemId: try #require(rows.first?["itemId"] as? String))
            #expect(own.allSatisfy { abs($0.createdAt.timeIntervalSince(made)) < 1 })
            // The next backup holds them.
            #expect(((try await reply("sharing.itemsWithMargins", [:]) as? [String: Any])?["items"] as? [Any])?.count == 1)
        }

        // The originals are still here.
        #expect(try await restore() == [0, 2])
        try await check()
        // A phone that has nothing, twice.
        _ = try await freshLibrary()
        #expect(try await restore() == [2, 0])
        #expect(try await restore() == [0, 2])
        try await check()
        // One that version 1 restored as a friend's.
        _ = try await freshLibrary()
        _ = try await reply("sharing.accept", ["path": path])
        #expect((try await reply("sharing.layers", [:]) as? [Any])?.count == 1)
        #expect(try await restore() == [2, 0])
        try await check()
    }

    /// Version 1 kept a Margin that two backups share in the first one's layer, and only the new ones in the second's.
    @Test func restoringOneBackupClearsWhatVersion1RestoredFromAnother() async throws {
        let root = try await freshLibrary()
        try addItem("mine", text: sea)
        func backUp(_ ids: [String], as name: String) async throws -> String {
            let sent = try #require(try await reply("sharing.export", [
                "itemId": "mine", "includeText": true, "record": false, "isBackup": true,
                "margins": ids.map { ["id": $0, "sendVoice": false] },
            ]) as? [String: Any])
            let kept = root.appendingPathComponent(name)
            try FileManager.default.copyItem(atPath: try #require(sent["path"] as? String), toPath: kept.path)
            return kept.path
        }
        func rows() async throws -> [String] {
            let all = try #require(try await reply("margins.list", [:]) as? [[String: Any]])
            return all.map { "\($0["layerId"] == nil ? "own" : "friend"): \($0["text"] as? String ?? "")" }.sorted()
        }
        // Made the way the app makes them: only a real session's id gives a Margin the token its copies share.
        var ids: [String] = []
        for words in ["One.", "Two.", "Three."] {
            let made = try await reply("margins.addWritten", ["itemId": "mine", "place": ["charStart": 0], "text": words])
            ids.append(try #require((made as? [String: Any])?["id"] as? String))
        }
        let first = try await backUp([ids[0], ids[1]], as: "first.spokenmargins")
        let second = try await backUp(ids, as: "second.spokenmargins")
        let later = try await backUp([ids[1], ids[2]], as: "later.spokenmargins")

        // Everything in the first backup is in the second, so nothing of it is left as a friend's.
        _ = try await freshLibrary()
        for path in [first, second] { _ = try await reply("sharing.accept", ["path": path]) }
        #expect(try await rows() == ["friend: One.", "friend: Three.", "friend: Two."])
        _ = try await reply("sharing.restoreOwn", ["path": second])
        #expect(try await rows() == ["own: One.", "own: Three.", "own: Two."])
        #expect((try await reply("sharing.layers", [:]) as? [Any])?.isEmpty == true)

        // A Margin only the first one holds stays, until that one is restored too.
        _ = try await freshLibrary()
        for path in [first, later] { _ = try await reply("sharing.accept", ["path": path]) }
        _ = try await reply("sharing.restoreOwn", ["path": later])
        #expect(try await rows() == ["friend: One.", "own: Three.", "own: Two."])
        _ = try await reply("sharing.restoreOwn", ["path": first])
        #expect(try await rows() == ["own: One.", "own: Three.", "own: Two."])
    }

    @Test func aFriendsNamedFileIsNeverRestoredAsTheListenersOwn() async throws {
        _ = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Dana's words.", voice: nil)
        let path = try #require(try await export("mine", margins: [["id": "session-mine::m1", "sendVoice": false]])["path"] as? String)
        await #expect(throws: CoreFailure.self) { try await reply("sharing.restoreOwn", ["path": path]) }
    }

    /// The time a Margin was made goes in the listener's own backup and in nothing sent to anyone.
    @Test func onlyABackupSaysWhenAMarginWasMade() async throws {
        let root = try await freshLibrary()
        try addItem("mine", text: sea)
        try addMargin("m1", item: "mine", words: "Then.", voice: nil)
        let made = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try CoreContext.current().store.updateInterjection(id: "m1", sessionId: "session-mine") { $0.createdAt = made }
        for (name, isBackup) in [("sent", false), ("backup", true)] {
            let file = try #require(try await reply("sharing.export", [
                "itemId": "mine", "includeText": true, "record": false, "isBackup": isBackup,
                "margins": [["id": "session-mine::m1", "sendVoice": false]],
            ]) as? [String: Any])
            let packet = try SpokenMarginsPackageArchive.read(
                from: URL(fileURLWithPath: file["path"] as! String), extractingAssetsTo: root.appendingPathComponent(name))
            let time = try #require(packet.commentaryLayers.first?.interjections.first?.createdAt)
            #expect((abs(time.timeIntervalSince(made)) < 1) == isBackup)
        }
    }
}
