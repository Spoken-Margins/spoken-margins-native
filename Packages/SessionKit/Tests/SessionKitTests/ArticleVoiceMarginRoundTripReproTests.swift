import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// Repro attempt (#5400): a voice Margin and a written Margin on an article read aloud by the on-device voice, shared as
/// a packet and placed on a friend's copy of the same article whose exact-edition digest differs. Each case drives the
/// real `SessionEngine` (with the test audio fakes), the real `SharedMarginExport.anchor`, the real
/// `SpokenMarginsPackageBuilder`, and the real `ImportedItemResolver`/`PortableArticleAnchorResolver`.
///
/// Observed (2026-11-30): a Margin on an ordinary sentence places on either edition, by live speech or prepared narration.
/// A voice Margin whose anchor is zero-width (start == end: read to the very end, or recorded while a prepared overview
/// or footnote aside plays) exports no quote and ends `.unresolved` even on a byte-identical copy. Those cases fail here
/// on purpose: this is a repro, not a guard.
///
/// Skipped: the share sheet's draft and audio re-encode (the voice Margin travels as text only here; the representation
/// does not touch the anchor, `SharingFoundation.swift` writes `selection.anchor.bounded(...)` either way), and the
/// Supertonic render itself (the prepared narration timeline is built by hand in `AssembledNarrationTimeline`'s shape).
final class ArticleVoiceMarginRoundTripReproTests: XCTestCase {
    private let sentences = [
        "Harbours shelter small fishing boats from winter storms.",
        "Gulls circle the old stone pier at dawn.",
        "The lighthouse keeper logs every passing ship by hand.",
        "Tourists arrive each summer for the regatta."
    ]
    private var text: String { sentences.joined(separator: " ") }
    private let url = "https://example.com/harbour"

    // MARK: Live speech (.itemTextTTS)

    func testLiveSpeechVoiceAndWrittenMarginsBothPlaceOnAnotherEdition() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = RecordingAudioClient()
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"]
            ]),
            repository: store, audio: audio
        )
        let started = try engine.startSession(itemId: item.id)
        XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue)
        let sessionId = try XCTUnwrap(started.sessionId)

        // Voice Margin in the third sentence, a few words in.
        audio.currentOffset = offset(ofSentence: 2) + "The lighthouse ".count
        _ = try engine.syncPlaybackProgress()
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
        // Written Margin in the second sentence.
        audio.currentOffset = offset(ofSentence: 1) + "Gulls ".count
        _ = try engine.syncPlaybackProgress()
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "live")
    }

    /// A voice Margin when the on-device voice has read to the very end of the article (the speech offset is the
    /// text's length), then a written Margin earlier on.
    func testLiveSpeechVoiceMarginAtTheEndOfTheArticlePlacesOnAnotherEdition() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = RecordingAudioClient()
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"]
            ]),
            repository: store, audio: audio
        )
        let started = try engine.startSession(itemId: item.id)
        let sessionId = try XCTUnwrap(started.sessionId)
        audio.currentOffset = text.count
        _ = try engine.syncPlaybackProgress()
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
        audio.currentOffset = offset(ofSentence: 1) + "Gulls ".count
        _ = try engine.syncPlaybackProgress()
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "live-end")
    }

    // MARK: Prepared narration (.transcriptBackedMedia on generated audio)

    func testPreparedNarrationVoiceAndWrittenMarginsBothPlaceOnAnotherEdition() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = RecordingAudioClient()
        let engine = preparedEngine(store: store, audio: audio, prepared: preparedNarration(overview: nil, aside: false))
        let started = try engine.startSession(itemId: item.id)
        XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue, "prepared narration plays")
        let sessionId = try XCTUnwrap(started.sessionId)

        try move(engine, audio, to: 2 * 4_000 + 1_500) // third sentence
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
        try move(engine, audio, to: 1 * 4_000 + 1_500) // second sentence
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "prepared")
    }

    /// The voice speaks an overview before the article (#prefix canonicalization) and a footnote aside: their segments
    /// have an empty character range. A voice Margin recorded while either plays.
    func testPreparedNarrationVoiceMarginInOverviewOrAsidePlacesOnAnotherEdition() throws {
        for (label, timeMs) in [("overview", 1_000), ("aside", 4_000 + 4 * 4_000 + 1_500)] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
            let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
            try store.saveItem(item)
            let audio = RecordingAudioClient()
            let overview = "An overview of the article. "
            let raw = preparedNarration(overview: overview, aside: true)
            let prepared = try XCTUnwrap(raw.canonicalized(toItemText: text), "the app canonicalizes before attaching")
            let engine = preparedEngine(store: store, audio: audio, prepared: prepared)
            let started = try engine.startSession(itemId: item.id)
            XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue)
            let sessionId = try XCTUnwrap(started.sessionId)

            try move(engine, audio, to: timeMs)
            _ = try engine.beginInterjection()
            _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
            try move(engine, audio, to: 4_000 + 4_000 + 1_500) // second article sentence (overview took 0..<4000)
            let capture = try engine.beginWrittenInterjection()
            _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

            try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "prepared-\(label)")
        }
    }

    // MARK: Round trip

    private func roundTrip(store: SQLiteSessionStore, itemId: String, sessionId: String, label: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
        let margins = try store.loadInterjections(sessionId: sessionId).filter { $0.status == "active" }
        let voice = try XCTUnwrap(margins.first { $0.captureKind != .written }, "\(label): voice Margin", file: file, line: line)
        let written = try XCTUnwrap(margins.first { $0.captureKind == .written }, "\(label): written Margin", file: file, line: line)
        let stored = try store.loadItem(id: itemId)
        // As ItemDetailLoader derives it for the share sheet.
        let isNativeAudio = stored.media?.sourceType == .nativeMediaFile || stored.media?.sourceType == .remoteStream
        let date = Date(timeIntervalSince1970: 1_777_000_000)
        var selections: [ReviewedInterjectionSelection] = []
        for (index, margin) in [voice, written].enumerated() {
            let anchor = SharedMarginExport.anchor(
                for: margin, item: stored, isNativeAudio: isNativeAudio, mediaChapters: [], machineEvidenceAssetIds: [])
            print("REPRO5400 \(label) \(margin.captureKind == .written ? "written" : "voice") stored: type=\(margin.anchor.anchorType) start=\(margin.anchor.startChar) end=\(margin.anchor.endChar) media=\(margin.anchor.mediaTimeMs.map(String.init) ?? "nil") seg=\(margin.anchor.transcriptSegmentId ?? "nil") before=\(margin.anchor.anchorBefore.debugDescription)")
            print("REPRO5400 \(label) \(margin.captureKind == .written ? "written" : "voice") exported: type=\(anchor.anchorType) start=\(anchor.startChar.map(String.init) ?? "nil") end=\(anchor.endChar.map(String.init) ?? "nil") exactText=\(anchor.exactText.debugDescription)")
            selections.append(.init(
                packageScopedId: String(format: "margin-%04d", index + 1),
                revision: InterjectionShareRevision(
                    id: "revision-\(index)", interjectionId: margin.id, itemId: itemId, sessionId: sessionId,
                    createdAt: date, approvedTranscript: margin.displayText ?? "A spoken thought.",
                    cleanedAudioPath: nil, cleanedAudioDurationMs: nil,
                    anchorBefore: margin.anchor.anchorBefore, anchorAfter: margin.anchor.anchorAfter, status: .senderApproved),
                anchor: anchor, representation: .textOnly))
        }
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-\(label)", createdAt: date,
            item: SharedItemIdentityBuilder.exportIdentity(for: stored, draftEditionDigests: [nil, nil]),
            itemTransportSelection: .reference, selections: selections)
        let layerData = try XCTUnwrap(prepared.artifactData["artifacts/commentary-layer.json"])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let layer = try decoder.decode(SharedCommentaryLayerArtifact.self, from: layerData)

        // The friend's copy: the same article fetched on its own. Same words; once byte-identical, once with a trailing
        // newline so its exact-edition digest differs.
        for (edition, friendText) in [("same-edition", text), ("other-edition", text + "\n")] {
            let friend = Item(id: "friend", title: "A harbour", mediaType: "text", text: friendText, externalReference: url, status: "ready")
            let resolution = ImportedItemResolver.resolve(
                item: prepared.manifest.item, interjections: layer.interjections,
                against: SharedItemIdentityBuilder.localIdentity(for: friend), itemText: friendText)
            for (id, kind) in [("margin-0001", "voice"), ("margin-0002", "written")] {
                let placed: ImportedAnchorResolution? = resolution.anchorsByPackageScopedId[id]
                print("REPRO5400 \(label) \(kind) \(edition): status=\(resolution.status) class=\(placed.map { "\($0.evidenceClass)" } ?? "nil") localStartChar=\(placed?.localStartChar.map(String.init) ?? "nil") line=\(placed.map { SharedMarginPlacementWording.line(for: $0) } ?? "nil")")
                XCTAssertEqual(placed?.evidenceClass, .articleTextVerified, "\(label) \(kind) \(edition)", file: file, line: line)
                XCTAssertNotNil(placed?.localStartChar, "\(label) \(kind) \(edition)", file: file, line: line)
            }
        }
    }

    // MARK: Helpers

    /// A listener's seek, then the player's clock there: the engine refuses an unsolicited backward clock sample.
    private func move(_ engine: SessionEngine, _ audio: RecordingAudioClient, to mediaTimeMs: Int) throws {
        _ = try engine.seekMedia(toMediaTimeMs: mediaTimeMs)
        audio.currentMediaTimeValue = mediaTimeMs
        _ = try engine.syncPlaybackProgress()
    }

    private func offset(ofSentence index: Int) -> Int {
        sentences.prefix(index).reduce(0) { $0 + $1.count + 1 }
    }

    /// One segment per sentence, 4 s each, char ranges into the article (as `AssembledNarrationTimeline` writes them).
    /// With `overview`, an overview segment comes first and every offset is in overview + article (the app's
    /// `canonicalized(toItemText:)` then collapses the overview to 0..<0). With `aside`, a footnote aside with an empty
    /// range follows the last sentence.
    private func preparedNarration(overview: String?, aside: Bool) -> PreparedTextAudio {
        var segments: [MediaTimelineSegment] = []
        var ms = 0
        let shift = overview?.count ?? 0
        if let overview {
            segments.append(MediaTimelineSegment(id: "supertonic-seg-0000", startMs: 0, endMs: 4_000, startChar: 0, endChar: overview.count - 1, text: overview.trimmingCharacters(in: .whitespaces)))
            ms = 4_000
        }
        for (index, sentence) in sentences.enumerated() {
            let start = shift + offset(ofSentence: index)
            segments.append(MediaTimelineSegment(id: String(format: "supertonic-seg-%04d", index + 1), startMs: ms, endMs: ms + 4_000, startChar: start, endChar: start + sentence.count, text: sentence))
            ms += 4_000
        }
        if aside {
            let end = shift + text.count
            segments.append(MediaTimelineSegment(id: "supertonic-seg-aside", startMs: ms, endMs: ms + 3_000, startChar: end, endChar: end, text: "Footnote one. A note."))
            ms += 3_000
        }
        let media = ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///tmp/repro5400.m4a", durationMs: ms, nativeMediaId: "file:///tmp/repro5400.m4a")
        return PreparedTextAudio(
            normalizedText: (overview ?? "") + text, media: media,
            timeline: TranscriptTimeline(segments: segments, chapters: [], durationMs: ms))
    }

    private func preparedEngine(store: SQLiteSessionStore, audio: RecordingAudioClient, prepared: PreparedTextAudio) -> SessionEngine {
        SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
                "sync": ["canonical_persistence"],
                "playback": ["realtime_tts", "prerendered_audio", "native_media"],
                "timeline": ["transcript_segments", "media_time", "chapter_timing"],
                "interjection": ["record_audio", "capture_transcript_anchor", "capture_text_anchor"]
            ]),
            repository: store, audio: audio, textAudio: FixedTextAudio(prepared: prepared)
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("repro5400-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private final class FixedTextAudio: TextAudioPreparationClient, @unchecked Sendable {
    let prepared: PreparedTextAudio
    init(prepared: PreparedTextAudio) { self.prepared = prepared }
    func prepareTextAudio(itemId: String, title: String, text: String) throws -> PreparedTextAudio? { prepared }
}
