import Foundation

/// The player's dock per pane (#5803).
///
/// On every pane the dock drew the chapter row, the scrubber, the transport, the Library · speed · Export · Share · More
/// row and Add a Margin, so on Timeline and Margins the list kept about half the screen, and at accessibility5 not one
/// whole Margin. The owner: Timeline and Margins should be "a much more comfortable place to actually glance and review
/// information visually", while Now stays "the more comfortable, detailed way of viewing and controlling the nuances of
/// playback". So Now keeps the full dock, and Timeline and Margins draw a compact one: a thin progress line, the time
/// beside back, play and forward, then Add a Margin, then the pane switch. The switch is the dock's bottom row on every
/// pane, so it never jumps.
///
/// This type only decides and measures; the app draws (`PlaybackScreen`). It never touches playback.
public enum PlayerDockLayout {
    public enum Pane: Equatable, Sendable, CaseIterable {
        case now, timeline, margins
    }

    public enum Form: Equatable, Sendable {
        /// Every row, as Now has always drawn them.
        case full
        /// The progress line, the time with the transport, and Add a Margin.
        case compact
        /// No dock: the Timeline editor has the keyboard (#4043).
        case hidden
    }

    /// The dock for a pane. The landscape split folds its column the same way, so a listener who turns the phone sees the
    /// same controls on the same pane.
    public static func decide(pane: Pane, editorHidesDock: Bool) -> Form {
        if editorHidesDock { return .hidden }
        return pane == .now ? .full : .compact
    }

    // MARK: The time beside the transport

    /// "30:25 / 41:36": elapsed and total, the owner's "the time in line with the play/pause button" (#5803), in the
    /// player's `m:ss` or `h:mm:ss`.
    public static func mediaTime(elapsedMs: Int, durationMs: Int) -> String {
        let total = max(durationMs, 0)
        return "\(clock(min(max(elapsedMs, 0), total))) / \(clock(total))"
    }

    /// What VoiceOver reads for `mediaTime`: "30 minutes 25 seconds of 41 minutes 36 seconds".
    public static func mediaTimeSpoken(elapsedMs: Int, durationMs: Int) -> String {
        let total = max(durationMs, 0)
        return "\(spoken(min(max(elapsedMs, 0), total))) of \(spoken(total))"
    }

    /// An article or paper: "49% · 6m left", the two strings Now's text scrubber shows, joined. With no estimate, the
    /// percent alone.
    public static func textTime(percent: Int, remaining: String?) -> String {
        let percentText = "\(min(max(percent, 0), 100))%"
        guard let remaining, !remaining.isEmpty else { return percentText }
        return "\(percentText) · \(remaining)"
    }

    /// The player's `m:ss` or `h:mm:ss` (the app's `formatPlaybackTime`).
    public static func clock(_ milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds / 1_000)
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%d:%02d", minutes, seconds)
    }

    private static func spoken(_ milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds / 1_000)
        let parts: [(Int, String)] = [
            (totalSeconds / 3_600, "hour"), ((totalSeconds % 3_600) / 60, "minute"), (totalSeconds % 60, "second"),
        ]
        let said = parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return said.isEmpty ? "0 seconds" : said.joined(separator: " ")
    }

    // MARK: Sizes

    /// The compact transport's buttons: the landscape split column's 44 / 56 (#5490) at every text size; only the
    /// glyphs grow. Each is still a 44 pt target.
    public static let compactSkipDiameter: Double = 44
    public static let compactPlayDiameter: Double = 56
    public static let compactTransportSpacing: Double = 16
    /// The transport's width: back, play and forward with their gaps.
    public static let compactTransportWidth: Double =
        compactSkipDiameter * 2 + compactPlayDiameter + compactTransportSpacing * 2
    /// The gap between the time and the transport when they share a row.
    public static let timeToTransport: Double = 12
    /// The progress line along the compact dock's top edge, in place of the full dock's 1 pt hairline.
    public static let progressLineHeight: Double = 3
    /// The space under the line before the transport's row: part of the tap band that opens Now.
    public static let underProgressLine: Double = 8
    /// The gap between the transport and Add a Margin, and between Add a Margin and the switch.
    public static let transportToMarginRow: Double = 10
    public static let marginRowToSwitch: Double = 16
    /// The pane switch: 44 pt slots in a 52 pt row (`PlaybackPaneSwitchView`).
    public static let switchHeight: Double = 52
    /// The largest size the compact time's words grow to. Past it a long press shows them full size (the Large Content
    /// Viewer), as the pill and the bar labels do: at accessibility5 the time alone took 64 pt of the list's room.
    public static let timeTextCap: TextSize = .accessibility2
    /// The largest size the compact transport's glyphs grow to. The circles never grow, so a glyph past half a skip
    /// circle's width is clipped: at accessibility5 "gobackward.15" lost its arrow and back read the same as forward
    /// (Test Desk on 8de22e4). Past the cap a long press shows the button full size (the Large Content Viewer).
    public static let compactGlyphCap: TextSize = .xLarge
    /// Now's skip circles (the full dock's transport).
    public static let fullSkipDiameter: Double = 62
    /// The largest size a text item's skip icon (a chevron beside the lines) grows to on Now. Past it the icon outgrew
    /// the 62 pt circle and lost its arrowheads at accessibility5 (#5979).
    public static let textSkipIconCap: TextSize = .xxxLarge

    /// An estimate of the text skip icon's width (`PlaybackTextSkipIcon`): a bold `.caption` chevron (about 0.6 of its
    /// point size), a 3 pt gap, and the lines or "¶" at the button's style (about 1.2 of its point size). The ratios are
    /// estimates from the SF Symbols' proportions, not measured on a device.
    public static func textSkipIconWidth(size: TextSize, glyphPoints: Double) -> Double {
        size.caption * 0.6 + 3 + glyphPoints * 1.2
    }

    /// Whether a glyph `width` wide sits inside a circle with 3 pt to spare on each side.
    public static func glyphFits(width: Double, diameter: Double) -> Bool {
        width <= diameter - 6
    }

    /// Whether the time sits beside the transport. It never does at accessibility sizes; otherwise it does when it fits,
    /// and on its own line above the centred transport when it doesn't (never cut off).
    public static func timeSitsBesideTransport(timeWidth: Double, rowWidth: Double, accessibilitySize: Bool) -> Bool {
        guard !accessibilitySize else { return false }
        return timeWidth + timeToTransport + compactTransportWidth <= rowWidth
    }

    // MARK: The height model (Done when 3)

    /// The Dynamic Type sizes, with Apple's point sizes for the two text styles the compact dock draws.
    public enum TextSize: Int, Comparable, Sendable, CaseIterable {
        case xSmall, small, medium, large, xLarge, xxLarge, xxxLarge
        case accessibility1, accessibility2, accessibility3, accessibility4, accessibility5

        public static func < (lhs: TextSize, rhs: TextSize) -> Bool { lhs.rawValue < rhs.rawValue }

        public var isAccessibilitySize: Bool { self >= .accessibility1 }

        /// `.subheadline`, the time's style.
        public var subheadline: Double {
            [12, 13, 14, 15, 17, 19, 21, 25, 30, 36, 42, 49][rawValue]
        }

        /// `.caption`, the text skip icon's chevron.
        public var caption: Double {
            [11, 11, 11, 12, 13, 15, 17, 20, 24, 29, 34, 40][rawValue]
        }

        /// `.title2`, Now's transport glyphs.
        public var title2: Double {
            [19, 20, 21, 22, 24, 26, 28, 34, 39, 44, 50, 56][rawValue]
        }

        /// `.title3`, the compact transport's glyphs.
        public var title3: Double {
            [17, 18, 19, 20, 22, 24, 26, 31, 37, 43, 49, 55][rawValue]
        }

        /// `.headline`, Add a Margin's style.
        public var headline: Double {
            [14, 15, 16, 17, 19, 21, 23, 28, 33, 40, 47, 53][rawValue]
        }
    }

    /// The Next Margin pill's lane: the pill at its own cap (`.xxxLarge`, one line, a 44 pt target), its 6 pt bottom
    /// padding, and 6 pt above it.
    public static let laneHeight: Double = 44 + 6 + 6

    /// The compact dock's height at a text size, from the progress line to the switch, plus the bottom safe area and,
    /// while a Margin is ahead, the pill's lane. The lane is part of the dock's inset, so the list ends above the pill
    /// rather than under it (#5775). The rows are a ceiling: the time on its own line at its capped size, and the Margin
    /// row at 1.3 times its headline plus its padding.
    public static func compactHeight(size: TextSize, timeBeside: Bool, bottomSafeArea: Double, laneShowing: Bool) -> Double {
        let timeSize = min(size, timeTextCap).subheadline
        let timeLine = timeBeside ? 0 : timeSize * 1.3
        let marginRow = max(52, size.headline * 1.3 + 22)
        return progressLineHeight + underProgressLine + timeLine + compactPlayDiameter + transportToMarginRow
            + marginRow + marginRowToSwitch + switchHeight + max(bottomSafeArea, 0) + (laneShowing ? laneHeight : 0)
    }

    /// The list's height under a bar of `topBar` (status bar and navigation bar) with the compact dock under it.
    public static func compactPaneHeight(
        screenHeight: Double, topBar: Double, size: TextSize, timeBeside: Bool, bottomSafeArea: Double, laneShowing: Bool
    ) -> Double {
        screenHeight - topBar
            - compactHeight(size: size, timeBeside: timeBeside, bottomSafeArea: bottomSafeArea, laneShowing: laneShowing)
    }
}
