import XCTest
@testable import SessionKit

/// #5537: four links side by side ("a long history of implementing", four Anthropic pages) were four Timeline cards, which
/// read as one link split in four. Adjacent links are now one run: the phrase, then one row per destination. These pin
/// what makes a run, its phrase and what each row shows. The URLs are the issue's own.
final class TimelineLinkRunsTests: XCTestCase {
    /// Builds the text and its link elements from a string with links in [brackets]: `[words](url)` or `[words]` (a URL
    /// is made up).
    private func source(_ marked: String, urls: [String]? = nil, extra: [SourceElement] = []) -> (TimelineSourceContent, [SourceElement]) {
        var text = ""
        var elements: [SourceElement] = []
        var index = marked.startIndex
        while index < marked.endIndex {
            if marked[index] == "[", let close = marked[index...].firstIndex(of: "]") {
                let words = String(marked[marked.index(after: index)..<close])
                let start = text.count
                text += words
                let number = elements.count
                let url = urls?[number] ?? "https://example.com/\(number)"
                elements.append(SourceElement(id: String(format: "e%05d", number), kind: .link, start: start, label: words, url: url))
                index = marked.index(after: close)
            } else {
                text.append(marked[index])
                index = marked.index(after: index)
            }
        }
        let all = (elements + extra).sorted { $0.start < $1.start }
        return (TimelineSourceContent(text: text, elements: all), elements)
    }

    private func runs(_ groups: [TimelineElementGroup]) -> [TimelineLinkRun] {
        groups.compactMap { if case .run(let run) = $0 { return run } else { return nil } }
    }

    private let anthropic = [
        "https://www.anthropic.com/news/anthropics-responsible-scaling-policy",
        "https://www.anthropic.com/news/activating-asl3-protections",
        "https://www.anthropic.com/glasswing",
        "https://www.anthropic.com/news/core-views-on-ai-safety"
    ]

    func testFourAdjacentLinksOnOneHostAreOneRunWithEveryDestination() throws {
        let (content, elements) = source(
            "Over the years the lab has built a [long] [history] [of] [implementing] safeguards before any rule required them.",
            urls: anthropic)
        let groups = TimelineLinkRuns.groups(in: content)
        XCTAssertEqual(groups.count, 1)
        let run = try XCTUnwrap(runs(groups).first)
        XCTAssertEqual(run.elements, elements, "every link keeps its own element, URL and id")
        XCTAssertEqual(run.elements.map(\.url), anthropic, "different URLs are never merged")
        XCTAssertEqual(run.id, "e00000")
        XCTAssertEqual(run.sharedHost, "anthropic.com")
        XCTAssertEqual(TimelineRowLines.linkRunHeader(count: run.elements.count, sharedHost: run.sharedHost), "4 links · anthropic.com")
        XCTAssertEqual(run.destinations, [
            "/news/anthropics-responsible-scaling-policy", "/news/activating-asl3-protections", "/glasswing",
            "/news/core-views-on-ai-safety"
        ])
        XCTAssertEqual(run.fullDestinations[2], "anthropic.com/glasswing")
        XCTAssertEqual(run.phrase, "…has built a long history of implementing safeguards before any…")
        XCTAssertEqual(run.spokenPhrase, "has built a long history of implementing safeguards before any")
        let phrase = Array(run.phrase)
        XCTAssertEqual(run.phraseRanges.map { String(phrase[$0]) }, ["long", "history", "of", "implementing"])
        XCTAssertEqual(run.visibleRowCount(expanded: false), 4)
        XCTAssertEqual(run.hiddenRowCount(expanded: false), 0)
    }

    func testTwoLinksOnTwoHostsAreARunWithNoSharedHost() throws {
        let (content, _) = source("It did so by publishing [system cards] and [risk reports].",
                                  urls: ["https://www.anthropic.com/system-cards", "https://assets.claude.com/risk/report-2026.pdf"])
        let run = try XCTUnwrap(runs(TimelineLinkRuns.groups(in: content)).first)
        XCTAssertNil(run.sharedHost)
        XCTAssertEqual(TimelineRowLines.linkRunHeader(count: 2, sharedHost: run.sharedHost), "2 links")
        XCTAssertEqual(run.destinations, ["anthropic.com/system-cards", "assets.claude.com/risk/report-2026.pdf"])
        XCTAssertEqual(run.phrase, "…so by publishing system cards and risk reports.")
    }

    /// Each row is one case that must stay a pair of lone links.
    func testNoRunAcrossABreak() {
        let cases: [(String, String)] = [
            ("four words apart", "See [one] and then the other [two] here."),
            ("a sentence end", "See [one]. Then [two] here."),
            ("a sentence end in a quote", "He said “[one].” Then [two] here."),
            ("a question", "Was it [one]? Or [two] here."),
            ("a newline", "See [one]\n[two] here."),
            ("a table pipe", "| [one] | [two] |")
        ]
        for (name, marked) in cases {
            let (content, _) = source(marked)
            XCTAssertEqual(runs(TimelineLinkRuns.groups(in: content)).count, 0, name)
            XCTAssertEqual(TimelineLinkRuns.groups(in: content).count, 2, name)
        }
    }

    func testThreeWordsBetweenStillJoin() {
        let (content, _) = source("See [one] and also the [two] here.")
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: content)).count, 1)
    }

    func testNoRunAcrossAParagraphChapterOrPicture() {
        let (paragraphs, _) = source("See [one]\n\n[two] here.")
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: paragraphs)).count, 0, "two entries")

        let (content, elements) = source("See [one] and [two] here.")
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: content, chapterStarts: [elements[1].start])).count, 0, "a chapter start")
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: content, chapterStarts: [0])).count, 1, "a chapter before both")

        let picture = SourceElement(id: "p", kind: .picture, start: elements[1].start - 1, label: "Picture", url: "https://x.example/a.jpg")
        let (withPicture, _) = source("See [one] and [two] here.", extra: [picture])
        let groups = TimelineLinkRuns.groups(in: withPicture)
        XCTAssertEqual(runs(groups).count, 0, "a picture between")
        XCTAssertEqual(groups.count, 3)
    }

    func testAShortenedOrMisplacedLabelStaysAlone() {
        let (content, elements) = source("See [one] and [two] here.")
        var shortened = elements
        shortened[1].label = "tw…"
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: TimelineSourceContent(text: "See one and two here.", elements: shortened))).count, 0)

        // The parser's fall-back puts a link whose words it couldn't find at the line start.
        var misplaced = elements
        misplaced[1].start = 0
        misplaced.sort { $0.start < $1.start }
        XCTAssertEqual(runs(TimelineLinkRuns.groups(in: TimelineSourceContent(text: "See one and two here.", elements: misplaced))).count, 0)
        XCTAssertEqual(TimelineLinkRuns.groups(in: content).count, 1)
    }

    func testARunOfSevenFoldsAfterFour() throws {
        let (content, _) = source("As independent reviews found [1], [2], [3], [4], [5], [6] and [7].")
        let run = try XCTUnwrap(runs(TimelineLinkRuns.groups(in: content)).first)
        XCTAssertEqual(run.elements.count, 7)
        XCTAssertEqual(run.visibleRowCount(expanded: false), 4)
        XCTAssertEqual(run.hiddenRowCount(expanded: false), 3)
        XCTAssertEqual(TimelineRowLines.linkRunMoreTitle(hidden: 3), "3 more links")
        XCTAssertEqual(TimelineRowLines.linkRunMoreSpoken(hidden: 3), "Show 3 more links")
        XCTAssertEqual(run.visibleRowCount(expanded: true), 7)
        XCTAssertEqual(run.hiddenRowCount(expanded: true), 0)

        let (five, _) = source("Found [1], [2], [3], [4] and [5].")
        let fiveRun = try XCTUnwrap(runs(TimelineLinkRuns.groups(in: five)).first)
        XCTAssertEqual(fiveRun.visibleRowCount(expanded: false), 5, "five or fewer: every row, no fold")
    }

    func testPhrases() throws {
        let table: [(String, String, [String])] = [
            ("[Long] [history] matters.", "Long history matters.", ["Long", "history"]),
            ("See “[one]” and “[two]”. Next sentence.", "See “one” and “two”.", ["one", "two"]),
            ("Spaces   collapse  in [one]   and [two]  here.", "Spaces collapse in one and two here.", ["one", "two"]),
            ("A [\(String(repeating: "x", count: 60))] and [two] end.", "A \(String(repeating: "x", count: 60)) and two end.",
             [String(repeating: "x", count: 60), "two"]),
            ("We 🎧 loved [one] 🎧 [two] today.", "We 🎧 loved one 🎧 two today.", ["one", "two"]),
            ("Le cafe\u{301} [one] et [two] fin.", "Le cafe\u{301} one et two fin.", ["one", "two"]),
            ("ראו [אחד] ו[שניים] כאן.", "ראו אחד ושניים כאן.", ["אחד", "שניים"]),
            ("First line\nso [one] and [two] here", "so one and two here", ["one", "two"])
        ]
        for (marked, phrase, words) in table {
            let (content, _) = source(marked)
            let run = try XCTUnwrap(runs(TimelineLinkRuns.groups(in: content)).first, marked)
            XCTAssertEqual(run.phrase, phrase, marked)
            let characters = Array(run.phrase)
            XCTAssertEqual(run.phraseRanges.map { String(characters[$0]) }, words, marked)
        }
    }

    func testDestinations() {
        let shared: [(String, String)] = [
            ("https://www.example.com/guide/", "/guide"),
            ("https://example.com/", "example.com"),
            ("https://example.com", "example.com"),
            ("https://example.com/search?q=1", "/search?q=1"),
            ("https://example.com/guide#install", "/guide#install"),
            ("https://example.com/my%20page", "/my page"),
            ("https://EXAMPLE.com/Case", "/Case")
        ]
        for (url, shown) in shared {
            XCTAssertEqual(TimelineLinkRuns.destination(url: url, sharedHost: "example.com"), shown, url)
        }
        XCTAssertEqual(TimelineLinkRuns.destination(url: "https://www.example.com/guide/", sharedHost: nil), "example.com/guide")
        XCTAssertEqual(TimelineLinkRuns.destination(url: "https://other.org/x", sharedHost: "example.com"), "other.org/x")
        // An IDN host: Foundation on Linux decodes the punycode, Apple's keeps it. Either names the right site.
        XCTAssertTrue(["xn--bcher-kva.example/x", "bücher.example/x"]
            .contains(TimelineLinkRuns.destination(url: "https://xn--bcher-kva.example/x", sharedHost: nil)))
        XCTAssertEqual(TimelineLinkRuns.fullDestination(url: "mailto:a@example.com"), "a@example.com", "no host: no scheme")
        XCTAssertEqual(TimelineLinkRuns.fullDestination(url: "https://www.anthropic.com/glasswing"), "anthropic.com/glasswing")
    }

    /// The same URL twice, far apart, is one element at its first place (`finalized`); inside a run, its second place is
    /// only words in the phrase, with no mark and no row.
    func testARepeatedURLInsideARunIsOnlyWords() throws {
        let text = "Read the study first. Then one the study two here."
        let oneStart = try XCTUnwrap(text.range(of: "one")).lowerBound.utf16Offset(in: text)
        let twoStart = try XCTUnwrap(text.range(of: "two")).lowerBound.utf16Offset(in: text)
        let elements = SourceElementCapture.finalized([
            SourceElement(id: "x", kind: .link, start: 9, label: "study", url: "https://example.com/study"),
            SourceElement(id: "x", kind: .link, start: oneStart, label: "one", url: "https://example.com/1"),
            SourceElement(id: "x", kind: .link, start: oneStart + 8, label: "study", url: "https://example.com/study"),
            SourceElement(id: "x", kind: .link, start: twoStart, label: "two", url: "https://example.com/2")
        ], textLength: text.count)
        XCTAssertEqual(elements.map(\.label), ["study", "one", "two"])
        let groups = TimelineLinkRuns.groups(in: TimelineSourceContent(text: text, elements: elements))
        XCTAssertEqual(groups.count, 2, "the first study alone, then one run")
        let run = try XCTUnwrap(runs(groups).first)
        XCTAssertEqual(run.elements.map(\.label), ["one", "two"])
        XCTAssertEqual(run.phrase, "Then one the study two here.")
        let characters = Array(run.phrase)
        XCTAssertEqual(run.phraseRanges.map { String(characters[$0]) }, ["one", "two"])
    }

    /// Device condition `long-source`: 5,000 links, in runs of four, take one pass and no clock.
    func testALongSourceGroupsEveryRun() {
        var marked = ""
        for index in 0..<1_250 {
            marked += "Para \(index) has [a\(index)] [b\(index)] [c\(index)] [d\(index)] in it. "
        }
        let (content, elements) = source(marked)
        XCTAssertEqual(elements.count, 5_000)
        let groups = TimelineLinkRuns.groups(in: content)
        XCTAssertEqual(runs(groups).count, 1_250)
        XCTAssertTrue(runs(groups).allSatisfy { $0.elements.count == 4 })
        XCTAssertEqual(runs(groups)[7].phrase, "Para 7 has a7 b7 c7 d7 in it.")
    }

    func testPicturesAndLoneLinksStaySingle() {
        let picture = SourceElement(id: "p", kind: .picture, start: 0, label: "Picture", url: "https://x.example/a.jpg")
        let (content, _) = source("Only [one] link here.", extra: [picture])
        let kinds: [SourceElement.Kind?] = TimelineLinkRuns.groups(in: content).map { group -> SourceElement.Kind? in
            if case .single(let element) = group { return element.kind } else { return nil }
        }
        XCTAssertEqual(kinds, [.picture, .link])
    }
}
