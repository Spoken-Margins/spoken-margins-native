import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// Chapter summaries (#2060): one on-device sentence per publisher chapter, kept in the episode map as one scene per
/// chapter, shown on the chapter rows, and never sent off the phone.
final class ChapterSummariesTests: XCTestCase {
    // MARK: Drafts and scenes

    func testChapterModeMakesOneSceneePerPublisherChapterNeverSplitsAndSkipsTranscriptSections() {
        let timeline = Self.timeline(chapters: [
            Self.chapter("intro", "Cold open", 0),
            Self.chapter("ch-transcript-0", "Made from the transcript", 30_000),
            Self.chapter("ana", "Ana Ferreira", 120_000),
            Self.chapter("sponsor", "Sponsor", 1_320_000),
        ], durationMs: 1_500_000)

        let drafts = EpisodeSceneSegmenter.makeDrafts(timeline: timeline)

        XCTAssertTrue(EpisodeSceneSegmenter.isChapterMode(timeline: timeline))
        XCTAssertEqual(drafts.map(\.id), ["intro-scene-1", "ana-scene-1", "sponsor-scene-1"])
        XCTAssertEqual(drafts.map(\.order), [0, 1, 2])
        XCTAssertEqual(drafts.map(\.publisherTitle), ["Cold open", "Ana Ferreira", "Sponsor"])
        // Ana's chapter runs 20 minutes and stays one scene, from her start to the sponsor's.
        XCTAssertEqual(drafts[1].startMs, 120_000)
        XCTAssertEqual(drafts[1].endMs, 1_320_000)
        XCTAssertEqual(drafts.last?.endMs, 1_500_000)
    }

    func testChaptersThatShareAStartOrStartPastTheEndStillGetOneSceneEach() {
        let chapters = [
            Self.chapter("a", "A", 0), Self.chapter("b", "B", 60_000), Self.chapter("c", "C", 60_000),
            Self.chapter("late", "Late", 2_000_000),
        ]
        let drafts = EpisodeSceneSegmenter.makeDrafts(timeline: Self.timeline(chapters: chapters, durationMs: 1_500_000))
        XCTAssertEqual(drafts.map(\.id), ["a-scene-1", "b-scene-1", "c-scene-1", "late-scene-1"])
        let map = Self.proposal(scenes: drafts.map {
            EpisodeMapAssembly.scene(draft: $0, label: nil, landmarks: [], chapterMode: true)
        })
        XCTAssertTrue(ChapterFollowingMap.follows(proposal: map, projection: nil, publisherChapters: chapters))
    }

    /// The saved map says why sentences are missing, so the card is right after a relaunch (audit on c42eeac).
    func testASavedMapSaysWhySentencesAreMissing() {
        func blank(_ id: String, _ reason: String?) -> PortableListeningMapScene {
            let draft = EpisodeSceneDraft(
                id: id, order: 0, startMs: 0, endMs: 1, startTranscriptSegmentId: nil, endTranscriptSegmentId: nil,
                publisherTitle: id)
            return EpisodeMapAssembly.scene(draft: draft, label: nil, landmarks: [], chapterMode: true, blankReason: reason)
        }
        let written = Self.chapterMap().scenes[1]
        XCTAssertEqual(ChapterFollowingMap.savedStop(Self.proposal(scenes: [blank("a", ChapterFollowingMap.tooLittleSpeechReason)])), .tooLittleSpeech)
        XCTAssertEqual(ChapterFollowingMap.savedStop(Self.proposal(scenes: [
            blank("a", ChapterFollowingMap.tooLittleSpeechReason), blank("b", ChapterFollowingMap.unsupportedLanguageReason),
        ])), .language)
        // One chapter the model never answered is undecided, even beside a written one.
        XCTAssertEqual(ChapterFollowingMap.savedStop(Self.proposal(scenes: [written, blank("b", ChapterFollowingMap.modelFailedReason)])), .other)
        XCTAssertNil(ChapterFollowingMap.savedStop(Self.chapterMap()))
        XCTAssertNil(ChapterFollowingMap.savedStop(Self.proposal(scenes: [blank("a", nil)])), "a checked and refused answer is decided")
        XCTAssertNil(ChapterFollowingMap.savedStop(nil))
    }

    func testOnlyTranscriptSectionsKeepTheOldSplitScenes() {
        let timeline = Self.timeline(chapters: [Self.chapter("ch-transcript-0", "Section", 0)], durationMs: 1_500_000)
        XCTAssertFalse(EpisodeSceneSegmenter.isChapterMode(timeline: timeline))
        XCTAssertGreaterThan(EpisodeSceneSegmenter.makeDrafts(timeline: timeline).count, 1)
    }

    func testAChapterSceneKeepsThePublisherTitleWhateverTheModelWrote() {
        let draft = EpisodeSceneDraft(
            id: "ana-scene-1", order: 1, startMs: 120_000, endMs: 600_000,
            startTranscriptSegmentId: "s1", endTranscriptSegmentId: "s9", publisherTitle: "Ana Ferreira")
        let label = ListeningMapSummaryValidator.SceneLabel(
            title: "A model's own title", description: "The treasurer on selling power.",
            eligibility: .eligible, eligibilityReason: nil)

        let scene = EpisodeMapAssembly.scene(draft: draft, label: label, landmarks: [], chapterMode: true)
        XCTAssertEqual(scene.title, "Ana Ferreira")
        XCTAssertEqual(scene.startAnchor.chapterTitle, "Ana Ferreira")
        XCTAssertEqual(scene.startAnchor.mediaTimeMs, 120_000)
        XCTAssertEqual(scene.summaryText, "The treasurer on selling power.")

        let blank = EpisodeMapAssembly.scene(draft: draft, label: nil, landmarks: [], chapterMode: true)
        XCTAssertEqual(blank.title, "Ana Ferreira")
        XCTAssertNil(blank.summaryText, "a chapter with too little speech keeps its title and no sentence")

        // The scene mode is unchanged: the model's title wins there.
        XCTAssertEqual(EpisodeMapAssembly.scene(draft: draft, label: label, landmarks: []).title, "A model's own title")
    }

    // MARK: The chapter rules

    func testTheChapterValidatorSkipsTitleRulesAndKeepsUnknownAsEligible() throws {
        let source = "Ana Ferreira talks about how the co-op sells power back to the grid and the hard year it nearly failed."
        let label = try ListeningMapSummaryValidator.validateChapterSummary(
            description: "How the co-op sells power, and the year it nearly failed.",
            eligibility: .unknown, eligibilityReason: nil, publisherTitle: "Ana Ferreira", sourceText: source)
        XCTAssertEqual(label.title, "Ana Ferreira")
        XCTAssertEqual(label.eligibility, .eligible)

        let excluded = try ListeningMapSummaryValidator.validateChapterSummary(
            description: "A sponsor read.", eligibility: .excluded, eligibilityReason: "ad",
            publisherTitle: "Sponsor", sourceText: source)
        XCTAssertEqual(excluded.eligibility, .excluded)

        // A name from the publisher's title is grounded even when the transcript misspells it.
        XCTAssertNoThrow(try ListeningMapSummaryValidator.validateChapterSummary(
            description: "Why Ana left the board.", eligibility: nil, eligibilityReason: nil,
            publisherTitle: "Ana Ferreira", sourceText: "she left the board after the vote"))
    }

    func testTheChapterValidatorRejectsLongCopiedEmptyAndUngroundedSentences() {
        let source = "one two three four five six seven eight nine ten eleven twelve words of the chapter"
        func rejection(_ description: String) -> ListeningMapSummaryValidator.Rejection? {
            do {
                _ = try ListeningMapSummaryValidator.validateChapterSummary(
                    description: description, eligibility: .eligible, eligibilityReason: nil,
                    publisherTitle: "Title", sourceText: source)
                return nil
            } catch { return error as? ListeningMapSummaryValidator.Rejection }
        }
        XCTAssertEqual(rejection(String(repeating: "word ", count: 25)), .tooLong, "over 120 characters")
        XCTAssertEqual(rejection("   "), .empty)
        XCTAssertEqual(rejection("It says one two three four five six seven eight nine ten again."), .excessiveSourceQuotation)
        XCTAssertEqual(rejection("A talk about 1987."), .ungroundedNumber("1987"))
        XCTAssertEqual(rejection("A talk about the chapter with Marta."), .ungroundedName("Marta"))
        XCTAssertNil(rejection("A short sentence about the chapter."))
    }

    func testTheChapterAnswerDecodesWithNoTitleAndTakesThePublishersTitle() throws {
        let label = try LocalInterjectionDecoder.decodeChapterSummary(
            "```json\n{\"description\":\"About the vote.\",\"eligibility\":\"unknown\"}\n```", publisherTitle: "The vote")
        XCTAssertEqual(label.title, "The vote")
        XCTAssertEqual(label.description, "About the vote.")
        XCTAssertEqual(label.eligibility, .unknown)
        XCTAssertThrowsError(try LocalInterjectionDecoder.decodeChapterSummary("no json", publisherTitle: "x"))
    }

    // MARK: Following the chapters

    func testAMapWithOneSceneePerChapterFollowsThemAndASplitOrShiftedMapDoesNot() {
        let chapters = Self.publisherChapters
        XCTAssertTrue(ChapterFollowingMap.follows(proposal: Self.chapterMap(), projection: nil, publisherChapters: chapters))
        let exact = EpisodeFingerprintAlignment.makeProjection(
            id: "p", itemId: "A", proposalId: Self.chapterMap().id, matches: [], exactEdition: true)
        XCTAssertTrue(ChapterFollowingMap.follows(proposal: Self.chapterMap(), projection: exact, publisherChapters: chapters))
        // A transcript section among the saved chapters is not one of the publisher's.
        XCTAssertTrue(ChapterFollowingMap.follows(
            proposal: Self.chapterMap(), projection: nil,
            publisherChapters: chapters + [Self.chapter("ch-transcript-4", "Section", 50_000)]))
        // An earlier build's map split a long chapter into two scenes with the model's titles.
        let split = Self.proposal(scenes: [
            Self.scene("a", 0, "Cold open", 0), Self.scene("b", 1, "Model title", 120_000),
            Self.scene("c", 2, "Another", 400_000), Self.scene("d", 3, "Sponsor", 1_320_000),
        ])
        XCTAssertFalse(ChapterFollowingMap.follows(proposal: split, projection: nil, publisherChapters: chapters))
        // Another edition moved the starts by 30 seconds of inserted ads.
        let shifted = chapters.map { Self.chapter($0.id, $0.title, $0.startMs + ($0.startMs > 0 ? 30_000 : 0)) }
        XCTAssertFalse(ChapterFollowingMap.follows(proposal: Self.chapterMap(), projection: nil, publisherChapters: shifted))
        XCTAssertFalse(ChapterFollowingMap.follows(proposal: nil, projection: nil, publisherChapters: chapters))
    }

    func testSentencesLandOnTheChapterWithTheSameTitleAndOrderAfterAStartTimeShift() {
        let shifted = [
            Self.chapter("intro-2", "Cold open", 0),
            Self.chapter("ad-2", "A new ad break", 60_000),
            Self.chapter("ana-2", "Ana  Ferreira", 150_000),
            Self.chapter("sponsor-2", "Sponsor", 1_350_000),
        ]
        let summaries = ChapterFollowingMap.summaries(proposal: Self.chapterMap(), publisherChapters: shifted)
        XCTAssertEqual(summaries, ["intro-2": "How the show opens.", "ana-2": "The treasurer on selling power."])
        XCTAssertNil(summaries["ad-2"], "a chapter with no matching title is left alone")
        XCTAssertNil(summaries["sponsor-2"], "a blank chapter has no sentence")
    }

    func testOnlyTheLocalMapCountsNeverAFriends() {
        let friend = PortableListeningMapProposalArtifact(
            id: "friend-map", createdAt: Date(timeIntervalSince1970: 1), generator: "friend", scenes: Self.chapterMap().scenes)
        XCTAssertNil(ChapterFollowingMap.localProposal(in: [friend]))
        XCTAssertEqual(ChapterFollowingMap.localProposal(in: [friend, Self.chapterMap()])?.id, Self.chapterMap().id)
        XCTAssertFalse(ChapterFollowingMap.staysOnDevice(proposal: friend, projection: nil, publisherChapters: Self.publisherChapters))
    }

    func testThePublishersOwnDescriptionWinsOverTheSentence() {
        var described = Self.chapter("ana", "Ana Ferreira", 120_000)
        described.description = "  The publisher's words.  "
        XCTAssertEqual(ChapterFollowingMap.detailLine(for: described, summaries: ["ana": "Ours."]), "The publisher's words.")
        XCTAssertEqual(ChapterFollowingMap.detailLine(for: Self.chapter("ana", "Ana", 0), summaries: ["ana": "Ours."]), "Ours.")
        XCTAssertNil(ChapterFollowingMap.detailLine(for: Self.chapter("x", "X", 0), summaries: [:]))
    }

    func testABlankChapterIsASilentSkimStopAndKeepsTheSpansRight() {
        // The exact-edition projection a run saves with the map.
        let projection = EpisodeFingerprintAlignment.makeProjection(
            id: "episode-projection-A", itemId: "A", proposalId: Self.chapterMap().id, matches: [], exactEdition: true)
        let starts = SceneStarts(scenes: Self.chapterMap().scenes, projection: projection)
        XCTAssertEqual(starts.summarySpans.map(\.startMs), [0, 120_000, 1_320_000], "every chapter has a span")
        XCTAssertNil(starts.summarySpans.last?.summary, "Now shows no sentence during the sponsor")
        // Skim forward from inside the sponsor has no summary to speak.
        XCTAssertNil(starts.skimPlan(direction: .forward, at: 1_330_000, durationMs: 1_500_000))
        XCTAssertEqual(
            starts.skimPlan(direction: .forward, at: 130_000, durationMs: 1_500_000)?.destinationMediaTimeMs, 1_320_000)
    }

    // MARK: The button

    func testTheButtonShowsOnlyForAChapteredEpisodeWithTheModelAndSomethingLeftToWrite() {
        func kind(
            podcast: Bool = true, chapters: [MediaTimelineChapter] = ChapterSummariesTests.publisherChapters,
            model: Bool = true, follows: Bool = false, saved: [String: String] = [:]
        ) -> ChapterSummaryButtonState.Kind {
            ChapterSummaryButtonState.state(
                isPodcastEpisode: podcast, mediaChapters: chapters, modelAvailable: model,
                followsChapters: follows, savedSummaries: saved, progress: nil).kind
        }
        XCTAssertEqual(kind(), .summarize)
        XCTAssertEqual(kind(model: false), .hidden, "no button when the on-device model is unavailable for any reason")
        XCTAssertEqual(kind(podcast: false), .hidden)
        XCTAssertEqual(kind(chapters: []), .hidden)
        XCTAssertEqual(kind(chapters: [Self.chapter("ch-transcript-0", "Section", 0)]), .hidden)
        let described = Self.publisherChapters.map { chapter -> MediaTimelineChapter in
            var copy = chapter
            copy.description = "The publisher's words."
            return copy
        }
        XCTAssertEqual(kind(chapters: described), .hidden, "every chapter already has the publisher's description")
        XCTAssertEqual(kind(follows: true, saved: ["ana": "x"]), .done)
        XCTAssertEqual(kind(follows: true, saved: [:]), .tryAgain, "a run that saved no sentence earns no tag")
        let tooShort = ChapterSummaryButtonState.state(
            isPodcastEpisode: true, mediaChapters: Self.publisherChapters, modelAvailable: true,
            followsChapters: true, savedSummaries: [:], progress: nil, savedStop: .tooLittleSpeech)
        XCTAssertEqual(tooShort.kind, .hidden, "every chapter too short hides the button after a relaunch too")
        XCTAssertEqual(tooShort.reasonLine, ChapterSummaryButtonState.reason(.tooLittleSpeech))
        func saved(_ stop: EpisodeMapProgress.StopReason?, summaries: [String: String]) -> ChapterSummaryButtonState {
            ChapterSummaryButtonState.state(
                isPodcastEpisode: true, mediaChapters: Self.publisherChapters, modelAvailable: true,
                followsChapters: true, savedSummaries: summaries, progress: nil, savedStop: stop)
        }
        XCTAssertEqual(saved(.language, summaries: [:]).kind, .hidden, "a language refusal hides the button after a relaunch")
        XCTAssertEqual(saved(.language, summaries: [:]).reasonLine, ChapterSummaryButtonState.reason(.language))
        // Two sentences written and the rest never answered: no tag, the retry stays (audit on c42eeac).
        XCTAssertEqual(saved(.other, summaries: ["intro": "x", "ana": "y"]).kind, .tryAgain)
        // An episode that can't be downloaded keeps its button hidden after a relaunch, with no run (audit on 129eec8).
        let undownloadable = ChapterSummaryButtonState.state(
            isPodcastEpisode: true, mediaChapters: Self.publisherChapters, modelAvailable: true,
            followsChapters: false, savedSummaries: [:], progress: nil, canDownload: false)
        XCTAssertEqual(undownloadable.kind, .hidden)
        XCTAssertEqual(undownloadable.reasonLine, ChapterSummaryButtonState.reason(.cannotDownload))
    }

    func testEveryRunStateHasItsExactLabelReasonAndVoiceOverWords() {
        func state(
            _ stage: EpisodeMapProgress.Stage, decided: Int = 0, total: Int = 8,
            download: PodcastDownloadState? = .downloading, waiting: Bool = true
        )
            -> ChapterSummaryButtonState {
            ChapterSummaryButtonState.state(
                isPodcastEpisode: true, mediaChapters: Self.publisherChapters, modelAvailable: true,
                followsChapters: false, savedSummaries: [:],
                progress: EpisodeMapProgress(itemId: "A", stage: stage, decided: decided, total: total),
                downloadState: download, isWaitingForDownload: waiting)
        }
        XCTAssertEqual(ChapterSummaryButtonState(kind: .summarize).label, "Summarize")
        XCTAssertEqual(ChapterSummaryButtonState(kind: .summarize).accessibilityLabel, "Summarize chapters")
        XCTAssertEqual(state(.downloading).label, "Downloading")
        XCTAssertEqual(state(.transcribing).label, "Transcribing")
        XCTAssertEqual(state(.writing, decided: 2).label, "Writing 3 of 8")
        XCTAssertEqual(state(.writing, decided: 2).accessibilityLabel, "Writing chapter summaries, 3 of 8")
        XCTAssertEqual(state(.writing, decided: 8).label, "Writing 8 of 8", "it stays up through the bridges and the save")
        XCTAssertEqual(state(.writing, decided: 2).ringFraction(downloadFraction: nil), 0.25)
        XCTAssertEqual(state(.downloading).ringFraction(downloadFraction: 0.4), 0.4)
        XCTAssertNil(state(.transcribing).ringFraction(downloadFraction: 0.4), "the ring spins while transcribing")
        XCTAssertFalse(state(.writing).isTappable)

        let paused = state(.paused)
        XCTAssertEqual(paused.label, "Paused")
        XCTAssertEqual(paused.reasonLine, EpisodeMapRunGuard.pausedStatus(.heat(.serious)))
        XCTAssertFalse(paused.isTappable)

        let tryAgain: [(EpisodeMapProgress.StopReason, String)] = [
            (.download, "The episode couldn't download. Check your connection."),
            (.busy, "Another episode is being summarized. Try again when it's done."),
            (.speechPermission, "Speech recognition is off for Spoken Margins."),
            (.other, "Summaries stopped before they finished."),
        ]
        for (reason, words) in tryAgain {
            let stopped = state(.stopped(reason))
            XCTAssertEqual(stopped.kind, .tryAgain, "\(reason)")
            XCTAssertEqual(stopped.label, "Try again")
            XCTAssertEqual(stopped.accessibilityLabel, "Try summarizing chapters again")
            XCTAssertEqual(stopped.reasonLine, words)
            XCTAssertTrue(stopped.isTappable)
        }
        let hidden: [(EpisodeMapProgress.StopReason, String)] = [
            (.cannotDownload, "This episode can't be downloaded, so it can't be summarized."),
            (.language, "Summaries aren't available in this episode's language."),
            (.tooLittleSpeech, "This episode has too little speech to summarize."),
        ]
        for (reason, words) in hidden {
            let stopped = state(.stopped(reason))
            XCTAssertEqual(stopped.kind, .hidden, "\(reason) hides the button for this item")
            XCTAssertEqual(stopped.reasonLine, words)
        }
        XCTAssertEqual(state(.downloading, download: .failed).reasonLine, ChapterSummaryButtonState.reason(.download))
        XCTAssertEqual(state(.downloading, download: .failed).kind, .tryAgain)
        XCTAssertEqual(state(.downloading, download: .streamingOnly).kind, .hidden)
        // A download that went away, or a request the preparer dropped, never leaves the button stuck on Downloading.
        XCTAssertEqual(state(.downloading, download: nil).kind, .tryAgain)
        XCTAssertEqual(state(.downloading, download: .evicted).kind, .tryAgain)
        XCTAssertEqual(state(.downloading, waiting: false).reasonLine, ChapterSummaryButtonState.reason(.other))
        // An offline tap leaves the download waiting for Wi-Fi: Try again with the connection line, not a spinning ring.
        XCTAssertEqual(state(.downloading, download: .waitingForWiFi).kind, .tryAgain)
        XCTAssertEqual(state(.downloading, download: .waitingForWiFi).reasonLine, ChapterSummaryButtonState.reason(.download))
        // A finished run shows the tag at once, before the screen's reload of the saved map lands.
        XCTAssertEqual(state(.done).kind, .done)
        XCTAssertEqual(ChapterSummaryButtonState(kind: .done).accessibilityLabel, "Chapter summaries written by on-device AI")
    }

    func testANoSummaryRunSaysTooLittleSpeechOnlyWhenEveryChapterWasTooShort() {
        XCTAssertEqual(EpisodeMapProgress.reasonForNoSummaries(chapterWordCounts: [3, 39, 0], minimumWords: 40), .tooLittleSpeech)
        XCTAssertEqual(EpisodeMapProgress.reasonForNoSummaries(chapterWordCounts: [3, 400], minimumWords: 40), .other)
        XCTAssertEqual(ChapterSummaryText.wordCount("Hello there, it's one-two."), 6)
        XCTAssertEqual(ChapterSummaryText.chapterId(ofSceneId: "ana-scene-1"), "ana")
        XCTAssertTrue(ChapterSummaryDownload.canDownload(mediaURL: "https://example.com/a.mp3"))
        XCTAssertFalse(ChapterSummaryDownload.canDownload(mediaURL: nil))
        XCTAssertFalse(ChapterSummaryDownload.canDownload(mediaURL: "applemusic://track/1"))
    }

    func testAChapterRowReadsAsOneSentenceForVoiceOver() {
        XCTAssertEqual(
            ChapterRowSpeech.label(title: "Ana Ferreira", startMs: 1_865_000, detail: "The co-op's treasurer on selling power."),
            "Ana Ferreira, starts at 31 minutes 5 seconds. The co-op's treasurer on selling power.")
        XCTAssertEqual(ChapterRowSpeech.label(title: "Cold open", startMs: 0, detail: nil), "Cold open, starts at 0 seconds.")
        XCTAssertEqual(ChapterRowSpeech.spokenTime(3_660_000), "1 hour 1 minute")
    }

    // MARK: Nothing leaves the phone

    func testPacketsAndTheShareReviewCarryNoChapterSummaries() {
        let item = Item(id: "A", title: "Episode", mediaType: "podcast", text: nil, externalReference: nil, status: "Ready")
        let map = Self.chapterMap()
        XCTAssertEqual(SharedMarginExport.mapProposals(
            [map], currentProposalID: map.id, for: item, mediaChapters: Self.publisherChapters), [])
        XCTAssertEqual(SharedMarginExport.withheldSceneCount(
            [map], currentProposalID: map.id, for: item, mediaChapters: Self.publisherChapters), 0)
        // Without the publisher's chapters it is an ordinary map, which travels by the #3449 rules as before.
        XCTAssertEqual(SharedMarginExport.mapProposals(
            [map], currentProposalID: map.id, for: item, mediaChapters: []).map(\.id), [map.id])
        XCTAssertEqual(SharedMarginExport.withheldSceneCount(
            [map], currentProposalID: map.id, for: item, mediaChapters: []), 3)
    }

    func testTheItemScreenAndTheExportReadTheChapterMapFromTheStore() throws {
        try withStore { store in
            var episode = Item(id: "A", title: "Episode", mediaType: "podcast", text: nil, externalReference: nil, status: "Ready")
            episode.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///A.mp3", durationMs: 1_500_000)
            try store.saveItem(episode)
            try store.saveTranscriptTimeline(SourceTranscriptTimeline(
                id: "t", itemId: "A", createdAt: Date(timeIntervalSince1970: 5),
                timeline: Self.timeline(chapters: Self.publisherChapters, durationMs: 1_500_000)))
            try store.savePortableListeningMapProposal(Self.chapterMap(), itemId: "A")

            let detail = try load(store)
            XCTAssertTrue(detail.listeningMapFollowsChapters)
            XCTAssertEqual(detail.chapterSummaries, ["intro": "How the show opens.", "ana": "The treasurer on selling power."])
            XCTAssertEqual(detail.publisherMediaChapters.map(\.id), ["intro", "ana", "sponsor"])
            XCTAssertNil(
                try ListeningMapExportResolver.resolve(item: episode, repository: store, durationMs: 1_500_000),
                "an export carries the publisher's chapters only")

            // An earlier build's split map on the same episode shows as it did, and the button returns.
            try store.savePortableListeningMapProposal(Self.proposal(scenes: [
                Self.scene("a", 0, "Model title", 0), Self.scene("b", 1, "Another", 240_000),
            ]), itemId: "A")
            let legacy = try load(store)
            XCTAssertFalse(legacy.listeningMapFollowsChapters)
            XCTAssertEqual(legacy.chapterSummaries, [:])
            XCTAssertTrue(legacy.chapterSummariesMediaCanDownload, "a file on the phone can be summarized")

            // An address no run can fetch says so from the store, so a relaunch keeps the button hidden.
            for url in [nil, "applemusic://track/1", "  "] as [String?] {
                episode.media = ItemMedia(sourceType: .remoteStream, url: url, durationMs: 1_500_000)
                try store.saveItem(episode)
                XCTAssertFalse(try load(store).chapterSummariesMediaCanDownload, String(describing: url))
            }
            episode.media = ItemMedia(sourceType: .remoteStream, url: "HTTPS://example.com/a.mp3", durationMs: 1_500_000)
            try store.saveItem(episode)
            XCTAssertTrue(try load(store).chapterSummariesMediaCanDownload)
        }
    }

    // MARK: Fixtures

    static let publisherChapters = [
        chapter("intro", "Cold open", 0),
        chapter("ana", "Ana Ferreira", 120_000),
        chapter("sponsor", "Sponsor", 1_320_000),
    ]

    static func chapterMap() -> PortableListeningMapProposalArtifact {
        proposal(scenes: [
            scene("intro-scene-1", 0, "Cold open", 0, summary: "How the show opens."),
            scene("ana-scene-1", 1, "Ana Ferreira", 120_000, summary: "The treasurer on selling power."),
            scene("sponsor-scene-1", 2, "Sponsor", 1_320_000),
        ])
    }

    static func proposal(scenes: [PortableListeningMapScene]) -> PortableListeningMapProposalArtifact {
        PortableListeningMapProposalArtifact(
            id: ChapterFollowingMap.localProposalIdPrefix + "A", createdAt: Date(timeIntervalSince1970: 10),
            generator: "on-device-scene-map.v1", scenes: scenes)
    }

    static func scene(_ id: String, _ order: Int, _ title: String, _ startMs: Int, summary: String? = nil) -> PortableListeningMapScene {
        PortableListeningMapScene(
            id: id, order: order, title: title, summaryText: summary,
            summaryProvenance: summary == nil ? nil : .modelGenerated,
            eligibility: summary == nil ? .unknown : .eligible,
            startAnchor: PortableAnchorEvidence(anchorType: .transcript, mediaTimeMs: startMs, chapterTitle: title),
            endAnchor: PortableAnchorEvidence(anchorType: .transcript, mediaTimeMs: startMs + 1, chapterTitle: title))
    }

    static func chapter(_ id: String, _ title: String, _ startMs: Int) -> MediaTimelineChapter {
        MediaTimelineChapter(id: id, title: title, startMs: startMs, transcriptSegmentId: "seg-\(id)")
    }

    static func timeline(chapters: [MediaTimelineChapter], durationMs: Int) -> TranscriptTimeline {
        TranscriptTimeline(
            segments: stride(from: 0, to: durationMs, by: 60_000).map {
                MediaTimelineSegment(id: "seg-\($0)", startMs: $0, endMs: $0 + 60_000, text: "words at \($0)")
            },
            chapters: chapters, durationMs: durationMs)
    }

    private func load(_ store: SQLiteSessionStore) throws -> ItemDetailState {
        try ItemDetailLoader.load(
            id: "A", store: store, snapshotItemId: nil, snapshotSessionId: nil, placementPasses: SharedMarginPlacementPasses())
    }

    private func withStore(_ body: (SQLiteSessionStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chapter-summaries-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
            try body(store)
        }
    }
}
