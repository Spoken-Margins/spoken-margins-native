import Foundation
import SessionKit
import SessionKitPersistence
import Testing
@testable import AndroidCore

/// The Library handlers against a real store of their own, so these run beside the tests that open the shared one.
struct LibraryTests {
    private let context: CoreContext
    private var store: SQLiteSessionStore { context.store }

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        try store.migrate()
        context = CoreContext(store: store, files: root, cache: root.appendingPathComponent("cache"))
    }

    private func text(_ id: String, _ body: String) throws {
        var item = Item(id: id, title: id, mediaType: "text", text: body, externalReference: nil, status: "ready")
        item.createdAt = Date(timeIntervalSince1970: 1_000)
        try store.saveItem(item)
    }

    private func episode(_ id: String, durationMs: Int?) throws {
        var item = Item(id: id, title: id, mediaType: "transcript_backed_media", text: nil, externalReference: nil, status: "ready")
        item.media = ItemMedia(sourceType: .remoteStream, url: "https://example.com/\(id).mp3", durationMs: durationMs)
        item.createdAt = Date(timeIntervalSince1970: 1_000)
        try store.saveItem(item)
    }

    private func save(_ id: String, session: String? = nil, time: Int? = nil, char: Int? = nil, duration: Int? = nil,
                      ended: Bool = false, at now: Date = Date()) throws -> ListeningHandlers.Place {
        try ListeningHandlers.save(
            .init(itemId: id, sessionId: session, mediaTimeMs: time, charStart: char, durationMs: duration, ended: ended),
            store: store, now: now)
    }

    @Test func aPlaceInARecordingIsWhereContinueStarts() throws {
        try episode("e", durationMs: 100_000)
        let first = try save("e", time: 40_000)
        #expect(first.percent == 40)
        // A save without the session's id goes on in the same session.
        let second = try save("e", time: 41_000)
        #expect(second.sessionId == first.sessionId)
        let place = try ListeningHandlers.place(itemId: "e", store: store)
        #expect(place.mediaTimeMs == 41_000 && place.sessionId == first.sessionId && !place.finished)
        #expect(try store.loadSessions(itemId: "e").count == 1)
    }

    @Test func reachingTheEndFinishesTheItemAndTheNextPlayStartsOver() throws {
        try episode("e", durationMs: 100_000)
        let place = try save("e", time: 99_500)
        #expect(place.finished)
        #expect(try store.loadItem(id: "e").sourceCompletedAt != nil)
        _ = try save("e", session: place.sessionId, time: 100_000, ended: true)
        let next = try ListeningHandlers.place(itemId: "e", store: store)
        #expect(next.sessionId == nil && next.mediaTimeMs == 0 && next.finished)
    }

    @Test func aRecordingOfUnknownLengthIsNeverFinishedByASeek() throws {
        try episode("e", durationMs: nil)
        let place = try save("e", time: 3_000_000)
        #expect(place.percent == 0 && !place.finished)
        // The player's length, once it has one, is kept on the item.
        #expect(try save("e", session: place.sessionId, time: 30_000, duration: 60_000).percent == 50)
        #expect(try store.loadItem(id: "e").media?.durationMs == 60_000)
    }

    @Test func textPlacesCrossTheBridgeInUTF16() throws {
        // "🌊" is one Swift Character and two UTF-16 units; the family is one and eleven.
        let body = "🌊 tide 👨‍👩‍👧‍👦 and more words after it."
        try text("t", body)
        let start = (body as NSString).range(of: "and").location
        let saved = try save("t", char: start)
        #expect(saved.charStart == start)
        let stored = try #require(try store.loadSessions(itemId: "t").first)
        #expect(stored.position.charOffset == body.distance(from: body.startIndex, to: body.range(of: "and")!.lowerBound))
        #expect(try ListeningHandlers.place(itemId: "t", store: store).charStart == start)
        let offsets = LibraryTextOffsets(body)
        #expect(offsets.character(utf16: 1) == 0) // inside the wave
        #expect(offsets.character(utf16: 999) == body.count)
    }

    @Test func itemTextIsCutIntoPassages() throws {
        try text("t", "Tides 🌊\n\nThe sea was the first clock.\n\nA pilot read it.")
        let read = try #require(try LibraryHandlers.text(itemId: "t", store: store))
        let units = read.text as NSString
        #expect(read.blocks.map { units.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)) }
            == ["Tides 🌊", "The sea was the first clock.", "A pilot read it."])
    }

    @Test func onlyATrashedItemIsDeletedForGoodAndItsRecordingsGoWithIt() async throws {
        try text("t", "Words.")
        let audio = context.files.appendingPathComponent("SpokenMargins/Recordings/a.m4a")
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("voice".utf8).write(to: audio)
        let session = try #require(try save("t", char: 0).sessionId)
        try store.saveInterjection(Interjection(
            id: "m", itemId: "t", sessionId: session, targetType: .item, targetId: "t", createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: ""),
            audioPath: "SpokenMargins/Recordings/a.m4a", audioStatus: "ready", transcriptionStatus: "none",
            transcript: nil, cleanedTranscript: nil, displayText: nil, status: "active"))

        let kept = context.files.appendingPathComponent(LibraryHandlers.untrimmedRecordings, isDirectory: true)
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let whole = kept.appendingPathComponent("a.m4a"), another = kept.appendingPathComponent("b.m4a")
        for file in [whole, another] { try Data([1]).write(to: file) }

        await #expect(throws: CoreFailure.self) { try await LibraryHandlers.deleteForever(["t"], context: context) }
        #expect(FileManager.default.fileExists(atPath: audio.path))

        try store.moveItemToTrash(id: "t")
        try await LibraryHandlers.deleteForever(["t"], context: context)
        #expect(try store.loadItemSummary(id: "t") == nil)
        #expect(try store.loadSessions(itemId: "t").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(!FileManager.default.fileExists(atPath: whole.path), "the recording as it was before the cut goes too")
        #expect(FileManager.default.fileExists(atPath: another.path))
    }

    private func start(_ id: String, transport: String, userInitiated: Bool = false, wifiOnly: Bool = true)
        throws -> LibraryDownloadHandlers.Plan {
        try LibraryDownloadHandlers.start(
            .init(itemId: id, userInitiated: userInitiated, transport: transport, wifiOnly: wifiOnly), context: context)
    }

    private func finish(_ id: String, _ bytes: Data, limit: Int64? = nil) throws -> [String] {
        let staged = context.files.appendingPathComponent("\(UUID().uuidString).mp3")
        try bytes.write(to: staged)
        return try LibraryDownloadHandlers.finish(
            .init(itemId: id, path: staged.path, ok: true, limitBytes: limit), context: context).evicted
    }

    @Test func theIPhoneRuleDecidesWhatDownloads() throws {
        try episode("e", durationMs: 1_000)
        try text("t", "Words.")
        #expect(try start("t", transport: "wifi").action == "none")
        #expect(try start("e", transport: "cellular").action == "streamOnly")
        #expect(try start("e", transport: "other").action == "waitForWiFi")
        #expect(try start("e", transport: "cellular", userInitiated: true).action == "download")
        #expect(try start("e", transport: "cellular", wifiOnly: false).action == "download")
        #expect(try start("e", transport: "unavailable", wifiOnly: false).action == "waitForWiFi")
    }

    @Test func aWebPageIsNeverKeptAsAnEpisodeAndTheOldestMakesRoom() throws {
        try episode("a", durationMs: 1_000)
        try episode("b", durationMs: 1_000)
        _ = try start("a", transport: "wifi")
        _ = try finish("a", Data("<!DOCTYPE html><html>Sign in</html>".utf8))
        #expect(try store.loadPodcastDownload(itemId: "a")?.state == .failed)

        let audio = Data([0x49, 0x44, 0x33]) + Data(repeating: 0, count: 1_000)
        _ = try start("a", transport: "wifi")
        #expect(try finish("a", audio).isEmpty)
        let row = try #require(try LibraryHandlers.rows(context).first { $0.row.id == "a" }?.row)
        #expect(row.downloaded && row.downloadState == "available_offline")

        _ = try start("b", transport: "wifi")
        #expect(try finish("b", audio, limit: 1_500) == ["a"])
        #expect(try store.loadPodcastDownload(itemId: "a")?.state == .evicted)
        #expect(!FileManager.default.fileExists(atPath: try #require(row.downloadPath)))
    }

    @Test func deleteForeverTakesThePDFPicturesAndFinishesItsRecord() async throws {
        try text("paper", "A table.")
        let clips = context.files.appendingPathComponent("SpokenMargins/PDFClips/paper", isDirectory: true)
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        try Data([1]).write(to: clips.appendingPathComponent("1.png"))
        try store.moveItemToTrash(id: "paper")
        try await LibraryHandlers.deleteForever(["paper"], context: context)
        #expect(!FileManager.default.fileExists(atPath: clips.path))
        // A root the purge doesn't know leaves its record to be tried again at every launch.
        let journal = context.files.appendingPathComponent("SpokenMargins/PurgeJournal")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: journal.path)) ?? []).isEmpty)
    }

    @Test func deleteForeverTakesACopiedRecordingOfEveryTypeAndroidImports() async throws {
        let folder = context.files.appendingPathComponent("Audiobooks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for ext in ["mp3", "aac", "wav", "ogg", "opus", "flac"] {
            let id = "book-\(ext)"
            try text(id, "A recording.")
            let file = folder.appendingPathComponent("\(id).\(ext)")
            try Data([1]).write(to: file)
            try store.saveOwnedOfflineAsset(OwnedOfflineAsset(id: "copy-\(id)", itemId: id, category: .audiobook,
                relativePath: "Audiobooks/\(id).\(ext)", byteCount: 1, isReproducible: false))
            try store.moveItemToTrash(id: id)
            try await LibraryHandlers.deleteForever([id], context: context)
            #expect(!FileManager.default.fileExists(atPath: file.path), "\(ext)")
        }
    }

    @Test func theStorageBudgetRulesLaterDownloadsAndASmallerOneActsAtOnce() throws {
        for id in ["a", "b"] {
            try episode(id, durationMs: 1_000)
            _ = try start(id, transport: "wifi")
        }
        _ = try LibraryDownloadHandlers.trim(limitBytes: 1_500, context: context)
        #expect(try finish("a", Data(repeating: 0, count: 1_000)).isEmpty)
        // No limit comes with a finish from the background worker.
        #expect(try finish("b", Data(repeating: 0, count: 1_000)) == ["a"])
        #expect(try LibraryDownloadHandlers.trim(limitBytes: 500, context: context).evicted == ["b"])
    }

    @Test func aDownloadRemovedWhileItCameDownStaysRemoved() throws {
        try episode("e", durationMs: 1_000)
        _ = try start("e", transport: "wifi")
        var record = try #require(try store.loadPodcastDownload(itemId: "e"))
        record.state = .evicted
        try store.savePodcastDownload(record)
        _ = try finish("e", Data(repeating: 0, count: 100))
        #expect(try LibraryHandlers.rows(context).first?.row.downloaded == false)
    }
}
