import XCTest
@testable import SessionKit
import SessionKitPersistence

/// Moved from the app test target (#318): the loader needs only SessionKit and the SQLite store, so the
/// tests call it directly instead of through `Gate1AppModel.loadItemDetail`, and run on Linux.
final class ItemDetailLoaderTests: XCTestCase {
    func testSnapshotForAnotherItemCannotSelectThisItemsOlderSession() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            fixture.setSnapshot(item: "B", session: "A-old")
            let detail = try fixture.load("A", store)
            assertSelected(detail, session: "A-new")
        }
    }

    func testSnapshotSessionMustBelongToTheLoadedItem() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            fixture.setSnapshot(item: "A", session: "B-session")
            let detail = try fixture.load("A", store)
            assertSelected(detail, session: "A-new")
        }
    }

    func testValidOlderSessionIsKeptAndAbsentOrMissingSnapshotsUseNewest() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            let cases: [(String?, String?, String)] = [
                ("A", "A-old", "A-old"),
                ("A", "A-new", "A-new"),
                (nil, nil, "A-new"),
                ("A", nil, "A-new"),
                ("A", "missing", "A-new")
            ]
            for (item, session, expected) in cases {
                fixture.setSnapshot(item: item, session: session)
                let detail = try fixture.load("A", store)
                XCTAssertEqual(detail.sessions.map(\.id), ["A-new", "A-old"])
                assertSelected(detail, session: expected)
            }
        }
    }

    func testOnlyActiveMarginsAppearAndSessionRowsKeepTheirOwnActiveFilter() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            var active = note("note-A-new", session: "A-new", item: "A", time: 200)
            active.cleanedTranscript = "  Cleaned note  "
            try store.saveInterjection(active)
            var blank = note("zz-blank-cleaned", session: "A-new", item: "A", time: 250)
            blank.cleanedTranscript = " \n "
            blank.transcript = "Must not replace blank cleaned text"
            try store.saveInterjection(blank)
            var deleted = note("deleted", session: "A-new", item: "A", time: 300)
            deleted.status = "deleted"
            try store.saveInterjection(deleted)
            XCTAssertEqual(try store.loadInterjections(sessionId: "A-new")
                .filter { $0.status == "active" }.map(\.id), ["note-A-new", "zz-blank-cleaned"],
                "The blank cleaned note must be considered first by the reverse-order preview lookup")

            let detail = try fixture.load("A", store)
            XCTAssertEqual(Set(detail.interjections.map(\.id)), ["note-A-new", "zz-blank-cleaned"])
            let row = try XCTUnwrap(detail.sessionRows.first { $0.id == "A-new" })
            XCTAssertEqual(row.interjectionCount, 2)
            XCTAssertEqual(row.interjectionPreview, "Cleaned note")
            XCTAssertEqual(detail.sessionRows.first { $0.id == "A-old" }?.interjectionCount, 1)
        }
    }

    /// After a relaunch the screen opens on the newest listen, which may hold no Margins; the item's own Margins from
    /// every listen still reach the item screen's pill (#5533).
    func testANewestListenWithNoMarginsStillCarriesEveryListensOwnMargins() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            try store.saveInterjection(note("note-A-old-2", session: "A-old", item: "A", time: 110))
            try store.saveSession(Session(id: "A-newest", itemId: "A",
                createdAt: Date(timeIntervalSince1970: 400), updatedAt: Date(timeIntervalSince1970: 400),
                status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: "A", position: Position(), completionPercent: 0, playbackRate: 1))
            fixture.setSnapshot(item: nil, session: nil)
            let detail = try fixture.load("A", store)
            XCTAssertEqual(detail.sessions.first?.id, "A-newest")
            XCTAssertTrue(detail.interjections.isEmpty)
            XCTAssertEqual(detail.itemOwnMargins.count, 3)
            XCTAssertEqual(Set(detail.everyListenOwnMargins.map(\.id)), ["note-A-new", "note-A-old", "note-A-old-2"])
        }
    }

    func testSummaryTurnsRequireEveryReferencedMarginToRemainActive() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            var deleted = note("deleted", session: "A-new", item: "A", time: 300)
            deleted.status = "deleted"
            try store.saveInterjection(deleted)
            let references: [(String, [String])] = [
                ("summary-active", ["note-A-new"]),
                ("summary-deleted", ["deleted"]),
                ("summary-missing", ["missing"]),
                ("summary-mixed", ["note-A-new", "deleted"]),
                ("summary-empty", [])
            ]
            for (id, sources) in references {
                try store.saveTurn(turn(id, session: "A-new", type: "interjection_summary", sources: sources))
            }
            try store.saveTurn(turn("ordinary-missing-source", session: "A-new", sources: ["missing"]))

            let detail = try fixture.load("A", store)
            XCTAssertEqual(Set(detail.turns.map(\.id)),
                           ["turn-A-new", "summary-active", "summary-empty", "ordinary-missing-source"])
        }
    }

    func testDerivedMapIsReturnedAndPersistedThroughAnotherConnection() throws {
        try withFixture { fixture, store, database in
            try seedCanonical(store)
            XCTAssertNil(try store.loadListeningMap(itemId: "A"))
            let detail = try fixture.load("A", store)
            XCTAssertEqual(detail.navigation.map(\.id), ["chapter-one", "chapter-two"])
            assertChapters(detail.chapters)
            let reader = try SQLiteSessionStore(path: database.path)
            let saved = try XCTUnwrap(reader.loadListeningMap(itemId: "A"))
            XCTAssertEqual(saved.id, "canonical-navigation-A")
            assertChapters(saved.chapters)
        }
    }

    func testStrictTimelineFailurePropagatesAfterTheDerivedMapWasSaved() throws {
        try withFixture { fixture, store, database in
            try seedCanonical(store)
            try executeSQL([
                "INSERT INTO records(kind,id,item_id,payload) VALUES('source_transcript_timeline','bad-timeline','A','not json')",
                """
                CREATE TRIGGER refuse_timeline_quarantine BEFORE INSERT ON quarantined_records
                WHEN NEW.kind = 'source_transcript_timeline'
                BEGIN SELECT RAISE(ABORT, 'loader strict fixture'); END
                """
            ], database: database)

            XCTAssertThrowsError(try fixture.load("A", store)) { error in
                XCTAssertEqual(error as? SessionKitError, .persistenceFailed("step_quarantine"))
            }
            let reader = try SQLiteSessionStore(path: database.path)
            assertChapters(try XCTUnwrap(reader.loadListeningMap(itemId: "A")).chapters)
        }
    }

    /// #2073: opening an item that has a Listening Map and a full transcript decoded every saved transcript segment
    /// (several MB of JSON) on the main thread, only to read the chapter list. The record here has intact chapters
    /// but segments the full decoder rejects: if the loader decodes them the record is quarantined and the chapters
    /// are lost, so this fails before the fix and passes once the loader reads only the chapters and duration.
    func testItemDetailReadsTheChaptersWithoutDecodingTheTranscriptSegments() throws {
        try withFixture { fixture, store, database in
            try store.saveItem(item("A"))
            try executeSQL([
                """
                INSERT INTO records(kind,id,item_id,payload,updated_at) VALUES('source_transcript_timeline','t','A',
                '{"id":"t","itemId":"A","createdAt":0,"timeline":{"segments":"not a list","durationMs":3600000,"chapters":[{"id":"ch-0","title":"Intro","description":"","startMs":0,"transcriptSegmentId":"seg-0"},{"id":"ch-1","title":"Interview","description":"","startMs":600000,"transcriptSegmentId":"seg-0"}]}}',
                '2026-01-01 00:00:00')
                """
            ], database: database)

            let detail = try fixture.load("A", store)
            XCTAssertEqual(detail.mediaChapters.map(\.title), ["Intro", "Interview"])
            XCTAssertEqual(detail.mediaDurationMs, 3_600_000)
            XCTAssertEqual(try store.quarantinedRecordCount(), 0)
        }
    }

    /// #2102: every tap that reloaded a mapped episode's Item screen decoded its whole transcript again (several MB)
    /// to name the words around each media-timed Margin. The words are kept per timeline record: the first load
    /// decodes once, a repeat load decodes nothing, and a new timeline is read again.
    func testRepeatLoadsOfAMappedEpisodeDecodeItsTranscriptOnce() throws {
        try withFixture { fixture, store, _ in
            var episode = item("A")
            episode.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///A.mp3", durationMs: 600_000)
            try store.saveItem(episode)
            try store.saveSession(Session(id: "S", itemId: "A",
                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1),
                status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: "A", position: Position(), completionPercent: 0, playbackRate: 1))
            var margin = note("m1", session: "S", item: "A", time: 10)
            margin.anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 60_000)
            try store.saveInterjection(margin)
            func saveTimeline(id: String, text: String) throws {
                try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: id, itemId: "A",
                    createdAt: Date(timeIntervalSince1970: 5),
                    timeline: TranscriptTimeline(segments: [
                        MediaTimelineSegment(id: "seg", startMs: 30_000, endMs: 90_000, text: text)
                    ], chapters: [], durationMs: 600_000)))
            }
            try saveTimeline(id: "t1", text: "The first transcript.")

            let first = try fixture.load("A", store)
            XCTAssertEqual(first.interjections.first?.anchorContextStatus, .ready)
            XCTAssertEqual(store.anchorTimelineDecodes, 1)
            let again = try fixture.load("A", store)
            XCTAssertEqual(again.interjections.first?.anchor, first.interjections.first?.anchor)
            XCTAssertEqual(store.anchorTimelineDecodes, 1, "A repeat load must not decode the transcript again")

            try saveTimeline(id: "t2", text: "A replaced transcript.")
            let replaced = try fixture.load("A", store)
            XCTAssertEqual(store.anchorTimelineDecodes, 2)
            XCTAssertNotEqual(replaced.interjections.first?.anchor.anchorBefore, first.interjections.first?.anchor.anchorBefore)
        }
    }

    /// #4233: a Margin moved from a live session with no place stores a zero media time, which the loader would read as
    /// "the episode's opening" and name with words from there. It keeps the empty context it has; a Margin at a real time
    /// (even one placed at 0:30, inside the same segment) still gets its words.
    func testAMarginWithNoPlaceGetsNoContextWordsFromTheEpisodesOpening() throws {
        try withFixture { fixture, store, _ in
            var episode = item("A")
            episode.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///A.mp3", durationMs: 600_000)
            try store.saveItem(episode)
            try store.saveSession(Session(id: "S", itemId: "A",
                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1),
                status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: "A", position: Position(), completionPercent: 0, playbackRate: 1))
            func media(_ id: String, atMs: Int, unplaced: Bool) -> Interjection {
                var margin = note(id, session: "S", item: "A", time: 10)
                margin.anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: atMs)
                if unplaced {
                    margin.movedOrigin = MovedMarginOrigin(
                        marginId: id, itemId: "A", sessionId: "S", liveMarginId: "live-\(id)", fromLiveSessionId: "live",
                        fromLiveSessionTitle: "Quick session", markedAt: margin.createdAt, movedAt: margin.createdAt, placeKnown: false)
                }
                return margin
            }
            let unplacedMargin = media("unplaced", atMs: 0, unplaced: true)
            try store.saveInterjection(unplacedMargin)
            try store.saveMovedMarginOrigin(try XCTUnwrap(unplacedMargin.movedOrigin)) // stored as a record of its own
            try store.saveInterjection(media("placed", atMs: 5_000, unplaced: false))
            try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "t", itemId: "A",
                createdAt: Date(timeIntervalSince1970: 5),
                timeline: TranscriptTimeline(segments: [
                    MediaTimelineSegment(id: "opening", startMs: 0, endMs: 60_000, text: "The episode opens here.")
                ], chapters: [], durationMs: 600_000)))

            let detail = try fixture.load("A", store)
            let unplaced = try XCTUnwrap(detail.interjections.first { $0.id == "unplaced" })
            let placed = try XCTUnwrap(detail.interjections.first { $0.id == "placed" })
            XCTAssertEqual(placed.anchorContextStatus, .ready, "a placed Margin still gets its words")
            XCTAssertNotEqual(placed.anchor.transcriptSegmentId, nil)
            XCTAssertNil(unplaced.anchor.transcriptSegmentId, "no segment of the episode's opening")
            XCTAssertEqual(unplaced.anchor.anchorBefore, "")
            XCTAssertNotEqual(unplaced.anchorContextStatus, .ready)
            XCTAssertFalse(unplaced.hasPlace, "the origin survives the load")
        }
    }

    /// #3664: a Margin on a spoken note's sentence keeps the words and id it was made on when the note's audio is joined
    /// again with the sentence at another time. An episode's Margin is still placed by its time.
    func testASpokenNoteMarginKeepsItsSentenceWhenTheJoinedAudioMovesAndAnEpisodeMarginStillFollowsItsTime() throws {
        try withFixture { fixture, store, _ in
            func seed(_ id: String, mediaType: String) throws {
                var media = item(id)
                media.mediaType = mediaType
                media.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///\(id).m4a", durationMs: 600_000)
                try store.saveItem(media)
                try store.saveSession(Session(id: "S-\(id)", itemId: id,
                    createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1),
                    status: "in_progress", phase: .itemPlayback, currentTargetType: .transcriptBackedMedia,
                    currentTargetId: id, position: Position(), completionPercent: 0, playbackRate: 1))
                var margin = note("m-\(id)", session: "S-\(id)", item: id, time: 10)
                margin.anchor = Anchor(anchorType: .transcript, startChar: 0, endChar: 6, anchorBefore: "Made on", anchorAfter: "",
                    mediaTimeMs: 4_200, transcriptSegmentId: SpokenNoteMargins.segmentId(takeId: "b", sentenceIndex: 0))
                try store.saveInterjection(margin)
                // The audio was joined again: the sentence's time now holds other words.
                try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "t-\(id)", itemId: id,
                    createdAt: Date(timeIntervalSince1970: 5),
                    timeline: TranscriptTimeline(segments: [
                        MediaTimelineSegment(id: "other", startMs: 0, endMs: 9_000, startChar: 20, endChar: 30, text: "Other words")
                    ], chapters: [], durationMs: 600_000)))
            }
            try seed("note", mediaType: SpokenNoteItem.mediaType)
            try seed("episode", mediaType: "podcast")

            let noteAnchor = try XCTUnwrap(try fixture.load("note", store).interjections.first?.anchor)
            XCTAssertEqual(noteAnchor.anchorBefore, "Made on", "the note's Margin keeps the words it was made on")
            XCTAssertEqual(noteAnchor.transcriptSegmentId, SpokenNoteMargins.segmentId(takeId: "b", sentenceIndex: 0))
            let episodeAnchor = try XCTUnwrap(try fixture.load("episode", store).interjections.first?.anchor)
            XCTAssertEqual(episodeAnchor.transcriptSegmentId, "other", "an episode's Margin is still read from its time")
        }
    }

    /// #2506: the Item screen's `body` asked the store three questions on every render (the layers, the proposal ids,
    /// the timeline's chapters) to decide whether to show "A shared map couldn't be placed". The loader works the
    /// answer out once, and the screen reads it from the detail. Each row ends in what the old three reads said.
    func testTheDetailCarriesWhyASharedMapWasRefusedUntilTheListenerHasAMapOfTheirOwn() throws {
        enum Own { case none, communityMap, ownMap, publisherChapters }
        let reason = "The shared map has no audio to match near scene 1 (Opening)."
        let rows: [(own: Own, refusal: String?, expected: String?)] = [
            (.none, reason, reason),
            (.none, nil, nil),
            (.communityMap, reason, reason),   // a community map never blocks a friend's (#553)
            (.ownMap, reason, nil),
            (.publisherChapters, reason, nil)
        ]
        for (index, row) in rows.enumerated() {
            try withFixture { fixture, store, _ in
                try store.saveItem(item("A"))
                try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                    id: "layer", itemId: "A", packageDigest: "d", packageId: "p",
                    itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                    importedAt: Date(timeIntervalSince1970: 10), sharedMapRefusalReason: row.refusal))
                func proposal(_ id: String) -> PortableListeningMapProposalArtifact {
                    PortableListeningMapProposalArtifact(id: id, createdAt: Date(timeIntervalSince1970: 1), generator: "test", scenes: [])
                }
                switch row.own {
                case .none: break
                case .communityMap:
                    try store.savePortableListeningMapProposal(proposal(CommunityMapConverter.proposalIdPrefix + "x"), itemId: "A")
                case .ownMap:
                    try store.savePortableListeningMapProposal(proposal("my-map"), itemId: "A")
                case .publisherChapters:
                    try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "t", itemId: "A", createdAt: Date(timeIntervalSince1970: 5),
                        timeline: TranscriptTimeline(segments: [
                            MediaTimelineSegment(id: "seg", startMs: 0, endMs: 1_000, text: "Hello.")
                        ], chapters: [MediaTimelineChapter(id: "ch", title: "Intro", startMs: 0, transcriptSegmentId: "seg")])))
                }
                let detail = try fixture.load("A", store)
                XCTAssertEqual(detail.sharedMapRefusalReason, row.expected, "row \(index)")
                // The same answer the old per-render reads gave.
                let oldAnswer = SharedListeningMapPlacement.storedRefusalReason(
                    layers: try store.loadImportedCommentaryLayers(itemId: "A"),
                    listenerHasMap: SharedListeningMapPlacement.listenerHasMap(
                        proposalIds: try store.portableListeningMapProposalIds(itemId: "A"),
                        hasTimelineChapters: try !store.loadTranscriptTimelineChapters(itemId: "A").isEmpty))
                XCTAssertEqual(detail.sharedMapRefusalReason, oldAnswer, "row \(index)")
            }
        }
    }

    func testOptionalTurnReadFailureReturnsNoTurnsAfterAHealthyControl() throws {
        try withFixture { fixture, store, database in
            try seedSessions(store)
            assertSelected(try fixture.load("A", store), session: "A-new")
            try executeSQL([
                "INSERT INTO records(kind,id,session_id,payload) VALUES('turn','bad-turn','A-new','not json')",
                """
                CREATE TRIGGER refuse_turn_quarantine BEFORE INSERT ON quarantined_records
                WHEN NEW.kind = 'turn'
                BEGIN SELECT RAISE(ABORT, 'loader optional fixture'); END
                """
            ], database: database)

            let detail = try fixture.load("A", store)
            XCTAssertTrue(detail.turns.isEmpty)
            XCTAssertEqual(detail.interjections.map(\.id), ["note-A-new"])
        }
    }

    func testPlacementPassUsesDecodedItemIdentityWhenStoredKeyDiffers() throws {
        try withFixture { _, store, database in
            try store.saveItem(item("A"))
            try executeSQL(["UPDATE records SET id = 'alias' WHERE kind = 'item' AND id = 'A'"], database: database)
            XCTAssertEqual(try store.loadItem(id: "alias").id, "A", "Only the stored key changed")
            var passes = SharedMarginPlacementPasses()
            passes.begin(.matching, itemId: "A")
            passes.begin(.transcript, itemId: "alias")
            let decodedPass = try XCTUnwrap(passes.pass(itemId: "A"))
            let requestedPass = try XCTUnwrap(passes.pass(itemId: "alias"))
            XCTAssertNotEqual(decodedPass, requestedPass)

            let detail = try ItemDetailLoader.load(id: "alias", store: store,
                snapshotItemId: nil, snapshotSessionId: nil, placementPasses: passes)
            XCTAssertEqual(detail.id, "A")
            XCTAssertEqual(detail.sharedMarginPlacement, decodedPass)
        }
    }

    func testItemScreenCarriesTheReadableDateAndDescriptionOnlyWhenTheFeedGaveThem() throws {
        try withFixture { _, store, _ in
            var episode = item("episode")
            episode.publishedAt = "Tue, 29 Sep 2026 10:00:00 GMT"
            episode.descriptionText = String(repeating: "A long description. ", count: 200)
            episode.createdAt = Date().addingTimeInterval(-86_400)
            try store.saveItem(episode)
            try store.saveItem(item("pasted"))
            var garbage = item("garbage")
            garbage.publishedAt = "not a date"
            try store.saveItem(garbage)

            let present = try ItemDetailLoader.load(id: "episode", store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
            XCTAssertEqual(present.publishedDateText?.contains("2026"), true)
            XCTAssertEqual(present.descriptionText, episode.descriptionText, "the stored text is whole; the screen cuts the preview")
            let missing = try ItemDetailLoader.load(id: "pasted", store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
            XCTAssertNil(missing.publishedDateText)
            XCTAssertNil(missing.descriptionText)
            let unreadable = try ItemDetailLoader.load(id: "garbage", store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
            XCTAssertNil(unreadable.publishedDateText, "an unreadable date is omitted, not shown as written")
            XCTAssertNotNil(present.addedDateText, "#3212: an item with a createdAt shows when it was added")
            XCTAssertNil(missing.addedDateText, "#3212: an item with no createdAt says nothing")
        }
    }

    /// #3599: the Item screen titles itself and speaks of the source by the listener's word, not the app's "item".
    /// The loader works the word out once, from the same facts the Library row reads, so `body` never scans the Library.
    func testTheDetailNamesTheSourceTheWayTheLibraryRowDoes() throws {
        try withFixture { fixture, store, _ in
            let rows: [(id: String, mediaType: String, reference: String?, type: String?, expected: SourceNoun)] = [
                ("podcast", "podcast", nil, nil, .episode),
                ("transcript", "transcript_backed_media", nil, nil, .episode),
                ("pdf", "pdf", nil, nil, .pdf),
                ("article", "article", nil, nil, .article),
                ("linked-text", "text", "https://example.com/a", "url", .article),
                ("pasted", "text", nil, nil, .text),
                ("unknown-kind", "something-new", nil, nil, .text)
            ]
            for row in rows {
                var saved = item(row.id)
                saved.mediaType = row.mediaType
                saved.externalReference = row.reference
                saved.externalReferenceType = row.type
                try store.saveItem(saved)
                let detail = try fixture.load(row.id, store)
                XCTAssertEqual(detail.sourceNoun, row.expected, row.id)
                XCTAssertFalse(detail.sourceNoun.capitalized.lowercased().contains("item"), row.id)
            }
            XCTAssertEqual(ItemDetailState().sourceNoun, .text, "an empty detail, before anything loads, says text, never item")
        }
    }

    /// The item screen names the audio's host from the detail (#7285).
    func testTheDetailCarriesTheItemsAudioAddress() throws {
        try withFixture { fixture, store, _ in
            try seedSessions(store)
            XCTAssertNil(try fixture.load("A", store).mediaAddress)
            var item = try XCTUnwrap(store.loadItem(id: "A"))
            item.media = ItemMedia(sourceType: .remoteStream, url: "https://media.example.com/1.mp3", durationMs: 60_000)
            try store.saveItem(item)
            XCTAssertEqual(try fixture.load("A", store).mediaAddress, "https://media.example.com/1.mp3")
        }
    }

    /// #1167: the Item screen's "Open Original Source" shows for an item added by link and not for one
    /// imported from a file, a feed link that may hold a secret, or an item with no address.
    func testOriginalSourceIsOfferedOnlyForAPublicWebAddress() throws {
        try withFixture { fixture, store, _ in
            let rows: [(id: String, reference: String?, type: String?, expected: String?)] = [
                ("link", "https://example.com/essay", "url", "https://example.com/essay"),
                ("file", "/var/mobile/Documents/essay.md", "file", nil),
                ("manual", "manual-import", "manual", nil),
                ("private", "https://feeds.supercast.com/podcasts/123/abc?token=abc", "url", nil),
                ("none", nil, nil, nil)
            ]
            for row in rows {
                var saved = item(row.id)
                saved.externalReference = row.reference
                saved.externalReferenceType = row.type
                try store.saveItem(saved)
                let detail = try fixture.load(row.id, store)
                XCTAssertEqual(detail.originalSourceURL?.absoluteString, row.expected, row.id)
            }
        }
    }

    /// #2846: hiding a sender removes their layers from everything the detail feeds (the layers, their Margins, the
    /// shared map's refusal), keeps them in the store, and brings them back when the sender is shown again.
    func testAHiddenSendersLayersLeaveTheDetailAndComeBackWhenShownAgain() throws {
        let ana = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", ben = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        try withFixture { _, store, _ in
            try store.saveItem(item("A"))
            for (id, sender) in [("ana", ana as String?), ("ben", ben), ("old", nil)] {
                try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                    id: id, itemId: "A", packageDigest: "d-\(id)", packageId: "p-\(id)",
                    itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                    importedAt: Date(timeIntervalSince1970: 10), sharedMapRefusalReason: id == "ana" ? "Ana's map" : nil,
                    senderId: sender))
            }
            func load(_ hidden: HiddenSenders) throws -> ItemDetailState {
                try ItemDetailLoader.load(id: "A", store: store, snapshotItemId: nil, snapshotSessionId: nil,
                    placementPasses: SharedMarginPlacementPasses(), hiddenSenders: hidden)
            }
            XCTAssertEqual(Set(try load(HiddenSenders()).importedCommentaryLayers.map(\.id)), ["ana", "ben", "old"])
            XCTAssertEqual(try load(HiddenSenders()).sharedMapRefusalReason, "Ana's map")

            var hidden = HiddenSenders()
            hidden.hide(ana, displayLabel: "Ana")
            let hiddenDetail = try load(hidden)
            XCTAssertEqual(Set(hiddenDetail.importedCommentaryLayers.map(\.id)), ["ben", "old"],
                "a layer with no sender id is always shown: nothing says who it is from")
            XCTAssertEqual(Set(hiddenDetail.importedCommentaryInterjections.keys), ["ben", "old"])
            XCTAssertNil(hiddenDetail.sharedMapRefusalReason, "a hidden sender's refused map no longer speaks for the screen")
            XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "A").count, 3, "nothing is deleted")

            hidden.unhide(ana)
            XCTAssertEqual(Set(try load(hidden).importedCommentaryLayers.map(\.id)), ["ana", "ben", "old"])
        }
    }

    /// #2846: the Margins tab, the Now card and the skim stops read the same rows, so they drop a hidden sender too.
    func testAHiddenSendersMarginsLeaveTheMarginRowsToo() throws {
        let ana = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", ben = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        try withFixture { _, store, _ in
            try store.saveItem(item("A"))
            for (id, sender) in [("ana", ana), ("ben", ben)] {
                try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                    id: id, itemId: "A", packageDigest: "d-\(id)", packageId: "p-\(id)",
                    itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                    displayLabel: id, importedAt: Date(timeIntervalSince1970: 10), isEnabled: true, senderId: sender))
                try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                    id: "margin-\(id)", layerId: id, packageScopedId: "margin-001", createdAt: Date(timeIntervalSince1970: 11),
                    anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000),
                    approvedTranscript: "From \(id)",
                    resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 9_000)))
            }
            var hidden = HiddenSenders()
            hidden.hide(ana)
            XCTAssertEqual(Set(try MarginRowsReading.all(store: store).sharedRows.map(\.layer.id)), ["ana", "ben"])
            XCTAssertEqual(Set(try MarginRowsReading.all(store: store, hiddenSenders: hidden).sharedRows.map(\.layer.id)), ["ben"])
            XCTAssertEqual(Set(try MarginRowsReading.item("A", store: store, hiddenSenders: hidden).sharedRows.map(\.layer.id)), ["ben"])
            hidden.unhide(ana)
            XCTAssertEqual(Set(try MarginRowsReading.item("A", store: store, hiddenSenders: hidden).sharedRows.map(\.layer.id)), ["ana", "ben"])
        }
    }

    /// #2846: one Margin hidden on its own leaves the item detail and the Margins rows, its neighbour in the same
    /// layer stays, nothing is deleted, and showing it again brings it back.
    func testASingleHiddenMarginLeavesTheDetailAndTheRowsAndComesBack() throws {
        try withFixture { _, store, _ in
            try store.saveItem(item("A"))
            try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                id: "layer", itemId: "A", packageDigest: "d", packageId: "p",
                itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                displayLabel: "Ana", importedAt: Date(timeIntervalSince1970: 10), isEnabled: true))
            for id in ["margin-one", "margin-two"] {
                try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                    id: id, layerId: "layer", packageScopedId: id, createdAt: Date(timeIntervalSince1970: 11),
                    anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000),
                    approvedTranscript: "Words of \(id)",
                    resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 9_000)))
            }
            func detailIds(_ hidden: HiddenSenders) throws -> Set<String> {
                let detail = try ItemDetailLoader.load(id: "A", store: store, snapshotItemId: nil, snapshotSessionId: nil,
                    placementPasses: SharedMarginPlacementPasses(), hiddenSenders: hidden)
                return Set(detail.importedCommentaryInterjections["layer", default: []].map(\.id))
            }
            func rowIds(_ hidden: HiddenSenders) throws -> Set<String> {
                Set(try MarginRowsReading.all(store: store, hiddenSenders: hidden).sharedRows.map(\.interjection.id))
            }
            XCTAssertEqual(try detailIds(HiddenSenders()), ["margin-one", "margin-two"])

            var hidden = HiddenSenders()
            hidden.hideMargin("margin-one", senderLabel: "Ana", text: "Words of margin-one")
            XCTAssertEqual(try detailIds(hidden), ["margin-two"])
            XCTAssertEqual(try rowIds(hidden), ["margin-two"])
            XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "layer").count, 2, "nothing is deleted")
            XCTAssertEqual(try ItemDetailLoader.load(id: "A", store: store, snapshotItemId: nil, snapshotSessionId: nil,
                placementPasses: SharedMarginPlacementPasses(), hiddenSenders: hidden).importedCommentaryLayers.map(\.id),
                ["layer"], "the layer itself stays: only the one Margin is hidden")

            hidden.unhideMargin("margin-one")
            XCTAssertEqual(try detailIds(hidden), ["margin-one", "margin-two"])
            XCTAssertEqual(try rowIds(hidden), ["margin-one", "margin-two"])
        }
    }

    /// #5818: with every Margin of a link friend's layer hidden, the layer stays in the detail but gets no card, the item's
    /// ⋯ still offers "Report this link", the hide holds over a relaunch, and Show again brings the card back.
    func testALayerWithEveryMarginHiddenHasNoCardButKeepsItsReportLinkAndComesBack() throws {
        try withFixture { _, store, _ in
            try store.saveItem(item("A"))
            let linkId = String(repeating: "c", count: 32)
            try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                id: "layer", itemId: "A", packageDigest: "d", packageId: "p",
                itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
                displayLabel: "Ana", importedAt: Date(timeIntervalSince1970: 10), isEnabled: true, shareLinkId: linkId))
            try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                id: "only-margin", layerId: "layer", packageScopedId: "only-margin", createdAt: Date(timeIntervalSince1970: 11),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_000), approvedTranscript: "Words",
                resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 9_000)))
            func detail(_ hidden: HiddenSenders) throws -> ItemDetailState {
                try ItemDetailLoader.load(id: "A", store: store, snapshotItemId: nil, snapshotSessionId: nil,
                    placementPasses: SharedMarginPlacementPasses(), hiddenSenders: hidden)
            }
            func cards(_ detail: ItemDetailState) -> [String] {
                FriendLayerCards.shown(detail.importedCommentaryLayers, records: detail.importedCommentaryInterjections).map(\.id)
            }
            XCTAssertEqual(cards(try detail(HiddenSenders())), ["layer"])

            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hidden-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            var keeper = HiddenSendersKeeper(directory: directory)
            XCTAssertTrue(keeper.hideMargin("only-margin", senderLabel: "Ana", text: "Words"))
            let hidden = try detail(HiddenSendersKeeper(directory: directory).current) // a relaunch reads the file again
            XCTAssertEqual(hidden.importedCommentaryLayers.map(\.id), ["layer"], "the layer stays in the item's data")
            XCTAssertEqual(cards(hidden), [], "but has no card")
            XCTAssertEqual(ShareLinkReport.entries(for: hidden.importedCommentaryLayers).map(\.id), [linkId],
                           "the item's ⋯ still offers Report this link")

            keeper.unhideMargin("only-margin")
            XCTAssertEqual(cards(try detail(HiddenSendersKeeper(directory: directory).current)), ["layer"], "Show again")
        }
    }

    // MARK: #4186 PR 1: the length the item screen and the Library row both read

    func testDetailLengthIsTheMediaLengthNotTheTimelinesAndMatchesTheLibraryRow() throws {
        try withFixture { fixture, store, _ in
            var timelineOnly = item("T")
            timelineOnly.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///T.mp3")
            try store.saveItem(timelineOnly)
            try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "tt", itemId: "T", createdAt: Date(timeIntervalSince1970: 5),
                timeline: TranscriptTimeline(segments: [MediaTimelineSegment(id: "s", startMs: 0, endMs: 1000, text: "Hi.")],
                                             chapters: [], durationMs: 900_000)))
            var both = item("B")
            both.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///B.mp3", durationMs: 3_725_000)
            try store.saveItem(both)
            try store.saveTranscriptTimeline(SourceTranscriptTimeline(id: "tb", itemId: "B", createdAt: Date(timeIntervalSince1970: 5),
                timeline: TranscriptTimeline(segments: [MediaTimelineSegment(id: "s", startMs: 0, endMs: 1000, text: "Hi.")],
                                             chapters: [], durationMs: 900_000)))

            let onlyTimeline = try fixture.load("T", store)
            XCTAssertNil(onlyTimeline.lengthMs, "the transcript timeline's length is never the shown length")
            XCTAssertEqual(onlyTimeline.mediaDurationMs, 900_000, "the rail and Margin placement keep their fallback")
            XCTAssertTrue(onlyTimeline.isNativeAudio)
            XCTAssertNil(onlyTimeline.lengthTextCharacterCount)

            let bothDetail = try fixture.load("B", store)
            XCTAssertEqual(bothDetail.lengthMs, 3_725_000)
            XCTAssertEqual(bothDetail.mediaDurationMs, 3_725_000)

            // One value on both screens, saved through the store: the row and the detail state agree.
            let summaries = try store.listItemSummaries()
            let snapshot = LibraryReadSnapshot(items: summaries, sessions: [], manifests: [], jobs: [], downloads: [])
            let rows = LibraryRowBuilder.rows(from: snapshot, context: StartupAudioContext(
                hasAcceptedCurrentTerms: true, hasSupertonicVoice: true, suppressedItemIds: [], liveSpeechFallbackItemIds: [],
                failedItemIds: [], preparingItemId: nil, playingItemId: nil, renderSignature: nil, allowsRendering: true))
            XCTAssertEqual(rows.first { $0.id == "B" }?.mediaDurationMs, bothDetail.lengthMs)
            XCTAssertEqual(rows.first { $0.id == "T" }?.mediaDurationMs, onlyTimeline.lengthMs)
        }
    }

    func testDetailOfTextCarriesItsCharacterCountAndNoLengthAndPreparedNarrationStaysText() throws {
        try withFixture { fixture, store, _ in
            try store.saveItem(item("A"))
            var narrated = item("N")
            narrated.media = ItemMedia(sourceType: .generatedTTSPrerendered, durationMs: 900_000)
            try store.saveItem(narrated)
            var episode = item("E")
            episode.media = ItemMedia(sourceType: .remoteStream, url: "https://example.com/e.mp3", durationMs: 600_000)
            try store.saveItem(episode)

            let text = try fixture.load("A", store)
            XCTAssertNil(text.lengthMs)
            XCTAssertEqual(text.lengthTextCharacterCount, ListeningTimeEstimator.characterCount(of: "One.\n\nTwo."))
            XCTAssertFalse(text.isNativeAudio)

            let narration = try fixture.load("N", store)
            XCTAssertNil(narration.lengthMs, "prepared narration is text")
            XCTAssertNotNil(narration.lengthTextCharacterCount)

            let audio = try fixture.load("E", store)
            XCTAssertEqual(audio.lengthMs, 600_000)
            XCTAssertNil(audio.lengthTextCharacterCount, "recorded audio is never counted by its transcript's characters")
        }
    }

    /// What the app model passes in beside the id: the snapshot's selected item and session.
    private final class Fixture {
        var snapshotItemId: String?
        var snapshotSessionId: String?

        func setSnapshot(item: String?, session: String?) {
            snapshotItemId = item
            snapshotSessionId = session
        }

        func load(_ id: String, _ store: SQLiteSessionStore) throws -> ItemDetailState {
            try ItemDetailLoader.load(id: id, store: store, snapshotItemId: snapshotItemId,
                snapshotSessionId: snapshotSessionId, placementPasses: SharedMarginPlacementPasses())
        }
    }

    private func withFixture(_ body: (Fixture, SQLiteSessionStore, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("item-detail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("library.sqlite")
        // This scope releases the SQLite owner before the directory is removed.
        do {
            let store = try SQLiteSessionStore(path: database.path)
            try body(Fixture(), store, database)
        }
    }

    private func assertSelected(_ detail: ItemDetailState, session: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(detail.id, "A", file: file, line: line)
        XCTAssertEqual(detail.interjections.map(\.id), ["note-\(session)"], file: file, line: line)
        XCTAssertEqual(detail.turns.map(\.id), ["turn-\(session)"], file: file, line: line)
    }

    private func assertChapters(_ chapters: [Chapter], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(chapters.map(\.id), ["chapter-one", "chapter-two"], file: file, line: line)
        XCTAssertEqual(chapters.map(\.startChar), [0, 6], file: file, line: line)
        XCTAssertEqual(chapters.map(\.endChar), [6, 10], file: file, line: line)
        XCTAssertEqual(chapters.map(\.percent), [0, 60], file: file, line: line)
    }

    private func seedSessions(_ store: SQLiteSessionStore) throws {
        try store.saveItem(item("A"))
        try store.saveItem(item("B"))
        for (id, itemID, time) in [("A-new", "A", 200.0), ("B-session", "B", 300.0), ("A-old", "A", 100.0)] {
            try store.saveSession(Session(id: id, itemId: itemID,
                createdAt: Date(timeIntervalSince1970: time), updatedAt: Date(timeIntervalSince1970: time),
                status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
                currentTargetId: itemID, position: Position(), completionPercent: 0, playbackRate: 1))
            try store.saveInterjection(note("note-\(id)", session: id, item: itemID, time: time))
            try store.saveTurn(turn("turn-\(id)", session: id))
        }
    }

    private func seedCanonical(_ store: SQLiteSessionStore) throws {
        try store.saveItem(item("A"))
        let first = SourceLocator(documentId: "doc", segmentId: "one", utf8Start: 0, utf8End: 4)
        let second = SourceLocator(documentId: "doc", segmentId: "two", utf8Start: 6, utf8End: 10)
        try store.saveCanonicalSource(CanonicalSourcePackage(id: "canonical-A", itemId: "A", sourceDocumentId: "doc",
            format: .plainText, title: "A", navigation: [
                CanonicalNavigationNode(id: "chapter-one", title: "One", locator: first),
                CanonicalNavigationNode(id: "chapter-two", title: "Two", locator: second)
            ], segments: [SpeakableSegment(id: "one", text: "One.", locator: first),
                          SpeakableSegment(id: "two", text: "Two.", locator: second)]))
    }

    /// #5409, audit on #5422: the detail says whether a new session starts on media, so the shared-Margin offer knows its
    /// review's clock without a store read on the screen's render. An article read by live speech doesn't; one with a
    /// recording of its own, with finished prepared narration, or with its publisher's recording (never stored as its
    /// media) does, unless the listener chose the app's voice.
    func testTheDetailSaysWhetherANewSessionStartsOnMedia() throws {
        try withFixture { fixture, store, _ in
            let text = "One sentence here. Two sentences here."
            func article(_ id: String, media: ItemMedia? = nil) throws {
                var stored = Item(id: id, title: id, mediaType: "text", text: text, externalReference: nil, status: "ready")
                stored.media = media
                try store.saveItem(stored)
            }
            try article("speech")
            try article("recording", media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///r.m4a", durationMs: 60_000))
            try article("prepared", media: ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///p.m4a", durationMs: 60_000))
            try article("publisher")
            try article("app-voice")
            for id in ["publisher", "app-voice"] {
                try store.savePublisherAudio(PublisherAudio(
                    itemId: id, audioURL: "https://example.com/\(id).mp3", durationMs: 9_000, detectedFrom: "feed_enclosure",
                    textMap: TranscriptTimeline(segments: [
                        MediaTimelineSegment(id: "s1", startMs: 0, endMs: 4_000, startChar: 0, endChar: 18, text: "One sentence here.")
                    ], chapters: [], durationMs: 9_000),
                    textMapStatus: "aligned(1 of 1 sentences)"))
            }
            try store.savePublisherAudioChoice(PublisherAudioChoice(itemId: "app-voice", prefersAppVoice: true, chosenAt: Date()))
            let expected: [(String, Bool)] = [
                ("speech", false), ("recording", true), ("prepared", true), ("publisher", true), ("app-voice", false),
            ]
            for (id, startsOnMedia) in expected {
                XCTAssertEqual(try fixture.load(id, store).startsOnMedia, startsOnMedia, id)
            }
            // #7285: the host line names the recording's host while the article plays it, and none for the app's voice.
            XCTAssertEqual(try fixture.load("publisher", store).mediaAddress, "https://example.com/publisher.mp3")
            XCTAssertNil(try fixture.load("app-voice", store).mediaAddress)
        }
    }

    private func item(_ id: String) -> Item {
        Item(id: id, title: id, mediaType: "text", text: "One.\n\nTwo.", externalReference: nil, status: "Ready")
    }

    private func note(_ id: String, session: String, item: String, time: Double) -> Interjection {
        Interjection(id: id, itemId: item, sessionId: session, targetType: .item, targetId: item,
            createdAt: Date(timeIntervalSince1970: time), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 4, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed",
            transcript: id, cleanedTranscript: nil, displayText: nil, status: "active")
    }

    private func turn(_ id: String, session: String, type: String = "assistant_response", sources: [String] = []) -> ConversationTurn {
        ConversationTurn(id: id, sessionId: session, role: "assistant", turnType: type, status: "complete",
                         summary: nil, text: id, rawText: nil, chapters: nil, sourceInterjectionIds: sources)
    }

    private func executeSQL(_ statements: [String], database: URL) throws {
        try StoreRawSQL.execute(statements, at: database.path)
    }
}
