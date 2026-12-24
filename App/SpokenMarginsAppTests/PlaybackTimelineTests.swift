import XCTest
@testable import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

@MainActor
final class PlaybackTimelineTests: XCTestCase {
    func testOpeningAnItemRetainsRichSourceRolesInTimelineAndNow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("library.sqlite")
        let store = try SQLiteSessionStore(path: database.path)
        let text = "Caption\n\nCell A | Cell B\n\nA footnote"
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 2, textSHA256: nil),
            text: text,
            segments: [
                .init(id: "caption", role: .caption, range: .init(start: 0, length: 7), pageIndex: 0),
                .init(id: "table", role: .table, range: .init(start: 9, length: 15), pageIndex: 0),
                .init(id: "footnote", role: .footnote, range: .init(start: 26, length: 10), pageIndex: 1)
            ], markers: [],
            floats: [.init(id: "figure", kind: .figure, label: "Figure 1: authored label", pageIndex: 0,
                           bounds: .init(x: 0, y: 0, width: 1, height: 1), captionSegmentId: "caption")])
        for nativeAudio in [false, true] {
            let item = Item(id: nativeAudio ? "podcast" : "pdf", title: "Authored source",
                            mediaType: nativeAudio ? TargetType.transcriptBackedMedia.rawValue : "pdf",
                            text: text, externalReference: "https://example.invalid/source", status: "Ready",
                            media: nativeAudio ? ItemMedia(sourceType: .remoteStream,
                                url: "https://example.invalid/audio.mp3", durationMs: 60_000) : nil)
            try store.saveItem(item)
            try store.saveStructuredDocument(document, itemId: item.id)
        }
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        model.bootstrapLibraryIfNeeded()
        model.openItem(id: "pdf")
        let entries = ExperienceTimelineRailScreen.makeEntries(from: model.selectedItem, sessionID: nil)
        let source = model.selectedItem.timelineSource.entries
        XCTAssertEqual(source.map(\.text), ["Caption", "Cell A | Cell B", "A footnote"])
        XCTAssertEqual(source.map(\.role), [.caption, .table, .footnote])
        XCTAssertEqual(source.map(\.pageIndex), [0, 0, 1])
        XCTAssertEqual(source.first?.label, "Figure 1: authored label")
        let richSource = entries.compactMap { entry -> TimelineSourceContent.Entry? in
            guard case .sourceText(let source) = entry.action else { return nil }
            return source
        }
        XCTAssertEqual(richSource, source, "Retained captions, tables and footnotes stay in Timeline")
        let index = PlaybackLivePassage.SourceIndex(model.selectedItem.timelineSource)
        let sentence = PlaybackLivePassage.Sentence(start: 0, end: 7, text: "Caption", isCurrent: true, diamonds: [])
        XCTAssertEqual(index.fragments(for: sentence).first?.label, "Figure 1: authored label",
                       "Now still annotates the retained source passage")

        model.openItem(id: "podcast")
        XCTAssertTrue(model.selectedItem.isNativeAudio)
        XCTAssertTrue(model.selectedItem.timelineSource.entries.isEmpty,
                      "An audio transcript must not become source text without time mapping")
    }

    func testTimelineKeepsOnlySupportedRichSourceElementsAlongsideNavigation() {
        let roles = StructuredDocument.Role.allCases
        let text = roles.map { $0.rawValue + "." }.joined(separator: "\n\n")
        var start = 0
        let segments = roles.enumerated().map { index, role -> StructuredDocument.Segment in
            let length = role.rawValue.count + 1
            defer { start += length + 2 }
            return .init(id: "segment-\(index)", role: role, range: .init(start: start, length: length))
        }
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: text, segments: segments, markers: [])
        let item = ItemDetailState(id: "rich-source", title: "Document", text: text).includingTimelineSource(document)
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let displayed = entries.compactMap { entry -> StructuredDocument.Role? in
            guard case .sourceText(let source) = entry.action else { return nil }
            return source.role
        }
        XCTAssertEqual(displayed, [.caption, .table, .footnote, .reference, .figureText],
                       "Pictures/embeds/link payloads are not retained by this schema; metadata and headings are not scenes")
        XCTAssertEqual(item.timelineSource.entries.map(\.role), roles, "Now and the reader still receive every retained role")
    }

    /// #4778, device condition `long-source`: on a long article every chapter is a compact header and every link a compact
    /// child, and none of them repeats its type in a detail line. No work is added per row, so there is no timing test.
    func testALongSourceMapsEveryChapterAndLinkToItsCompactRole() {
        let text = String(repeating: "word ", count: 12_000)
        let chapters = (0..<120).map { index in
            Chapter(id: "c\(index)", title: "Section \(index)", startChar: index * 500, endChar: index * 500 + 499,
                    percent: index * 100 / 120)
        }
        let links = (0..<300).map { index in
            SourceElement(id: "l\(index)", kind: .link, start: index * 190 + 7, label: "Link \(index)",
                          url: "https://www.example\(index % 7).com/p/\(index)")
        }
        var item = ItemDetailState(id: "long", title: "Long", text: text)
            .includingTimelineSource(nil, elements: SourceElementsRecord(text: text, elements: links))
        item.chapters = chapters
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let chapterRows = entries.filter { if case .chapter = $0.action { return true } else { return false } }
        let linkRows = entries.filter { if case .sourceElement = $0.action { return true } else { return false } }
        XCTAssertEqual(chapterRows.count, 120)
        XCTAssertEqual(linkRows.count, 300)
        XCTAssertTrue(chapterRows.allSatisfy { $0.rowRole == .chapter })
        XCTAssertTrue(linkRows.allSatisfy {
            if case .sourceElement(.link, let host) = $0.rowRole { return host?.hasPrefix("example") == true } else { return false }
        })
        XCTAssertFalse((chapterRows + linkRows).contains { $0.detail.contains("Chapter ·") || $0.detail.contains("Link ·") })
    }

    /// 2026-11-14: a table is a Timeline row named by its columns; a link row's tap goes straight to its address; a
    /// picture and a YouTube embed have a picture to draw, a link and a table don't.
    func testTableRowsLinkTapsAndPreviewPictures() throws {
        let text = "Intro paragraph.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nSee the study here."
        let tableStart = try XCTUnwrap(text.range(of: "| A")).lowerBound.utf16Offset(in: text)
        let record = SourceElementsRecord(text: text, elements: [
            SourceElement(id: "t0", kind: .table, start: tableStart, label: "A · B", url: "", rows: [["A", "B"], ["1", "2"]]),
            SourceElement(id: "l0", kind: .link, start: text.count - 10, label: "the study", url: "https://example.com/study")
        ])
        let item = ItemDetailState(id: "web", title: "Post", text: text).includingTimelineSource(nil, elements: record)
        let rows = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil).filter {
            if case .sourceElement = $0.action { return true } else { return false }
        }
        XCTAssertEqual(rows.map(\.title), ["A · B", "the study"])
        // The kind and the host are the compact row's first line now, so the detail is empty (#4778).
        XCTAssertEqual(rows.map(\.detail), ["", ""])
        XCTAssertEqual(rows.map(\.rowRole), [.sourceElement(kind: .table, linkHost: nil),
                                             .sourceElement(kind: .link, linkHost: "example.com")])
        XCTAssertEqual(rows.map(\.provenanceLabel), ["Table", "Link"])

        let link = record.elements[1]
        XCTAssertEqual(link.linkDestination?.absoluteString, "https://example.com/study")
        XCTAssertNil(record.elements[0].linkDestination)
        XCTAssertNil(SourceElement(id: "x", kind: .link, start: 0, label: "x", url: "javascript:alert(1)").linkDestination)
        XCTAssertNil(SourceElement(id: "p", kind: .picture, start: 0, label: "p", url: "https://x.example/p.gif").linkDestination,
                     "a picture opens its sheet, not the address")

        XCTAssertEqual(SourceElement(id: "p", kind: .picture, start: 0, label: "p", url: "https://x.example/p.gif").previewImageURL?.absoluteString,
                       "https://x.example/p.gif")
        XCTAssertNil(link.previewImageURL)
        XCTAssertNil(record.elements[0].previewImageURL)
    }

    /// Neighbouring inputs for the YouTube still: each address form, lookalike hosts, and ids that aren't ids.
    func testYouTubeStillAddresses() {
        let cases: [(String, String?)] = [
            ("https://www.youtube.com/watch?v=abc123XYZ_-", "abc123XYZ_-"),
            ("https://m.youtube.com/watch?v=abc123XYZ&t=10", "abc123XYZ"),
            ("https://youtu.be/abc123XYZ?si=share", "abc123XYZ"),
            ("https://www.youtube.com/embed/abc123XYZ", "abc123XYZ"),
            ("https://www.youtube-nocookie.com/embed/abc123XYZ", "abc123XYZ"),
            ("https://youtube.com/shorts/abc123XYZ", "abc123XYZ"),
            ("https://www.youtube.com/channel/UCxyz", nil),
            ("https://www.youtube.com/watch", nil),
            ("https://notyoutube.com/watch?v=abc123XYZ", nil),
            ("https://youtube.com.evil.example/watch?v=abc123XYZ", nil),
            ("https://www.youtube.com/watch?v=../../x", nil),
            ("https://vimeo.com/12345678", nil)
        ]
        for (address, id) in cases {
            XCTAssertEqual(SourceElement.youTubeID(address), id, address)
        }
        XCTAssertEqual(SourceElement(id: "e", kind: .embed, start: 0, label: "YouTube video", url: "https://youtu.be/abc123XYZ").previewImageURL?.absoluteString,
                       "https://i.ytimg.com/vi/abc123XYZ/hqdefault.jpg")
    }

    /// #3895: a PDF's chapters fold. Folding the dense one hides its table and figure text, keeps every chapter row,
    /// and a Margin the listener is taken to unfolds the chapter that held it.
    func testFoldingAChapterHidesItsRowsAndKeepsTheNextChapterReachable() {
        let text = "Intro.\n\nTable A | B\n\nText in figure\n\nSecond chapter body."
        let tableStart = (text as NSString).range(of: "Table").location
        let figureStart = (text as NSString).range(of: "Text in").location
        let secondStart = (text as NSString).range(of: "Second").location
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 2, textSHA256: nil),
            text: text,
            segments: [
                .init(id: "table", role: .table, range: .init(start: tableStart, length: 9), pageIndex: 0),
                .init(id: "figure", role: .figureText, range: .init(start: figureStart, length: 14), pageIndex: 0)
            ], markers: [])
        var item = ItemDetailState(id: "pdf", title: "Paper", text: text).includingTimelineSource(document)
        item.chapters = [
            Chapter(id: "c1", title: "1 Introduction", startChar: 0, endChar: secondStart, percent: 0),
            Chapter(id: "c2", title: "2 Method", startChar: secondStart, endChar: text.count, percent: 70)
        ]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let rows = entries.map(\.foldingRow)
        XCTAssertEqual(entries.count, 4, "two chapters, the table and the figure text")
        XCTAssertEqual([entries.first?.id, entries.last?.id], ["source.chapter.c1", "source.chapter.c2"])
        XCTAssertEqual(rows.filter(\.isChapter).map(\.id), ["source.chapter.c1", "source.chapter.c2"],
                       "only chapters open a section, not the rich source rows")

        var folding = TimelineChapterFolding()
        folding.toggle("source.chapter.c1", in: rows)
        let visible = folding.visibleRows(in: rows).map(\.id)
        XCTAssertTrue(visible.contains("source.chapter.c1") && visible.contains("source.chapter.c2"))
        XCTAssertEqual(visible.count, 2, "the table and the figure text are folded under the first chapter")
        XCTAssertEqual(folding.summary(forChapter: "source.chapter.c1", in: rows, currentIDs: [])?.hiddenCount, 2)

        let tableRowID = entries.first { if case .sourceText(let e) = $0.action { return e.role == .table } else { return false } }?.id
        XCTAssertNotNil(tableRowID)
        XCTAssertTrue(folding.reveal(tableRowID ?? "", in: rows))
        XCTAssertEqual(folding.visibleRows(in: rows).count, rows.count)
    }

    /// #4586: a PDF's Timeline opens with only the playing chapter expanded, built from the real rail rows, and
    /// playback moving into the next chapter folds the first and opens the second.
    func testTimelineOpensWithOnlyThePlayingChapterExpandedAndFollowsPlayback() {
        let text = "Intro.\n\nTable A | B\n\nText in figure\n\nSecond chapter body.\n\nSecond table | C"
        let tableStart = (text as NSString).range(of: "Table A").location
        let figureStart = (text as NSString).range(of: "Text in").location
        let secondStart = (text as NSString).range(of: "Second chapter").location
        let table2Start = (text as NSString).range(of: "Second table").location
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 2, textSHA256: nil),
            text: text,
            segments: [
                .init(id: "table", role: .table, range: .init(start: tableStart, length: 9), pageIndex: 0),
                .init(id: "figure", role: .figureText, range: .init(start: figureStart, length: 14), pageIndex: 0),
                .init(id: "table2", role: .table, range: .init(start: table2Start, length: 14), pageIndex: 1)
            ], markers: [])
        var item = ItemDetailState(id: "pdf2", title: "Paper", text: text).includingTimelineSource(document)
        item.chapters = [
            Chapter(id: "c1", title: "1 Introduction", startChar: 0, endChar: secondStart, percent: 0),
            Chapter(id: "c2", title: "2 Method", startChar: secondStart, endChar: text.count, percent: 70)
        ]
        let rows = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil).map(\.foldingRow)
        let c1 = "source.chapter.c1", c2 = "source.chapter.c2"
        XCTAssertEqual(rows.filter(\.isChapter).map(\.id), [c1, c2])

        var folding = TimelineChapterFolding()
        folding.sync(rows: rows, currentIDs: [c1])
        XCTAssertEqual(folding.foldedChapterIDs, [c2], "the playing chapter is open, the other is folded")
        XCTAssertEqual(folding.visibleRows(in: rows).count, rows.count - TimelineChapterFolding.members(in: rows)[c2]!.count)

        folding.sync(rows: rows, currentIDs: [c2])
        XCTAssertEqual(folding.foldedChapterIDs, [c1], "playback entered the second chapter")
    }

    /// #5537: four links side by side on one host ("a long history of implementing") are one Timeline row, a link run,
    /// at the first link's place, holding all four elements in order with their own URLs; a lone link keeps today's row.
    /// The run's rows open through `.sourceElement`, so "of" opens Project Glasswing as its own row did.
    func testAdjacentLinksAreOneRunRowAndEachKeepsItsDestination() throws {
        let text = "Intro.\n\nOver the years the lab has built a long history of implementing safeguards before any rule required them. See the policy page."
        let urls = [
            "https://www.anthropic.com/news/anthropics-responsible-scaling-policy",
            "https://www.anthropic.com/news/activating-asl3-protections",
            "https://www.anthropic.com/glasswing",
            "https://www.anthropic.com/news/core-views-on-ai-safety"
        ]
        var elements: [SourceElement] = []
        for (index, word) in ["long", "history", "of", "implementing"].enumerated() {
            let range = try XCTUnwrap(text.range(of: " \(word) ")).lowerBound
            elements.append(SourceElement(id: String(format: "e%05d", index), kind: .link,
                                          start: text.distance(from: text.startIndex, to: range) + 1, label: word, url: urls[index]))
        }
        let policy = try XCTUnwrap(text.range(of: "the policy page")).lowerBound
        elements.append(SourceElement(id: "e00004", kind: .link, start: text.distance(from: text.startIndex, to: policy),
                                      label: "the policy page", url: "https://www.anthropic.com/policy"))
        let item = ItemDetailState(id: "pace", title: "Pace", text: text)
            .includingTimelineSource(nil, elements: SourceElementsRecord(text: text, elements: elements))
        let rows = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let runRows = rows.filter { if case .linkRun = $0.action { return true } else { return false } }
        XCTAssertEqual(runRows.count, 1)
        let runRow = try XCTUnwrap(runRows.first)
        guard case .linkRun(let run) = runRow.action else { return XCTFail("not a run") }
        XCTAssertEqual(run.elements.map(\.id), ["e00000", "e00001", "e00002", "e00003"])
        XCTAssertEqual(runRow.id, "source.linkRun.e00000")
        XCTAssertEqual(runRow.accessibilityIdentifier, "timeline.linkRun.e00000")
        XCTAssertEqual(runRow.rowRole, .linkRun(count: 4, sharedHost: "anthropic.com"))
        XCTAssertEqual(runRow.precisePosition, Double(elements[0].start) / Double(text.count) * 100)
        XCTAssertEqual(run.elements[2].linkDestination?.absoluteString, "https://www.anthropic.com/glasswing")
        XCTAssertEqual(run.destinations[2], "/glasswing")

        let lone = rows.filter { if case .sourceElement = $0.action { return true } else { return false } }
        XCTAssertEqual(lone.map(\.title), ["the policy page"], "a link standing alone keeps today's row")
        XCTAssertEqual(rows.firstIndex(of: runRow).map { $0 < rows.firstIndex(of: lone[0])! }, true, "source order kept")

        // A chapter that starts between two links splits the run.
        var chaptered = item
        chaptered.chapters = [Chapter(id: "c1", title: "Two", startChar: elements[2].start, endChar: text.count, percent: 50)]
        let split = ExperienceTimelineRailScreen.makeEntries(from: chaptered, sessionID: nil).compactMap { row -> TimelineLinkRun? in
            if case .linkRun(let run) = row.action { return run } else { return nil }
        }
        XCTAssertEqual(split.map { $0.elements.count }, [2, 2])
    }

    /// #2032: pictures, embeds and links an imported Substack page kept are Timeline rows, in text order and
    /// labelled; a page that kept none shows none, and ordinary paragraphs still get no row of their own.
    func testTimelineShowsKeptPicturesEmbedsAndLinksAndNoEmptyRows() throws {
        let text = "Intro paragraph.\n\nA chart caption.\n\nSee the study here.\n\nClosing paragraph."
        let characters = text.count
        let chartStart = try XCTUnwrap(text.range(of: "A chart")).lowerBound.utf16Offset(in: text)
        let linkStart = try XCTUnwrap(text.range(of: "the study")).lowerBound.utf16Offset(in: text)
        let record = SourceElementsRecord(text: text, elements: [
            SourceElement(id: "e0", kind: .picture, start: chartStart, label: "A chart caption.",
                          altText: "Rates", url: "https://substackcdn.com/a.jpg"),
            SourceElement(id: "e1", kind: .link, start: linkStart, label: "the study", url: "https://www.example.com/study"),
            SourceElement(id: "e2", kind: .embed, start: characters, label: "YouTube video", url: "https://www.youtube.com/watch?v=x")
        ])
        let item = ItemDetailState(id: "substack", title: "Post", text: text).includingTimelineSource(nil, elements: record)
        let rows = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let elementRows = rows.filter { if case .sourceElement = $0.action { return true } else { return false } }
        XCTAssertEqual(elementRows.map(\.title), ["A chart caption.", "the study", "YouTube video"])
        XCTAssertEqual(elementRows.map(\.detail), ["", "", ""])
        XCTAssertEqual(elementRows.map(\.rowRole), [.sourceElement(kind: .picture, linkHost: nil),
                                                    .sourceElement(kind: .link, linkHost: "example.com"),
                                                    .sourceElement(kind: .embed, linkHost: nil)], "the www. is dropped")
        XCTAssertEqual(elementRows.map(\.position), elementRows.map(\.position).sorted())
        XCTAssertEqual(elementRows.map(\.accessibilityIdentifier),
                       ["timeline.sourceElement.e0", "timeline.sourceElement.e1", "timeline.sourceElement.e2"])
        XCTAssertEqual(rows.count, elementRows.count + 1, "only the beginning and the kept elements: no row per paragraph")

        let none = ItemDetailState(id: "plain", title: "Post", text: text).includingTimelineSource(nil)
        XCTAssertEqual(ExperienceTimelineRailScreen.makeEntries(from: none, sessionID: nil).map(\.id), ["source.beginning"])
        // Elements made for other text are ignored.
        let stale = ItemDetailState(id: "edited", title: "Post", text: text + " edited").includingTimelineSource(nil, elements: record)
        XCTAssertEqual(ExperienceTimelineRailScreen.makeEntries(from: stale, sessionID: nil).map(\.id), ["source.beginning"])
    }

    func testParagraphsDoNotInventNavigationWhenAnArticleHasNoScenes() {
        for text in ["", "One paragraph.", "First.\n\nSecond.\n \nThird.",
                     (0..<100).map { "Paragraph \($0)." }.joined(separator: "\n\n")] {
            let item = ItemDetailState(id: "article", title: "Article", text: text).includingTimelineSource(nil)
            let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
            XCTAssertTrue(item.chapters.isEmpty)
            XCTAssertTrue(item.listeningMapScenes.isEmpty)
            XCTAssertEqual(entries.map(\.id), ["source.beginning"], "No invented navigation for \(text.count) characters")
        }
    }

    func testRealNavigationAppearsOnceWithoutParagraphRows() {
        var item = ItemDetailState(id: "article", title: "Article", text: "First.\n\nSecond.")
            .includingTimelineSource(nil)
        item.chapters = [.init(id: "authored", title: "Opening", startChar: 0, endChar: 15, percent: 0)]
        item.mediaChapters = [
            .init(id: "authored", title: "Opening", startMs: 0, transcriptSegmentId: "first"),
            .init(id: "publisher", title: "Publisher chapter", startMs: 30_000, transcriptSegmentId: "second")
        ]
        item.listeningMapScenes = [.init(id: "scene", title: "A real scene", startMs: 45_000, transcriptSegmentId: "third")]
        item.mediaDurationMs = 60_000
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        XCTAssertEqual(entries.map(\.id), ["source.chapter.authored", "source.mediaChapter.publisher", "source.listeningMapScene.scene"])
        XCTAssertEqual(entries.map(\.title), ["Opening", "Publisher chapter", "A real scene"])
        guard case .chapter = entries[0].action, case .mediaChapter = entries[1].action,
              case .listeningMapScene = entries[2].action else { return XCTFail("Navigation actions were lost") }
    }

    func testPlaybackFocusNeverTargetsAnOmittedParagraphOrAnEarlierCaption() throws {
        let text = "Caption\n\nBody paragraph."
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: text, segments: [
                .init(id: "caption", role: .caption, range: .init(start: 0, length: 7)),
                .init(id: "body", role: .body, range: .init(start: 9, length: 15))
            ], markers: [])
        var item = ItemDetailState(id: "article", title: "Article", text: text).includingTimelineSource(document)
        item.chapters = [.init(id: "scene", title: "Actual scene", startChar: 0, endChar: text.count, percent: 0)]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = item.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .playing
        let source = try XCTUnwrap(item.timelineSource.entries.first { $0.role == .caption })
        for offset in [2, 7, 8, 10, text.count] {
            snapshot.currentTextStart = offset
            let selection = ExperienceTimelineRailScreen.selectionForPlayback(entries: entries, item: item, snapshot: snapshot) {
                if case .chapter = $0 { true } else { false }
            }
            XCTAssertEqual(selection.focusID, offset < 7 ? source.id : "source.chapter.scene")
            XCTAssertEqual(selection.currentIDs, offset < 7 ? [source.id, "source.chapter.scene"] : ["source.chapter.scene"])
            XCTAssertTrue(entries.contains { $0.id == selection.focusID }, "Follow playback must scroll to a displayed row")
        }
        for text in ["", "Only body text."] {
            let item = ItemDetailState(id: "article", text: text).includingTimelineSource(nil)
            let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
            snapshot.currentTextStart = 0
            let selection = ExperienceTimelineRailScreen.selectionForPlayback(entries: entries, item: item, snapshot: snapshot) { _ in false }
            XCTAssertEqual(selection.focusID, "source.beginning")
            XCTAssertTrue(selection.currentIDs.isEmpty)
        }
    }

    /// #1291 APO-09: `Gate1FlowUITests` checked only that some Timeline row reads "Current chapter." after Next
    /// chapter, which is true before the jump too, and that class runs nowhere. Here the model's real Next chapter
    /// press must move the Timeline's current chapter from the one playing to the next one, and only that one.
    func testNextChapterMovesTheTimelinesCurrentChapterToTheNextChapter() throws {
        let restoreTerms = acceptTerms()
        defer { restoreTerms() }
        let (model, cleanUp) = try seededModel()
        defer { cleanUp() }
        model.startItem(id: "item-pill")
        let before = currentTimelineChapterIDs(model)
        XCTAssertEqual(before.count, 1, "precondition: one Timeline chapter is current while the item plays")
        let next = try XCTUnwrap(model.nextPlaybackChapter, "precondition: the seeded item has a next chapter")
        XCTAssertNotEqual(before, [next.id])
        XCTAssertTrue(model.canJumpToNextChapter)

        model.jumpToNextChapter()

        XCTAssertEqual(currentTimelineChapterIDs(model), [next.id], "Next chapter moves the Timeline's current chapter")
        XCTAssertEqual(model.snapshot.chapterTitle, next.title)
        XCTAssertEqual(model.screen, .playback)
    }

    /// #1291 APO-09: the same UI test tapped the forward and back buttons and asserted nothing. A text item's
    /// skip forward must move the reading position on, and skip back must move it back again.
    func testTextSkipForwardThenBackMovesTheReadingPositionOnAndBack() throws {
        let restoreTerms = acceptTerms()
        defer { restoreTerms() }
        let (model, cleanUp) = try seededModel()
        defer { cleanUp() }
        model.startItem(id: "item-pill")
        model.skipUnit = "paragraph"
        let start = try XCTUnwrap(model.snapshot.currentTextStart, "precondition: the item is read as text")

        model.skipForward()
        let forward = try XCTUnwrap(model.snapshot.currentTextStart)
        XCTAssertGreaterThan(forward, start, "skip forward moves the reading position on")

        model.skipBack()
        let back = try XCTUnwrap(model.snapshot.currentTextStart)
        XCTAssertLessThan(back, forward, "skip back moves the reading position back")
        XCTAssertNil(model.lastError)
    }

    private func seededModel() throws -> (Gate1AppModel, () -> Void) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(),
                                  databaseURLOverride: root.appendingPathComponent("library.sqlite"))
        model.resetAndSeed()
        return (model, { try? FileManager.default.removeItem(at: root) })
    }

    /// The chapter rows the Timeline marks "Current chapter", read the way the rail reads them.
    private func currentTimelineChapterIDs(_ model: Gate1AppModel) -> [String] {
        ExperienceTimelineRailScreen.makeEntries(from: model.selectedItem, sessionID: model.snapshot.sessionId)
            .compactMap { entry in
                guard case .chapter(let chapter) = entry.action, model.isCurrentTimelineChapter(chapter) else { return nil }
                return chapter.id
            }
    }

    /// The Terms gate holds text playback on a fresh simulator, so accept them for the test and put them back.
    private func acceptTerms() -> () -> Void {
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        SpokenMarginsTerms.recordAcceptance()
        return {
            for (key, value) in zip(keys, prior) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }

    func testSourceChapterAndMarginUseUnroundedPositionsWithoutChangingActions() throws {
        var item = ItemDetailState(id: "item", title: "Article", text: String(repeating: "x", count: 1_000))
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: item.text,
            segments: [.init(id: "passage", role: .body, range: .init(start: 13, length: 1))], markers: [])
        item = item.includingTimelineSource(document)
        item.chapters = [.init(id: "chapter", title: "Chapter", startChar: 12, endChar: 999, percent: 1)]
        item.interjections = [.init(id: "margin", itemId: item.id, sessionId: "session", targetType: .item,
            targetId: item.id, createdAt: Date(), roughPercent: 1,
            anchor: .init(anchorType: .text, startChar: 11, endChar: 12, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed", transcript: "My thought",
            cleanedTranscript: nil, displayText: nil, status: "active")]
        item.turns = [.init(id: "reply", sessionId: "session", role: "assistant", turnType: "assistant_response",
                            status: "complete", text: "Response", sourceInterjectionIds: ["margin"])]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: "session")
        let relevant = entries.filter { entry in
            switch entry.action {
            case .margin, .chapter, .turn: true
            default: false
            }
        }
        XCTAssertEqual(relevant.map(\.position), [1, 1, 1])
        XCTAssertEqual(relevant.count, 3)
        XCTAssertFalse(entries.contains { if case .sourceText = $0.action { true } else { false } })
        for (entry, expected) in zip(relevant, [1.1, 1.1, 1.2]) {
            XCTAssertEqual(try XCTUnwrap(entry.precisePosition), expected, accuracy: 1e-9,
                           "Compare source coordinates before rounding for display")
        }
        XCTAssertEqual(relevant.map(\.accessibilityIdentifier).prefix(3),
                       ["timeline.interjection.margin", "timeline.turn.play.reply", "timeline.chapter.jump.chapter"],
                       "A response must follow its own Margin even inside one rounded percentage")
        guard case .margin = relevant.first?.action else { return XCTFail("Margin detail action was lost") }
        guard case .chapter = relevant.dropFirst(2).first?.action else { return XCTFail("Chapter seek action was lost") }
    }

    func testUnknownAudioDurationKeepsTheMarginAndResponseAtTheirRoughPosition() throws {
        for duration in [nil, 0, -1] as [Int?] {
            var item = ItemDetailState(id: "podcast", title: "Episode", mediaDurationMs: duration, isNativeAudio: true)
            item.interjections = [.init(id: "margin", itemId: item.id, sessionId: "session", targetType: .item,
                targetId: item.id, createdAt: Date(), roughPercent: 20,
                anchor: .init(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                              mediaTimeMs: 30_000),
                audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed", transcript: "My thought",
                cleanedTranscript: nil, displayText: nil, status: "active")]
            item.turns = [.init(id: "reply", sessionId: "session", role: "assistant", turnType: "assistant_response",
                                status: "complete", text: "Response", sourceInterjectionIds: ["margin"])]
            let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: "session")
            let margin = try XCTUnwrap(entries.first { $0.id == "session::margin" })
            let reply = try XCTUnwrap(entries.first { $0.id == "turn.reply" })
            XCTAssertNil(margin.precisePosition)
            XCTAssertEqual(margin.position, 20)
            XCTAssertEqual(reply.position, 20)
            XCTAssertEqual(entries.map(\.id), ["source.beginning", "session::margin", "turn.reply"])
        }
    }

    /// A 5:00 spoken note whose Shorter pauses version is 4:00 (the minute from 1:00 to 2:00 was cut) names that version
    /// (#4779). A Margin saved at the recording's 4:50 is at 3:50 on the file the Timeline's playhead runs on.
    func testASpokenNotesMarginSitsAndReadsOnTheShorterFilesClock() throws {
        let layout = SpokenNoteWholeAudioLayout(
            requested: [.init(id: "t1", audioFileName: "take-1.m4a", durationMs: 300_000)],
            placed: [.init(takeId: "t1", startMs: 0, durationMs: 300_000)], durationMs: 300_000)
        let map = SpokenNoteCleanMap(placements: [
            SpokenNoteCleanPlacement(takeId: "t1", takeStartMs: 0, takeEndMs: 60_000, outputStartMs: 0),
            SpokenNoteCleanPlacement(takeId: "t1", takeStartMs: 120_000, takeEndMs: 300_000, outputStartMs: 60_000)
        ], recorded: layout, cleanDurationMs: 240_000)
        var item = ItemDetailState(id: SpokenNoteItem.itemId(forNoteId: "n1"), title: "Note", mediaDurationMs: 240_000, isNativeAudio: true)
        item.interjections = [.init(id: "margin", itemId: item.id, sessionId: "session", targetType: .item,
            targetId: item.id, createdAt: Date(), roughPercent: 97,
            anchor: .init(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 290_000),
            audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed", transcript: "Late thought",
            cleanedTranscript: nil, displayText: nil, status: "active")]

        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: "session", noteClock: map)
        let margin = try XCTUnwrap(entries.first { $0.id == "session::margin" })
        XCTAssertEqual(margin.cornerLabel, "3:50", "4:50 is past the end of a 4:00 file")
        XCTAssertEqual(try XCTUnwrap(margin.precisePosition), 230.0 / 240.0 * 100, accuracy: 0.01)
        guard case .margin(let row) = margin.action else { return XCTFail("the row lost its Margin") }
        XCTAssertEqual(row.interjection.anchor.mediaTimeMs, 290_000, "a tap seeks from the saved time, which it moves itself")

        let asRecorded = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: "session")
        XCTAssertEqual(asRecorded.first { $0.id == "session::margin" }?.cornerLabel, "4:50", "no map: the recording plays")
    }

    // MARK: #3862 one unit per item, matching its scrubber

    /// A podcast's publisher chapters are saved twice with one id: `chapters` (a percent) and `mediaChapters` (the exact start).
    private func podcastWithPublisherChapters(durationMs: Int = 6_180_000) -> ItemDetailState {
        var item = ItemDetailState(id: "podcast", title: "Episode", text: "", isNativeAudio: true)
        item.mediaDurationMs = durationMs
        item.chapters = [
            Chapter(id: "open", title: "Opening", startChar: 0, endChar: 0, percent: 0),
            Chapter(id: "long", title: "Self modification", startChar: 0, endChar: 0, percent: 65),
            Chapter(id: "rough", title: "Rough chapter", startChar: 0, endChar: 0, percent: 72)
        ]
        // "rough" has no exact twin: it was saved only as a fraction by an earlier build.
        item.mediaChapters = [
            MediaTimelineChapter(id: "open", title: "Opening", startMs: 0, transcriptSegmentId: "s0"),
            MediaTimelineChapter(id: "long", title: "Self modification", startMs: 4_050_000, transcriptSegmentId: "s1")
        ]
        return item
    }

    func testAPodcastChapterWithAnExactStartShowsItsTimeNotItsPercent() throws {
        let entries = ExperienceTimelineRailScreen.makeEntries(from: podcastWithPublisherChapters(), sessionID: nil)
        let long = try XCTUnwrap(entries.first { $0.id == "source.chapter.long" })
        XCTAssertEqual(long.cornerLabel, "1:07:30", "an hour in is 1:07:30, never 67:30")
        XCTAssertEqual(long.detail, "", "the place shows once, in the corner (#4778)")
        XCTAssertEqual(long.spokenPosition, "1 hour, 7 minutes, 30 seconds")
        XCTAssertEqual(long.position, 65, "the sort coordinate stays a percent, so the order does not move")
        let open = try XCTUnwrap(entries.first { $0.id == "source.chapter.open" })
        XCTAssertEqual(open.cornerLabel, "0:00")
        XCTAssertEqual(entries.map(\.id), ["source.chapter.open", "source.chapter.long", "source.chapter.rough"],
                       "showing a time does not move a card")
    }

    /// #6892: every Margin of a chaptered episode with a transcript was filed under the last chapter, because a
    /// publisher chapter's `startChar` is its index and the header sorted by it against the transcript's length.
    func testMarginsSitUnderTheirOwnChapterOfAPodcastWithATranscript() throws {
        let duration = 2_686_000
        let starts = [0, 274, 477, 687, 875, 969, 1012, 1266, 1425, 1493, 1769, 2085, 2166, 2250, 2342].map { $0 * 1000 }
        var item = ItemDetailState(id: "podcast", title: "Episode", text: String(repeating: "x", count: 45_248),
                                   isNativeAudio: true)
        item.mediaDurationMs = duration
        item.chapters = starts.enumerated().map { index, start in
            Chapter(id: "ch-publisher-embeddedAudio-\(index)", title: "Chapter \(index)", startChar: index,
                    endChar: index + 1, percent: Int((Double(start) / Double(duration) * 100).rounded()))
        }
        item.mediaChapters = starts.enumerated().map { index, start in
            MediaTimelineChapter(id: "ch-publisher-embeddedAudio-\(index)", title: "Chapter \(index)", startMs: start,
                                 transcriptSegmentId: "s")
        }
        let times = [("early", 12_000, 0), ("boundary", 478_000, 2), ("middle", 1_300_000, 7), ("late", 2_600_000, 14)]
        item.interjections = times.map { name, time, _ in
            Interjection(id: name, itemId: item.id, sessionId: "session", targetType: .item, targetId: item.id,
                         createdAt: Date(), roughPercent: time * 100 / duration,
                         anchor: .init(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                                       mediaTimeMs: time),
                         audioPath: nil, audioStatus: "not_recorded", transcriptionStatus: "transcribed", transcript: name,
                         cleanedTranscript: nil, displayText: nil, status: "active")
        }

        let ids = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: "session")
            .sorted { $0.sortKey < $1.sortKey }.map(\.id)

        for (name, _, chapter) in times {
            let row = try XCTUnwrap(ids.firstIndex(of: "session::\(name)"))
            XCTAssertEqual(ids[..<row].last { $0.hasPrefix("source.chapter.") },
                           "source.chapter.ch-publisher-embeddedAudio-\(chapter)", name)
        }
    }

    func testAPodcastChapterSavedOnlyAsAFractionSaysAboutAndNeverMakesATime() throws {
        let entries = ExperienceTimelineRailScreen.makeEntries(from: podcastWithPublisherChapters(), sessionID: nil)
        let rough = try XCTUnwrap(entries.first { $0.id == "source.chapter.rough" })
        XCTAssertEqual(rough.cornerLabel, "about 72%", "the corner keeps the about now the detail line is gone (#4778)")
        XCTAssertEqual(rough.detail, "")
        XCTAssertEqual(rough.spokenPosition, "about 72 percent")

        // An episode whose chapters an earlier build saved only as percents (no exact twins at all).
        var returning = podcastWithPublisherChapters()
        returning.mediaChapters = []
        for entry in ExperienceTimelineRailScreen.makeEntries(from: returning, sessionID: nil)
        where entry.id.hasPrefix("source.chapter.") {
            XCTAssertTrue(entry.cornerLabel.hasSuffix("%"), "\(entry.id) has no exact time to show")
            XCTAssertTrue(entry.cornerLabel.contains("about"), entry.cornerLabel)
        }
    }

    func testAnArticleKeepsPercentsEvenWhenItHasPreparedAudioChapters() throws {
        var item = ItemDetailState(id: "article", title: "Essay", text: String(repeating: "word ", count: 400))
        item.chapters = [Chapter(id: "c1", title: "Middle", startChar: 1_100, endChar: 1_500, percent: 56)]
        item.mediaChapters = [MediaTimelineChapter(id: "c1", title: "Middle", startMs: 502_000, transcriptSegmentId: "s")]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let chapter = try XCTUnwrap(entries.first { $0.id == "source.chapter.c1" })
        XCTAssertEqual(chapter.cornerLabel, "56%", "text never shows a time")
        XCTAssertEqual(chapter.detail, "")
        XCTAssertEqual(chapter.spokenPosition, "56 percent")
        XCTAssertEqual(try XCTUnwrap(entries.first { $0.id == "source.beginning" }).cornerLabel, "0%")
    }

    func testAMediaChapterAndSceneOverAnHourReadAsHoursInTheirCorners() throws {
        var item = ItemDetailState(id: "long", title: "Long episode", text: "", isNativeAudio: true)
        item.mediaDurationMs = 7_200_000
        item.mediaChapters = [MediaTimelineChapter(id: "m1", title: "Late", startMs: 4_050_000, transcriptSegmentId: "s")]
        item.listeningMapScenes = [MediaTimelineChapter(id: "sc1", title: "Scene", startMs: 3_725_000, transcriptSegmentId: "s")]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let chapter = try XCTUnwrap(entries.first { $0.id == "source.mediaChapter.m1" })
        XCTAssertEqual(chapter.detail, "")
        XCTAssertEqual(chapter.cornerLabel, "1:07:30")
        let scene = try XCTUnwrap(entries.first { $0.id == "source.listeningMapScene.sc1" })
        XCTAssertTrue(scene.detail.hasPrefix("Generated scene"), scene.detail)
        XCTAssertFalse(scene.detail.contains("1:02:05"), "the time is in the corner, once (#4778)")
        XCTAssertEqual(scene.cornerLabel, "1:02:05")
    }

    func testTheCurrentLineOnAPodcastHasTheClockAndTheFlooredPercent() throws {
        let item = podcastWithPublisherChapters(durationMs: 6_180_000)
        var snapshot = SessionSnapshot()
        snapshot.itemId = item.id
        snapshot.currentMediaTimeMs = 4_008_000
        snapshot.currentPlaybackDurationMs = 6_180_000
        let position = try XCTUnwrap(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
        XCTAssertEqual(position.line(for: "Current chapter"), "Current chapter · 1:06:48 · 64%")

        snapshot.currentMediaTimeMs = 6_130_000
        XCTAssertEqual(try XCTUnwrap(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
            .line(for: "Current chapter"), "Current chapter · 1:42:10 · 99%", "99% is not rounded up to finished")

        snapshot.currentPlaybackDurationMs = nil
        XCTAssertEqual(try XCTUnwrap(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
            .line(for: "Current chapter"), "Current chapter · 1:42:10", "no duration, no percent: none is made up")
    }

    func testTheCurrentLineOnAnArticleUsesTheTextScrubbersPercent() throws {
        let text = String(repeating: "word ", count: 200)
        let item = ItemDetailState(id: "article", title: "Essay", text: text)
        var snapshot = SessionSnapshot()
        snapshot.itemId = item.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.currentTextStart = 470
        let position = try XCTUnwrap(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
        let scrubber = TimelinePositionLabel.textScrubberPercent(offset: 470, length: text.count)
        XCTAssertEqual(position.percent, scrubber)
        XCTAssertEqual(position.line(for: "Current passage"), "Current passage · \(scrubber)%")
        XCTAssertNil(position.ms)
    }

    func testTheCurrentLineIsLeftOutWhenAnotherItemOrAReplyIsPlaying() {
        let item = ItemDetailState(id: "article", title: "Essay", text: String(repeating: "word ", count: 200))
        var snapshot = SessionSnapshot()
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.currentTextStart = 100
        snapshot.itemId = "another"
        XCTAssertNil(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
        snapshot.itemId = item.id
        snapshot.targetType = TargetType.assistantTurnTTS.rawValue
        XCTAssertNil(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot),
                     "a reply counts characters in its own text, not the item's")
        snapshot.itemId = nil
        XCTAssertNil(ExperienceTimelineRailScreen.currentPosition(forItem: item, snapshot: snapshot))
    }

    /// #4233, PR 3c: a Margin moved onto a podcast with no saved place sits after every placed entry on the Timeline, its
    /// corner and detail say "No place", and it never sorts at the start from its stored zeros. The two placed Margins and
    /// the chapter are the control.
    func testAMarginWithNoPlaceSitsAfterThePlacedEntriesOnThePodcastTimeline() {
        func margin(_ id: String, ms: Int?, percent: Int, unplaced: Bool = false) -> Interjection {
            var margin = Interjection(
                id: id, itemId: "podcast", sessionId: "session", targetType: .item, targetId: "podcast",
                createdAt: Date(timeIntervalSince1970: 1_780_000_000), roughPercent: percent,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: ms),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: id, cleanedTranscript: nil, displayText: id, status: "active", captureKind: .written)
            if unplaced {
                margin.movedOrigin = MovedMarginOrigin(
                    marginId: id, itemId: "podcast", sessionId: "session", liveMarginId: "live-\(id)", fromLiveSessionId: "live",
                    fromLiveSessionTitle: "Quick session", sessionPlaceLabel: nil, markedAt: margin.createdAt,
                    movedAt: margin.createdAt.addingTimeInterval(60), placeKnown: false)
            }
            return margin
        }
        var item = ItemDetailState(id: "podcast", title: "Episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 100_000
        item.mediaChapters = [MediaTimelineChapter(id: "late", title: "Late chapter", startMs: 95_000, transcriptSegmentId: "seg-late")]
        item.interjections = [
            margin("unplaced", ms: 0, percent: 0, unplaced: true),
            margin("early", ms: 10_000, percent: 10),
            margin("end", ms: 99_000, percent: 99)
        ]
        let entries = ExperienceTimelineRailScreen.makeEntries(from: item, sessionID: nil)
        let ids = entries.map(\.id)
        let unplacedIndex = ids.firstIndex(of: "session::unplaced")
        XCTAssertEqual(unplacedIndex, ids.indices.last, "after the last placed entry: \(ids)")
        let unplaced = entries.first { $0.id == "session::unplaced" }
        XCTAssertEqual(unplaced?.cornerLabel, "No place")
        XCTAssertEqual(unplaced?.spokenPosition, "No place")
        XCTAssertEqual(unplaced?.detail, "No place")
        let end = entries.first { $0.id == "session::end" }
        XCTAssertEqual(end?.detail, "Captured at 99%", "a placed Margin reads as before")
        XCTAssertNotEqual(end?.cornerLabel, "No place")
        XCTAssertEqual(InterjectionPositionPresentation.sortPercent(for: item.interjections[0], durationMs: 100_000),
                       MarginPlacePresentation.timelineSortPosition)
        XCTAssertEqual(InterjectionPositionPresentation.sortPercent(for: item.interjections[1], durationMs: 100_000), 10)
    }
}
