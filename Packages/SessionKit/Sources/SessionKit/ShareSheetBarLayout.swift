import Foundation

/// How the Share Margins sheet draws its pinned send bar (#5335).
///
/// The bar holds the step line, the count ("5 of 5 selected"), Share link, Send as a file and, at standard sizes, the
/// caption under Send as a file. At AX5 on an iPhone 17 it grew to two thirds of the sheet, and the list of Margins showed
/// through a window about four lines high (Test Desk, `main` 6288d39). Sideways, the same bar took most of the short
/// sheet at any size.
///
/// Every control stays pinned in every mode. In portrait at the accessibility sizes the bar's text stops growing at AX1
/// (the Large Content Viewer shows it full size); sideways the actions share one row. In both, the caption moves to the
/// end of the scrolling content, at the listener's full size. Portrait at standard sizes is unchanged.
///
/// The link's status lines (the companion-file note, why no link was made, the takedown line, the play check's warning)
/// have no line limit, and at AX5 they could fill the sheet even with the bar's text capped (#5411). In the capped
/// modes they move to the top of the scrolling content, under the header, where each stage opens.
public enum ShareSheetBarLayout {
    public enum Mode: Equatable, Sendable, CaseIterable {
        /// Portrait (or regular height) at xSmall-xxxLarge: the bar as it was before #5335.
        case standard
        /// Portrait at AX1-AX5: the bar's text capped at AX1, the caption in the list.
        case tallAccessibility
        /// iPhone sideways (compact height) at any size: the actions on one row, the caption in the list.
        case compactHeight

        /// Whether the caption under Send as a file ("Your friend needs Spoken Margins to open a file…") is drawn in
        /// the bar. When false it is the last row of the scrolling content.
        public var fileCaptionInBar: Bool { self == .standard }

        /// Whether the link's status lines are drawn in the bar, above the main action. When false they are drawn near
        /// the top of the scrolling content (#5411).
        public var linkStatusInBar: Bool { self == .standard }

        /// Whether the count, Send as a file and the main action share one row (falling back to two rows when they
        /// don't fit the width).
        public var actionsShareOneRow: Bool { self == .compactHeight }

        /// The pinned step line's line limit at every size, with "More" for the rest. `nil` keeps the step line's own
        /// rule: the whole step below the accessibility sizes, two lines from AX1 (#3839).
        public var stepLineLimit: Int? {
            switch self {
            case .standard: nil
            case .tallAccessibility: 2
            case .compactHeight: 1
            }
        }
    }

    /// - Parameters:
    ///   - accessibilityTextSize: the listener's text size is one of the five accessibility sizes
    ///     (`DynamicTypeSize.isAccessibilitySize`), read before any cap.
    ///   - compactHeight: the vertical size class is compact (an iPhone turned sideways). It wins over the text size:
    ///     sideways, even the standard bar takes most of the sheet.
    public static func mode(accessibilityTextSize: Bool, compactHeight: Bool) -> Mode {
        if compactHeight { return .compactHeight }
        return accessibilityTextSize ? .tallAccessibility : .standard
    }
}
