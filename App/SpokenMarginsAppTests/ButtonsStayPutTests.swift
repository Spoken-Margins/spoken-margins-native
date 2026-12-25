import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// A button moves only when the listener moved it (#6479; the owner, 2026-12-18: "never, ever have a button shift
/// underneath someone's finger"). Each test mounts a bottom-pinned dock with a hint, status line or choice that arrives on
/// its own absent and present, and fails if any of the dock's controls moves. The recording screen's chip has its own
/// test (`RecordingStopMarginChipLayoutTests`). The player's end line keeps its room through `KeepsRoom`, as
/// `scripts/tests/test_playback_one_share.py` checks in the source; the first test here checks that `KeepsRoom` holds.
@MainActor
final class ButtonsStayPutTests: XCTestCase {
    private static let phone = CGSize(width: 393, height: 852)
    private static let small = CGSize(width: 320, height: 568)
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    // MARK: - KeepsRoom (the player's end line)

    func testKeepsRoomHoldsTheButtonAboveWhetherOrNotItsContentDraws() async throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            var frames: [CGRect] = []
            for showing in [false, true] {
                let view = VStack(spacing: 8) {
                    Button("Add a Margin") {}.accessibilityIdentifier("probe.add")
                    KeepsRoom {
                        Text("Mark complete · Export · Share")
                    } content: {
                        if showing { Text("Mark complete · Export · Share") }
                    }
                }
                frames.append(try await frame(of: "probe.add", in: view, size: size, window: Self.phone))
            }
            assertSame(frames, "Add a Margin", size)
        }
    }

    // MARK: - A notes folder page's Obsidian switch (#6356)

    /// The Test Desk on #6789: with a folder's page scrolled to its end, turning "Link notes for Obsidian" off moved the
    /// switch and everything above it down by about 39 points, because the picture under it was 124 points tall with
    /// links on and 84 with links off. The picture keeps one height, so the switch stays under the finger. (At
    /// accessibility sizes the pages leave the picture out.)
    func testTheObsidianSwitchStaysPutWhenItsPictureChanges() async throws {
        for size in [DynamicTypeSize.large, .xxxLarge] {
            var frames: [CGRect] = []
            for linked in [true, false] {
                // `frames` pins it to the window's bottom, as the page is when scrolled to its end.
                let view = VStack(spacing: 8) {
                    Toggle("Link notes for Obsidian", isOn: .constant(linked)).accessibilityIdentifier("probe.linkNotes")
                    ObsidianLinksPreview(linked: linked, people: false)
                }
                .padding()
                frames.append(try await frame(of: "probe.linkNotes", in: view, size: size, window: Self.phone))
            }
            assertSame(frames, "Link notes for Obsidian", size)
        }
    }

    // MARK: - Compact dock: the start's status

    func testCompactDockTransportAndAddAMarginStayWhenTheStartsStatusComesAndGoes() async throws {
        let ids = ["probe.back", "probe.play", "probe.forward", "probe.add"]
        // The waiting words and the short give-up words the dock draws (`miniPlayerStartSlotText`).
        let statuses: [String?] = [nil, "Preparing voice…", "Voice didn't start", "Audio didn't load"]
        for window in [Self.phone, Self.small] {
            for size in [DynamicTypeSize.large, .accessibility1, .accessibility5] {
                var perStatus: [[CGRect]] = []
                for status in statuses {
                    let dock = PlaybackCompactDock(
                        time: PlaybackCompactTime(text: "30:25 / 41:36", spoken: "30 minutes 25 seconds of 41 minutes 36 seconds",
                                                  fraction: 0.73, status: status),
                        openNow: {}
                    ) {
                        HStack(spacing: 24) {
                            Button {} label: { Image(systemName: "gobackward.15").frame(width: 44, height: 44) }
                                .accessibilityIdentifier("probe.back")
                            Button {} label: { Image(systemName: "play.fill").frame(width: 56, height: 56) }
                                .accessibilityIdentifier("probe.play")
                            Button {} label: { Image(systemName: "goforward.30").frame(width: 44, height: 44) }
                                .accessibilityIdentifier("probe.forward")
                        }
                    } marginRow: {
                        Button {} label: { Label("Add a Margin", systemImage: "mic.fill").frame(maxWidth: .infinity, minHeight: 52) }
                            .accessibilityIdentifier("probe.add")
                    }
                    perStatus.append(try await frames(of: ids, in: dock, size: size, window: window))
                }
                for (index, id) in ids.enumerated() {
                    assertSame(perStatus.map { $0[index] }, id, size, window)
                }
            }
        }
    }

    // MARK: - Item screen: the second choice

    func testItemScreenPlayStaysWhenTheSecondChoiceArrives() async throws {
        let friend = ItemListeningChoices.WaitingMargin(senderName: "Samantha", audioDurationMs: 95_000, transcript: "")
        // Preparing, then ready with nothing waiting, then a friend's Margins arriving: Play itself is the listener's.
        let states: [(ItemStartControls.Preparing?, ItemListeningChoices)] = [
            (.init(showsSpinner: true, description: "Preparing audio for this article…"),
             ItemListeningChoices(unheardFriendMargins: [], hasFinishedSession: false, hasContinuationSession: true, isPreparingAudio: true)),
            (nil, ItemListeningChoices(unheardFriendMargins: [], hasFinishedSession: false, hasContinuationSession: true, isPreparingAudio: false)),
            (nil, ItemListeningChoices(unheardFriendMargins: [friend, friend], hasFinishedSession: false,
                                       hasContinuationSession: true, isPreparingAudio: false)),
        ]
        // At the accessibility sizes only Play is pinned and the rest is in the scrolling content (#5110), so the
        // default size is the one where the second choice shares the dock with Play.
        for size in [DynamicTypeSize.large, .xxxLarge] {
            var frames: [CGRect] = []
            for (preparing, choices) in states {
                let controls = VStack(spacing: 8) {
                    ItemStartControls(
                        placement: .pinned, layout: ItemStartControlsLayout(accessibilityTextSize: size.isAccessibilitySize),
                        preparing: preparing, arrivalLine: nil, choices: choices, onMainButton: {}, onSecondChoice: {})
                }
                .padding(.horizontal, 18)
                frames.append(try await frame(of: "item.start.button", in: controls, size: size, window: Self.phone))
            }
            assertSame(frames, "Play", size)
        }
    }

    // MARK: - Live session dock: Resume's window and the clock's caption

    func testLiveSessionPaneSwitchStaysWhenResumesWindowClosesOrTheCaptionChanges() async throws {
        let ids = [LiveSessionPane.margins.identifier, "liveSession.dock"]
        for size in [DynamicTypeSize.large, .accessibility3] {
            // Ended: Resume offered, then its window closed. The listener's End is what took the row there.
            var ended: [[CGRect]] = []
            for until in [Date().addingTimeInterval(600), Date().addingTimeInterval(-1)] {
                ended.append(try await frames(of: ids, in: liveDock(isRunning: false, resumeUntil: until, caption: "Ended"),
                                              size: size, window: Self.phone))
            }
            // Running: the clock's caption there and not.
            var running: [[CGRect]] = []
            for caption in ["Meeting · session 1:06:40", nil] {
                running.append(try await frames(of: ids, in: liveDock(isRunning: true, resumeUntil: nil, caption: caption),
                                                size: size, window: Self.phone))
            }
            for (index, id) in ids.enumerated() {
                assertSame(ended.map { $0[index] }, "\(id) (Resume)", size)
                assertSame(running.map { $0[index] }, "\(id) (caption)", size)
            }
        }
    }

    private func liveDock(isRunning: Bool, resumeUntil: Date?, caption: String?) -> some View {
        LiveSessionDock(
            pane: .constant(.margins), marginCount: 2, isRunning: isRunning, resumeUntil: resumeUntil,
            clock: { _ in LiveSessionDockClock(main: "1:06:40", caption: caption, accessibility: "Session time 1:06:40") },
            end: {}, resume: {}, record: {}, write: {})
            .background(AppColors.listeningBackground)
    }

    // MARK: - Find the good parts: Manage a set that asks (#6345)

    /// The Manage sheet's bar for a set with decisions: Send answers and Done stay put when the answers finish loading in
    /// the background (audit 1 on b687538). Before, Send answers arrived on top and Done dropped into Remove's place.
    func testTheManageBarStaysPutWhenADecisionSetsAnswersLoad() async throws {
        let ids = ["goodParts.sendAnswers", "goodParts.done"]
        for window in [Self.phone, Self.small] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                var perState: [[CGRect]] = []
                for ready in [false, true] {
                    let bar = VStack(spacing: 10) {
                        GoodPartsManageBar(hasDecisions: true, asker: "Claude", answersReady: ready,
                                           sendAnswers: {}, close: {}, remove: {})
                    }
                    .padding(.horizontal, 20)
                    perState.append(try await frames(of: ids, in: bar, size: size, window: window))
                }
                for (index, id) in ids.enumerated() {
                    assertSame(perState.map { $0[index] }, id, size, window)
                }
            }
        }
    }

    // MARK: - Hear what changed (#6006)

    /// The run's card on Now: Next change and Play on stay put as the run hops from a change a Margin asked for to one none
    /// did, past "9 of 10" to "10 of 10", and Play the whole draft takes Next change's height when the run finishes on its
    /// own. Mounted at the bottom (a card that grew or shrank below the buttons moves them) and at the top, where Now pins
    /// it (one that grew or shrank above them moves them).
    func testTheChangesCardsButtonsStayPutAsTheRunHopsAndFinishes() async throws {
        let margin = Interjection(
            id: "m1", itemId: "d1", sessionId: "s", targetType: .item, targetId: "d1", createdAt: Date(), roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 10, anchorBefore: "", anchorAfter: "The canal"),
            audioPath: "m1.m4a", audioStatus: "ready", transcriptionStatus: "transcribed",
            transcript: "Do we need the whole history of the canal here, or only the part about the locks?",
            cleanedTranscript: nil, displayText: nil, status: "active")
        let changes = [DraftChange(kind: .rewritten, start: 100, end: 200, playStart: 80, playEnd: 200, askingMarginIds: ["m1"])]
            + (1...9).map { DraftChange(kind: .added, start: 400 * $0, end: 400 * $0 + 100, playStart: 400 * $0 - 20, playEnd: 400 * $0 + 100) }
        let plan = DraftChangesPlan(changes: changes, textLength: 2_000, earlierDraftId: "d1", earlierDraftNumber: 1,
                                    earlierMarginCount: 1, revisedMarginIds: ["m1"],
                                    askingMargins: ["m1": .init(margin: margin)])
        var run = try XCTUnwrap(DraftChangesRun(itemId: "d2", changes: changes))
        _ = run.start()
        var states = [run] // 1 of 10, asked
        _ = run.next()
        states.append(run) // 2 of 10, not asked
        while run.index < 9 { _ = run.next() }
        states.append(run) // 10 of 10
        _ = run.next()
        let finished = run
        XCTAssertTrue(finished.isFinished)
        for top in [false, true] {
            for window in [Self.phone, Self.small] {
                for size in [DynamicTypeSize.large, .accessibility1, .accessibility5] {
                    let ids = ["now.draftChanges.next", "now.draftChanges.playOn"]
                    var hopping: [[CGRect]] = []
                    for state in states {
                        hopping.append(try await frames(
                            of: ids, in: DraftChangesCardBody(active: ActiveDraftChanges(run: state, plan: plan)),
                            size: size, window: window, pinnedTop: top))
                    }
                    for (index, id) in ids.enumerated() { assertSame(hopping.map { $0[index] }, id, size, window) }
                    let whole = try await frames(
                        of: ["now.draftChanges.wholeDraft"], in: DraftChangesCardBody(active: ActiveDraftChanges(run: finished, plan: plan)),
                        size: size, window: window, pinnedTop: top)[0]
                    let topButton = hopping[0].min { $0.minY < $1.minY }!
                    XCTAssertEqual(whole.minY, topButton.minY, accuracy: 0.5,
                                   "Play the whole draft is not where Next change was (\(size), \(window), top: \(top))")
                }
            }
        }
    }

    // MARK: - A collection row: its stop line and why (#6467)

    /// A collection row's stop line and the AI's why can land after the row is drawn (stops go on once the items are in).
    /// The row's title and ▶ stay where they were with no lines, a stop line, or a stop line and a long why, at the default
    /// and the largest text sizes: the lines go under the top line (under the ▶ line at accessibility sizes).
    func testACollectionRowsTitleAndPlayStayWhenItsStopAndWhyLinesArrive() async throws {
        var item = LibraryItemRow(
            id: "row", title: "Soil Food Web Basics, and the long way round to a second line of title", status: "Ready",
            canDelete: true, hasContinuationSession: false, continuationProgressPercent: nil, isCompleted: false,
            mediaType: "article", hasNativeAudio: false, sourceTitle: "example.org")
        item.textCharacterCount = 35_000
        let stopLine = Text("4 stops · 1 heard before").font(.footnote)
        let why = CollectionEntryWhyRow(
            why: "Answers chapter 2: biology, not minerals, drives fertility, and pushes back on the piece before it.", by: "Claude")
        let footers: [AnyView?] = [nil, AnyView(stopLine), AnyView(VStack(alignment: .leading, spacing: 4) { stopLine; why })]
        let ids = ["library.row.row", "queue.start.row"]
        for size in [DynamicTypeSize.large, .accessibility5] {
            var perFooter: [[CGRect]] = []
            for footer in footers {
                let row = ExperienceLibraryCompactRow(
                    row: item, isLoadedItem: false, isPlayingNow: false, showsFinishedCheck: true, playbackSpeed: 1,
                    spokenNoteFolders: SpokenNoteFolderLedger(), onOpen: {}, onPlay: {}, onComplete: {}, onMarkUnfinished: {},
                    onMarkMarginsHeard: {}, onPrepareOffline: {}, onPlayNext: {}, onAddToQueue: {}, onAddToCollection: {},
                    onDelete: {}, place: LibraryRowPlace(visible: "2", spoken: "2 of 9")
                ).withFooter(footer)
                // Top-aligned in a scroll view, as the collection's list holds it: at AX5 the row and its lines are
                // taller than the window, which a plain pinned stack would centre and shift as a whole.
                perFooter.append(try await frames(of: ids, in: row, size: size, window: Self.phone, scrolls: true))
            }
            for (index, id) in ids.enumerated() { assertSame(perFooter.map { $0[index] }, id, size) }
        }
    }

    // MARK: - A link note's card (#6653 audit)

    /// Play reaching a quote link's note raises "Link note · about 31:05" for 30 s and takes it away. It floats over the top of
    /// Now (`floatingCard`), so the quote link card's Keep and More, and a Nearby Margins row under them, hold still whether
    /// the card is up or not. In the pinned slot it pushed them all down by its height and back up 30 s later.
    func testALinkNotesCardMovesNoButtonOnNowWhenPlayRaisesIt() async throws {
        let note = QuoteLinkNotes.Note(
            id: QuoteLinkNotes.arrivingId(2), number: 2, note: "The counterpoint", quote: nil, timeMs: 1_865_000, heard: false)
        let landing = try XCTUnwrap(QuoteLinkNotes.landing(note, itemId: "item-1"))
        let card = landing.card(noun: .episode)
        XCTAssertTrue(card.subject.floatsOverPane)
        let ids = ["probe.keep", "probe.more", "probe.goTo"]
        for window in [Self.phone, Self.small] {
            for size in [DynamicTypeSize.large, .accessibility1, .accessibility5] {
                var perState: [[CGRect]] = []
                for showing in [false, true] {
                    let now = VStack(spacing: 12) {
                        Text("Found it. About here.")
                        HStack {
                            Button("Keep") {}.accessibilityIdentifier("probe.keep")
                            Button("2 more link notes") {}.accessibilityIdentifier("probe.more")
                        }
                        Button("Go to 31:05") {}.accessibilityIdentifier("probe.goTo")
                    }
                    .frame(maxWidth: .infinity)
                    .floatingCard(maxHeight: 400) {
                        if showing {
                            PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, perform: { _ in })
                        }
                    }
                    perState.append(try await frames(of: ids, in: now, size: size, window: window, pinnedTop: true))
                }
                for (index, id) in ids.enumerated() { assertSame(perState.map { $0[index] }, id, size, window) }
            }
        }
    }

    /// #6505: at the largest size Keep broke as "Kee / p" beside the eyebrow. Keep and ✕ share one top row, Keep on one line.
    func testTheQuoteLinkCardsKeepAndDismissShareOneTopRowAtTheLargestSize() async throws {
        let fragment = "episode=https%3A%2F%2Fa.example%2Fep.mp3&at=23:10&note=The+turn&by=Claude"
        guard case .success(let link) = QuoteLink.parse(fragment: fragment) else { return XCTFail("parse refused") }
        let state = QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 1_390_000))
        for window in [Self.phone, Self.small] {
            let card = QuoteLinkCard(state: state, keep: {}, dismiss: {})
            let found = try await frames(of: ["quoteLink.keep", "quoteLink.dismiss"], in: card, size: .accessibility5,
                                         window: window, pinnedTop: true)
            XCTAssertEqual(found[0].midY, found[1].midY, accuracy: 1, "Keep and ✕ are not on one row (\(window))")
            XCTAssertGreaterThan(found[0].width, found[0].height, "Keep broke in two (\(window))")
        }
    }

    // MARK: - Mounting

    private struct ControlsMissing: Error {}

    // MARK: - A podcast transcript's gutter marks (#6804)

    /// A one-line row is as tall with marks as without, so a friend's mark arriving never moves a strip under a finger.
    func testTranscriptRowsKeepTheirPlaceWhenGutterMarksArrive() async throws {
        let marks: [[PlaybackLivePassage.Diamond]] = [
            [],
            [.init(id: "f", origin: .shared)],
            [.init(id: "o", origin: .own), .init(id: "f", origin: .shared)],
            // Five, past what a sentence collapses to: the gutter itself must never size the row.
            (0..<5).map { .init(id: "m\($0)", origin: .shared) },
        ]
        for size in [DynamicTypeSize.large, .accessibility5] {
            var first: [CGRect] = [], second: [CGRect] = []
            for diamonds in marks {
                let found = try await frames(
                    of: ["playback.now.passage.sentence.0", "playback.now.passage.sentence.10"],
                    in: TranscriptRowsProbe(diamonds: diamonds), size: size, window: Self.phone, pinnedTop: true)
                first.append(found[0])
                second.append(found[1])
            }
            assertSame(first, "first sentence", size)
            assertSame(second, "next sentence", size)
        }
    }

    private func assertSame(_ frames: [CGRect], _ name: String, _ size: DynamicTypeSize, _ window: CGSize = ButtonsStayPutTests.phone,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let first = frames.first else { return }
        for other in frames.dropFirst() {
            XCTAssertEqual(first.minY, other.minY, accuracy: 0.5, "\(name) moved from \(first) to \(other) (\(size), \(window))",
                           file: file, line: line)
            XCTAssertEqual(first.minX, other.minX, accuracy: 0.5, "\(name) moved from \(first) to \(other) (\(size), \(window))",
                           file: file, line: line)
        }
    }

    private func frame(of id: String, in view: some View, size: DynamicTypeSize, window: CGSize) async throws -> CGRect {
        try await frames(of: [id], in: view, size: size, window: window)[0]
    }

    /// Mounts `view` pinned to the bottom of a window, as a dock is (or to the top, as Now's pinned cards are), and reads the
    /// controls' frames once they hold still.
    /// With `scrolls`, `view` sits at the top of a vertical scroll view, as a list row does, so content taller than the
    /// window runs on below it instead of being centred.
    private func frames(of ids: [String], in view: some View, size: DynamicTypeSize, window size2: CGSize,
                        pinnedTop: Bool = false, scrolls: Bool = false) async throws -> [CGRect] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size2)
        let root: AnyView = scrolls
            ? AnyView(ScrollView(.vertical) { view.frame(maxWidth: .infinity, alignment: .top) }
                .environment(\.dynamicTypeSize, size))
            : AnyView(VStack(spacing: 0) {
                if !pinnedTop { Spacer(minLength: 0) }
                view
                if pinnedTop { Spacer(minLength: 0) }
            }
            .environment(\.dynamicTypeSize, size))
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { mounted.close() }
        var last: [CGRect] = []
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            window.layoutIfNeeded()
            let nodes = mounted.nodes()
            let found = ids.compactMap { id in nodes.first { $0.identifier == id }.map { window.convert($0.frame, from: nil) } }
            guard found.count == ids.count else { return false }
            steady = found == last ? steady + 1 : 0
            last = found
            return steady >= 2
        }
        XCTAssertEqual(last.count, ids.count, "never found all of \(ids) on screen (\(size), \(size2))")
        guard last.count == ids.count else { throw ControlsMissing() }
        return last
    }
}

private struct TranscriptRowsProbe: View {
    let diamonds: [PlaybackLivePassage.Diamond]
    @AccessibilityFocusState private var focus: Int?

    var body: some View {
        VStack(spacing: 10) {
            row(start: 0, diamonds: diamonds)
            row(start: 10, diamonds: [])
        }
        .padding(.horizontal, 22)
    }

    private func row(start: Int, diamonds: [PlaybackLivePassage.Diamond]) -> some View {
        NowSceneRow(
            sentence: .init(start: start, end: start + 6, text: "Today.", isCurrent: false, diamonds: diamonds),
            fragments: PlaybackLivePassage.SourceIndex(TimelineSourceContent(text: "Today."))
                .fragments(for: .init(start: 0, end: 6, text: "Today.", isCurrent: false, diamonds: [])),
            isLit: false, focus: $focus, isTappable: true, hint: "", onTap: { _ in })
    }
}
