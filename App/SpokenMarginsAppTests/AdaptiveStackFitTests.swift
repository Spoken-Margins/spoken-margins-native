import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// #3897: an `AdaptiveStack` row never squeezes a button label into a broken word. Below the accessibility sizes it
/// is a row only when every label fits on one line each; otherwise it is a column. Each row here is rendered at the
/// default and the largest ordinary text size, 375 pt wide (the narrowest iOS 26 runs on) less 16 pt of padding on
/// each side, and its height must be exactly one line of buttons (a row) or exactly the same buttons stacked (a
/// column). A height between the two is a label wrapped inside a narrow button, which is what the share step's
/// "Return to recipient preview" beside "Open system share sheet" did. These are renderings of the container, with
/// the labels the app's rows carry, not screenshots of the screens.
@MainActor
final class AdaptiveStackFitTests: XCTestCase {
    private static let width: CGFloat = 343
    private static let spacing: CGFloat = 12
    private static let ordinarySizes: [DynamicTypeSize] = [.large, .xxxLarge]

    /// The labels the app's `AdaptiveStack` rows carry: the share step, the review step's old three-button row, and
    /// the editors' Undo/Redo rows.
    private static let rows: [(name: String, labels: [String])] = [
        ("share step", ["Return to recipient preview", "Open system share sheet"]),
        ("three buttons", ["Back to selection", "Send as a file", "Preview what your friend gets"]),
        ("undo and redo", ["Undo", "Redo", "Undo all edits"]),
        ("prepare queue", ["Prioritize", "Prepare Now", "Don't Prepare"]),
    ]

    func testEveryRowIsOneLineOfButtonsOrTheSameButtonsStacked() {
        for size in Self.ordinarySizes {
            let oneLine = height(of: buttons(["Back"], stacked: false), size: size)
            for row in Self.rows {
                let adaptive = height(
                    of: AdaptiveStack(spacing: Self.spacing) { self.buttonViews(row.labels) },
                    size: size
                )
                let stacked = height(of: buttons(row.labels, stacked: true), size: size)
                let isRowOfOneLines = abs(adaptive - oneLine) <= 2
                let isColumn = abs(adaptive - stacked) <= 2
                XCTAssertTrue(
                    isRowOfOneLines || isColumn,
                    "\(size), \(row.name): the row is \(adaptive) pt high; one line of buttons is \(oneLine) pt and the buttons stacked are \(stacked) pt, so a label wrapped inside a narrow button"
                )
            }
        }
    }

    func testLongLabelsBecomeAColumnAndShortOnesStayARow() {
        for size in Self.ordinarySizes {
            let oneLine = height(of: buttons(["Back"], stacked: false), size: size)
            let longLabels = ["Return to recipient preview", "Open system share sheet"]
            let long = height(of: AdaptiveStack(spacing: Self.spacing) { self.buttonViews(longLabels) }, size: size)
            XCTAssertGreaterThan(long, oneLine * 1.5, "\(size): two long labels still share one row")

            let shortLabels = ["Undo", "Redo"]
            let short = height(of: AdaptiveStack(spacing: Self.spacing) { self.buttonViews(shortLabels) }, size: size)
            XCTAssertEqual(short, oneLine, accuracy: 2, "\(size): two short labels were stacked, so a row that fits changed shape")
        }
    }

    /// An `AdaptiveSpacer` in a column draws nothing, whether the column came from the text size or from labels that
    /// did not fit, so the column is no taller than the buttons and the gaps between them.
    func testASpacerAddsNoHeightWhenTheRowBecomesAColumn() {
        for size in Self.ordinarySizes {
            let labels = ["Return to recipient preview", "Open system share sheet"]
            let withSpacer = height(
                of: AdaptiveStack(spacing: Self.spacing) {
                    Button(labels[0]) {}.buttonStyle(.bordered)
                    AdaptiveSpacer()
                    Button(labels[1]) {}.buttonStyle(.bordered)
                },
                size: size
            )
            let without = height(of: buttons(labels, stacked: true, withIcons: false), size: size)
            XCTAssertEqual(withSpacer, without, accuracy: 2, "\(size): the spacer added height to the column")
        }
    }

    /// #5334: at the largest text size the share sheet's back button read "Back to", with "selection" dropped and no
    /// ellipsis, so it no longer said where it went. Its title is too long for one line at that size on the narrowest
    /// phone, so it needs two lines. Rendered on its own with no height limit the button already took two lines (a
    /// hosted run of this file without the fix passed), so the sheet must have offered it less height than that and
    /// the label took it. Here it is offered one line's height, as a squeezed container would, and must still keep its
    /// whole title: at least two lines high. "Back" alone is one line. The offer goes through `OfferedHeight`, which
    /// reports the button's own answer: an `ImageRenderer` given a height draws exactly that height whatever the view
    /// answers (a hosted run with the fix came back 63.5 pt for a 63.5 pt offer), so it can't be the one offering.
    func testTheShareSheetBackButtonKeepsItsWholeTitleWhenOfferedOneLine() {
        let size = DynamicTypeSize.accessibility5
        let oneLine = height(of: Build23BackToSelectionButton(identifier: "back", title: "Back", action: {}), size: size)
        XCTAssertGreaterThan(oneLine, 0, "the back button did not render")
        for title in ["Back to selection", ShareReviewCardWords.backToYourMargins] {
            let button = Build23BackToSelectionButton(identifier: "back", title: title, action: {})
            let whole = height(of: OfferedHeight(height: oneLine) { button }, size: size)
            XCTAssertGreaterThan(
                whole, oneLine * 1.5,
                "\(size): offered one line (\(oneLine) pt), \"\(title)\" took \(whole) pt, so the rest of its title was cut off"
            )
        }
    }

    /// #5412: at the largest text size the Share Margins select step's "Select all shown" and "Select none shown" were
    /// cut at the right edge. Each label is wider than the card there, and the wrapping layout placed each button at its
    /// one-line width, past the edge. Here each button is placed by the real layout, 343 pt wide, through
    /// `PlacementProbe`, which records the size it was placed at and the height it needs at that width. At AX5 each
    /// must fit inside the width and get the whole height its label needs; at the ordinary sizes each must keep its
    /// one-line size, as before the fix.
    func testTheSelectShownButtonsWrapInsideTheWidthAtTheLargestTextSize() {
        let titles = [Build23SelectShownButtons.selectAllTitle, Build23SelectShownButtons.selectNoneTitle]
        for size in [DynamicTypeSize.accessibility5] + Self.ordinarySizes {
            let record = PlacementRecord()
            _ = height(
                of: Build23WrappingLayout(spacing: 8) {
                    ForEach(titles, id: \.self) { title in
                        PlacementProbe(name: title, record: record) { Button(title) {}.buttonStyle(.bordered) }
                    }
                },
                size: size
            )
            for title in titles {
                guard let placement = record.placements[title] else {
                    XCTFail("\(size): \"\(title)\" was not placed")
                    continue
                }
                XCTAssertLessThanOrEqual(
                    placement.frame.maxX, Self.width + 0.5,
                    "\(size): \"\(title)\" was placed at \(placement.frame), past the \(Self.width) pt width, so it is cut at the edge"
                )
                XCTAssertGreaterThanOrEqual(
                    placement.frame.height, placement.needed.height - 0.5,
                    "\(size): \"\(title)\" was placed \(placement.frame.height) pt high but needs \(placement.needed.height) pt at that width, so its label is cut"
                )
                if size == .accessibility5 {
                    XCTAssertGreaterThan(
                        placement.oneLine.width, Self.width,
                        "\(size): \"\(title)\" fits on one line, so this no longer tests a label wider than the card"
                    )
                } else {
                    XCTAssertEqual(
                        placement.frame.size.width, placement.oneLine.width, accuracy: 0.5,
                        "\(size): \"\(title)\" is not at its one-line width, so the ordinary sizes changed"
                    )
                    XCTAssertEqual(
                        placement.frame.size.height, placement.oneLine.height, accuracy: 0.5,
                        "\(size): \"\(title)\" is not at its one-line height, so the ordinary sizes changed"
                    )
                }
            }
        }
    }

    /// The probe above wraps the same buttons the app draws: the real `Build23SelectShownButtons` renders as high as the
    /// probed layout at every size.
    func testTheRealSelectShownButtonsMatchTheProbedLayout() {
        let titles = [Build23SelectShownButtons.selectAllTitle, Build23SelectShownButtons.selectNoneTitle]
        for size in [DynamicTypeSize.accessibility5] + Self.ordinarySizes {
            let real = height(of: Build23SelectShownButtons(selectAll: {}, selectNone: {}), size: size)
            let probed = height(
                of: Build23WrappingLayout(spacing: 8) {
                    ForEach(titles, id: \.self) { title in
                        PlacementProbe(name: title, record: PlacementRecord()) { Button(title) {}.buttonStyle(.bordered) }
                    }
                },
                size: size
            )
            XCTAssertGreaterThan(real, 0, "\(size): the select buttons did not render")
            XCTAssertEqual(real, probed, accuracy: 0.5, "\(size): the app's select buttons are not the ones the probe measures")
        }
    }

    // MARK: - Rendering

    @ViewBuilder
    private func buttonViews(_ labels: [String]) -> some View {
        ForEach(labels, id: \.self) { label in
            Button(label, systemImage: "arrow.left") {}.buttonStyle(.bordered)
        }
    }

    private func buttons(_ labels: [String], stacked: Bool, withIcons: Bool = true) -> some View {
        let content = ForEach(labels, id: \.self) { label in
            Button {
            } label: {
                if withIcons { Label(label, systemImage: "arrow.left") } else { Text(label) }
            }
            .buttonStyle(.bordered)
        }
        return Group {
            if stacked {
                VStack(alignment: .leading, spacing: Self.spacing) { content }
            } else {
                HStack(spacing: Self.spacing) { content }
            }
        }
    }

    private func height(of view: some View, size: DynamicTypeSize) -> CGFloat {
        let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
        renderer.proposedSize = ProposedViewSize(width: Self.width, height: nil)
        renderer.scale = 2
        return renderer.uiImage?.size.height ?? 0
    }
}

/// Offers its one subview a fixed height, as a squeezed container in a sheet would, and takes the height the subview
/// answers with, so a rendering's height is the subview's own answer, not the offer.
private struct OfferedHeight: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

/// Places its one subview where it is placed and records that frame, the size the subview needs at that width, and its
/// one-line size, so a test can tell a label that runs past the edge or is cut short from a whole one.
private struct PlacementProbe: Layout {
    let name: String
    let record: PlacementRecord

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        record.placements[name] = PlacementRecord.Placement(
            frame: bounds,
            needed: subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)),
            oneLine: subview.sizeThatFits(.unspecified)
        )
    }
}

private final class PlacementRecord: @unchecked Sendable {
    struct Placement {
        let frame: CGRect
        let needed: CGSize
        let oneLine: CGSize
    }

    var placements: [String: Placement] = [:]
}

/// #6145: at the largest text size the first-run article sheet cut "Save pages from Safari" to "Save pa…" and its "An
/// article" title at the top, and the Save from Safari coach's step numbers spilled out of their circles. The sheet
/// was a fixed 376 pt high, so its content was squeezed; the circles were a fixed 26 pt. These render the pieces the
/// app draws, 343 pt wide, not screenshots of the screens.
@MainActor
final class FirstRunArticleSheetFitTests: XCTestCase {
    private static let width: CGFloat = 343

    /// Offered one line's height, as a squeezed sheet would, the button keeps its whole title: more than one line at
    /// AX5, where "Save pages from Safari" is wider than the sheet. At the default size it is one line, as before.
    func testTheSaveFromSafariButtonKeepsItsWholeTitleWhenOfferedOneLine() {
        let oneLineButton = Button("Back", systemImage: "safari") {}
            .font(.body.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.large)
        let size = DynamicTypeSize.accessibility5
        let oneLine = height(of: oneLineButton, size: size)
        XCTAssertGreaterThan(oneLine, 0, "the one-line button did not render")
        let whole = height(of: OfferedHeight(height: oneLine) { FirstRunSaveFromSafariButton {} }, size: size)
        XCTAssertGreaterThan(
            whole, oneLine * 1.5,
            "\(size): offered one line (\(oneLine) pt), \"\(SaveFromSafariCoach.title)\" took \(whole) pt, so its title was cut to one line"
        )

        let defaultOneLine = height(of: oneLineButton, size: .large)
        let defaultButton = height(of: FirstRunSaveFromSafariButton {}, size: .large)
        XCTAssertEqual(defaultButton, defaultOneLine, accuracy: 2, "default size: the button is no longer one line")
    }

    /// At the accessibility sizes the sheet opens full height; below them it keeps today's 376 pt and full height.
    func testTheArticleSheetOpensFullHeightAtTheAccessibilitySizes() {
        for size in [DynamicTypeSize.accessibility1, .accessibility3, .accessibility5] {
            XCTAssertEqual(FirstRunArticleSheet.detents(for: size), [.large], "\(size): the sheet still opens 376 pt high")
        }
        for size in [DynamicTypeSize.large, .xxxLarge] {
            XCTAssertEqual(FirstRunArticleSheet.detents(for: size), [.height(376), .large], "\(size): the ordinary sheet changed")
        }
    }

    /// With the tasters under Paste (#6005) the sheet opens at half height, and still full height at the accessibility sizes.
    func testTheArticleSheetOpensTallerWithTasters() {
        XCTAssertEqual(FirstRunArticleSheet.detents(for: .large, showsTasters: true), [.medium, .large])
        XCTAssertEqual(FirstRunArticleSheet.detents(for: .accessibility3, showsTasters: true), [.large])
    }

    /// A step's circle is at least as high as its number at every size, so the number stays inside it; at the
    /// default size it is the 26 pt circle it was.
    func testAStepNumberStaysInsideItsCircle() {
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5] {
            let circle = height(of: SaveFromSafariStepNumber(number: 3, isLit: false), size: size)
            let number = height(of: Text("3").font(.subheadline.weight(.semibold)), size: size)
            XCTAssertGreaterThan(number, 0, "\(size): the number did not render")
            XCTAssertGreaterThanOrEqual(circle, number, "\(size): the circle is \(circle) pt, the number \(number) pt, so it spills out")
        }
        XCTAssertEqual(height(of: SaveFromSafariStepNumber(number: 3, isLit: false), size: .large), 26, accuracy: 0.5)
    }

    private func height(of view: some View, size: DynamicTypeSize) -> CGFloat {
        let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
        renderer.proposedSize = ProposedViewSize(width: Self.width, height: nil)
        renderer.scale = 2
        return renderer.uiImage?.size.height ?? 0
    }
}

/// Your AI's row labels at the largest text size (#6367): "Paste your AI's reply" ended in "…" and "Choose a file" broke
/// inside a word at AX5, as system `Label`s beside their icons, even with #5682's vertical `fixedSize`.
@MainActor
final class YourAIRowLabelFitTests: XCTestCase {
    /// About a Form row's content width on a 393 pt iPhone.
    private static let width: CGFloat = 320

    /// At AX5 the title takes more than one line under its icon, even where a container limits text to one line;
    /// at the default size it is one line beside the icon, as before.
    func testTheTitleWrapsInFullAtAX5AndStaysOneLineAtTheDefaultSize() {
        let title = YourAIWords.pasteReply
        let ax5 = DynamicTypeSize.accessibility5
        let oneLine = height(of: Text("Paste"), size: ax5)
        XCTAssertGreaterThan(oneLine, 0, "the one-line text did not render")
        let stacked = height(of: YourAIRowLabel(title: title, systemImage: "doc.on.clipboard", stacked: true).lineLimit(1), size: ax5)
        XCTAssertGreaterThan(stacked, oneLine * 2.5,
                             "AX5: \"\(title)\" took \(stacked) pt, at most icon and one line (\(oneLine) pt): cut short")

        let defaultLine = height(of: Text("Paste"), size: .large)
        let defaultRow = height(of: YourAIRowLabel(title: title, systemImage: "doc.on.clipboard", stacked: false), size: .large)
        XCTAssertGreaterThan(defaultRow, 0, "default size: the row did not render")
        XCTAssertLessThan(defaultRow, defaultLine * 1.6, "default size: the row took \(defaultRow) pt, more than one line")
    }

    private func height(of view: some View, size: DynamicTypeSize) -> CGFloat {
        let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
        renderer.proposedSize = ProposedViewSize(width: Self.width, height: nil)
        renderer.scale = 2
        return renderer.uiImage?.size.height ?? 0
    }
}

/// The collection screen's header buttons at the largest text size (#6404): the Desk saw "Add to Que…" at AX5, a system
/// `Label` in a bordered button carrying a vertical `fixedSize`. Each button is offered the column's width, with and
/// without a container's one-line limit, and must take the same height both ways, so the limit cut nothing. At the default size `WholeTitleLabel` must be exactly the height the old system `Label` was.
@MainActor
final class CollectionHeaderButtonsFitTests: XCTestCase {
    /// iPhone 17 and iPhone SE widths less the screen's 16 pt padding on each side.
    private static let widths: [CGFloat] = [370, 343]

    func testEachHeaderTitleWrapsInFullAtAX5() {
        let ax5 = DynamicTypeSize.accessibility5
        let queue = LibraryBulkAction.addToQueue
        for width in Self.widths {
            let free = height(of: Button {} label: { WholeTitleLabel(queue.title, systemImage: queue.symbol) }
                .buttonStyle(.bordered), size: ax5, width: width)
            let limited = height(of: Button {} label: { WholeTitleLabel(queue.title, systemImage: queue.symbol) }
                .buttonStyle(.bordered).lineLimit(1), size: ax5, width: width)
            XCTAssertGreaterThan(free, 0, "\(queue.title) did not render")
            XCTAssertEqual(limited, free, accuracy: 0.5,
                           "\(width) pt: under a one-line limit \"\(queue.title)\" took \(limited) pt, not its whole \(free) pt: cut short")
            for plan in [LibraryCollectionPlayPlan.Label.playAgain, .continue, .start] {
                let free = height(of: Button {} label: { WholeTitleLabel(plan.rawValue, systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle()), size: ax5, width: width)
                let limited = height(of: Button {} label: { WholeTitleLabel(plan.rawValue, systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle()).lineLimit(1), size: ax5, width: width)
                XCTAssertGreaterThan(free, 0, "\(plan.rawValue) did not render")
                XCTAssertEqual(limited, free, accuracy: 0.5, "\(width) pt: \"\(plan.rawValue)\" was cut under a one-line limit")
            }
        }
    }

    /// No word of a header title is wider than its button at AX5, so a title wraps between words and never inside one
    /// ("Con / tinue", #1939). The title sits under its icon there, so its room is the width less the button's padding
    /// (16 pt a side for Play All, about 12 for a bordered button).
    func testNoHeaderWordIsWiderThanItsRoomAtAX5() {
        let ax5 = DynamicTypeSize.accessibility5
        let width = Self.widths.min() ?? 343
        let playWords = [LibraryCollectionPlayPlan.Label.playAgain, .continue, .start].flatMap { $0.rawValue.split(separator: " ") }
        let checks: [(words: [Substring], font: Font, padding: CGFloat)] = [
            (playWords, .headline, 32),
            (LibraryBulkAction.addToQueue.title.split(separator: " "), .body, 24),
        ]
        for check in checks {
            let room = width - check.padding
            for word in check.words {
                let wide = size(of: Text(String(word)).font(check.font).fixedSize(), size: ax5).width
                XCTAssertLessThanOrEqual(wide, room, "AX5, \(width) pt: \"\(word)\" is \(wide) pt, the button has \(room) pt")
            }
        }
    }

    func testTheDefaultSizeLooksAsBefore() {
        for size in [DynamicTypeSize.large, .xxxLarge] {
            let before = height(of: Button {} label: {
                Label(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol)
                    .fixedSize(horizontal: false, vertical: true)
            }.buttonStyle(.bordered), size: size, width: Self.widths[0])
            let after = height(of: Button {} label: {
                WholeTitleLabel(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol)
            }.buttonStyle(.bordered), size: size, width: Self.widths[0])
            XCTAssertGreaterThan(before, 0, "\(size): the old label did not render")
            XCTAssertEqual(after, before, accuracy: 0.5, "\(size): the header button's height changed")
        }
    }

    private func height(of view: some View, size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = 2
        return renderer.uiImage?.size.height ?? 0
    }

    private func size(of view: some View, size: DynamicTypeSize) -> CGSize {
        let renderer = ImageRenderer(content: view.environment(\.dynamicTypeSize, size))
        renderer.scale = 1
        return renderer.uiImage?.size ?? .zero
    }
}
