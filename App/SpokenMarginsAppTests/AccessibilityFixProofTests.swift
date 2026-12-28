import Darwin
import SessionKit
import SessionKitPersistence
import SQLite3
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Proves the 2026-10-18 accessibility fixes on the mounted views, so the unattended lane can close them instead of
/// an agent-driven Test Desk journey. Each test fails on the code before its fix:
///
/// - #1916 (PR #1999): hand-built screen titles carry the header trait.
/// - #1919 (PR #2003): the catalog's in-progress and Retry controls name the show.
/// - #1922 (PR #2005): Increase Contrast strengthens the border; Differentiate Without Color adds the chip's glyph.
/// - #1934 (PR #2016): the Add Source picker is one column and the Paste button stacks at accessibility sizes, and
///   a catalog row's Follow control sits under the title instead of beside it.
/// - #1936 (PR #2017): a Following inbox title wraps fully at accessibility sizes.
/// - #1937 (PR #2018): the Library row's play circle grows with the text.
/// - #1969 (PR #2013): a Library this build can't open says so, never "Your Library is ready".
/// - #2900: the Margins pane's unselected filter chips and a Margin's play button take a tap over 44 × 44 pt.
/// - #3723: the share review's Cancel preparation button stacks under its progress line at accessibility sizes.
/// - #3724: the Supertonic download notice keeps Open Voices and Not Now on screen at accessibility5.
/// - #3726: the stop mark in a pending play button's spinner grows with the text size, to a limit.
/// - #5754 (with #5876): the Add sheet's paste-or-type bar stays one row, and every tile scrolls clear of it on an SE.
/// - #5695: the first-run pick screen hides the Library behind it from accessibility, and a root sheet stays readable.
///
/// SwiftUI builds its accessibility tree only when an assistive client is running, and an app-hosted test has none:
/// an earlier mounted test found the tree empty (PlaybackDockLayoutTests, #1666) and UIKit's own traits missing
/// (#428). The class turns on accessibility automation, as AccessibilitySnapshot does, before mounting anything, and
/// every tree test first checks the tree is there, so an empty tree fails with that reason rather than a wrong one.
@MainActor
final class AccessibilityFixProofTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    // MARK: - #1916 screen titles are headings

    func testAddSourceAndTermsTitlesAreHeadings() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        for (title, view) in [
            ("Add to Library", AnyView(ExperienceAddSourceFlow(initialRoute: .importFromFiles).environmentObject(model))),
            ("Spoken Margins Terms of Use", AnyView(SpokenMarginsTermsView(allowsAcceptance: false).environmentObject(model))),
        ] {
            let mounted = try mount(view)
            defer { mounted.close() }
            let node = try await mounted.waitForNode(title) { $0.label == title }
            XCTAssertTrue(node.traits.contains(.header), "\(title) is not a heading; traits \(node.traits.rawValue)")
        }
    }

    // MARK: - #1919 catalog controls name the show

    /// The drawer's one show row (#6005): + and Listen.
    private static func showRow(_ entry: SourceCatalogEntry, followState: CatalogDrawerFollowState?) -> CatalogGuidedRow {
        CatalogGuidedRow(
            id: entry.id, title: entry.title, detail: entry.author, artworkURL: nil, state: nil, isWaiting: false,
            canListen: true, followState: followState, canFollow: true) {}
    }

    func testCatalogRowInProgressAndRetryControlsNameTheShow() async throws {
        let entry = Self.catalogEntry(title: "The Daily Example")
        let following = try mount(AnyView(Self.showRow(entry, followState: .following)))
        let spinner = try await following.waitForNode("the Following spinner") { $0.label == "Following The Daily Example" }
        XCTAssertNotNil(spinner)
        following.close()

        let failed = try mount(AnyView(Self.showRow(entry, followState: .failed("Couldn’t reach the feed"))))
        defer { failed.close() }
        let retry = try await failed.waitForNode("the Retry button") {
            $0.identifier == "catalog.follow.\(entry.id)" || $0.label?.hasPrefix("Retry") == true
        }
        XCTAssertEqual(retry.label, "Retry following The Daily Example")
    }

    // MARK: - #1922 Increase Contrast and Differentiate Without Color

    func testIncreaseContrastStrengthensTheBorderInBothAppearances() {
        let border = UIColor(AppColors.border)
        for (style, expected) in [(UIUserInterfaceStyle.light, AppSemanticColorRGB.borderIncreased.light),
                                  (.dark, AppSemanticColorRGB.borderIncreased.dark)] {
            let normal = border.resolvedColor(with: UITraitCollection { traits in
                traits.userInterfaceStyle = style
                traits.accessibilityContrast = .normal
            })
            let increased = border.resolvedColor(with: UITraitCollection { traits in
                traits.userInterfaceStyle = style
                traits.accessibilityContrast = .high
            })
            let (red, green, blue) = Self.rgb(increased)
            let plain = Self.rgb(normal)
            XCTAssertFalse(plain.0 == red && plain.1 == green && plain.2 == blue,
                           "\(style.rawValue): Increase Contrast left the border unchanged")
            XCTAssertEqual(red, expected.red, accuracy: 0.01)
            XCTAssertEqual(green, expected.green, accuracy: 0.01)
            XCTAssertEqual(blue, expected.blue, accuracy: 0.01)
        }
    }

    func testDifferentiateWithoutColorAddsAGlyphToTheActiveChipOnly() {
        func width(active: Bool, differentiate: Bool) -> CGFloat {
            UIHostingController(rootView: ExperienceFilterChip(isActive: active) { Text("All") }
                .environment(\._accessibilityDifferentiateWithoutColor, differentiate))
                .sizeThatFits(in: CGSize(width: 400, height: 200)).width
        }
        XCTAssertGreaterThan(width(active: true, differentiate: true), width(active: true, differentiate: false) + 8,
                             "The active chip shows its state by colour alone under Differentiate Without Color")
        XCTAssertEqual(width(active: false, differentiate: true), width(active: false, differentiate: false), accuracy: 0.5,
                       "An inactive chip gains nothing")
    }

    // MARK: - #1934 Add Source picker, Paste bar and catalog rows at accessibility sizes

    func testAddSourcePickerIsOneColumnAtAccessibilitySizesAndTwoByDefault() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        for (size, stacked) in [(DynamicTypeSize.large, false), (.accessibility3, true)] {
            let mounted = try mount(AnyView(ExperienceAddSourceFlow(initialRoute: .importFromFiles).environmentObject(model)),
                                    textSize: size)
            defer { mounted.close() }
            // The first two tiles since the Link or Podcast and Paste Text tiles became the bar (#5876).
            let files = try await mounted.waitForNode("the Import from Files tile") {
                $0.identifier == "addSource.route.importFromFiles" || $0.label?.hasPrefix("Import from Files,") == true
            }
            let folder = try await mounted.waitForNode("the Quick Folder tile") {
                $0.identifier == "addSource.route.quickFolder" || $0.label?.hasPrefix("Quick Folder,") == true
            }
            if stacked {
                XCTAssertEqual(folder.frame.minX, files.frame.minX, accuracy: 1, "\(size): the tiles are not one column")
                XCTAssertGreaterThanOrEqual(folder.frame.minY, files.frame.maxY - 1, "\(size): Quick Folder is not under Import from Files")
            } else {
                XCTAssertGreaterThanOrEqual(folder.frame.minX, files.frame.maxX - 1, "\(size): the tiles are not side by side")
            }
        }
    }

    /// The Add sheet's paste-or-type bar (#5754, #5876) stays one row on an SE at every text size: it is capped at
    /// accessibility2, so Paste sits beside the field instead of stacking under it (about 160 pt of an SE's screen).
    func testThePasteBarStaysOneRowOnAnSEAtAccessibilitySizes() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let width: CGFloat = 375
        for size in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
            let mounted = try mount(AnyView(PasteAndGoBar(onAdded: {}).environmentObject(model)), textSize: size,
                                    width: width, height: 667)
            defer { mounted.close() }
            let field = try await mounted.waitForNode("the link field") {
                $0.identifier == "sourceLink.url.field" || $0.label == "Link to add"
            }
            // The system draws PasteButton's control and its "Paste" label; SwiftUI's label and identifier don't reach it.
            let paste = try await mounted.waitForNode("the Paste button") {
                $0.identifier == "addSource.pasteAndGo.button" || $0.label == "Paste"
            }
            XCTAssertGreaterThanOrEqual(paste.frame.minX, field.frame.maxX - 1, "\(size): Paste is not beside the field")
            XCTAssertLessThan(paste.frame.minY, field.frame.maxY, "\(size): Paste sits under the field, not in its row")
            XCTAssertLessThan(paste.frame.height, 80, "\(size): Paste grew to \(paste.frame.height) pt; the cap is gone")
        }
    }

    /// The whole Add sheet on an SE (#5754): at accessibility sizes the bar stays one row in the real sheet, the first tile
    /// starts above it, and scrolled to the end the last tile, Spoken Note, stops above the field instead of under the bar.
    /// 647 pt is an SE's 667 less the status bar, which the large sheet leaves.
    func testTheAddSheetKeepsEveryTileClearOfTheBarOnAnSE() async throws {
        for size in [DynamicTypeSize.accessibility3, .accessibility5] {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            let mounted = try mount(
                AnyView(ExperienceAddSourceFlow(initialRoute: .importFromFiles, onSearchPodcasts: {}).environmentObject(model)),
                textSize: size, width: 375, height: 647)
            defer { mounted.close() }
            let first = try await mounted.waitForNode("the Find a Podcast tile") {
                $0.identifier == "addSource.route.findPodcast" || $0.label?.hasPrefix("Find a Podcast,") == true
            }
            let field = try await mounted.waitForNode("the link field") {
                $0.identifier == "sourceLink.url.field" || $0.label == "Link to add"
            }
            let paste = try await mounted.waitForNode("the Paste button") {
                $0.identifier == "addSource.pasteAndGo.button" || $0.label == "Paste"
            }
            XCTAssertGreaterThanOrEqual(paste.frame.minX, field.frame.maxX - 1, "\(size): Paste is not beside the field")
            XCTAssertLessThan(paste.frame.minY, field.frame.maxY, "\(size): Paste sits under the field, not in its row")
            XCTAssertLessThan(paste.frame.height, 80, "\(size): Paste grew to \(paste.frame.height) pt; the cap is gone")
            XCTAssertLessThanOrEqual(first.frame.maxY, field.frame.minY,
                                     "\(size): the first tile, ending at \(first.frame.maxY), runs under the bar's field at \(field.frame.minY)")

            // Scroll to the end the way a listener's drag does: to the end of the content as it is now, again until the
            // content stops growing and the last tile holds still, so a list that grows as it lays out is followed.
            let scroll = try XCTUnwrap(largestVerticalScrollView(in: mounted.window), "\(size): no scroll view in the sheet")
            let isNote: (AccessibilityNode) -> Bool = {
                $0.identifier == "addSource.route.spokenNote" || $0.label?.hasPrefix("Spoken Note,") == true
            }
            var note = try await mounted.waitForNode("the Spoken Note tile", isNote)
            var steady = 0
            let pollDeadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < pollDeadline, steady < 3 {
                let end = max(-scroll.adjustedContentInset.top,
                              scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
                let moved = abs(scroll.contentOffset.y - end) > 0.5
                if moved { scroll.contentOffset.y = end }
                try await Task.sleep(for: .milliseconds(50))
                let now = try XCTUnwrap(mounted.nodes().first(where: isNote), "\(size): Spoken Note left the tree")
                steady = !moved && abs(now.frame.maxY - note.frame.maxY) < 0.5 ? steady + 1 : 0
                note = now
            }
            XCTAssertEqual(steady, 3, "\(size): the sheet never came to rest at the end of its tiles")
            let fieldAtEnd = try XCTUnwrap(mounted.nodes().first {
                $0.identifier == "sourceLink.url.field" || $0.label == "Link to add"
            }, "\(size): the link field left the tree at the end")
            XCTAssertLessThanOrEqual(note.frame.maxY, fieldAtEnd.frame.minY - 8,
                                     "\(size): scrolled to the end, Spoken Note ends at \(note.frame.maxY), under the bar's field "
                                     + "at \(fieldAtEnd.frame.minY); content \(scroll.contentSize.height), "
                                     + "bottom inset \(scroll.adjustedContentInset.bottom), offset \(scroll.contentOffset.y)")
        }
    }

    // MARK: - #3723 share-review button rows stack at accessibility sizes

    /// The Library's Live row: a session that can be resumed shows its line and a Resume button. Side by side by default,
    /// the button sits under the line at accessibility sizes, so the title keeps the whole row's width (#3723 item 1).
    func testTheLiveRowsResumeButtonSitsUnderItsLineAtAccessibilitySizes() async throws {
        let now = Date()
        let ended = LiveSessionFileWorker.Summary(
            id: "live-ax5", title: "Quarterly planning review with the whole product group", kind: .meeting, isQuick: false,
            isRunning: false, startedAt: now.addingTimeInterval(-3_600), endedAt: now.addingTimeInterval(-60), marginCount: 2,
            resumableUntil: now.addingTimeInterval(600))
        for (size, stacked) in [(DynamicTypeSize.large, false), (.accessibility5, true)] {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            let mounted = try mount(AnyView(LiveSessionLiveRows(board: LiveSessionBoard(rows: [ended])).environmentObject(model)),
                                    textSize: size)
            defer { mounted.close() }
            let line = try await mounted.waitForNode("the Live row's line") {
                $0.identifier == "library.liveRow.live-ax5" || $0.label?.contains("Quarterly planning review") == true
            }
            let resume = try await mounted.waitForNode("the Resume button") {
                $0.identifier == "library.liveRow.resume.live-ax5" || $0.label == "Resume"
            }
            if stacked {
                XCTAssertGreaterThanOrEqual(resume.frame.minY, line.frame.maxY - 1, "\(size): Resume is beside the line, not under it")
            } else {
                XCTAssertGreaterThanOrEqual(resume.frame.minX, line.frame.maxX - 1, "\(size): Resume is not beside the line")
            }
        }
    }

    // MARK: - #3724 the Supertonic download notice keeps its buttons on screen

    /// At accessibility5 the notice's words are taller than the screen. Squeezed into one stack, SwiftUI would cut the
    /// text short to keep the buttons in view; now the words keep their full height inside a ScrollView and the buttons
    /// stay pinned on screen. At the default size the words and buttons sit together, as before.
    func testSupertonicNoticeKeepsFullTextAndOnScreenButtonsAtTheLargestTextSize() async throws {
        let screenHeight: CGFloat = 844  // the height `mount` gives its window
        for size in [DynamicTypeSize.large, .accessibility5] {
            let mounted = try mount(AnyView(SupertonicDownloadNoticeCard(openVoices: {}, notNow: {})), textSize: size)
            defer { mounted.close() }
            let open = try await mounted.waitForNode("the Open Voices button") {
                $0.identifier == "supertonicNotice.openVoices" || $0.label == "Open Voices"
            }
            let notNow = try await mounted.waitForNode("the Not Now button") {
                $0.identifier == "supertonicNotice.notNow" || $0.label == "Not Now"
            }
            let sentence = try await mounted.waitForNode("the download sentence") {
                $0.label?.hasPrefix("James and Lily use the Supertonic voice") == true
            }
            let callout = try await mounted.waitForNode("the backup-voice line") {
                $0.label?.hasPrefix("Until then, the app") == true
            }
            for (name, button) in [("Open Voices", open), ("Not Now", notNow)] {
                XCTAssertGreaterThanOrEqual(button.frame.minY, 0, "\(size): \(name) starts above the screen")
                XCTAssertLessThanOrEqual(button.frame.maxY, screenHeight + 0.5,
                                         "\(size): \(name) ends at y \(button.frame.maxY), below the screen's \(screenHeight)")
            }
            XCTAssertLessThanOrEqual(open.frame.maxY, notNow.frame.minY + 1, "\(size): Not Now is not under Open Voices")
            if size == .accessibility5 {
                // Full-height words, not words cut short to fit: the two paragraphs alone are taller than the screen.
                XCTAssertGreaterThan(sentence.frame.height + callout.frame.height, screenHeight,
                                     "\(size): the words were squeezed to fit instead of scrolling")
            }
        }
    }

    func testCatalogRowFollowControlSitsUnderTheTitleAtAccessibilitySizes() async throws {
        let entry = Self.catalogEntry(title: "The Daily Example")
        for (size, stacked) in [(DynamicTypeSize.large, false), (.accessibility3, true)] {
            let mounted = try mount(AnyView(Self.showRow(entry, followState: nil)), textSize: size)
            defer { mounted.close() }
            let title = try await mounted.waitForNode("the show title") { $0.label == entry.title }
            let follow = try await mounted.waitForNode("the Follow button") {
                $0.identifier == "catalog.follow.\(entry.id)" || $0.label == "Follow \(entry.title)"
            }
            if stacked {
                XCTAssertGreaterThanOrEqual(follow.frame.minY, title.frame.maxY - 1, "\(size): Follow is beside the title, not under it")
            } else {
                XCTAssertGreaterThanOrEqual(follow.frame.minX, title.frame.maxX - 1, "\(size): Follow is not beside the title")
            }
        }
    }

    // MARK: - #3726 the pending-start stop mark scales with text, to a limit

    func testThePendingStartStopMarkGrowsWithTextAndStopsAtOnePointSixTimesItsSize() {
        func height(_ size: DynamicTypeSize, base: CGFloat) -> CGFloat {
            UIHostingController(rootView: StartPendingStopMark(baseSize: base).environment(\.dynamicTypeSize, size))
                .sizeThatFits(in: CGSize(width: 400, height: 400)).height
        }
        for base: CGFloat in [9, 12] {
            let atDefault = height(.large, base: base)
            let atLargest = height(.accessibility5, base: base)
            XCTAssertGreaterThan(atLargest, atDefault + 1, "base \(base): the mark ignores the text size (\(atDefault) to \(atLargest) pt)")
            // The limit is 1.6 times the base size; allow a point for the glyph's own rounding.
            XCTAssertLessThanOrEqual(atLargest, atDefault * 1.6 + 1,
                                     "base \(base): the mark outgrew its spinner (\(atDefault) to \(atLargest) pt)")
        }
    }

    // MARK: - #1936 Following inbox titles wrap

    /// Before the fix the title stopped at two lines at every size, so a long title and a two-line one made rows of
    /// the same height. At accessibility sizes the row now grows with the title; at the default size it still doesn't.
    func testFollowingInboxTitleWrapsFullyOnlyAtAccessibilitySizes() throws {
        let twoLines = "A title that wraps onto a second line"
        let long = Array(repeating: "a very long episode title that keeps going", count: 8).joined(separator: " ")
        let accessible = [twoLines, long].map { inboxRowHeight(title: $0, textSize: .accessibility3) }
        XCTAssertGreaterThan(accessible[1], accessible[0] + 100,
                             "At accessibility sizes the long title was cut: \(accessible[1]) vs \(accessible[0]) pt")
        let standard = [twoLines, long].map { inboxRowHeight(title: $0, textSize: .large) }
        XCTAssertEqual(standard[1], standard[0], accuracy: 30, "At the default size the row should keep its two-line cap (#884)")
    }

    private func inboxRowHeight(title: String, textSize: DynamicTypeSize) -> CGFloat {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.quickAccess.followingPool = []
        model.libraryItems = []
        model.feedSubscriptions = []
        model.followedSourceEntries = [FeedEntry(id: "episode", subscriptionId: "show", canonicalURL: "https://example.com/e/1",
                                                 title: title, publishedAt: Date(timeIntervalSince1970: 50))]
        guard let candidate = model.quickAddCandidates.first(where: { $0.id == "followed-source:episode" }) else {
            XCTFail("The followed entry is not an inbox candidate")
            return 0
        }
        let row = SourceInboxRow(candidate: candidate, artwork: FollowingArtworkCache())
            .environmentObject(model)
            .environment(\.dynamicTypeSize, textSize)
        return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 390, height: 4_000)).height
    }

    // MARK: - #1937 Library row play button

    func testLibraryPlayCircleGrowsWithTheText() {
        func size(_ textSize: DynamicTypeSize) -> CGSize {
            UIHostingController(rootView: LibraryRowPlayLabel(isReadyOffline: true, isPreparing: false)
                .environment(\.dynamicTypeSize, textSize))
                .sizeThatFits(in: CGSize(width: 400, height: 400))
        }
        let standard = size(.large)
        let largest = size(.accessibility5)
        XCTAssertEqual(standard.height, TapTarget.minimum, accuracy: 0.5, "The default circle keeps its 44 pt hit area")
        XCTAssertGreaterThan(largest.height, standard.height + 10, "At the largest size the circle stayed \(largest.height) pt")
        XCTAssertLessThanOrEqual(largest.height, 80.5, "The circle grows at most to twice its size")
    }

    // MARK: - #2900 Margins pane tap targets

    func testMarginsFilterChipsAndPlayButtonTakeAFullTapTarget() async throws {
        let tray = try mount(AnyView(PlaybackMarginsFilterView(selection: .constant(.all))))
        defer { tray.close() }
        // "Mine" and "Shared" are the unselected chips, drawn with a clear background: the audit found only their text.
        for filter in ["mine", "shared"] {
            let chip = try await tray.waitForNode("the \(filter) chip") { $0.identifier == "playback.margins.filter.\(filter)" }
            XCTAssertGreaterThanOrEqual(chip.frame.height, TapTarget.minimum - 0.5, "The \(filter) chip is \(chip.frame.height) pt tall")
            XCTAssertGreaterThanOrEqual(chip.frame.width, TapTarget.minimum - 0.5, "The \(filter) chip is \(chip.frame.width) pt wide")
        }

        let row = try mount(AnyView(PlaybackMarginRowView(title: "A Margin", detail: "00:01", isShared: false, identifier: "margins.row.x",
                                                          showDetails: {}, play: {})))
        defer { row.close() }
        let play = try await row.waitForNode("the play button") { $0.identifier == "margins.row.x.play" }
        XCTAssertGreaterThanOrEqual(play.frame.height, TapTarget.minimum - 0.5, "Play is \(play.frame.height) pt tall")
        XCTAssertGreaterThanOrEqual(play.frame.width, TapTarget.minimum - 0.5, "Play is \(play.frame.width) pt wide")
    }

    // MARK: - #5773 the filter fills its line

    func testMarginsFilterChipsShareTheWholeLineEqually() async throws {
        // The Margins tab's layout: 22 pt side margins on a 390 pt screen, the count under the filter.
        let tray = try mount(AnyView(VStack(alignment: .leading, spacing: 8) {
            MarginsFilterControls(filter: .constant(.all), count: "1 Margin", showsAutoplay: false)
        }.padding(.horizontal, 22)))
        defer { tray.close() }
        var widths: [CGFloat] = []
        for filter in ["all", "mine", "shared"] {
            let chip = try await tray.waitForNode("the \(filter) chip") { $0.identifier == "playback.margins.filter.\(filter)" }
            widths.append(chip.frame.width)
        }
        // At its ideal width the selected chip was only as wide as "✓ All" and the others as wide as their words (#5773).
        // Filling 346 pt, each of three chips gets over 100 pt, the same for each.
        for (filter, width) in zip(["all", "mine", "shared"], widths) {
            XCTAssertGreaterThan(width, 100, "The \(filter) chip is \(width) pt wide; the filter no longer fills its line")
        }
        XCTAssertLessThan((widths.max() ?? 0) - (widths.min() ?? 0), 1, "The chips are not the same width: \(widths)")
    }

    // MARK: - #1969 a Library this build can't open

    func testALibraryThisBuildCannotOpenShowsTheSafeNoteNotTheEmptyState() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "a11y-future-schema-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let databaseURL = root.appending(path: "library.sqlite")
        do {
            let store = try SQLiteSessionStore(path: databaseURL.path)
            try store.saveItem(Item(id: "item-future", title: "Do Not Delete", mediaType: "text", text: "Keep this.",
                                    externalReference: nil, status: "ready"))
        }
        try Self.setSchemaVersion(99, at: databaseURL)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: databaseURL)
        model.bootstrapLibraryIfNeeded()
        XCTAssertNotNil(model.libraryAccessError, "precondition: the future schema must not open")

        let mounted = try mount(AnyView(ExperienceLibraryScreen(addSourceRoute: .constant(nil), scrollMemory: .constant(FollowingScrollMemory()), openCollection: .constant(nil)).environmentObject(model)))
        defer { mounted.close() }
        let title = try await mounted.waitForNode("the cannot-open title") { $0.label == LibraryAccessNote.title }
        XCTAssertTrue(title.traits.contains(.header))
        let nodes = mounted.nodes()
        XCTAssertTrue(nodes.contains { $0.identifier == "library.cannotOpen.retry" || $0.label == "Try again" },
                      "No Try again button: saw \(nodes.compactMap(\.label).prefix(30))")
        XCTAssertFalse(nodes.contains { $0.label == "Your Library is ready" }, "The happy empty state is showing")
        XCTAssertEqual(SQLiteSessionStore.schemaVersion(atPath: databaseURL.path), 99, "The Library was touched")
    }

    // MARK: - #5695 the pick screen is what VoiceOver reads first

    /// While "What do you want to hear first?" is up, the four choices and Skip are in the tree and the Library under it
    /// is not; after Skip the Library is back. Fails on the code before #5695, where the Library stayed in the tree.
    func testFirstRunPickHidesTheLibraryBehindItFromAccessibility() async throws {
        let (guide, root) = try Self.firstRunPickRoot(presentsSheetFromLibrary: false)
        guide.presentPick()
        let mounted = try mount(root)
        defer { mounted.close() }

        // #6008: the pictures come first; the four doors are on the screen after Just listen.
        for path in FirstRunPath.allCases {
            let node = try await mounted.waitForNode("the \(path.rawValue) picture") { $0.identifier == "firstRun.picture.\(path.rawValue)" }
            XCTAssertEqual(node.label, path.title)
        }
        guide.pickStep = .hear(nil)
        for tile in FirstRunGuide.Tile.allCases {
            let node = try await mounted.waitForNode("the \(tile.rawValue) tile") { $0.identifier == "firstRun.tile.\(tile.rawValue)" }
            XCTAssertTrue(node.traits.contains(.button), "\(tile.rawValue) is not a button")
            let named = [false, true].map { FirstRunTileWords.accessibilityLabel(tile, needsInternet: $0) }
            XCTAssertTrue(named.contains(node.label ?? ""), "\(tile.rawValue) reads \(node.label ?? "nothing")")
        }
        _ = try await mounted.waitForNode("Skip") { $0.identifier == "firstRun.skip" }
        _ = try await mounted.waitForNode("the pick's heading") { $0.label == "What do you want to hear first?" }
        let behind = mounted.nodes().filter {
            $0.identifier == Self.libraryProbe || $0.identifier == Self.libraryTabProbe || $0.label == "Settings"
        }
        XCTAssertTrue(behind.isEmpty, "The Library behind the pick screen is still in the accessibility tree: "
                      + "\(behind.map { "\($0.label ?? "")[\($0.identifier ?? "")]" })")

        guide.skip()
        _ = try await mounted.waitForNode("the Library after Skip") { $0.identifier == Self.libraryProbe }
    }

    /// A sheet presented from inside the hidden Library (the packet-failure sheet is one) stays readable over the pick.
    func testFirstRunPickLeavesASheetFromTheLibraryReadable() async throws {
        let (guide, root) = try Self.firstRunPickRoot(presentsSheetFromLibrary: true)
        guide.presentPick()
        let mounted = try mount(root)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the sheet presented from the Library") { $0.identifier == Self.sheetProbe }
    }

    private static let libraryProbe = "probe5695.library"
    private static let sheetProbe = "probe5695.sheet"
    private static let libraryTabProbe = "probe5695.libraryTab"

    private static func firstRunPickRoot(presentsSheetFromLibrary: Bool) throws -> (FirstRunGuideModel, AnyView) {
        let name = "AccessibilityFixProofTests-5695-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let guide = FirstRunGuideModel(defaults: defaults)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
        // The real Library sits in `ExperienceRootTabs`: a `.sidebarAdaptable` TabView, which UIKit hosts in its own tab
        // controller, with a NavigationStack in each tab. A plain SwiftUI stack here let the first fix pass this test
        // while the app's tree still listed the Library and its tab bar (the Test Desk's proof on #5695, 2026-12-18).
        let library = TabView {
            NavigationStack {
                VStack {
                    Button("Library row") {}.accessibilityIdentifier(libraryProbe)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: .constant(presentsSheetFromLibrary)) {
                    Button("Sheet row") {}.accessibilityIdentifier(sheetProbe)
                }
            }
            .tabItem { Label("Library", systemImage: "books.vertical").accessibilityIdentifier(libraryTabProbe) }
            NavigationStack { Text("Settings") }
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .tabViewStyle(.sidebarAdaptable)
        let root = library
            .firstRunPick(model: model)
            .environmentObject(guide)
            .environmentObject(model)
            .environmentObject(drawer)
        return (guide, AnyView(root))
    }

    // MARK: - Helpers

    private static func catalogEntry(title: String) -> SourceCatalogEntry {
        SourceCatalogEntry(id: "daily-example", kind: .podcastFeed, contentKind: .podcast, title: title, author: "Example Radio",
                           feedURL: "https://example.com/feed.xml", subjects: ["News"], provenanceIds: [])
    }

    private static func rgb(_ color: UIColor) -> (Double, Double, Double) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (Double(red), Double(green), Double(blue))
    }

    private static func setSchemaVersion(_ version: Int, at databaseURL: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(databaseURL.path, &database) == SQLITE_OK else { throw NSError(domain: "AccessibilityFixProofTests", code: 1) }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "UPDATE metadata SET value = '\(version)' WHERE key = 'schema_version';", nil, nil, nil) == SQLITE_OK
        else { throw NSError(domain: "AccessibilityFixProofTests", code: 2) }
    }

    private func mount(
        _ view: AnyView, textSize: DynamicTypeSize = .large, width: CGFloat = 390, height: CGFloat = 844
    ) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(view.environment(\.dynamicTypeSize, textSize)))
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func largestVerticalScrollView(in view: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.bounds.height > 200 { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

/// The size checks compare a drawn size to a whole number of points. SwiftUI lays text out in binary floating point, so a
/// button drawn exactly 44 pt can measure 43.999999999999986 on one iOS and 44 on another (#3984). A measured size meets a
/// minimum when it is short of it by no more than `tolerance`, a thousandth of a point: far below one screen pixel, far
/// above the rounding. A button 0.01 pt short, or any real shortfall, still fails.
enum PointSizeCheck {
    static let tolerance: CGFloat = 0.001

    static func meets(_ measured: CGFloat, atLeast minimum: CGFloat) -> Bool {
        measured >= minimum - tolerance
    }
}

func XCTAssertAtLeastPoints(
    _ measured: CGFloat, _ minimum: CGFloat, _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertTrue(PointSizeCheck.meets(measured, atLeast: minimum),
                  message().isEmpty ? "\(measured) pt is under \(minimum) pt" : message(), file: file, line: line)
}

/// Turns on the accessibility automation flag an assistive client would set, so UIKit loads its accessibility
/// bundles and SwiftUI vends its tree in-process. Test-only and simulator-only; the app never calls it.
enum AccessibilityAutomation {
    private typealias Getter = @convention(c) () -> Int32
    private typealias Setter = @convention(c) (Int32) -> Void

    private static let handle: UnsafeMutableRawPointer? = {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        return dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW) ?? dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
    }()

    /// Returns the previous value, or nil when the library or its functions are missing.
    static func enable() -> Int32? {
        guard let handle, let getter = dlsym(handle, "_AXSAutomationEnabled") else { return nil }
        let previous = unsafeBitCast(getter, to: Getter.self)()
        set(1)
        return previous
    }

    static func set(_ value: Int32) {
        guard let handle, let setter = dlsym(handle, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(setter, to: Setter.self)(value)
    }
}

@MainActor
struct AccessibilityNode {
    let label: String?
    let identifier: String?
    let traits: UIAccessibilityTraits
    let frame: CGRect
    /// What Voice Control matches a spoken name against (#4312).
    let inputLabels: [String]
}

@MainActor
struct MountedTree {
    let window: UIWindow
    let previousKeyWindow: UIWindow?

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previousKeyWindow?.makeKeyAndVisible()
    }

    /// Every labelled or identified node: views, and the elements SwiftUI vends, which are not always views. A subtree
    /// marked `accessibilityElementsHidden` is skipped, as VoiceOver skips it (#5695: the hidden tab controller).
    func nodes() -> [AccessibilityNode] {
        window.layoutIfNeeded()
        var found: [AccessibilityNode] = []
        var visited = Set<ObjectIdentifier>()
        Self.collect(window, into: &found, visited: &visited)
        return found
    }

    /// Waits up to five seconds for a node. When none appears, the failure says whether the tree was empty, which
    /// means accessibility never turned on rather than the fix being missing.
    func waitForNode(_ description: String, file: StaticString = #filePath, line: UInt = #line,
                     _ matches: (AccessibilityNode) -> Bool) async throws -> AccessibilityNode {
        var seen: [AccessibilityNode] = []
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            seen = nodes()
            if let node = seen.first(where: matches) { return node }
            try await Task.sleep(for: .milliseconds(50))
        }
        let labelled = seen.filter { $0.label?.isEmpty == false }
        let reason = labelled.isEmpty
            ? "the accessibility tree was empty, so accessibility automation did not turn on"
            : "saw \(labelled.prefix(30).map { "\($0.label ?? "")[\($0.identifier ?? "")]" })"
        XCTFail("Never found \(description): \(reason)", file: file, line: line)
        throw NodeNotFound()
    }

    private struct NodeNotFound: Error {}

    /// Activates the first node `matches` picks, as a VoiceOver double tap does. False when none matched or the element
    /// refused the activation.
    func activate(_ matches: (AccessibilityNode) -> Bool) -> Bool {
        window.layoutIfNeeded()
        var visited = Set<ObjectIdentifier>()
        guard let element = Self.firstElement(in: window, matching: matches, visited: &visited) else { return false }
        return element.accessibilityActivate()
    }

    /// Presses the first node `matches` picks the way a finger's tap ends: the control under the node's centre gets
    /// touchUpInside. A SwiftUI toolbar (bar) button refuses `accessibilityActivate()` in a hosted test, so tests of a
    /// toolbar button press it this way (#4688, #5660). This is the listener's finger tap, which fires the same control
    /// action. False when no node matched or no control sits under its centre.
    func tap(_ matches: (AccessibilityNode) -> Bool) -> Bool {
        guard let node = nodes().first(where: matches) else { return false }
        var view = window.hitTest(window.convert(CGPoint(x: node.frame.midX, y: node.frame.midY), from: nil), with: nil)
        while let current = view {
            if let control = current as? UIControl {
                control.sendActions(for: .touchUpInside)
                return true
            }
            view = current.superview
        }
        return false
    }

    /// Activates the node as VoiceOver does, or, when the element refuses (a hosted toolbar button does), taps it.
    func press(_ matches: (AccessibilityNode) -> Bool) -> Bool {
        activate(matches) || tap(matches)
    }

    private static func node(for element: NSObject) -> AccessibilityNode? {
        let identifier = Self.identifier(of: element)
        let label = element.accessibilityLabel
        guard label?.isEmpty == false || identifier?.isEmpty == false else { return nil }
        return AccessibilityNode(label: label, identifier: identifier, traits: element.accessibilityTraits,
                                 frame: element.accessibilityFrame, inputLabels: element.accessibilityUserInputLabels ?? [])
    }

    private static func children(of node: NSObject) -> [NSObject] {
        var children: [NSObject] = []
        if let view = node as? UIView { children += view.subviews }
        children += (node.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let count = node.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            children += (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject }
        }
        return children
    }

    private static func collect(_ node: NSObject, into found: inout [AccessibilityNode], visited: inout Set<ObjectIdentifier>) {
        guard visited.insert(ObjectIdentifier(node)).inserted, !node.accessibilityElementsHidden else { return }
        if let described = Self.node(for: node) { found.append(described) }
        for child in children(of: node) { collect(child, into: &found, visited: &visited) }
    }

    private static func firstElement(in node: NSObject, matching matches: (AccessibilityNode) -> Bool,
                                     visited: inout Set<ObjectIdentifier>) -> NSObject? {
        guard visited.insert(ObjectIdentifier(node)).inserted, !node.accessibilityElementsHidden else { return nil }
        if let described = Self.node(for: node), matches(described) { return node }
        for child in children(of: node) {
            if let found = firstElement(in: child, matching: matches, visited: &visited) { return found }
        }
        return nil
    }

    /// SwiftUI's vended elements answer `accessibilityIdentifier` without declaring `UIAccessibilityIdentification`,
    /// so a protocol cast reads nothing (the first T3 run on #2049 saw every identifier empty). Ask by selector.
    private static func identifier(of node: NSObject) -> String? {
        if let identifier = (node as? UIAccessibilityIdentification)?.accessibilityIdentifier, !identifier.isEmpty {
            return identifier
        }
        let selector = NSSelectorFromString("accessibilityIdentifier")
        guard node.responds(to: selector) else { return nil }
        return node.perform(selector)?.takeUnretainedValue() as? String
    }
}
