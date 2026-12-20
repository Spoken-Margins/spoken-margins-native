import Foundation

/// Where Now's controls go in the upright player (#6166). This type only decides; `PlaybackScreen` draws.
///
/// The owner (2026-12-11, Build 39) found the row under play/pause crowded (Library, speed, Export, Share, More and Next)
/// while Now's top right was empty, and Library and Next in queue each on screen twice. His layout:
/// 1. Share and ⋯ at Now's top right, as on Timeline and Margins. The ⋯ holds Export until the end line shows it.
/// 2. Back at the top left wears the Library glyph (it has always opened the Library), so the row's Library goes.
/// 3. Speed to the left of skip back, Next in queue to the right of skip forward, and Next only when the chapter row
///    isn't already offering it.
/// 4. Export and Share in the dock only from the point where Mark complete is offered, on its line: "those could come
///    with it". They stay after Mark complete is tapped and once the item finishes.
/// The end line's Share never stands beside the end-of-item share pill (#6157): while that pill is the share callout,
/// it is the item's one end-of-item share prompt and the line leaves Share out.
public enum PlayerNowControls {
    /// Next in queue at the transport's right end: an item is queued and the chapter row's forward slot isn't already
    /// "Next in queue" (the owner: "I don't think it needs to even be visible if there's already a version of it above").
    public static func transportShowsQueueNext(hasQueuedNext: Bool, chapterRowOffersNextInQueue: Bool) -> Bool {
        hasQueuedNext && !chapterRowOffersNextInQueue
    }

    /// What the line under Add a Margin draws on Now's full dock.
    public struct EndLine: Equatable, Sendable {
        public var markComplete: Bool
        public var export: Bool
        public var share: Bool

        public init(markComplete: Bool, export: Bool, share: Bool) {
            self.markComplete = markComplete
            self.export = export
            self.share = share
        }

        public static let empty = EndLine(markComplete: false, export: false, share: false)
        public var isEmpty: Bool { !markComplete && !export && !share }

        /// Everything the line ever draws: the room it keeps before Mark complete is offered, so its arrival moves no
        /// control (#6479).
        public static let fullRoom = EndLine(markComplete: true, export: true, share: true)
    }

    /// - Parameters:
    ///   - completion: the completion offer at the playhead (`PlaybackCompletionOffer`); anything past `.notYet` means the
    ///     position says offer, whether Mark complete itself shows or the row is already complete.
    ///   - finished: the session reached the item's end.
    ///   - compact: Timeline and Margins' compact dock, whose ⋯ holds these instead.
    ///   - friendMarginPlaying: a friend's Margin is playing; the dock draws Return to Source then.
    ///   - skimPlaying: the Skim bridge is playing; the dock draws Return to Source then.
    ///   - pillIsShareCallout: the floating Margins pill is the end-of-item share callout (#6157).
    public static func endLine(
        completion: PlaybackCompletionOffer.Presence, finished: Bool, compact: Bool,
        friendMarginPlaying: Bool, skimPlaying: Bool, pillIsShareCallout: Bool
    ) -> EndLine {
        guard !compact, !friendMarginPlaying, !skimPlaying else { return .empty }
        let atEnd = finished || completion != .notYet
        return EndLine(markComplete: !finished && completion == .offered,
                       export: atEnd,
                       share: atEnd && !pillIsShareCallout)
    }

    /// The end line's three text sizes above Large, smallest first: accessibility1, 2 and 3 (#5970). The app maps an
    /// index from `endLineTextSizeIndex` to these.
    public static let endLineAccessibilitySizeCount = 3
    /// The gap between the end line's controls at accessibility sizes, where Export and Share are icons.
    public static let endLineIconSpacing = 14.0
    /// Export's and Share's icon width at accessibility sizes (their 44 pt tap target).
    public static let endLineIconWidth = 44.0

    /// The largest accessibility text size at which "Mark complete" stays on one line beside the Export and Share icons
    /// (#5970). On an iPhone SE upright at accessibility5 the line's old cap (accessibility3) wrapped the words to two
    /// lines, the dock's rows from play/pause down outgrew their room, and Mark complete sat under the pane switch.
    ///
    /// - Parameters:
    ///   - rowWidth: the end line's width, from the screen's geometry (never the line's own frame, so the answer is known
    ///     on the first layout and the line's height never changes during a listen).
    ///   - labelWidths: the Mark complete label's one-line width (glyph, gap and words) at accessibility1, 2 and 3.
    /// - Returns: the index into `labelWidths` of the largest size that fits, or nil when none does (the line then draws
    ///   at accessibility1 and lets the words wrap). The line always keeps the room of all three controls, so the answer
    ///   depends only on the width.
    public static func endLineTextSizeIndex(rowWidth: Double, labelWidths: [Double]) -> Int? {
        let icons = 2 * (endLineIconSpacing + endLineIconWidth)
        return labelWidths.indices.last { labelWidths[$0] + icons <= rowWidth }
    }

    /// Whether Now's ⋯ lists Export: only while the end line doesn't draw it, so the pane has one Export door (#5601).
    public static func menuIncludesExport(endLine: EndLine) -> Bool { !endLine.export }
}
