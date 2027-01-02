import Foundation

/// #5836, #5873: the Library's Getting started rows for a new install. Each row is one tap to its action, ticks off
/// when that action is done, shows ticked once, and leaves. Help's Getting started group reads the same state, so the
/// two never disagree. Ticks are derived from stored facts, never stored themselves.
public enum GettingStarted {
    /// Hides the section (the ✕). Help keeps the open rows.
    public static let dismissedKey = "gettingStarted.dismissedV1"
    /// Rows already shown ticked on a Library appearance, as raw values: they are gone from the next one.
    public static let shownTickedKey = "gettingStarted.shownTickedV1"
    /// The pick screen's tile, stored at the tap (`FirstRunGuide.Tile` raw value).
    public static let pickedTileKey = "firstRun.pickedTile"

    public enum Row: String, CaseIterable, Identifiable, Hashable, Sendable {
        case margin
        /// Hear a practice recording with its pauses taken out (#7152).
        case pauses
        case follow
        case safari

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .margin: return "Make your first Margin"
            case .pauses: return MarginPauseWords.rowTitle
            case .follow: return "Follow a show you like"
            case .safari: return "Save pages from Safari"
            }
        }

        public var buttonTitle: String {
            switch self {
            case .margin, .pauses: return "Try it"
            case .follow: return "Browse"
            case .safari: return "Set up"
            }
        }

        public var accessibilityIdentifier: String { "library.gettingStarted.\(rawValue)" }
    }

    /// The listener heard both versions of a recording, or answered the first-share question from there.
    /// No dot in the key: the app keeps it in memory, and can't watch a dotted one.
    public static let heardPausesKey = "gettingStartedHeardPausesV1"

    /// The order: "Make your first Margin" first, then hearing the pauses go, then the row that fits the tile the listener picked (An article →
    /// Safari, anything else → Follow), then the other.
    public static func rows(pickedTile: FirstRunGuide.Tile?) -> [Row] {
        pickedTile == .article ? [.margin, .pauses, .safari, .follow] : [.margin, .pauses, .follow, .safari]
    }

    /// Which rows are done.
    /// - Parameters:
    ///   - heardFirstMargin: the `heardFirstMargin` step is stored.
    ///   - ownMarginCount: Margins of the listener's own in the store.
    ///   - followCount: followed sources.
    ///   - savedFromShareSheet: the `savedFromShareSheet` step is stored (not `addedFromSafari`, which an in-app link
    ///     sets too).
    ///   - heardPausesGone: `heardPausesKey` is stored, or the first-share question is answered.
    public static func ticks(heardFirstMargin: Bool, ownMarginCount: Int, followCount: Int, savedFromShareSheet: Bool,
                             heardPausesGone: Bool) -> Set<Row> {
        var done: Set<Row> = []
        if heardFirstMargin || ownMarginCount > 0 { done.insert(.margin) }
        if heardPausesGone { done.insert(.pauses) }
        if followCount > 0 { done.insert(.follow) }
        if savedFromShareSheet { done.insert(.safari) }
        return done
    }

    /// The rows a Library appearance shows: every open row, and each done row not yet shown ticked once.
    ///
    /// A row already shown ticked never comes back, whatever the ticks say now: on a cold launch the Margin and follow
    /// counts are read after the first draw, and an untick read too early must not bring a done row back (audit on
    /// 4a0580f).
    public static func visibleRows(order: [Row], ticks: Set<Row>, shownTickedOnce: Set<Row>) -> [Row] {
        order.filter { !shownTickedOnce.contains($0) }
    }

    /// The rows still to do, for Help's group and the header's count. A row the Library already showed ticked is done.
    public static func openRows(order: [Row], ticks: Set<Row>, shownTickedOnce: Set<Row> = []) -> [Row] {
        order.filter { !ticks.contains($0) && !shownTickedOnce.contains($0) }
    }

    /// Whether the Library draws the section: only on an eligible install, not dismissed, with a row to show.
    public static func isVisible(eligible: Bool, dismissed: Bool, visibleRows: [Row]) -> Bool {
        eligible && !dismissed && !visibleRows.isEmpty
    }

    /// What a Library appearance stores so its ticked rows are gone from the next one.
    public static func shownTickedAfterAppearance(previous: Set<Row>, ticks: Set<Row>) -> Set<Row> {
        previous.union(ticks)
    }

    /// A row that ticks while an appearance is on screen (#5966): the appearance keeps drawing its rows, the ticked one
    /// now ticked, and only the rows it draws join the shown-ticked set, so they are gone from the next appearance. The
    /// rows never change mid-visit: working the appearance out again read its own saved set back and dropped a row ticked
    /// earlier in the same visit as soon as a second one ticked (audit on PR #6236).
    public static func shownTickedDuringAppearance(drawnRows: [Row], previous: Set<Row>, ticks: Set<Row>) -> Set<Row> {
        previous.union(ticks.intersection(drawnRows))
    }

    /// What one Library appearance draws, and the shown-ticked set it stores so its ticked rows are gone from the next.
    public struct Appearance: Equatable, Sendable {
        public let rows: [Row]
        public let shownTicked: Set<Row>

        /// Whether the Library places the section at all. With no row left it doesn't, so no blank List cell is left
        /// behind (the audit on PR #5962).
        public var drawsSection: Bool { !rows.isEmpty }
    }

    /// One Library appearance. A section that isn't drawn (an existing install, the ✕, no row left) draws no rows and
    /// marks nothing shown.
    public static func appearance(
        eligible: Bool, dismissed: Bool, order: [Row], ticks: Set<Row>, shownTickedOnce: Set<Row>
    ) -> Appearance {
        let rows = visibleRows(order: order, ticks: ticks, shownTickedOnce: shownTickedOnce)
        guard isVisible(eligible: eligible, dismissed: dismissed, visibleRows: rows) else {
            return Appearance(rows: [], shownTicked: shownTickedOnce)
        }
        return Appearance(rows: rows, shownTicked: shownTickedAfterAppearance(previous: shownTickedOnce, ticks: ticks))
    }

    /// The header's VoiceOver label: "Getting started, 2 left".
    public static func headerAccessibilityLabel(openCount: Int) -> String {
        openCount == 0 ? "Getting started, all done" : "Getting started, \(openCount) left"
    }

    /// Reads stored raw values; unknown names are dropped.
    public static func rows(stored: [String]?) -> Set<Row> {
        Set((stored ?? []).compactMap(Row.init(rawValue:)))
    }
}
