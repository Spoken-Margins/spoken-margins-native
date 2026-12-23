import Foundation

/// How the Now screen draws the source title (#3598). While the pinned Margin card holds its slot, which it does for
/// the whole of a friend's listen, countdown between Margins included, the big title gives way to one small line.
/// The mode follows whether the slot is held, never the card's stage, so the title changes once when the listen starts
/// and once when it ends, and never per card (#3220).
public enum PlaybackTitleMode: Equatable, Sendable {
    case full
    /// One small line: the show or source name when known, else the title itself.
    case compact
    /// On its side, when the split's column left the title out (#5490 Design, 2026-12-20): the item's own title (never
    /// the show's name) in one quiet line at the top of the Now pane, so the passage under it keeps at least three lines.
    /// The full serif title filled the pane at accessibility5 and pushed the passage below it (Test Desk on 2d259c93c).
    case paneLine

    public static func choose(cardSlotHeld: Bool) -> PlaybackTitleMode {
        cardSlotHeld ? .compact : .full
    }

    /// The title's mode at the top of the Now page. `onSideTitleInColumn` is nil upright (and on an iPad), else whether
    /// the split's column drew the title. A friend's card keeps its compact line in every layout (#3598); on its side
    /// with the title left out of the column, one pane line; otherwise the full title.
    public static func choose(cardSlotHeld: Bool, onSideTitleInColumn: Bool?) -> PlaybackTitleMode {
        if cardSlotHeld { return .compact }
        if onSideTitleInColumn == false { return .paneLine }
        return .full
    }

    /// The separate show-name line under the title. The compact title already shows the show name, so it is drawn
    /// only with the full title or the pane line, which names the item, and the show appears once (#3598).
    public var showsSeparateShowLine: Bool { self != .compact }

    /// The small line. VoiceOver keeps reading the full title.
    public static func compactLine(title: String, sourceName: String?) -> String {
        showName(sourceTitle: sourceName) ?? title
    }

    /// The show or source name the Now screen draws (the separate show line, or the compact title), or nil for none.
    /// A Library row's source title falls back to the item's reference when it has no name, so it can be a
    /// `note://<id>` or a raw URL; those never reach the screen or VoiceOver (#5345). A web address shows as its site.
    public static func showName(sourceTitle: String?) -> String? {
        LibraryRowWording.readableName(sourceTitle)
    }

    /// The names Voice Control answers to on the title button. The button's accessibility label stays the full title
    /// (the journeys compare it), so in compact mode the drawn words must be added as input labels, or "Tap The Show"
    /// matches nothing (the #3849 class).
    public func voiceControlNames(title: String, sourceName: String?) -> [String] {
        let drawn = self == .compact ? Self.compactLine(title: title, sourceName: sourceName) : title
        var names: [String] = []
        for name in [drawn, title] where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        return names
    }
}
