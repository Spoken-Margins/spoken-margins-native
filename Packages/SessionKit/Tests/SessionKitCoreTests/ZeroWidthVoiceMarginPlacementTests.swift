import Foundation
import XCTest
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// A voice Margin on an article read aloud, shared as a packet and placed on a friend's copy (#5558, found on #5400).
/// Each case drives the real `SessionEngine` (with a test audio fake), the real `SharedMarginExport.anchor`, the real
/// `SpokenMarginsPackageBuilder`, and the real `ImportedItemResolver`/`PortableArticleAnchorResolver`, against a
/// byte-identical copy and a copy whose exact-edition digest differs.
///
/// A voice Margin whose stored anchor is zero-width (start == end: read to the very end, or recorded while a prepared
/// overview or footnote aside plays) exported no quote and ended `.unresolved` even on the identical copy. It now travels
/// as the sentence starting at its point (the last sentence at the very end) and is placed there.
///
/// Skipped: the share sheet's draft and audio re-encode (the voice Margin travels as text only here; the representation
/// does not touch the anchor), and the Supertonic render itself (the prepared narration timeline is built by hand in
/// `AssembledNarrationTimeline`'s shape).
final class ZeroWidthVoiceMarginPlacementTests: XCTestCase {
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
        let audio = PointAudioClient()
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

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "live", voiceQuote: nil)
    }

    /// A voice Margin when the on-device voice has read to the very end of the article (the speech offset is the
    /// text's length), then a written Margin earlier on.
    func testLiveSpeechVoiceMarginAtTheEndOfTheArticlePlacesOnAnotherEdition() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = PointAudioClient()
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

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "live-end", voiceQuote: sentences[3])
    }

    // MARK: Prepared narration (.transcriptBackedMedia on generated audio)

    func testPreparedNarrationVoiceAndWrittenMarginsBothPlaceOnAnotherEdition() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = PointAudioClient()
        let engine = preparedEngine(store: store, audio: audio, prepared: preparedNarration(overview: nil, asideBefore: nil))
        let started = try engine.startSession(itemId: item.id)
        XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue, "prepared narration plays")
        let sessionId = try XCTUnwrap(started.sessionId)

        try move(engine, audio, to: 2 * 4_000 + 1_500) // third sentence
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
        try move(engine, audio, to: 1 * 4_000 + 1_500) // second sentence
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "prepared", voiceQuote: nil)
    }

    /// The voice speaks an overview before the article (#prefix canonicalization) and a footnote aside: their segments
    /// have an empty character range. A voice Margin recorded while either plays.
    func testPreparedNarrationVoiceMarginInOverviewOrAsidePlacesOnAnotherEdition() throws {
        for (label, timeMs, quote) in [("overview", 1_000, sentences[0]), ("aside", 4_000 + 4 * 4_000 + 1_500, sentences[3])] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
            let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
            try store.saveItem(item)
            let audio = PointAudioClient()
            let overview = "An overview of the article. "
            let raw = preparedNarration(overview: overview, asideBefore: sentences.count)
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

            try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "prepared-\(label)", voiceQuote: quote)
        }
    }

    /// A footnote aside in the middle of the article (audit on 0706e54): it plays after the cited sentence and before the
    /// next one, and starts where the next one does. A voice Margin recorded during it must not travel as the cited
    /// sentence, or the friend's copy would play it before the friend heard that sentence or the aside it answers.
    func testPreparedNarrationVoiceMarginInAMidArticleAsideStartsWhereTheAsideDoes() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        try store.saveItem(item)
        let audio = PointAudioClient()
        let engine = preparedEngine(store: store, audio: audio, prepared: preparedNarration(overview: nil, asideBefore: 2))
        let started = try engine.startSession(itemId: item.id)
        XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue)
        let sessionId = try XCTUnwrap(started.sessionId)

        try move(engine, audio, to: 2 * 4_000 + 1_500) // in the aside, after sentences 0 and 1
        _ = try engine.beginInterjection()
        _ = try engine.finishInterjection(audioRef: "interjections/voice.m4a")
        let voice = try XCTUnwrap(try store.loadInterjections(sessionId: sessionId).first { $0.status == "active" })
        XCTAssertEqual([voice.anchor.startChar, voice.anchor.endChar], [offset(ofSentence: 2), offset(ofSentence: 2)],
                       "the aside's point is where the next sentence starts")
        let anchor = SharedMarginExport.anchor(
            for: voice, item: try store.loadItem(id: item.id), isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: [])
        XCTAssertEqual(anchor.startChar, offset(ofSentence: 2), "the start sent is the sender's point, not the sentence before")
        XCTAssertEqual(anchor.exactText, sentences[2])
        try move(engine, audio, to: 1 * 4_000 + 1_500) // second sentence
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A written thought.")

        try roundTrip(store: store, itemId: item.id, sessionId: sessionId, label: "prepared-mid-aside", voiceQuote: sentences[2])
    }

    // MARK: Round trip

    /// `voiceQuote` is the article text a zero-width voice Margin must be placed on, on both copies.
    private func roundTrip(store: SQLiteSessionStore, itemId: String, sessionId: String, label: String, voiceQuote: String?,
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
            // The quote is exactly the text at the offsets sent: the last shipped build's exact-edition check needs it.
            let start = try XCTUnwrap(anchor.startChar, file: file, line: line)
            let end = try XCTUnwrap(anchor.endChar, file: file, line: line)
            XCTAssertGreaterThan(end, start, "\(label): a non-empty range travels", file: file, line: line)
            XCTAssertEqual(anchor.exactText, PointAnchorSpan.slice(text, start..<end), "\(label)", file: file, line: line)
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
                XCTAssertEqual(placed?.evidenceClass, .articleTextVerified, "\(label) \(kind) \(edition)", file: file, line: line)
                XCTAssertNotNil(placed?.localStartChar, "\(label) \(kind) \(edition)", file: file, line: line)
                // The friend's Reply, Margins-tab Play and go-to take the passage matched in their copy, never the sender's
                // narration time: that clock is another voice's, and a text session can't seek to it (#6425).
                let record = try XCTUnwrap(layer.interjections.first { $0.packageScopedId == id }, file: file, line: line)
                let imported = ImportedCommentaryInterjection(
                    id: "imported-\(id)", layerId: "layer", packageScopedId: id, createdAt: record.createdAt,
                    anchorEvidence: record.anchor, approvedTranscript: "A thought.",
                    resolution: placed ?? ImportedAnchorResolution(evidenceClass: .unresolved))
                if let start = placed?.localStartChar {
                    XCTAssertEqual(SharedMarginReplyPlace(imported), .text(charOffset: start),
                                   "\(label) \(kind) \(edition): reply place", file: file, line: line)
                    XCTAssertEqual(SharedMarginListPlay(imported), .textPassage,
                                   "\(label) \(kind) \(edition): Margins tab play", file: file, line: line)
                }
                if kind == "voice", let voiceQuote, let start = placed?.localStartChar, let end = placed?.localEndChar, end > start {
                    XCTAssertEqual(PointAnchorSpan.slice(friendText, start..<end).trimmingCharacters(in: .whitespaces),
                                   voiceQuote, "\(label) voice \(edition)", file: file, line: line)
                }
            }
        }
    }

    // MARK: Packets from builds before #5558

    /// A zero-width anchor with no quote, as an older build sent it: placed by its offset on the sender's exact edition,
    /// and by the text before it (or after it) on another edition when that text occurs once.
    func testOlderPacketsZeroWidthAnchorPlacesWhereItsContextAllows() {
        let digest = PortableArticleAnchorResolver.exactEditionSHA256(text)
        let other = "A note from the editor. " + text + "\n"
        let atEnd = PortableAnchorEvidence(
            anchorType: .text, startChar: text.count, endChar: text.count,
            prefix: "passing ship by hand. Tourists arrive each summer for the regatta.")
        let inAside = PortableAnchorEvidence(
            anchorType: .transcript, startChar: text.count, endChar: text.count, prefix: "Footnote one. A note.")
        let inOverview = PortableAnchorEvidence(
            anchorType: .transcript, startChar: 0, endChar: 0,
            prefix: "An overview of the article.", suffix: "Harbours shelter small fishing boats from winter storms.")
        let midAside = PortableAnchorEvidence(
            anchorType: .transcript, startChar: offset(ofSentence: 2), endChar: offset(ofSentence: 2),
            prefix: "Gulls circle the old stone pier at dawn.", suffix: "The lighthouse keeper logs every passing ship by hand.")
        let turn = PortableAnchorEvidence(anchorType: .turn, startChar: text.count, endChar: text.count)
        let cases: [(String, PortableAnchorEvidence, String, String?)] = [
            ("mid-article aside, same edition: starts at the point", midAside, text, sentences[2]),
            ("mid-article aside, other edition: starts where the text before it ends", midAside, other, sentences[2]),
            ("a turn's offsets are not into the article", turn, text, nil),
            ("end, same edition", atEnd, text, sentences[3]),
            ("end, other edition", atEnd, other, sentences[3]),
            ("aside, same edition", inAside, text, sentences[3]),
            ("aside, other edition: its words are not in the article", inAside, other, nil),
            ("overview, same edition", inOverview, text, sentences[0]),
            ("overview, other edition: placed by the text after it", inOverview, other, sentences[0]),
        ]
        for (label, anchor, copy, expected) in cases {
            let placed = PortableArticleAnchorResolver.resolve(anchor: anchor, in: copy, expectedExactEditionSHA256: digest)
            guard let expected else {
                XCTAssertEqual(placed.evidenceClass, .unresolved, label)
                continue
            }
            XCTAssertEqual(placed.evidenceClass, .articleTextVerified, label)
            guard let start = placed.localStartChar, let end = placed.localEndChar else { XCTFail(label); continue }
            XCTAssertEqual(PointAnchorSpan.slice(copy, start..<end), expected, label)
        }
    }

    /// Context that occurs twice, or is too short to mean anything, places nothing rather than guessing.
    func testOlderPacketsZeroWidthAnchorWithRepeatedOrShortContextStaysUnplaced() {
        let repeated = text + " " + text
        for (label, prefix) in [("repeated", "Tourists arrive each summer for the regatta."), ("short", "the regatta.")] {
            let anchor = PortableAnchorEvidence(anchorType: .text, startChar: 3, endChar: 3, prefix: prefix)
            let copy = label == "repeated" ? repeated : text + "\n"
            let placed = PortableArticleAnchorResolver.resolve(anchor: anchor, in: copy, expectedExactEditionSHA256: "not this copy")
            XCTAssertEqual(placed.evidenceClass, .unresolved, label)
        }
    }

    // MARK: Exporter

    /// Only a point on the item's own text widens: a turn's offsets are into the turn, and native audio sends none.
    func testExporterWidensOnlyAPointOnTheItemsText() {
        let item = Item(id: "article", title: "A harbour", mediaType: "text", text: text, externalReference: url, status: "ready")
        func margin(_ type: AnchorType, _ offset: Int) -> Interjection {
            Interjection(
                id: "m", itemId: item.id, sessionId: "s", targetType: .item, targetId: item.id,
                createdAt: Date(timeIntervalSince1970: 0), roughPercent: 100,
                anchor: Anchor(anchorType: type, startChar: offset, endChar: offset, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "missing", transcriptionStatus: "none", transcript: nil,
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        let turn = SharedMarginExport.anchor(for: margin(.turn, 10), item: item, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: [])
        XCTAssertEqual([turn.startChar, turn.endChar], [10, 10])
        XCTAssertNil(turn.exactText)
        let native = SharedMarginExport.anchor(for: margin(.text, text.count), item: item, isNativeAudio: true, mediaChapters: [], machineEvidenceAssetIds: [])
        XCTAssertNil(native.startChar)
        XCTAssertNil(native.exactText)
        let end = SharedMarginExport.anchor(for: margin(.text, text.count), item: item, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: [])
        XCTAssertEqual(end.exactText, sentences[3])
        XCTAssertEqual(end.endChar, text.count)
        let beyond = SharedMarginExport.anchor(for: margin(.text, text.count + 5), item: item, isNativeAudio: false, mediaChapters: [], machineEvidenceAssetIds: [])
        XCTAssertNil(beyond.exactText, "an offset past the text is not guessed at")
    }

    // MARK: The span (neighbouring inputs)

    func testPointSpanTable() {
        let long = String(repeating: "word ", count: 400) + "end."
        let rows: [(String, String, Int, String?)] = [
            ("end of text", text, text.count, sentences[3]),
            ("past the end is clamped", text, text.count + 9, sentences[3]),
            ("negative is clamped to the start", text, -4, sentences[0]),
            ("trailing newline and spaces", text + "\n  ", text.count + 3, sentences[3]),
            ("start of text", text, 0, sentences[0]),
            ("only blanks before", "  \n" + text, 2, sentences[0]),
            ("between sentences takes the one after", text, sentences[0].count + 1, sentences[1]),
            ("blank before the next sentence is skipped", text, sentences[0].count, sentences[1]),
            ("mid sentence starts at the point", text, sentences[0].count + 1 + "Gulls ".count, "circle the old stone pier at dawn."),
            ("short sentence after the point gathers the next", "Gulls circle. Yes. The keeper logs every ship by hand.", 14,
             "Yes. The keeper logs every ship by hand."),
            ("no sentence ends", "a heading with no full stop", 27, "a heading with no full stop"),
            ("short last sentence gathers the one before", "The keeper logs every ship by hand. Yes.", 41, "The keeper logs every ship by hand. Yes."),
            ("short first sentence gathers the one after", "Yes. The keeper logs every ship by hand.", 0, "Yes. The keeper logs every ship by hand."),
            ("question and exclamation", "Is the keeper awake tonight? He is not!", 40, "Is the keeper awake tonight? He is not!"),
            ("accents and other scripts", "Le gardien écrit chaque navire à la main. 灯台守は毎晩記録する。", 63, "Le gardien écrit chaque navire à la main. 灯台守は毎晩記録する。"),
            ("emoji", "Gulls 🐦 circle the old stone pier at dawn.", 42, "Gulls 🐦 circle the old stone pier at dawn."),
            ("empty", "", 0, nil),
            ("blanks only", "   \n ", 3, nil),
            ("punctuation only", "... !", 5, nil),
        ]
        for (label, input, offset, expected) in rows {
            let span = PointAnchorSpan.span(in: input, at: offset)
            XCTAssertEqual(span.map { PointAnchorSpan.slice(input, $0) }, expected, label)
        }
        for point in 0...text.count {
            guard let span = PointAnchorSpan.span(in: text, at: point) else { XCTFail("\(point)"); continue }
            if text.dropFirst(point).contains(where: { $0.isLetter }) {
                XCTAssertGreaterThanOrEqual(span.lowerBound, point, "never starts before the point while words follow (\(point))")
            }
        }
        let capped = PointAnchorSpan.span(in: long, at: long.count)
        XCTAssertNotNil(capped)
        if let capped {
            let quote = PointAnchorSpan.slice(long, capped)
            XCTAssertLessThanOrEqual(quote.count, BoundedAnchorContext.maximumExactTextCharacters, "a long sentence is cut to the quote cap")
            XCTAssertTrue(quote.hasSuffix("end."), "the words nearest the point are kept")
            XCTAssertTrue(quote.hasPrefix("word "), "the cut lands at a blank")
        }
    }

    // MARK: Helpers

    /// A listener's seek, then the player's clock there: the engine refuses an unsolicited backward clock sample.
    private func move(_ engine: SessionEngine, _ audio: PointAudioClient, to mediaTimeMs: Int) throws {
        _ = try engine.seekMedia(toMediaTimeMs: mediaTimeMs)
        audio.currentMediaTimeValue = mediaTimeMs
        _ = try engine.syncPlaybackProgress()
    }

    private func offset(ofSentence index: Int) -> Int {
        sentences.prefix(index).reduce(0) { $0 + $1.count + 1 }
    }

    /// One segment per sentence, 4 s each, char ranges into the article (as `AssembledNarrationTimeline` writes them).
    /// With `overview`, an overview segment comes first and every offset is in overview + article (the app's
    /// `canonicalized(toItemText:)` then collapses the overview to 0..<0). With `asideBefore`, a 3 s footnote aside with
    /// an empty range plays just before that sentence and starts where it does (`SupertonicPreparedAudioAssembler`);
    /// `sentences.count` puts it after the last sentence, at the end of the text.
    private func preparedNarration(overview: String?, asideBefore: Int?) -> PreparedTextAudio {
        var segments: [MediaTimelineSegment] = []
        var ms = 0
        let shift = overview?.count ?? 0
        if let overview {
            segments.append(MediaTimelineSegment(id: "supertonic-seg-0000", startMs: 0, endMs: 4_000, startChar: 0, endChar: overview.count - 1, text: overview.trimmingCharacters(in: .whitespaces)))
            ms = 4_000
        }
        func appendAside(at start: Int) {
            segments.append(MediaTimelineSegment(id: "supertonic-seg-aside", startMs: ms, endMs: ms + 3_000, startChar: start, endChar: start, text: "Footnote one. A note."))
            ms += 3_000
        }
        for (index, sentence) in sentences.enumerated() {
            let start = shift + offset(ofSentence: index)
            if asideBefore == index { appendAside(at: start) }
            segments.append(MediaTimelineSegment(id: String(format: "supertonic-seg-%04d", index + 1), startMs: ms, endMs: ms + 4_000, startChar: start, endChar: start + sentence.count, text: sentence))
            ms += 4_000
        }
        if asideBefore == sentences.count { appendAside(at: shift + text.count) }
        let media = ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///tmp/repro5400.m4a", durationMs: ms, nativeMediaId: "file:///tmp/repro5400.m4a")
        return PreparedTextAudio(
            normalizedText: (overview ?? "") + text, media: media,
            timeline: TranscriptTimeline(segments: segments, chapters: [], durationMs: ms))
    }

    private func preparedEngine(store: SQLiteSessionStore, audio: PointAudioClient, prepared: PreparedTextAudio) -> SessionEngine {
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

/// The speech offset or media clock a test sets, as the player reports it.
private final class PointAudioClient: AudioPlaybackClient {
    var currentOffset: Int?
    var currentMediaTimeValue: Int?

    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws { currentMediaTimeValue = mediaTimeMs }
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { currentOffset }
    func currentRecoveryCharOffset() -> Int? { currentOffset }
    func currentMediaTimeMs() -> Int? { currentMediaTimeValue }
    func currentPlaybackDurationMs() -> Int? { nil }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
