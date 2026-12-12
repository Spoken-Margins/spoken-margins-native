import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

/// #6155 (Cole, 2026-12-11): a friend's voice Margin that arrived without words showed "No transcript yet." forever,
/// because nothing on the listener's phone wrote it out. The phone's own words are stored locally and shown in place of
/// blank or placeholder words; the sender's words are never changed.
final class FriendMarginWordsTests: XCTestCase {
    private let placeholder = "Voice Margin at 0:41 in “My essay”, recorded 10 Dec 2026"

    private func layer() -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: "digest", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "My essay", durationMs: 900_000),
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func margin(_ id: String, words: String, audio: Bool = true, local: String? = nil) -> ImportedCommentaryInterjection {
        var margin = ImportedCommentaryInterjection(
            id: id, layerId: "layer", packageScopedId: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            anchorEvidence: PortableAnchorEvidence(anchorType: .text), approvedTranscript: words,
            audioPath: audio ? "ImportedCommentary/\(id).m4a" : nil, audioDurationMs: audio ? 4_000 : nil
        )
        margin.localTranscript = local
        return margin
    }

    /// Which words show, and whether the phone still has to write them out, for neighbouring inputs.
    func testShownWordsPreferTheSendersAndFallBackOnlyForMissingWords() {
        let rows: [(name: String, words: String, audio: Bool, local: String?, shown: String, needs: Bool, here: Bool)] = [
            ("blank, not tried", "", true, nil, "", true, false),
            ("whitespace, not tried", "  \n", true, nil, "  \n", true, false),
            ("placeholder, not tried", placeholder, true, nil, placeholder, true, false),
            ("placeholder, decomposed title", "Voice Margin at 1:28 in “Cafe\u{301}”", true, nil, "Voice Margin at 1:28 in “Cafe\u{301}”", true, false),
            ("placeholder, written here", placeholder, true, "I love this line.", "I love this line.", false, true),
            ("blank, written here with spaces", "", true, "  Yes!  ", "Yes!", false, true),
            ("placeholder, nothing heard", placeholder, true, "", placeholder, false, false),
            ("sender's own words", "Great point.", true, nil, "Great point.", false, false),
            ("sender's words beat stray local ones", "Great point.", true, "something else", "Great point.", false, false),
            ("a note that only begins like a placeholder", "Voice Margin at 0:41 is my favourite", true, nil, "Voice Margin at 0:41 is my favourite", false, false),
            ("blank with no recording", "", false, nil, "", false, false),
        ]
        for row in rows {
            let m = margin("m", words: row.words, audio: row.audio, local: row.local)
            XCTAssertEqual(m.shownTranscript, row.shown, row.name)
            XCTAssertEqual(m.needsWordsWrittenHere, row.needs, row.name)
            XCTAssertEqual(m.showsWordsWrittenHere, row.here, row.name)
            XCTAssertEqual(m.approvedTranscript, row.words, "\(row.name): the sender's words never change")
        }
    }

    /// The Margins tab row shows the phone's words, says so, and still says "coming" when there are none.
    func testTheMarginsTabRowShowsWordsWrittenHere() {
        let written = margin("written", words: placeholder, local: "I love this line.")
        let waiting = margin("waiting", words: placeholder)
        let rows = MarginsControlCenter.rows(itemId: "item", localMargins: [], layers: [layer()], importedMargins: [written, waiting])
        let byId = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        XCTAssertEqual(byId["imported-written"]?.words, .text("I love this line."))
        XCTAssertEqual(byId["imported-written"]?.wordsWrittenHere, true)
        XCTAssertEqual(byId["imported-waiting"]?.words, .coming)
        XCTAssertEqual(byId["imported-waiting"]?.wordsWrittenHere, false)
    }

    /// The field is local JSON only: a record from an older build has no key and decodes as not tried.
    func testARecordFromAnOlderBuildDecodesAsNotTried() throws {
        let encoded = try JSONEncoder().encode(margin("m", words: placeholder))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["localTranscript"], "nil is not written")
        object.removeValue(forKey: "localTranscript")
        let decoded = try JSONDecoder().decode(ImportedCommentaryInterjection.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.localTranscript)
        XCTAssertTrue(decoded.needsWordsWrittenHere)
    }

    private func temporaryDatabasePath() -> String {
        FileManager.default.temporaryDirectory.appending(path: "friend-words-\(UUID().uuidString).sqlite").path
    }

    /// The store keeps the first words, across a stale save (a placement pass that loaded the Margin before the words
    /// landed) and a reopen, and never touches the sender's words.
    func testTheStoreKeepsTheWordsAcrossAStaleSaveAndAReopen() throws {
        let path = temporaryDatabasePath()
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let store = try SQLiteSessionStore(path: path)
        _ = try store.importCommentaryLayer(layer(), interjections: [margin("m", words: placeholder), margin("other", words: "")])
        let stale = try XCTUnwrap(store.loadImportedCommentaryInterjections(layerId: "layer").first { $0.id == "m" })

        let saved = try store.saveImportedCommentaryLocalTranscript(id: "m", words: "  I love this line. ")
        XCTAssertEqual(saved?.localTranscript, "I love this line.")
        XCTAssertEqual(saved?.approvedTranscript, placeholder)
        XCTAssertEqual(try store.saveImportedCommentaryLocalTranscript(id: "m", words: "later words")?.localTranscript,
                       "I love this line.", "the first words stay")
        XCTAssertNil(try store.saveImportedCommentaryLocalTranscript(id: "missing", words: "x"))

        var staleCopy = stale
        staleCopy.resolution = ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 41_000, confidence: 1)
        try store.saveImportedCommentaryInterjection(staleCopy)

        let reopened = try SQLiteSessionStore(path: path)
        let stored = Dictionary(uniqueKeysWithValues: try reopened.loadImportedCommentaryInterjections(layerId: "layer").map { ($0.id, $0) })
        XCTAssertEqual(stored["m"]?.localTranscript, "I love this line.", "a stale save keeps the words")
        XCTAssertEqual(stored["m"]?.resolution.localMediaTimeMs, 41_000, "and still stores its own change")
        XCTAssertEqual(stored["m"]?.shownTranscript, "I love this line.")
        XCTAssertNil(stored["other"]?.localTranscript, "writing one Margin's words leaves the others")
    }

    /// The in-memory repository keeps the words across a stale save too, as the SQLite store does.
    func testTheInMemoryRepositoryKeepsTheWordsAcrossAStaleSave() throws {
        let repository = InMemorySessionRepository()
        _ = try repository.importCommentaryLayer(layer(), interjections: [margin("m", words: placeholder)])
        let stale = try XCTUnwrap(repository.loadImportedCommentaryInterjections(layerId: "layer").first)
        try repository.saveImportedCommentaryInterjection(margin("m", words: placeholder, local: "I love this line."))
        try repository.saveImportedCommentaryInterjection(stale)
        XCTAssertEqual(try repository.loadImportedCommentaryInterjections(layerId: "layer").first?.localTranscript, "I love this line.")
    }

    /// #6155 audit: the speech client throws on silence instead of returning blank words, so silence must be told apart
    /// from a real failure, or a silent Margin is transcribed again after every launch.
    func testSilenceIsToldApartFromOtherFailures() {
        let rows: [(String, Bool)] = [
            ("persistenceFailed(\"empty_transcript(duration_ms=4000,bytes=28361)\")", true),
            ("persistenceFailed(\"empty_transcript(duration_ms=unknown,bytes=-1)\")", true),
            ("persistenceFailed(\"long_form_speech_transcript_empty\")", true),
            ("persistenceFailed(\"interjection_audio_chunk_empty(index=1,count=1)\")", true),
            ("Error Domain=kAFAssistantErrorDomain Code=1110 \"No speech detected\" UserInfo={}", true),
            ("persistenceFailed(\"speech_recognizer_unavailable\")", false),
            ("persistenceFailed(\"on_device_speech_recognition_unavailable\")", false),
            ("persistenceFailed(\"audio_file_missing\")", false),
            ("persistenceFailed(\"speech_recognition_not_yet_asked\")", false),
            ("persistenceFailed(\"source_audio_chunk_empty(index=1,count=2)\")", false),
            ("", false),
        ]
        for (description, heardNothing) in rows {
            XCTAssertEqual(TranscriptionHeardNothing.matches(description: description), heardNothing, description)
        }
    }

    /// The silence markers are the client's own words: renaming one there without here would bring the retries back.
    func testTheClientStillThrowsTheSilenceMarkers() throws {
        let adapters = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SessionKitAudio/AudioAdapters.swift")
        let source = try String(contentsOf: adapters, encoding: .utf8)
        for marker in ["empty_transcript(", "long_form_speech_transcript_empty", "interjection_audio_chunk_empty("] {
            XCTAssertTrue(source.contains(marker), "SystemSpeechTranscriptionClient no longer throws \(marker)")
            XCTAssertTrue(TranscriptionHeardNothing.matches(description: marker), marker)
        }
    }
}
