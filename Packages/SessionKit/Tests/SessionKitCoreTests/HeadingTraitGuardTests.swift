import XCTest
import SessionKitTestInputs

/// #3729: the Headings rotor jumps between sections only where a title carries the heading trait. #1916 marked the
/// screen titles; these guards cover the section titles it left: the item screen's sections, the Live session's headlines,
/// the Margins tab's item groups and the share extension's title.
final class HeadingTraitGuardTests: XCTestCase {
    /// The file's lines, comments blanked (#4306): a trait that only a comment mentions is not a trait. Line numbers match the file.
    private func source(_ input: TestInputs.Input, _ name: String, keepComments: Bool = false) throws -> [String] {
        let directory = try TestInputs.directory(input)
        let text = try String(contentsOf: directory.appending(path: name), encoding: .utf8)
        return (keepComments ? text : TestInputs.withoutComments(text)).components(separatedBy: "\n")
    }

    /// The item screen's `sectionHeading` is used for Recent Margins, Listening sessions, Chapters and the Listening Map.
    func testSourceTextEveryItemScreenSectionHeadingCarriesTheHeaderTrait() throws {
        var found = 0
        for name in ["ExperienceItemDetailScreen.swift", "ExperienceReactionsScreen.swift"] {
            let lines = try source(.appSources, name)
            let starts = lines.indices.filter { lines[$0].contains("func sectionHeading(") }
            found += starts.count
            for start in starts {
                let body = lines[start..<min(start + 6, lines.count)].joined(separator: "\n")
                XCTAssertTrue(body.contains(".accessibilityAddTraits(.isHeader)"), "\(name): sectionHeading at line \(start + 1) has no heading trait")
            }
        }
        XCTAssertGreaterThanOrEqual(found, 3, "the scan must find every sectionHeading")
    }

    /// Every headline on the Live session screens is a section title, except the one marked as a field label.
    /// The screen drawn like playback (#3491) keeps the setup field label, "End Session", and the ended cards' serif
    /// titles, "Session ended" and "Practice done" (#4678), whose trait is on the line after the font.
    func testEveryLiveSessionHeadlineCarriesTheHeaderTrait() throws {
        let lines = try source(.appSources, "LiveSessionView.swift")
        let commented = try source(.appSources, "LiveSessionView.swift", keepComments: true)  // the field-label mark is a comment
        let headlines = lines.indices.filter {
            lines[$0].contains(".font(.headline)") || lines[$0].contains(".font(.system(.title3, design: .serif)")
        }
        XCTAssertGreaterThanOrEqual(headlines.count, 4, "the scan must see the headlines")
        for index in headlines where !commented[index].contains("a field label") {
            let near = lines[index..<min(index + 3, lines.count)].joined(separator: "\n")
            XCTAssertTrue(near.contains(".isHeader"), "LiveSessionView.swift:\(index + 1) is a headline without the heading trait")
        }
    }

    /// An item's group title in the Margins tab is a button that opens the item, and also a heading.
    func testTheMarginsTabGroupTitleIsAButtonAndAHeading() throws {
        let lines = try source(.appSources, "ExperienceMarginsScreen.swift")
        let identifier = try XCTUnwrap(lines.firstIndex { $0.contains("margins.openItem.") && $0.contains("accessibilityIdentifier") })
        let traits = lines[max(0, identifier - 2)...identifier].joined(separator: "\n")
        XCTAssertTrue(traits.contains(".isButton") && traits.contains(".isHeader"), "the group title must keep .isButton and add .isHeader")
    }

    /// The pinned Margin card's headline is the card's title.
    func testThePinnedMarginCardHeadlineIsAHeading() throws {
        let lines = try source(.appSources, "PinnedMarginCardView.swift")
        let start = try XCTUnwrap(lines.firstIndex { $0.contains("Text(card.headline)") })
        let body = lines[start..<min(start + 4, lines.count)].joined(separator: "\n")
        XCTAssertTrue(body.contains(".accessibilityAddTraits(.isHeader)"), "the card headline has no heading trait")
    }

    /// UIKit: the share extension's title label.
    func testTheShareExtensionTitleHasTheHeaderTrait() throws {
        let lines = try source(.appShareExtension, "Sources/SourceLinkShareViewController.swift")
        XCTAssertTrue(lines.contains { $0.contains("titleLabel.accessibilityTraits.insert(.header)") })
    }
}
