@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Mounts the real playback screen at phone sizes and measures where the dock's playback bar lands.
/// The bar container once took every point SwiftUI offered, so the bottom dock filled the screen and
/// the Now pane above it got almost no height (#1475). Unit checks on the bare UIView passed throughout,
/// because they never asked SwiftUI what size it actually gives the bar.
@MainActor
final class PlaybackDockLayoutTests: XCTestCase {
    private static let phones: [(name: String, size: CGSize)] = [
        ("iPhone 16 class", CGSize(width: 393, height: 852)),
        ("iPhone SE class", CGSize(width: 375, height: 667)),
    ]

    /// The bar is one touch target tall: 44 points, or the slider's own height if that is ever more (#430).
    private static var barHeight: CGFloat { max(TrackingPlaybackSlider().intrinsicContentSize.height, TapTarget.minimum) }

    func testHostedPlaybackBarIsOnlyAsTallAsATouchTarget() throws {
        let host = UIHostingController(rootView: PlaybackPositionSlider(
            value: .constant(10), range: 0...100, onEditingChanged: { _ in },
            barContent: PlaybackBarContent(length: 100, chapterStarts: [25, 50], marks: [.init(id: "m", position: 40, kind: .own)])
        ))
        let fitted = host.sizeThatFits(in: CGSize(width: 300, height: 800))
        XCTAssertEqual(fitted.height, Self.barHeight, accuracy: 0.5,
                       "Offered 800 points, the bar must keep a touch target's height instead of stretching")
    }

    /// #430: the scrubber was the slider's own height, about 31 points, so a touch 16 points off the track missed it.
    /// The bar is now 44 points, reaching into the 4-point row gaps either side, and the slider fills it. This asks
    /// UIKit which view takes a touch 20 points above and below the track's centre on the mounted screen.
    func testScrubberTakesTouchesAcrossA44PointHeight() async throws {
        for phone in Self.phones {
            let builds: [(String, () -> Gate1AppModel)] = [
                ("article", { self.makeArticleModel() }), ("podcast", { self.makePodcastModel() }),
            ]
            for (kind, build) in builds {
                let mounted = try mount(build(), size: phone.size)
                defer { mounted.close() }
                let bar = try await waitForBar(in: mounted)
                let frame = bar.convert(bar.bounds, to: mounted.window)
                let track = bar.slider.trackRect(forBounds: bar.slider.bounds)
                let trackMidY = bar.slider.convert(CGPoint(x: track.midX, y: track.midY), to: mounted.window).y
                for offset: CGFloat in [-20, 0, 20] {
                    let point = CGPoint(x: frame.midX, y: trackMidY + offset)
                    let hit = mounted.window.hitTest(point, with: nil)
                    XCTAssertTrue(hit.map { $0 === bar.slider || $0.isDescendant(of: bar.slider) } ?? false,
                                  "\(phone.name), \(kind): a touch \(offset) points from the track's centre went to "
                                  + "\(hit.map { String(describing: type(of: $0)) } ?? "nothing"), not the scrubber "
                                  + "(bar \(frame.minY)–\(frame.maxY))")
                }
            }
        }
    }

    func testDockStaysCompactAndNowPaneKeepsRealHeightForAnArticle() async throws {
        for phone in Self.phones {
            let mounted = try mount(makeArticleModel(), size: phone.size)
            defer { mounted.close() }
            try await assertCompactDock(mounted, phone: phone.name, size: phone.size)
        }
    }

    func testDockStaysCompactAndNowPaneKeepsRealHeightForAPodcast() async throws {
        for phone in Self.phones {
            let mounted = try mount(makePodcastModel(), size: phone.size)
            defer { mounted.close() }
            try await assertCompactDock(mounted, phone: phone.name, size: phone.size)
        }
    }

    /// The owner's podcast screenshot (build 32 `25b2cdb`, #1475) had chapters and Back/Skim showing, which no other
    /// test here mounts: the chapter row carries a Skim arrow either side of the title, and the Now header no longer
    /// repeats the chapter title above the dock.
    func testDockStaysCompactForAPodcastWithChaptersAndSkim() async throws {
        for phone in Self.phones {
            let model = makePodcastModel(withChapters: true)
            model.snapshot.skimBridgeState = forwardSkimBridge(for: model)
            let mounted = try mount(model, size: phone.size)
            defer { mounted.close() }
            try await assertCompactDock(mounted, phone: phone.name, size: phone.size)
        }
    }

    /// The owner scrubbed and a "loading" line appeared under Play/Pause, which pushed the whole dock up (#430).
    /// Starting playback is a status the dock must show without changing its height, so the bar stays where it was.
    func testStartingPlaybackDoesNotMoveTheDock() async throws {
        for phone in Self.phones {
            let builds: [() -> Gate1AppModel] = [{ self.makeArticleModel() }, { self.makePodcastModel() }]
            for build in builds {
                let model = build()
                let mounted = try mount(model, size: phone.size)
                defer { mounted.close() }
                let restingBar = try await waitForBar(in: mounted)
                let restingTop = restingBar.convert(restingBar.bounds, to: mounted.window).minY
                var starting = model.snapshot
                starting.status = .starting
                model.snapshot = starting
                try await Task.sleep(for: .milliseconds(300))
                mounted.window.layoutIfNeeded()
                let startingBar = try await waitForBar(in: mounted)
                let startingTop = startingBar.convert(startingBar.bounds, to: mounted.window).minY
                XCTAssertEqual(startingTop, restingTop, accuracy: 0.5,
                               "\(phone.name): the bar moved from \(restingTop) to \(startingTop) while playback was starting")
            }
        }
    }

    // MARK: - Skim in the chapter row (#1666, replacing #1628)

    /// The owner saw a Next chapter button above the scrubber and a forward Skim control below the transport on the
    /// same screen. The model decides which of them the dock draws; these pin that decision for each state the issue
    /// names. The first run read the mounted screen's accessibility tree for the buttons and could not find anything in
    /// it (all four such tests failed, including the ones that expect a button), so the screen is not mounted here.
    private func forwardSkimBridge(for model: Gate1AppModel) -> SkimBridgeState {
        SkimBridgeState(
            direction: .forward, itemId: model.selectedItem.id, originMediaTimeMs: 1_200_000, summarySceneId: "chapter-0",
            destinationSceneId: "chapter-1", destinationMediaTimeMs: 1_800_000, summaryAssetId: "summary",
            wasSourcePlaying: false, status: .playing
        )
    }

    func testForwardSkimIsTheOnlyForwardControlWhenItIsOffered() {
        let model = makePodcastModel(withChapters: true)
        model.snapshot.skimBridgeState = forwardSkimBridge(for: model)
        XCTAssertTrue(model.snapshot.canSkimForward, "precondition: forward Skim is offered")
        XCTAssertTrue(model.showsSkimRow)
        XCTAssertTrue(model.canJumpToNextChapter, "the Lock Screen and external commands keep Next chapter (#569)")
        XCTAssertEqual(model.chapterRowForwardControl, .skim, "the chapter row must draw one forward control")
        XCTAssertEqual(model.chapterRowBackwardControl, .skim)
    }

    // The end-of-map state (Skim row up for Skim Back, forward off, a feed chapter still ahead) is pinned by the
    // truth table in NextChapterSummaryTests. It can't be set up here: the snapshot observer recomputes the Skim
    // flags from the store on every change, so a hand-set `canSkimBackward` without a real map is reset at once.

    /// #3865: two or more chapters always draw the chapter row with both arrows, on every item kind. Here there is no
    /// store, so Skim has no stops: Next chapter stands in for forward Skim and back is drawn dimmed, never hidden.
    func testNextChapterStandsInForSkimWhenThereIsNoForwardSkim() {
        let model = makePodcastModel(withChapters: true)
        XCTAssertFalse(model.snapshot.canSkimForward, "precondition: no map, so no forward Skim")
        XCTAssertTrue(model.showsSkimRow, "two chapters: the row shows")
        XCTAssertTrue(model.canJumpToNextChapter)
        XCTAssertEqual(model.chapterRowForwardControl, .nextChapterInSkimSlot)
        XCTAssertEqual(model.chapterRowBackwardControl, .skimDisabled)
    }

    func testAnArticleWithChaptersGetsTheSameChapterRowAsAPodcast() {
        let model = makeArticleModel(withChapters: true)
        XCTAssertTrue(model.canJumpToNextChapter, "precondition: the article has a chapter after this one")
        XCTAssertTrue(model.showsSkimRow, "an article with two chapters shows the chapter row, as a podcast does")
        XCTAssertEqual(model.chapterRowForwardControl, .nextChapterInSkimSlot)
        XCTAssertEqual(model.chapterRowBackwardControl, .skimDisabled)
        let podcast = makePodcastModel(withChapters: true)
        XCTAssertEqual(model.chapterRowForwardControl, podcast.chapterRowForwardControl)
        XCTAssertEqual(model.chapterRowBackwardControl, podcast.chapterRowBackwardControl)
    }

    /// The owner's text item: chapters ahead at 56%, 65% and 74%, playing at 47%, and no arrows (#3865). Each item
    /// kind with two or more chapters, at 0%, 47%, the last chapter past its start and 99%, never hides either arrow.
    func testNoItemWithTwoOrMoreChaptersHidesEitherChapterArrow() {
        func article(chapterCount: Int, atPercent percent: Int) -> Gate1AppModel {
            let model = makeArticleModel(withChapters: true)
            let length = model.selectedItem.text.count
            let starts = [0, 56, 65, 74].prefix(max(chapterCount, 0))
            model.selectedItem.chapters = starts.enumerated().map { index, start in
                let end = index + 1 < starts.count ? Array(starts)[index + 1] : 100
                return Chapter(id: "c\(index)", title: "Chapter \(index)", startChar: length * start / 100,
                               endChar: length * end / 100, percent: start)
            }
            model.snapshot.chapterTitle = nil // the position, not a stale title, says which chapter this is
            model.snapshot.currentTextStart = length * percent / 100
            return model
        }
        func podcast(atPercent percent: Int) -> Gate1AppModel {
            let model = makePodcastModel(withChapters: true)
            model.selectedItem.mediaChapters = [0, 56, 65, 74].enumerated().map { index, start in
                MediaTimelineChapter(id: "c\(index)", title: "Chapter \(index)", startMs: 36_000 * start,
                                     transcriptSegmentId: "segment-\(index)")
            }
            model.snapshot.currentMediaTimeMs = 36_000 * percent
            return model
        }
        for percent in [0, 47, 70, 99] {
            for (name, model) in [("article", article(chapterCount: 4, atPercent: percent)), ("podcast", podcast(atPercent: percent))] {
                XCTAssertTrue(model.showsSkimRow, "\(name) at \(percent)%: the row shows")
                XCTAssertNotEqual(model.chapterRowForwardControl, .hidden, "\(name) at \(percent)%: forward is never hidden")
                XCTAssertNotEqual(model.chapterRowBackwardControl, .hidden, "\(name) at \(percent)%: back is never hidden")
            }
        }
        // Forward is Next chapter wherever a chapter is ahead, and dimmed in the last chapter.
        XCTAssertEqual(article(chapterCount: 4, atPercent: 47).chapterRowForwardControl, .nextChapterInSkimSlot)
        XCTAssertEqual(article(chapterCount: 4, atPercent: 99).chapterRowForwardControl, .skimDisabled)
        // One chapter, or none, keeps the title-only row, as before.
        for count in [0, 1] {
            let model = article(chapterCount: count, atPercent: 47)
            XCTAssertFalse(model.showsSkimRow, "\(count) chapters: no row")
            XCTAssertEqual(model.chapterRowBackwardControl, .hidden)
            XCTAssertEqual(model.chapterRowForwardControl, .hidden)
        }
    }

    /// The transcript's own sections are not chapters the listener sees, so an episode with only those keeps the plain
    /// row (#3865).
    func testTranscriptSectionsAreNotChaptersForTheChapterRow() {
        let model = makePodcastModel(withChapters: true)
        model.selectedItem.mediaChapters = ["ch-transcript-0", "ch-transcript-1", "ch-transcript-2"].enumerated().map { index, id in
            MediaTimelineChapter(id: id, title: "Section \(index)", startMs: index * 1_000_000, transcriptSegmentId: "segment-\(index)")
        }
        XCTAssertFalse(model.showsSkimRow)
        XCTAssertEqual(model.chapterRowBackwardControl, .hidden)
    }

    /// #4773: an episode whose only media chapters are the transcript's own sections, with a Listening Map whose scenes
    /// the title and the Timeline name, counted zero chapters and lost both arrows. The owner's Substack episode
    /// (chapter "We could be <12 months away from AIs that can overthrow the government", 7%) had that shape.
    func testScenesCountWhenTheOnlyMediaChaptersAreTranscriptSections() {
        let model = makePodcastModel(withChapters: true)
        model.selectedItem.mediaChapters = ["ch-transcript-0", "ch-transcript-1"].enumerated().map { index, id in
            MediaTimelineChapter(id: id, title: "Section \(index)", startMs: index * 1_800_000, transcriptSegmentId: "segment-\(index)")
        }
        model.selectedItem.listeningMapScenes = [
            MediaTimelineChapter(id: "scene-0", title: "We could be <12 months away from AIs that can overthrow the government",
                                 startMs: 0, transcriptSegmentId: "segment-0"),
            MediaTimelineChapter(id: "scene-1", title: "Alignment", startMs: 1_800_000, transcriptSegmentId: "segment-1"),
        ]
        XCTAssertTrue(model.showsSkimRow, "two scenes are two chapters, as the Timeline lists them")
        XCTAssertNotEqual(model.chapterRowBackwardControl, .hidden)
        XCTAssertNotEqual(model.chapterRowForwardControl, .hidden)
    }

    func testTheLastChapterDimsForwardInsteadOfHidingIt() {
        let model = makePodcastModel(withChapters: true)
        model.snapshot.currentMediaTimeMs = 2_000_000
        XCTAssertFalse(model.canJumpToNextChapter, "precondition: nothing after the last chapter")
        XCTAssertEqual(model.chapterRowForwardControl, .skimDisabled)
    }

    /// The real chapter row, laid out: each control asked for makes the row a button (44-point minimum) wider, and a
    /// dimmed Skim takes the same room as a live one, so the title doesn't shift when the listener crosses a chapter.
    func testChapterRowDrawsEachControlOnlyWhenAsked() {
        func idealWidth(
            backward: NextChapterSummaryRule.ChapterRowControl, forward: NextChapterSummaryRule.ChapterRowControl
        ) -> CGFloat {
            let row = PlaybackChapterRowView(
                title: "Chapter 2", sourceTitle: "An episode", backward: backward, forward: forward,
                backwardSpeech: SkimDestinationSpeech.skim(.backward, to: .chapter(title: "Intro"), position: "12 minutes, 5 seconds"),
                forwardSpeech: SkimDestinationSpeech.skim(.forward, to: .chapter(title: "Chapter 3"), position: "36 minutes, 11 seconds"),
                showItem: {}, nextChapter: {}
            )
            return UIHostingController(rootView: row.fixedSize(horizontal: true, vertical: false))
                .sizeThatFits(in: CGSize(width: 2_000, height: 200)).width
        }
        let bare = idealWidth(backward: .hidden, forward: .hidden)
        let next = idealWidth(backward: .hidden, forward: .nextChapter)
        XCTAssertAtLeastPoints(next - bare, 44, "the Next chapter button added \(next - bare) points to the row")
        let skim = idealWidth(backward: .skim, forward: .skim)
        let dimmed = idealWidth(backward: .skimDisabled, forward: .skimDisabled)
        XCTAssertAtLeastPoints(skim - bare, 88, "the two Skim arrows added \(skim - bare) points to the row")
        XCTAssertEqual(dimmed, skim, accuracy: 0.5, "a dimmed Skim must keep its place")
        XCTAssertEqual(idealWidth(backward: .skim, forward: .nextChapter), skim, accuracy: 0.5,
                       "Next chapter takes Skim forward's slot, no wider")
        XCTAssertEqual(idealWidth(backward: .skimDisabled, forward: .nextChapterInSkimSlot), skim, accuracy: 0.5,
                       "Next chapter standing in for Skim keeps the slot's size too")
    }

    /// #2185: forward Skim that couldn't be pressed became Next chapter with a near-identical arrow, so a plain chapter
    /// jump passed for a Skim. Standing in for Skim, Next chapter has its own arrow and says why.
    func testNextChapterStandingInForSkimLooksAndReadsUnlikeSkim() {
        typealias Row = PlaybackChapterRowView
        XCTAssertNotEqual(Row.nextChapterInSkimSlotSymbol, Row.skimForwardSymbol)
        XCTAssertNotEqual(Row.nextChapterInSkimSlotSymbol, Row.nextChapterSymbol)
        XCTAssertFalse(Row.nextChapterInSkimSlotSymbol.hasPrefix("forward.end"), "not a variant of Skim's own arrow")
        XCTAssertNotNil(UIImage(systemName: Row.nextChapterInSkimSlotSymbol), "the symbol exists on this OS")
        // The row reads what the model gives it, and falls back to the action alone (#3986).
        let spoken = SkimDestinationSpeech.nextChapterInSkimSlot(reason: nil, title: "Alignment", position: "65 percent")
        let row = PlaybackChapterRowView(
            title: "Chapter 2", sourceTitle: "An episode", backward: .skim, forward: .nextChapterInSkimSlot,
            backwardSpeech: SkimDestinationSpeech.skim(.backward, to: .chapterStart, position: nil),
            forwardSpeech: spoken, showItem: {}, nextChapter: {})
        XCTAssertEqual(row.nextChapterWords, spoken)
        XCTAssertEqual(row.skimWords(backward: true), .init(label: "Skim back", value: "Start of this chapter"))
        XCTAssertEqual(row.skimWords(backward: false), spoken, "the forward arrow reads the forward words")
        let bare = PlaybackChapterRowView(
            title: "Chapter 2", sourceTitle: "An episode", backward: .skim, forward: .skim,
            backwardSpeech: nil, forwardSpeech: nil, showItem: {}, nextChapter: {})
        XCTAssertEqual(bare.skimWords(backward: false), .init(label: "Skim forward", value: ""))
        XCTAssertEqual(bare.skimWords(backward: true), .init(label: "Skim back", value: ""))
        XCTAssertEqual(bare.nextChapterWords, .init(label: "Next chapter", value: ""))
        // VoiceOver hears the action and the destination, never a reason that no longer applies (#3986).
        XCTAssertEqual(SkimDestinationSpeech.nextChapterInSkimSlot(reason: nil, title: "Alignment", position: "65 percent"),
                       .init(label: "Next chapter", value: "Alignment, 65 percent"))
        XCTAssertEqual(SkimDestinationSpeech.nextChapterInSkimSlot(reason: .suppliedSummaryMissing, title: "Alignment", position: nil).value,
                       SkimUnavailableReason.suppliedSummaryMissing.message, "a real reason still says why it isn't Skim")
    }

    /// #1933: at accessibility sizes the chapter title was one line between two 44-point buttons and showed a few
    /// characters, and it is the only place the title appears. The row now gives the title the full width, up to two
    /// lines, with the skim controls under it.
    func testChapterRowShowsMoreOfALongTitleAtAccessibilitySizes() {
        func fittedHeight(title: String, size: DynamicTypeSize) -> CGFloat {
            let row = PlaybackChapterRowView(
                title: title, sourceTitle: "An episode", backward: .skim, forward: .skim,
                backwardSpeech: SkimDestinationSpeech.skim(.backward, to: .chapter(title: "Intro"), position: "12 minutes, 5 seconds"),
                forwardSpeech: SkimDestinationSpeech.skim(.forward, to: .chapter(title: "Chapter 3"), position: "36 minutes, 11 seconds"),
                showItem: {}, nextChapter: {}
            )
            return UIHostingController(rootView: row.environment(\.dynamicTypeSize, size))
                .sizeThatFits(in: CGSize(width: 375 - 44, height: 2_000)).height
        }
        let long = "The long and winding road to a chapter title that does not fit on one line"
        let short = fittedHeight(title: "Intro", size: .accessibility5)
        XCTAssertAtLeastPoints(short, 88, "the skim controls sit under the title, not beside it")
        // A one-line row is a 44-point title, a 4-point gap and the 44-point control line: 92 points. Two reserved
        // title lines at AX5 are well over 44 points, so a long title wraps and a short one keeps the same room.
        XCTAssertAtLeastPoints(short, 92 + 30, "the title slot reserves a second line at AX5")
        XCTAssertEqual(fittedHeight(title: long, size: .accessibility5), short, accuracy: 1,
                       "a long and a short title take the same height (#357, #430)")
        XCTAssertEqual(fittedHeight(title: long, size: .large), 44, accuracy: 1,
                       "the default layout is still one 44-point row")
    }

    /// #357, #430: the dock never changes height while the listener scrubs or starts a source. At accessibility sizes
    /// the stacked row must take the same height with a short title, a long one, the waiting text, and no skim controls.
    func testChapterRowKeepsOneHeightAtAccessibilitySizes() {
        func fittedHeight(
            title: String, waitingText: String? = nil,
            backward: NextChapterSummaryRule.ChapterRowControl = .skim,
            forward: NextChapterSummaryRule.ChapterRowControl = .skim
        ) -> CGFloat {
            let row = PlaybackChapterRowView(
                title: title, sourceTitle: "An episode", backward: backward, forward: forward,
                backwardSpeech: SkimDestinationSpeech.skim(.backward, to: .chapter(title: "Intro"), position: "12 minutes, 5 seconds"),
                forwardSpeech: SkimDestinationSpeech.skim(.forward, to: .chapter(title: "Chapter 3"), position: "36 minutes, 11 seconds"), waitingText: waitingText,
                showItem: {}, nextChapter: {}
            )
            return UIHostingController(rootView: row.environment(\.dynamicTypeSize, .accessibility3))
                .sizeThatFits(in: CGSize(width: 375 - 44, height: 2_000)).height
        }
        let long = "The long and winding road to a chapter title that does not fit on one line"
        let reference = fittedHeight(title: long)
        XCTAssertEqual(fittedHeight(title: "Intro"), reference, accuracy: 1, "a short title keeps the two-line slot")
        XCTAssertEqual(fittedHeight(title: "Intro", waitingText: "Starting"), reference, accuracy: 1,
                       "the waiting text takes the title's slot")
        XCTAssertEqual(fittedHeight(title: "Intro", backward: .hidden, forward: .hidden), reference, accuracy: 1,
                       "the row keeps its control line when no control shows")
    }

    // MARK: - Assertions

    private func assertCompactDock(_ mounted: Mounted, phone: String, size: CGSize) async throws {
        let bar = try await waitForBar(in: mounted)
        let frame = bar.convert(bar.bounds, to: mounted.window)
        XCTAssertEqual(frame.height, Self.barHeight, accuracy: 0.5,
                       "\(phone): the playback bar must stay one touch target tall; it was \(frame.height) points")
        // Measure the dock's own top, not a guess from the bar. Until #5803 the test took the dock's top to be 106 pt
        // above the bar (the pane switch, the chapter row, a gap and the top padding). #5803 moved the switch to the
        // dock's bottom by design, so the bar is nearer the dock's top and `barTop - 106` overstated how high the dock
        // reached: the integration run at 80f2049 failed on an iPhone SE (#5987).
        // The bound is the old one restated for the dock's top: 0.4 of the screen plus 140, less those 106 points.
        // The build 32 fault put the bar's top near 130 on any phone.
        let top = try dockTop(in: mounted, phone: phone)
        let dockShare = (size.height - top) / size.height
        print("PlaybackDockLayout \(phone) \(Int(size.width))x\(Int(size.height)): dock top \(top), bar top \(frame.minY), bar height \(frame.height), dock share \(Int((dockShare * 100).rounded()))%")
        XCTAssertGreaterThan(top, size.height * 0.4 + 34,
                             "\(phone): the dock reaches too far up the screen; it starts at \(top) of \(size.height)")
        // A check that the measurement found the dock: the bar is inside it, under at most the chapter row and the
        // switch (the 106 points above it before #5803).
        XCTAssertGreaterThanOrEqual(frame.minY, top - 0.5, "\(phone): the bar is inside the dock")
        XCTAssertLessThanOrEqual(frame.minY - top, 106, "\(phone): the measured dock top is far above the bar")
        XCTAssertLessThanOrEqual(frame.maxY, size.height, "\(phone): the bar must stay on screen")
    }

    // MARK: - Models

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("dock-layout-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        return Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
    }

    private func makeArticleModel(withChapters: Bool = false) -> Gate1AppModel {
        let model = makeModel()
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        var article = ItemDetailState(id: "dock-article", title: "A long article", text: text)
        if withChapters {
            article.chapters = [
                Chapter(id: "a", title: "Opening", startChar: 0, endChar: text.count / 2, percent: 0),
                Chapter(id: "b", title: "Ending", startChar: text.count / 2, endChar: text.count, percent: 50),
            ]
        }
        model.selectedItem = article.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        if withChapters { snapshot.chapterTitle = "Opening" }
        model.snapshot = snapshot
        return model
    }

    private func makePodcastModel(withChapters: Bool = false) -> Gate1AppModel {
        let model = makeModel()
        var item = ItemDetailState(id: "dock-podcast", title: "An episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 3_600_000
        if withChapters {
            // The snapshot sits at 1,200,000 ms, so the next chapter starts at 1,800,000 ms.
            item.mediaChapters = [("chapter-0", 0), ("chapter-1", 1_800_000)].map {
                MediaTimelineChapter(id: $0.0, title: "Chapter \($0.0)", startMs: $0.1, transcriptSegmentId: "segment-\($0.0)")
            }
        }
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 1_200_000
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        return model
    }

    // MARK: - Mounting

    private func mount(_ model: Gate1AppModel, size: CGSize) throws -> Mounted {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(PlaybackScreen().environmentObject(model)))
        // Measure the screen itself, without the test device's own safe areas.
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(host: host, window: window, previousKeyWindow: previousKeyWindow)
    }

    private func waitForBar(in mounted: Mounted) async throws -> PlaybackBarAccessibilityView {
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            mounted.window.layoutIfNeeded()
            if let bar = Self.find(PlaybackBarAccessibilityView.self, in: mounted.window), bar.bounds.height > 0 {
                // Let SwiftUI finish any follow-up layout pass before measuring.
                try await Task.sleep(for: .milliseconds(100))
                mounted.window.layoutIfNeeded()
                return bar
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The mounted playback screen never laid out its playback bar")
        throw BarNotFound()
    }

    /// The dock's top in the window, read from the pane it sits under: the dock is the pane's bottom safe-area inset, so
    /// the pane's scroll view reserves exactly the dock's height at its bottom (`adjustedContentInset.bottom`). The
    /// pane is the widest, tallest scroll view that reserves room at its bottom. The first try read the `playback.controls`
    /// accessibility container, but a mounted screen in the test host exposes no accessibility tree (branch-t3 on
    /// 5160607), as the chapter-row tests below found too.
    private func dockTop(in mounted: Mounted, phone: String) throws -> CGFloat {
        let window = mounted.window
        var scrollViews: [UIScrollView] = []
        Self.collect(UIScrollView.self, in: window, into: &scrollViews)
        let described = scrollViews.map { view -> String in
            let frame = view.convert(view.bounds, to: window)
            return "\(type(of: view)) frame \(frame) inset \(view.adjustedContentInset) hidden \(view.isHidden)"
        }
        let pane = scrollViews
            .filter { !$0.isHidden && $0.window != nil && $0.adjustedContentInset.bottom > 40 }
            .filter { $0.convert($0.bounds, to: window).width >= window.bounds.width * 0.8 }
            .max { $0.convert($0.bounds, to: window).height < $1.convert($1.bounds, to: window).height }
        let found = try XCTUnwrap(pane, "\(phone): no pane scroll view reserves room for the dock; scroll views: \(described)")
        return found.convert(found.bounds, to: window).maxY - found.adjustedContentInset.bottom
    }

    private static func collect<T: UIView>(_ type: T.Type, in view: UIView, into found: inout [T]) {
        if let match = view as? T { found.append(match) }
        for child in view.subviews { collect(type, in: child, into: &found) }
    }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }

    private struct BarNotFound: Error {}

    @MainActor
    private struct Mounted {
        let host: UIHostingController<AnyView>
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
