import XCTest
@testable import SessionKit

/// #4778: compact Timeline rows say each thing once. A chapter's type is its icon and one "Chapter:" to VoiceOver, its
/// place is the corner, a folded chapter's hidden count is on the fold control and never in the row, and a link folds
/// its host into its kind line.
final class TimelineRowLinesTests: XCTestCase {
    private let title = "The Quest for Sane Regulations"

    // MARK: lines and icons per role

    func testEachRoleGetsItsIconsKindLineAndHeaderTrait() {
        let table: [(String, TimelineRowRole, Bool, String?, String?, String?, Bool)] = [
            // name, role, compact, leading icon, kind line, kind icon, header
            ("chapter", .chapter, true, "list.bullet", nil, nil, true),
            ("beginning", .beginning, true, "backward.end", nil, nil, false),
            ("link with host", .sourceElement(kind: .link, linkHost: "x.com"), true, nil, "Link · x.com", "link", false),
            ("link without host", .sourceElement(kind: .link, linkHost: nil), true, nil, "Link", "link", false),
            ("link with empty host", .sourceElement(kind: .link, linkHost: ""), true, nil, "Link", "link", false),
            ("picture", .sourceElement(kind: .picture, linkHost: nil), true, nil, "Picture", "photo", false),
            ("embed", .sourceElement(kind: .embed, linkHost: nil), true, nil, "Embed", "play.rectangle", false),
            ("table", .sourceElement(kind: .table, linkHost: nil), true, nil, "Table", "tablecells", false),
            ("reply chapter", .turnChapter, true, "list.bullet", nil, nil, false),
            ("full", .full, false, nil, nil, nil, false),
        ]
        for (name, role, compact, leading, kindLine, kindIcon, header) in table {
            let lines = TimelineRowLines(role: role)
            XCTAssertEqual(lines.isCompact, compact, name)
            XCTAssertEqual(lines.leadingSystemImage, leading, name)
            XCTAssertEqual(lines.kindLine, kindLine, name)
            XCTAssertEqual(lines.kindSystemImage, kindIcon, name)
            XCTAssertEqual(lines.isHeader, header, name)
        }
    }

    func testKindNamesAreTheOnesTheSheetAndRowShare() {
        XCTAssertEqual(TimelineRowLines.kindName(.link), "Link")
        XCTAssertEqual(TimelineRowLines.kindName(.picture), "Picture")
        XCTAssertEqual(TimelineRowLines.kindName(.embed), "Embed")
        XCTAssertEqual(TimelineRowLines.kindName(.table), "Table")
    }

    // MARK: VoiceOver labels: role crossed with plain, current, folded with the playhead inside

    func testChapterLabelsMatchTheDesignTable() {
        XCTAssertEqual(spoken(.chapter), "Chapter: The Quest for Sane Regulations, 48 percent.")
        XCTAssertEqual(spoken(.chapter, current: "Current chapter, 51%"),
                       "Current chapter, 51%. The Quest for Sane Regulations. Starts at 48 percent.")
        XCTAssertEqual(spoken(.chapter, containsCurrent: true),
                       "Chapter: The Quest for Sane Regulations, 48 percent. Playing in this chapter.")
        XCTAssertEqual(spoken(.chapter, current: "Current chapter, 51%", containsCurrent: true),
                       "Current chapter, 51%. The Quest for Sane Regulations. Starts at 48 percent.",
                       "a current row doesn't also say the playhead is folded inside it")
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .chapter, title: "  ", spokenPosition: "48 percent",
                                                    currentSpoken: nil, containsCurrent: false),
                       "Chapter: Untitled chapter, 48 percent.")
    }

    func testEveryChapterLabelSaysItsTypeAndPlaceOnceAndNeverTheHiddenCount() {
        let places = ["48 percent", "about 65 percent", "1 hour, 7 minutes, 30 seconds"]
        for place in places {
            for current in [nil, "Current chapter, 51%"] as [String?] {
                for containsCurrent in [false, true] {
                    let label = TimelineRowLines.spokenLabel(role: .chapter, title: title, spokenPosition: place,
                                                             currentSpoken: current, containsCurrent: containsCurrent) ?? ""
                    let name = "\(place) current=\(current ?? "nil") inside=\(containsCurrent)"
                    XCTAssertEqual(occurrences(of: "Chapter", in: label), current == nil ? 1 : 0, name)
                    XCTAssertLessThanOrEqual(occurrences(of: "Current chapter", in: label), 1, name)
                    XCTAssertEqual(occurrences(of: place, in: label), 1, name)
                    XCTAssertEqual(occurrences(of: title, in: label), 1, name)
                    XCTAssertFalse(label.contains("rows hidden") || label.contains("row hidden"), name)
                    XCTAssertFalse(label.contains("Chapter ·"), name)
                }
            }
        }
    }

    func testBeginningLabelReadsItsPlaceThenTheOverview() {
        XCTAssertEqual(spoken(.beginning, title: "Beginning", place: "0 percent"), "Beginning, 0 percent.")
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .beginning, title: "Beginning", spokenPosition: "0 percent",
                                                    currentSpoken: nil, containsCurrent: false, detail: "A short overview."),
                       "Beginning, 0 percent. A short overview.")
        XCTAssertEqual(spoken(.beginning, title: "Beginning", place: "0 percent", current: "Current chapter, 0%"),
                       "Current chapter, 0%. Beginning, 0 percent.")
    }

    func testSourceElementLabelsNameTheirKindAndHost() {
        let link = TimelineRowRole.sourceElement(kind: .link, linkHost: "x.com")
        XCTAssertEqual(spoken(link, title: "Senator Chris Van Hollen", place: "50 percent"),
                       "Link to x.com: Senator Chris Van Hollen, 50 percent.")
        XCTAssertEqual(spoken(.sourceElement(kind: .link, linkHost: nil), title: "Senator", place: "50 percent"),
                       "Link: Senator, 50 percent.")
        XCTAssertEqual(spoken(.sourceElement(kind: .picture, linkHost: nil), title: "A map", place: "50 percent"),
                       "Picture: A map, 50 percent.")
        XCTAssertEqual(spoken(.sourceElement(kind: .embed, linkHost: nil), title: "YouTube video", place: "50 percent"),
                       "Embed: YouTube video, 50 percent.")
        XCTAssertEqual(spoken(.sourceElement(kind: .table, linkHost: nil), title: "Year, Cost", place: "50 percent"),
                       "Table: Year, Cost, 50 percent.")
        XCTAssertFalse(spoken(link, title: "x", place: "50 percent", containsCurrent: true)?.contains("Playing") ?? true,
                       "only chapters say the playhead is folded inside them")
    }

    /// #5537: a run of adjacent links is one card. Its header counts the links and names their shared host; its first
    /// VoiceOver element reads the count, the place and the phrase; each row reads its words and whole destination.
    func testLinkRunHeaderAndVoiceOverStrings() {
        let lines = TimelineRowLines(role: .linkRun(count: 4, sharedHost: "anthropic.com"))
        XCTAssertTrue(lines.isCompact)
        XCTAssertEqual(lines.kindLine, "4 links · anthropic.com")
        XCTAssertEqual(lines.kindSystemImage, "link")
        XCTAssertFalse(lines.isHeader)
        XCTAssertEqual(TimelineRowLines(role: .linkRun(count: 2, sharedHost: nil)).kindLine, "2 links")
        XCTAssertEqual(TimelineRowLines.linkRunHeader(count: 4, sharedHost: "anthropic.com", accessibilitySize: true), "4 links",
                       "at accessibility sizes the host moves into every row")
        XCTAssertEqual(spoken(.linkRun(count: 4, sharedHost: "anthropic.com"),
                              title: "has built a long history of implementing safeguards before", place: "64 percent"),
                       "4 links, 64 percent. has built a long history of implementing safeguards before")
        XCTAssertEqual(TimelineRowLines.linkRunRowLabel(words: "of", fullDestination: "anthropic.com/glasswing"),
                       "of, anthropic.com/glasswing")
        XCTAssertEqual(TimelineRowLines.linkRunMoreTitle(hidden: 1), "1 more link")
    }

    func testFullRowsKeepTheirOwnLabel() {
        XCTAssertNil(spoken(.full))
    }

    // MARK: the fold control

    func testFoldControlLabelValueAndInputLabels() {
        XCTAssertEqual(TimelineRowLines.foldLabel(isFolded: true), "Expand")
        XCTAssertEqual(TimelineRowLines.foldLabel(isFolded: false), "Collapse")
        let folded = TimelineChapterFolding.HiddenSummary(hiddenCount: 3, hasNew: false, containsCurrent: false)
        let foldedNew = TimelineChapterFolding.HiddenSummary(hiddenCount: 3, hasNew: true, containsCurrent: true)
        XCTAssertEqual(TimelineRowLines.foldValue(summary: folded), "3 rows hidden")
        XCTAssertEqual(TimelineRowLines.foldValue(summary: foldedNew), "3 rows hidden, new inside")
        XCTAssertEqual(TimelineRowLines.foldValue(summary: nil), "Expanded")
        XCTAssertEqual(TimelineRowLines.foldInputLabels(isFolded: true, title: title),
                       ["Expand", "Expand chapter", "Expand \(title)"])
        XCTAssertEqual(TimelineRowLines.foldInputLabels(isFolded: false, title: ""),
                       ["Collapse", "Collapse chapter", "Collapse Untitled chapter"])
        XCTAssertEqual(TimelineRowLines.rowFoldActionName(isFolded: true), "Expand chapter")
        XCTAssertEqual(TimelineRowLines.rowFoldActionName(isFolded: false), "Collapse chapter")
    }

    func testDisplayTitleOnlyFillsAnEmptyChapter() {
        XCTAssertEqual(TimelineRowLines.displayTitle(role: .chapter, title: ""), "Untitled chapter")
        XCTAssertEqual(TimelineRowLines.displayTitle(role: .chapter, title: title), title)
        XCTAssertEqual(TimelineRowLines.displayTitle(role: .sourceElement(kind: .link, linkHost: nil), title: ""), "")
    }

    // MARK: #5624: a row says its kind and place once

    func testReplyChapterSaysWhichReplyOnceAndNeverFolds() {
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .turnChapter, title: "Salvage rights, briefly", spokenPosition: "40 percent",
                                                    currentSpoken: nil, containsCurrent: false, nestedIn: "AI Response 2"),
                       "Chapter in AI Response 2: Salvage rights, briefly, 40 percent.")
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .turnChapter, title: "Salvage rights, briefly", spokenPosition: "40 percent",
                                                    currentSpoken: "Current chapter", containsCurrent: false, nestedIn: "AI Response 2"),
                       "Current chapter in AI Response 2. Salvage rights, briefly. Starts at 40 percent.")
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .turnChapter, title: "Salvage", spokenPosition: "40 percent",
                                                    currentSpoken: "Current chapter, 51%", containsCurrent: false, nestedIn: "AI Response 2"),
                       "Current chapter in AI Response 2, 51%. Salvage. Starts at 40 percent.")
        XCTAssertEqual(TimelineRowLines.spokenLabel(role: .turnChapter, title: " ", spokenPosition: "40 percent",
                                                    currentSpoken: nil, containsCurrent: true, nestedIn: nil),
                       "Chapter: Untitled chapter, 40 percent.", "a reply chapter never says the playhead is folded inside it")
        XCTAssertEqual(TimelineRowLines.displayTitle(role: .turnChapter, title: ""), "Untitled chapter")
        XCTAssertFalse(TimelineRowLines(role: .turnChapter).isHeader, "the headings rotor walks the item's own chapters")
    }

    func testFullCardKindNamesTheReplyOnlyWhenNested() {
        XCTAssertEqual(TimelineRowLines.fullCardKind(kind: "My Margin", nestedIn: "AI Response 2"), "My Margin in AI Response 2")
        XCTAssertEqual(TimelineRowLines.fullCardKind(kind: "My Margin", nestedIn: nil), "My Margin")
        XCTAssertEqual(TimelineRowLines.fullCardKind(kind: "My Margin", nestedIn: ""), "My Margin")
    }

    func testContentTitleDropsTheLabelTheKindLineAlreadyShows() {
        let table: [(String, String?, String, String)] = [
            // name, label, excerpt, expected words
            ("full stop", "Table 2", "Table 2. Mass loss by depth", "Mass loss by depth"),
            ("other case and colon", "Table 2", "TABLE 2: Mass loss by depth", "Mass loss by depth"),
            ("space only", "Table 2", "Table 2 Mass loss by depth", "Mass loss by depth"),
            ("label only", "Table 2", "Table 2", ""),
            ("label and full stop only", "Table 2", "Table 2.", ""),
            ("longer number kept", "Table 2", "Table 20. Mass loss by depth", "Table 20. Mass loss by depth"),
            ("no-break space", "Table 2", "Table 2.\u{00A0}Mass loss", "Mass loss"),
            ("empty excerpt", "Table 2", "", ""),
            ("no label", nil, "Table 2. Mass loss", "Table 2. Mass loss"),
            ("empty label", "", "Table 2. Mass loss", "Table 2. Mass loss"),
            ("em dash", "Figure 3", "Figure 3\u{2014}The wreck at 40 m", "The wreck at 40 m"),
            ("en dash with spaces", "Figure 3", "Figure 3 \u{2013} The wreck", "The wreck"),
            ("label elsewhere", "Table 2", "As Table 2 shows, mass falls", "As Table 2 shows, mass falls"),
            ("lookalike word", "Figure 3", "Figure 3a. The wreck", "Figure 3a. The wreck"),
            ("decimal label", "Table 2", "Table 2.5 Mass loss", "Table 2.5 Mass loss"),
            ("comma list", "Figure 3", "Figure 3,4 The wreck", "Figure 3,4 The wreck"),
            ("accented", "Tableau 2", "Tableáu 2 : Perte", "Perte"),
        ]
        for (name, label, excerpt, expected) in table {
            XCTAssertEqual(TimelineRowLines.contentTitle(label: label, excerpt: excerpt), expected, name)
        }
    }

    func testSourceRolesEachHaveTheDesignsIcon() {
        XCTAssertEqual(TimelineRowLines.sourceRoleSystemImage(.caption), "text.below.photo")
        XCTAssertEqual(TimelineRowLines.sourceRoleSystemImage(.table), "tablecells")
        XCTAssertEqual(TimelineRowLines.sourceRoleSystemImage(.footnote), "text.append")
        XCTAssertEqual(TimelineRowLines.sourceRoleSystemImage(.reference), "books.vertical")
        XCTAssertEqual(TimelineRowLines.sourceRoleSystemImage(.figureText), "photo")
    }

    // MARK: helpers

    private func spoken(_ role: TimelineRowRole, title: String? = nil, place: String = "48 percent",
                        current: String? = nil, containsCurrent: Bool = false) -> String? {
        TimelineRowLines.spokenLabel(role: role, title: title ?? self.title, spokenPosition: place,
                                     currentSpoken: current, containsCurrent: containsCurrent)
    }

    private func occurrences(of needle: String, in haystack: String) -> Int {
        haystack.components(separatedBy: needle).count - 1
    }
}
