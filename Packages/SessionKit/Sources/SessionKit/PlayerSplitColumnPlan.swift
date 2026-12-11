import Foundation

/// What the landscape split's controls column draws, in one order of giving way (#5623 Design of 2026-12-10).
///
/// Each part of the column used to decide on its own whether it fit: the title first, then the rows got what was left,
/// so whatever came last lost, and that was Record (#6023, #5976), or the Next Margin pill floated over the Margins pane
/// while a cut one-line title held its room. Now one plan decides every part from the measured room.
///
/// - The core never gives way: Back · Share · ⋯, the bar with its times, the transport, and the Margin row (or Return to
///   Source in its place). It is not an input to give way; it is what the room is measured against.
/// - On Now, first to last: the show's name, then the title (both to the top of the Now page), then Now's own row
///   (speed, Export, Mark complete), which folds into ⋯.
/// - On Timeline and Margins: the show's name, then the title or the pill. The pill wins whenever a Margin is ahead.
///
/// This type only decides; the app measures and draws (`PlaybackScreen`). It never touches playback.
public struct PlayerSplitColumnPlan: Equatable, Sendable {
    /// The show's name under the title, in the column.
    public var showLine: Bool
    /// The item's title at the column's top.
    public var title: Bool
    /// Where the Next Margin pill sits: `.columnLane` (above the progress line) or `.overPane`. Always `.overPane` on Now.
    public var pill: PlayerPillPlacement
    /// Now's own row is not drawn; its speed, Export and Mark complete are in ⋯.
    public var nowFolded: Bool

    public init(showLine: Bool, title: Bool, pill: PlayerPillPlacement, nowFolded: Bool) {
        self.showLine = showLine
        self.title = title
        self.pill = pill
        self.nowFolded = nowFolded
    }

    /// The heights the plan is decided from, in points, measured as drawn when the key settles.
    public struct Inputs: Equatable, Sendable {
        /// The column under its Back row.
        public var column: Double
        /// The guided-start line, drawn and counted whenever it shows.
        public var eyebrow: Double
        /// The rows that never give way: the bar and times, the transport and the Margin row, with their gaps.
        public var core: Double
        /// Now's own row with its gap; 0 on Timeline and Margins.
        public var nowRow: Double
        /// Whether Now's own row fits on one line at the column's width, "Mark complete" counted whether it shows or not.
        public var nowRowFitsWidth: Bool
        /// The title block alone and with the show's name under it, nil when it can't be drawn whole.
        public var titleOnly: Double?
        public var titleWithShow: Double?
        /// The pill's lane (`PlayerDockLayout.laneHeight`).
        public var lane: Double
        /// Whether a Margin is ahead, so the pill shows (`.next`, `.off` or `.secondListen`).
        public var marginAhead: Bool

        public init(
            column: Double, eyebrow: Double, core: Double, nowRow: Double = 0, nowRowFitsWidth: Bool = true,
            titleOnly: Double?, titleWithShow: Double?, lane: Double = PlayerDockLayout.laneHeight, marginAhead: Bool
        ) {
            self.column = column
            self.eyebrow = eyebrow
            self.core = core
            self.nowRow = nowRow
            self.nowRowFitsWidth = nowRowFitsWidth
            self.titleOnly = titleOnly
            self.titleWithShow = titleWithShow
            self.lane = lane
            self.marginAhead = marginAhead
        }
    }

    /// The plan for a pane from its heights. An exact tie fits, so a tie between the pill and the title goes to the lane.
    public static func decide(pane: PlayerDockLayout.Pane, inputs: Inputs) -> PlayerSplitColumnPlan {
        var free = inputs.column - inputs.eyebrow - inputs.core
        var pill = PlayerPillPlacement.overPane
        var nowFolded = false
        if pane == .now {
            // The title and the show give way before the row, so a folded row has neither.
            nowFolded = !inputs.nowRowFitsWidth || inputs.nowRow > free
            if nowFolded { return PlayerSplitColumnPlan(showLine: false, title: false, pill: .overPane, nowFolded: true) }
            free -= inputs.nowRow
        } else if inputs.marginAhead {
            // The pill outranks the title for the column's free room.
            if inputs.lane <= free {
                pill = .columnLane
                free -= inputs.lane
            }
        }
        if let whole = inputs.titleWithShow, whole <= free {
            return PlayerSplitColumnPlan(showLine: true, title: true, pill: pill, nowFolded: nowFolded)
        }
        if let whole = inputs.titleOnly, whole <= free {
            return PlayerSplitColumnPlan(showLine: false, title: true, pill: pill, nowFolded: nowFolded)
        }
        return PlayerSplitColumnPlan(showLine: false, title: false, pill: pill, nowFolded: nowFolded)
    }

    /// What a decision is made for. A turn of the phone, a pane change, a new text size, a new title or title mode, or
    /// the guided start coming or going is a new key; everything else (a sleep tag, "Preparing voice…", Return to
    /// Source, a queued item, a Margin coming up) happens under the same key.
    public struct Key: Equatable, Sendable {
        public var pane: PlayerDockLayout.Pane
        public var isSplit: Bool
        public var textSize: Int
        public var title: String
        public var compactTitle: Bool
        public var guidedStart: Bool

        public init(pane: PlayerDockLayout.Pane, isSplit: Bool, textSize: Int, title: String, compactTitle: Bool,
                    guidedStart: Bool) {
            self.pane = pane
            self.isSplit = isSplit
            self.textSize = textSize
            self.title = title
            self.compactTitle = compactTitle
            self.guidedStart = guidedStart
        }
    }

    /// The held plan. Under one key parts only give way; they come back only at the next key, so nothing reflows while
    /// the listener reads, and the Margins pane's own title line changes only at a key change.
    public struct Hold: Equatable, Sendable {
        public private(set) var key: Key?
        public private(set) var plan: PlayerSplitColumnPlan?
        /// The pill had the lane under this key: the room stays its own after the last Margin passes.
        private var laneHeld = false
        /// A settle with a Margin ahead has placed the pill under this key, so a pill over the pane is a decision.
        private var laneDecided = false
        /// Whether two settles in a row under this key, from two layout passes, saw the same inputs. Until then each
        /// settle decides afresh: the first may still read heights laid out for the old pane or orientation (review on
        /// 6706318), and the app settles again a turn later (`isConfirmed`). Only a confirmed plan holds parts that gave
        /// way. Two settles from the same pass read the same heights whether or not they are stale, so they never agree
        /// (audit on 342df1f: a key change and an inputs change queued two settles in one turn and confirmed the old
        /// pane's heights, and the pill stayed over the first Margin's words).
        public private(set) var isConfirmed = false
        private var lastInputs: Inputs?
        private var lastPass: Int?
        private var provisionalSettles = 0
        /// The column's title as the first confirmed plan under this key had it (audit on 81b9ff5).
        private var titleAtConfirm: Bool?
        /// The last settle under this key had the column, its core and Now's row measured. One that didn't changed
        /// nothing, so it asks for no re-settle: the heights' own change settles again (review on 9017661).
        public private(set) var lastSettleMeasured = false
        /// After this many provisional settles the plan is confirmed anyway, so a height that wobbles can't keep it open.
        static let provisionalLimit = 8

        public init() {}

        /// The key changed, or is new: the held plan when it is the same key, and otherwise nil until `settle`, while
        /// the pane draws `measuring`.
        public mutating func begin(key: Key) -> PlayerSplitColumnPlan? {
            if key == self.key, let plan { return plan }
            self.key = key
            plan = nil
            laneHeld = false
            laneDecided = false
            isConfirmed = false
            lastInputs = nil
            lastPass = nil
            provisionalSettles = 0
            titleAtConfirm = nil
            lastSettleMeasured = false
            return nil
        }

        /// Decides for the key `begin` last saw, from heights laid out for it. Until the plan is confirmed each settle
        /// decides afresh; once it is, a settle under the same key keeps only what gives way: a part held off stays off,
        /// a folded row stays folded, and a lane the pill took stays its own (`marginAhead` turning false hands nothing
        /// back). A settle for an older key, or with the column, its core or Now's row still unmeasured, changes nothing.
        ///
        /// `pass` names the layout pass the inputs were read in: a settle with the pass of the last provisional settle
        /// decides afresh but neither confirms nor counts toward `provisionalLimit`. Nil is a pass of its own.
        public mutating func settle(key: Key, inputs: Inputs, pass: Int? = nil) -> PlayerSplitColumnPlan? {
            guard key == self.key else { return plan }
            guard inputs.column > 0, inputs.core > 0, key.pane != .now || inputs.nowRow > 0 else {
                lastSettleMeasured = false
                return plan
            }
            lastSettleMeasured = true
            let wasConfirmed = isConfirmed
            let samePass = pass != nil && pass == lastPass && provisionalSettles > 0
            if !wasConfirmed, !samePass {
                isConfirmed = inputs == lastInputs || provisionalSettles + 1 >= Self.provisionalLimit
                lastInputs = inputs
                lastPass = pass
                provisionalSettles += 1
            }
            var inputs = inputs
            if wasConfirmed, laneHeld { inputs.marginAhead = true }
            var decided = PlayerSplitColumnPlan.decide(pane: key.pane, inputs: inputs)
            if wasConfirmed, let held = plan {
                decided.showLine = decided.showLine && held.showLine
                decided.title = decided.title && held.title
                decided.nowFolded = decided.nowFolded || held.nowFolded
                if decided.nowFolded { decided.showLine = false; decided.title = false }
                // A pill pushed over the pane under this key doesn't come back into the column.
                if held.pill == .overPane, laneDecided { decided.pill = .overPane }
            }
            if !decided.title { decided.showLine = false }
            if isConfirmed {
                if titleAtConfirm == nil { titleAtConfirm = decided.title }
                if decided.pill == .columnLane { laneHeld = true }
                if inputs.marginAhead { laneDecided = true }
            }
            plan = decided
            return decided
        }

        /// Whether the column names the item for the Margins pane, which then leaves its own title line out
        /// (`marginsPaneColumnNamesItem`). Once the plan is confirmed it is the first confirmed plan's title, until the
        /// next key: a Margin coming up later takes the column's title away, but the pane's line doesn't come back and
        /// push the list down while the listener reads (#5623 Design, audit on 81b9ff5). Before that, the current plan's.
        public var columnNamesItemForPane: Bool { titleAtConfirm ?? plan?.title ?? false }
    }

    /// Feeds `Hold` the layout pass its inputs were read in. The pass moves only when the app says a layout pass has
    /// been delivered (`layoutPassed`), never because a settle ran: a settle that ran again before the next layout pass
    /// reads the same heights, stale or not, so it must not confirm (audit on 81b9ff5: the app counted settles, so every
    /// settle was a pass of its own and `Hold`'s same-pass guard never held). A provisional plan asks for a settle after
    /// the next layout pass (`wantsSettleAfterLayout`), not on the next turn of the main loop.
    public struct Settler: Equatable, Sendable {
        public private(set) var hold = Hold()
        public private(set) var layoutPass = 0

        public init() {}

        public mutating func begin(key: Key) -> PlayerSplitColumnPlan? { hold.begin(key: key) }

        /// A layout pass was delivered: heights read from now on are a later layout than any settle before.
        public mutating func layoutPassed() { layoutPass &+= 1 }

        public mutating func settle(key: Key, inputs: Inputs) -> PlayerSplitColumnPlan? {
            hold.settle(key: key, inputs: inputs, pass: layoutPass)
        }

        /// The plan is still provisional: settle again once the next layout pass has been delivered.
        public var wantsSettleAfterLayout: Bool { hold.plan != nil && !hold.isConfirmed && hold.lastSettleMeasured }

        public var columnNamesItemForPane: Bool { hold.columnNamesItemForPane }
    }
}
