import SessionKit
import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Mount the actual view: pure passage tests cannot catch missing SwiftUI lifecycle hooks.
@MainActor
final class PlaybackLivePassageViewTests: XCTestCase {
    private let text = "First sentence. Current sentence. Last sentence."

    func testPassageRendersWhenTheSourceIsEligibleBeforeMounting() async throws {
        let model = makeModel(target: .itemTextTTS)
        let mounted = try mount(model)
        defer { mounted.close() }
        try await waitForAppearance(mounted)

        let height = try await waitForHeight(mounted) { $0 > 130 }
        XCTAssertGreaterThan(height, 130, "The actual sentence rows must appear from the initially empty view state")

        model.selectedItem = ItemDetailState(id: "passage-view", title: "Article", text: "One sentence.")
            .includingTimelineSource(nil)
        model.snapshot.currentTextStart = 0
        let shorterHeight = try await waitForHeight(mounted) { $0 > 30 && $0 < 125 }
        XCTAssertGreaterThan(shorterHeight, 30)
        XCTAssertLessThan(shorterHeight, 125, "Changing the retained source must rebuild the mounted passage")
    }

    func testPassageAppearsAsTheMountedSourceBecomesEligibleAndStaysWhileAMarginOrSummaryPlaysOnTheItem() async throws {
        let model = makeModel(target: .summaryTurnTTS)
        let mounted = try mount(model)
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        XCTAssertEqual(mounted.height, 1, accuracy: 0.5, "A generated summary must not display the source passage before the source has played")

        model.snapshot.targetType = TargetType.itemTextTTS.rawValue
        let visibleHeight = try await waitForHeight(mounted) { $0 > 130 }
        XCTAssertGreaterThan(visibleHeight, 130, "The same mounted view must react when source playback arrives")

        // A summary on this item: the scene stays with its last sentence lit, so a long list never loses the listener's place (#4453).
        model.snapshot.targetType = TargetType.summaryTurnTTS.rawValue
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(mounted.height, 130)

        // Another item playing hides it, as before.
        model.snapshot.itemId = "another-item"
        let hiddenHeight = try await waitForHeight(mounted) { $0 < 2 }
        XCTAssertEqual(hiddenHeight, 1, accuracy: 0.5)

        model.snapshot.itemId = model.selectedItem.id
        model.snapshot.targetType = TargetType.itemTextTTS.rawValue
        let restoredHeight = try await waitForHeight(mounted) { $0 > 130 }
        XCTAssertGreaterThan(restoredHeight, 130, "Hiding the passage must not detach its next update hook")
    }

    /// #6800 (Test Desk at dd0d7eb): a podcast's transcript opened while its words aren't playing (paused after a
    /// relaunch, or another item playing) drew no sentences, only its top row. Its scene is drawn once moved, and only a
    /// playing offset moved it. Both the lined-up words and an untimed block are readable on open.
    func testAPodcastTranscriptOpenedWhileItsWordsArentPlayingShowsItsSentences() async throws {
        for kind in [PodcastTranscriptFollow.Kind.spotChecked, .untimed] {
            let model = makeModel(target: .transcriptBackedMedia)
            model.snapshot.itemId = "another-item" // nothing of this episode plays: no source offset
            let mounted = try mount(model, podcastKind: kind)
            defer { mounted.close() }
            try await waitForAppearance(mounted)
            let height = try await waitForHeight(mounted) { $0 > 130 }
            XCTAssertGreaterThan(height, 130, "\(kind): the transcript's sentences must show when it is opened to read")
        }
    }

    /// #6800 (Test Desk at dd0d7eb): while the episode PLAYED, its opened transcript drew no sentences. A podcast's
    /// Listening Map chapters are placeholders (a publisher's chapters are saved as characters 0-1, 1-2, …), so the
    /// transcript split by them put a late sentence in the last chapter's one-character scene (one letter drawn). The playing case, with the
    /// map's placeholder chapters as `PublisherChaptersPersister` saves them.
    func testAPlayingPodcastTranscriptWithPublisherChaptersShowsItsSentences() async throws {
        let model = makeModel(target: .transcriptBackedMedia)
        model.selectedItem.chapters = (0..<3).map {
            Chapter(id: "ch-publisher-podcast_namespace-00\($0 + 1)", title: "Part \($0 + 1)", startChar: $0, endChar: $0 + 1, percent: $0 * 30)
        }
        model.snapshot.status = .playing
        model.snapshot.currentTextStart = "First sentence. Current sentence. ".count // the last sentence, past every placeholder
        let mounted = try mount(model, podcastKind: .spotChecked)
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        // Before the fix the scene held one letter (one short row); all three sentences show now, as for an article.
        let height = try await waitForHeight(mounted) { $0 > 130 }
        XCTAssertGreaterThan(height, 130, "the transcript's sentences must show in the opened transcript")
    }

    /// #6800 desk, rounds 2 and 3: a transcript with times opened at "End of this scene" (paused near a scene's end,
    /// back through the mini player). Its scene was built twice, whole and then split by chapters once the times were
    /// read, and the scroll made in the whole transcript ended past the end of the smaller scene. Now the scene waits
    /// for the times and is built once. The test holds the times back with a gate it controls: without the fix the
    /// whole transcript is built while the gate is shut, every time.
    func testAPodcastTranscriptIsBuiltOnceItsChaptersAreKnownAndOpensAtItsLitSentence() async throws {
        let sentences = (0..<2_000).map { "Sentence number \($0) of the transcript." }
        let text = sentences.joined(separator: " ")
        var starts: [Int] = []
        var cursor = 0
        for sentence in sentences { starts.append(cursor); cursor += sentence.count + 1 }
        let model = makeModel(target: .transcriptBackedMedia, text: text)
        model.selectedItem.mediaChapters = [
            MediaTimelineChapter(id: "one", title: "One", startMs: 0, transcriptSegmentId: ""),
            MediaTimelineChapter(id: "two", title: "Two", startMs: 1_000_000, transcriptSegmentId: ""),
        ]
        let lit = starts[995] // paused five sentences before the first chapter's end
        model.snapshot.currentTextStart = lit
        let segmentStarts = PodcastTranscriptFollow.SegmentStarts(characters: starts, milliseconds: starts.indices.map { $0 * 1_000 })
        let release = Appearance(), asked = Appearance(), arrived = Appearance()
        let controller = NowSceneController()
        NowSceneRowCounter.reset()
        let mounted = try mount(model, inScrollView: true, controller: controller, podcastKind: .spotChecked, podcastStarts: { _ in
            // The times arrive after the open has drawn, as a store read finishing: a gate the test opens.
            asked.value = true
            while !release.value { try? await Task.sleep(for: .milliseconds(20)) }
            arrived.value = true
            return segmentStarts
        })
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        await poll { asked.value }
        XCTAssertTrue(asked.value, "the passage asks for the transcript's times")
        XCTAssertNil(controller.state, "no scene is built before its chapters are known")
        XCTAssertTrue(NowSceneRowCounter.sentences.isEmpty, "no row is drawn before its chapters are known")
        release.value = true
        await poll { arrived.value && NowSceneRowCounter.sentences.contains(lit) }
        XCTAssertNotNil(controller.state, "the scene is built once the times arrive")
        XCTAssertTrue(NowSceneRowCounter.sentences.contains(lit),
                      "the lit sentence's row is drawn (rows drawn at \(NowSceneRowCounter.sentences.min() ?? -1) to \(NowSceneRowCounter.sentences.max() ?? -1))")
        XCTAssertLessThan(NowSceneRowCounter.sentences.max() ?? Int.max, starts[1_000],
                          "only the first chapter's scene is drawn, built once and split as it stays")
    }

    /// #4453: a scene of 9,000 sentences (a 1.1 MB book with no chapters) draws only the rows near the screen, and a
    /// tick that stays in the same sentence draws none. Structural and not timed: it counts row bodies.
    func testALongSceneRealizesFewRowsAndASameSentenceTickDrawsNone() async throws {
        let text = (1...9_000).map { "This is sentence number \($0) of a very long book." }.joined(separator: " ")
        let model = makeModel(target: .itemTextTTS, text: text)
        let middle = (text as NSString).range(of: "sentence number 4500 ").location
        model.snapshot.currentTextStart = middle
        NowSceneRowCounter.reset()
        let mounted = try mount(model, inScrollView: true)
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        try await Task.sleep(for: .seconds(2))
        let realizedIDs = NowSceneRowCounter.sentences
        let realized = realizedIDs.count
        XCTAssertGreaterThan(realized, 0, "The rows near the lit sentence are drawn")
        // Distinct sentences, not body runs: a publish elsewhere that redraws the visible rows once more is not a row
        // realized. Counting bodies read 106 and 123 in the 11-18 batch run, with nothing in this view changed.
        // The limit is a fraction of the scene, not a count picked from one quiet run (#4664): the hosted main-t3 runs
        // read 145 and 151 distinct rows of 9,000, because LazyVStack realizes a lead-in beyond the visible rows, and
        // how far it reads ahead varies with load. What this test guards is a list that is not lazy at all (9,000 rows)
        // or that realizes the rows it scrolls past (thousands), so the limit sits at 5%, three times the highest
        // reading so far and twenty times below either failure. The message carries the span so the next reading
        // shows where the rows were.
        let limit = 9_000 / 20
        XCTAssertLessThan(
            realized, limit,
            "Fewer than \(limit) of 9,000 rows are realized (\(realized) were, at text offsets \(realizedIDs.min() ?? -1) to \(realizedIDs.max() ?? -1); the lit one is at \(middle))"
        )
        let drawn = NowSceneRowCounter.bodies

        // The same sentence, a few Characters on: nothing is drawn again.
        model.snapshot.currentTextStart = middle + 3
        // fixed-sleep ok: the claim is that this tick draws no row, and no signal marks a row that is never drawn; the
        // update path is one published change and one main-actor hop, which 600 ms covers many times over.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(NowSceneRowCounter.bodies, drawn, "A tick that keeps the same sentence draws no row")
    }

    // MARK: Table and figure cards (#4588)

    /// A table and a figure with a picture each stand in the scene before the sentence that holds their caption, in the
    /// order of the text, and are drawn there. An article has no document and so no cards.
    func testAPDFsPicturesAreDrawnBeforeTheirCaptionsAndAnArticleDrawsNone() async throws {
        let itemID = "passage-clips-\(UUID().uuidString)"
        let parts: [(id: String, role: StructuredDocument.Role, text: String)] = [
            ("a", .body, "Intro sentence one. Intro sentence two."),
            ("t", .table, "a 1 2\nb 3 4"),
            ("b", .body, "Table 1. Results by arm. More body here."),
            ("fig", .figureText, "axis"),
            ("c", .body, "Figure 2. Accuracy by model. Last sentence here."),
        ]
        var text = ""
        var segments: [StructuredDocument.Segment] = []
        for part in parts {
            if !text.isEmpty { text += "\n\n" }
            segments.append(.init(id: part.id, role: part.role, range: .init(start: text.count, length: part.text.count)))
            text += part.text
        }
        let floats: [StructuredDocument.Float] = [
            .init(id: "t1", kind: .table, label: nil, pageIndex: 0, bounds: .init(x: 0.1, y: 0.5, width: 0.6, height: 0.2),
                  captionSegmentId: nil, textSegmentId: "t"),
            .init(id: "f1", kind: .figure, label: nil, pageIndex: 0, bounds: .init(x: 0.1, y: 0.2, width: 0.6, height: 0.2),
                  captionSegmentId: nil, textSegmentId: "fig"),
        ]
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: text, segments: segments, markers: [], floats: floats)

        let model = makeModel(target: .itemTextTTS, text: text)
        model.selectedItem = ItemDetailState(id: itemID, title: "Paper", text: text).includingTimelineSource(document)
        model.snapshot.itemId = itemID
        model.snapshot.currentTextStart = 0
        let store = Gate1AppModel.pdfClipStore(support: try model.applicationSupportDirectory())
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 100)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        }
        try store.replaceClips(["t1": picture, "f1": picture], forItem: itemID, document: document)
        addTeardownBlock { try? store.removeClips(forItem: itemID) }

        NowClipCardCounter.reset()
        let controller = NowSceneController()
        let mounted = try mount(model, inScrollView: true, controller: controller)
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        // Wait on the condition, with a deadline that is only a ceiling.
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline, Set(NowClipCardCounter.floatIds) != ["t1", "f1"] {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(Set(NowClipCardCounter.floatIds), ["t1", "f1"], "both pictures are drawn in the scene")
        let shape = (controller.state?.shownItems ?? []).map { item -> String in
            switch item {
            case .sentence(let sentence): sentence.text
            case .clip(let floatId, _): "card \(floatId)"
            case .margin(let item, _): "margin \(item.marginId)"
            }
        }
        let table = try XCTUnwrap(shape.firstIndex(of: "card t1"))
        let figure = try XCTUnwrap(shape.firstIndex(of: "card f1"))
        XCTAssertEqual(shape[table + 1], "Table 1.", "the table's card stands before the sentence that holds its caption")
        XCTAssertEqual(shape[figure + 1], "Figure 2.", "the figure's card stands before its caption's sentence")
        XCTAssertLessThan(table, figure, "cards stand in the order of the text")

        mounted.close()
        // An article has no document: the scene is its sentences and nothing else.
        let articleModel = makeModel(target: .itemTextTTS)
        NowClipCardCounter.reset()
        let articleController = NowSceneController()
        let article = try mount(articleModel, inScrollView: true, controller: articleController)
        defer { article.close() }
        try await waitForAppearance(article)
        let articleDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < articleDeadline, (articleController.state?.shownItems.count ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse((articleController.state?.shownItems ?? []).isEmpty, "the article's sentences are in the scene")
        XCTAssertTrue((articleController.state?.shownItems ?? []).allSatisfy { $0.sentence != nil }, "and no card among them")
        // Counted by item: the paper's cards can still redraw once after `close()` when their picture decode lands
        // late, and the global count read 2 in full runs while the article drew none (#4921).
        XCTAssertEqual(NowClipCardCounter.bodies(forItem: articleModel.selectedItem.id), 0, "an article draws no card")
    }

    // MARK: Play from here (#5936, #6744)

    /// "Play from here, earlier" on a sentence, through the handler the strip and the VoiceOver action call, with a real
    /// engine session behind the model: the source moves to the sentence's start and following comes back on. While a
    /// Margin is being written the same action is refused and changes nothing.
    func testPlayFromHereMovesTheSourceToTheSentenceAndFollowsAndIsRefusedWhileWriting() async throws {
        let defaults = UserDefaults.standard
        let termsVersion = defaults.object(forKey: SpokenMarginsTerms.acceptanceVersionKey)
        let termsDate = defaults.object(forKey: SpokenMarginsTerms.acceptanceDateKey)
        defer {
            for (key, value) in [(SpokenMarginsTerms.acceptanceVersionKey, termsVersion), (SpokenMarginsTerms.acceptanceDateKey, termsDate)] {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        // Accepted before the model exists, which reads it at creation, or the first read-aloud waits for a choice.
        SpokenMarginsTerms.recordAcceptance()
        let root = FileManager.default.temporaryDirectory.appending(path: "play-from-here-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appending(path: "library.sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: databaseURL)
        model.resetAndSeed()
        defer { model.pause() }
        let store = try SQLiteSessionStore(path: databaseURL.path)
        let sentence = { (number: Int) in String(format: "Sentence %02d is one small thing to hear. ", number) }
        let text = (0..<12).map(sentence).joined()
        try store.saveItem(Item(id: "jump-article", title: "Jump article", mediaType: "text", text: text,
            externalReference: "local", status: "ready"))
        model.startItem(id: "jump-article")
        XCTAssertEqual(model.snapshot.targetType, TargetType.itemTextTTS.rawValue, "read aloud on the device")
        let playingStart = sentence(0).count * 8
        model.seekText(toCharOffset: playingStart)
        model.pause()
        XCTAssertEqual(model.snapshot.currentTextStart, playingStart)

        let controller = NowSceneController()
        let mounted = try mount(model, inScrollView: true, controller: controller)
        defer { mounted.close() }
        try await waitForAppearance(mounted)
        try await pollUntil { controller.state?.litSentenceID == playingStart }
        let state = try XCTUnwrap(controller.state)
        // As the view finds it (`PlaybackLivePassageView.jumpPivot`).
        let pivot = try XCTUnwrap(NowSceneJump.pivot(playingSentenceStart: state.playingSentenceID,
                                                     shownSceneStart: state.shownScene.sentences.first?.start,
                                                     shownIsPlaying: !state.isReadingAnotherScene), "Now lights the playing sentence")
        XCTAssertEqual(pivot, playingStart)
        // The listener scrolls up to read: following goes off, as it does before a jump back.
        controller.listenerScrolled()
        XCTAssertEqual(controller.state?.follow.isFollowing, false)

        // Refused while a Margin is written: no seek, following as it was.
        model.beginWrittenMargin()
        XCTAssertNotNil(model.writtenMarginDraft, "a written Margin is open")
        let earlier = sentence(0).count * 3
        XCTAssertFalse(NowSentenceJumpAction.perform(toSentence: earlier, pivot: pivot, model: model, scene: controller, margins: []))
        XCTAssertEqual(model.snapshot.currentTextStart, playingStart, "a refused jump leaves the source where it was")
        XCTAssertEqual(controller.state?.follow.isFollowing, false, "and following as it was")
        model.cancelWrittenMargin()
        XCTAssertNil(model.writtenMarginDraft)

        // Play from here, earlier.
        XCTAssertEqual(NowSceneJump.direction(rowStart: earlier, playingSentenceStart: pivot), .behind,
                       "the row's mark is the rewind mark")
        XCTAssertTrue(NowSentenceJumpAction.perform(toSentence: earlier, pivot: pivot, model: model, scene: controller, margins: []))
        XCTAssertEqual(model.snapshot.currentTextStart, earlier, "the engine's source moved to the sentence's start")
        XCTAssertEqual(model.snapshot.status, .paused, "a jump keeps the play state")
        XCTAssertEqual(controller.state?.follow.isFollowing, true, "following is on again")
        try await pollUntil { controller.state?.litSentenceID == earlier }
        XCTAssertEqual(controller.state?.litSentenceID, earlier, "the tapped sentence is lit")

        // On the playing sentence itself the action does nothing.
        XCTAssertFalse(NowSentenceJumpAction.perform(toSentence: earlier, pivot: earlier, model: model, scene: controller, margins: []))
    }

    private func makeModel(target: TargetType, text: String? = nil) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("passage-view-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        // No bootstrap, source playback, or database reset: only the view's published inputs.
        model.selectedItem = ItemDetailState(id: "passage-view", title: "Article", text: text ?? self.text)
            .includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = target.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = "First sentence. ".count
        model.snapshot = snapshot
        return model
    }

    private func mount(_ model: Gate1AppModel, inScrollView: Bool = false, controller suppliedController: NowSceneController? = nil,
                       podcastKind: PodcastTranscriptFollow.Kind? = nil,
                       podcastStarts: (@MainActor (String) async -> PodcastTranscriptFollow.SegmentStarts?)? = nil) throws -> MountedPassage {
        // Made here, not as a default argument: a default argument is evaluated outside the main actor, and the
        // controller's initializer is main-actor isolated (the hosted app build failed on it).
        let controller = suppliedController ?? NowSceneController()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let appeared = Appearance()
        // The one-point sibling proves the host appeared even when the passage has no children.
        let root = VStack(spacing: 0) {
            // As on the Now tab: the reader wraps the page scroll view, whose proxy the passage scrolls with.
            ScrollViewReader { proxy in
                let passage = PlaybackLivePassageView(scene: controller, proxy: proxy, openReader: { _ in XCTFail("Mounting must not open the reader") },
                                                      podcastKind: podcastKind, podcastStartsSource: podcastStarts)
                if inScrollView {
                    // The passage in a page scroll view, which is what makes its rows lazy.
                    ScrollView { passage }.frame(height: 700)
                } else {
                    passage
                }
            }
            Color.clear.frame(height: 1).onAppear { appeared.value = true }
        }.environmentObject(model)
        let host = UIHostingController(rootView: AnyView(root))
        // Measure the passage itself, without the test phone's status-bar safe area.
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedPassage(host: host, window: window, previousKeyWindow: previousKeyWindow, appeared: appeared)
    }

    private func waitForAppearance(_ mounted: MountedPassage) async throws {
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            if mounted.appeared.value { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The test's real SwiftUI host did not appear")
    }

    private func waitForHeight(_ mounted: MountedPassage, matching predicate: (CGFloat) -> Bool) async throws -> CGFloat {
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            let height = mounted.height
            if predicate(height) { return height }
            try await Task.sleep(for: .milliseconds(20))
        }
        return mounted.height
    }

    @MainActor
    private final class Appearance { var value = false }

    /// Waits for `condition`, with a deadline that is only a ceiling.
    private func poll(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline, !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @MainActor
    private struct MountedPassage {
        let host: UIHostingController<AnyView>
        let window: UIWindow
        let previousKeyWindow: UIWindow?
        let appeared: Appearance

        var height: CGFloat {
            host.view.layoutIfNeeded()
            return host.sizeThatFits(in: CGSize(width: 360, height: 1200)).height
        }

        func close() {
            // Tear the SwiftUI graph down, not only the window: a hidden host kept alive by this value still runs its
            // views' tasks, so a card whose picture decoded late redrew into the next case's counts (#4921).
            host.rootView = AnyView(EmptyView())
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
