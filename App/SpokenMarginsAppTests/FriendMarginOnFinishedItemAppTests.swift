import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import XCTest
@testable import SpokenMarginsApp

/// #5701, the app half. A friend's web packet (one voice Margin at exactly the episode's length, anchored by media time
/// only, no evidence) imported onto a podcast episode the listener marked complete by hand, with the saved place at
/// 821 638 ms (98%) and five of their own Margins on it. On the owner's phone the item screen then offered only
/// "Continue" (`newSharedMargins` empty) and "Mark not complete" (the Library row's new count 0), yet playback played the
/// Margin. The SessionKit steps keep it new (`FriendMarginAtEpisodeEndStoreTests`), so this drives the real model: the
/// packet opened as a file is, the direct open or the confirm, the item screen it opens, then the same item opened again.
/// Each filter inside `newSharedMargins` prints its count, so a failure names the stage that dropped the Margin.
@MainActor
final class FriendMarginOnFinishedItemAppTests: XCTestCase {
    private let itemID = "item-5701-episode"
    private let durationMs = 829_640
    private let when = Date(timeIntervalSince1970: 1_780_000_000)
    private lazy var episode = SharedItemIdentity(
        itemType: .podcast, canonicalURL: "https://example.com/podcast/episodes/end-margin", title: "End Margin Episode",
        showTitle: "Example Show", episodeGUID: "end-margin-guid", enclosureURL: "https://example.com/podcast/end-margin.mp3",
        publishedAt: "2026-11-30T17:40:42Z", durationMs: durationMs)

    func testAFriendsMarginAtTheEpisodesEndStaysNewOnAFinishedEpisode() async throws {
        preserveVoiceDefaults()
        let root = FileManager.default.temporaryDirectory.appending(path: "friend-5701-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(),
                                  databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try model.libraryStoreForTesting()
        try seedFinishedEpisode(in: store)
        model.refreshLibraryRowsInBackground(mustPublish: true)
        await model.settleLibraryReload()
        try await pollUntil { model.libraryItems.contains { $0.id == self.itemID } }

        // The listener has the episode open, as on the phone, before the friend's file arrives.
        model.openItem(id: itemID)
        XCTAssertEqual(model.selectedItem.id, itemID)
        report("before import", model)

        let packetURL = try writeWebPacket(in: root)
        model.handleIncomingURL(packetURL)
        await model.waitForPackageStaging()
        let review = try XCTUnwrap(model.spokenMarginsPackageImportReview, "the packet was staged")
        print("[5701] staged: matchingItemId=\(review.matchingItemId ?? "nil") opensDirectly=\(review.opensDirectly)")
        XCTAssertEqual(review.matchingItemId, itemID, "the packet matches the listener's episode")
        if review.opensDirectly {
            let opening = try XCTUnwrap(model.openSharedPacketDirectlyIfReady(), "a file with nothing to decide opens directly")
            await opening.value
        } else {
            model.confirmSpokenMarginsPackageImport()
        }
        try await pollUntil { !model.isImportingSpokenMarginsPackage && model.spokenMarginsPackageImportReview == nil }
        XCTAssertNil(model.spokenMarginsPackageImportError)
        print("[5701] import diag=\(model.diagnostics["lastSpokenMarginsPackageImport"] ?? "nil")")
        try await pollUntil { model.selectedItem.id == self.itemID && !model.selectedItem.importedCommentaryLayers.isEmpty }
        await model.settleLibraryReload()
        try await pollUntil(timeout: .seconds(5)) { self.row(model)?.sharedMargins.new == 1 }
        report("after import (screen the import opened)", model)
        assertNew("after import", model)

        // The listener goes back and opens the episode again.
        model.openItem(id: itemID)
        await model.settleLibraryReload()
        report("after reopening", model)
        assertNew("after reopening", model)
    }

    // MARK: Assertions and the printed stages

    private func row(_ model: Gate1AppModel) -> LibraryItemRow? {
        model.libraryItems.first { $0.id == itemID }
    }

    private func assertNew(_ stage: String, _ model: Gate1AppModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(model.newSharedMargins(itemId: itemID).count, 1, "\(stage): newSharedMargins offers the friend's Margin", file: file, line: line)
        XCTAssertEqual(row(model)?.sharedMargins.new, 1, "\(stage): the Library row counts it new", file: file, line: line)
        XCTAssertEqual(row(model).flatMap(ItemQuickAction.completionAction(for:)), .markMarginsHeard,
                       "\(stage): the completion control offers Mark Margins Heard", file: file, line: line)
    }

    /// Every filter of `newSharedMargins` (Gate1AppModel+SharedMarginReview.swift:34-61), in order, and the row.
    private func report(_ stage: String, _ model: Gate1AppModel) {
        let item = model.selectedItem
        let records = item.importedCommentaryInterjections.values.flatMap { $0 }
        print("[5701] --- \(stage) ---")
        print("[5701] selectedItem.id=\(item.id) durationMs=\(item.mediaDurationMs.map(String.init) ?? "nil") isNativeAudio=\(item.isNativeAudio) startsOnMedia=\(item.startsOnMedia) layers=\(item.importedCommentaryLayers.count) records=\(records.count) ownOnScreen=\(item.interjections.count)")
        for layer in item.importedCommentaryLayers {
            print("[5701] layer \(layer.id) label=\(layer.displayLabel ?? "nil") item=\(layer.itemId ?? "nil") deleted=\(layer.deletedAt != nil) eligible=\(SharedMarginPrompts.isLayerPlaybackEligible(layer, records: item.importedCommentaryInterjections[layer.id] ?? []))")
            for record in item.importedCommentaryInterjections[layer.id] ?? [] {
                let audio = WrittenMarginReadings.audio(for: record, in: layer, voiceFile: model.resolvedApplicationSupportAssetURL(for:))
                print("[5701]   record \(record.packageScopedId) new=\(record.isNewToListener) firstHeardAt=\(String(describing: record.firstHeardAt)) playable=\(SharedMarginPrompts.isPlayable(record, in: layer)) plan=\(SharedMarginPrompts.plan(record, in: layer, durationMs: item.mediaDurationMs)) audioPath=\(record.audioPath ?? "nil") resolved=\(model.resolvedApplicationSupportAssetURL(for: record.audioPath ?? "")?.path ?? "nil") audioFile=\(audio.file?.path ?? "nil") echo=\(OwnMarginEchoes.isEcho(record, in: layer, ownIdentities: OwnMarginEchoes.identities(of: model.ownMargins(itemId: self.itemID))))")
            }
        }
        let dead = model.deadEpisodeEntries(itemId: itemID)
        let entries = SharedMarginReview.entries(
            layers: item.importedCommentaryLayers, records: item.importedCommentaryInterjections,
            ownMargins: model.ownMargins(itemId: itemID), durationMs: item.mediaDurationMs)
        let storeEntries = (try? model.libraryStoreForTesting()).flatMap {
            try? SharedMarginReview.entries(itemId: itemID, in: $0, ownMargins: model.ownMargins(itemId: itemID), hiddenSenders: model.hiddenSenders.current)
        }
        let clock = model.expectedReviewClock(itemId: itemID)
        let placeable = clock.map { SharedMarginReview.placeable(entries, on: $0) } ?? entries
        let withVoice = placeable.filter {
            WrittenMarginReadings.audio(for: $0.interjection, in: $0.layer, voiceFile: model.resolvedApplicationSupportAssetURL(for:)).file != nil
        }
        print("[5701] deadEpisodeEntries=\(dead.map { String($0.count) } ?? "nil (not dead)") snapshot.itemId=\(model.snapshot.itemId ?? "nil") status=\(model.snapshot.status)")
        print("[5701] selectedItem entries=\(entries.count) times=\(entries.map(\.mediaTimeMs)) storeEntries=\(storeEntries.map { String($0.count) } ?? "read failed")")
        print("[5701] expectedReviewClock=\(clock.map { "\($0)" } ?? "nil") placeable=\(placeable.count) withVoiceFile=\(withVoice.count)")
        print("[5701] newSharedMargins=\(model.newSharedMargins(itemId: itemID).count) itemScreenMarginsBehind=\(model.itemScreenMarginsBehindSavedPlace(itemId: itemID).count) savedPlaceAtEnd=\(model.selectedItemSavedPlaceIsAtEnd())")
        if let row = row(model) {
            print("[5701] row isCompleted=\(row.isCompleted) canMarkUnfinished=\(row.canMarkUnfinished) sharedMargins total=\(row.sharedMargins.total) new=\(row.sharedMargins.new) completionActions=\(ItemQuickAction.completionActions(for: row))")
        } else {
            print("[5701] row missing from libraryItems (\(model.libraryItems.count) rows)")
        }
    }

    // MARK: Seeding

    private func seedFinishedEpisode(in store: SQLiteSessionStore) throws {
        var item = Item(
            id: itemID, title: episode.title, mediaType: "transcript_backed_media", text: nil,
            externalReference: episode.canonicalURL ?? "", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: episode.enclosureURL ?? "", durationMs: durationMs))
        item.episodeGUID = episode.episodeGUID
        item.showTitle = episode.showTitle
        item.publishedAt = episode.publishedAt
        item.sourceCompletedAt = when // marked complete by hand
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "session-5701", itemId: itemID, createdAt: when, updatedAt: when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .transcriptBackedMedia, currentTargetId: itemID,
            position: Position(charOffset: 0, mediaTimeMs: 821_638), completionPercent: 98, playbackRate: 1))
        for index in 1...5 {
            let ms = index * 120_000
            try store.saveInterjection(Interjection(
                id: "ij-00\(index)", itemId: itemID, sessionId: "session-5701", targetType: .item, targetId: itemID,
                createdAt: when.addingTimeInterval(Double(index)), roughPercent: ms * 100 / durationMs,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: ms),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete",
                transcript: "My own Margin \(index).", cleanedTranscript: nil, displayText: "My own Margin \(index).",
                status: "active", captureKind: .written))
        }
    }

    /// A web packet as the web writes it: the episode by reference, one voice Margin at the episode's length, media only.
    private func writeWebPacket(in root: URL) throws -> URL {
        let voice = root.appending(path: "sam-voice.m4a")
        try writeSilentVoice(to: voice, seconds: 4)
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-end", interjectionId: "friend-margin", itemId: "friend-item", sessionId: "friend-session",
                createdAt: when, approvedTranscript: "Voice Margin at 13:49 in the episode", anchorBefore: "", anchorAfter: "",
                status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: durationMs, roughPercent: 100),
            representation: .originalAudio(sourceURL: voice, durationMs: 4_000))
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-end-margin-\(UUID().uuidString)", createdAt: when, item: episode, itemTransportSelection: .reference,
            selections: [selection], senderDisplayLabel: "Sam")
        let url = root.appending(path: "end-margin.spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return url
    }

    private func writeSilentVoice(to url: URL, seconds: Int) throws {
        let sampleRate = 24_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate) * AVAudioFrameCount(seconds)))
        buffer.frameLength = buffer.frameCapacity // zero-filled: silent
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        try file.write(from: buffer)
    }

    private func preserveVoiceDefaults() {
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey,
                    "supertonicVoicePendingTermsV1", "supertonicTTSMigrationV1", "ttsVoiceSelection", "ttsMode"]
        let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
        addTeardownBlock {
            for (key, value) in saved {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }
}
