import SessionKit
import SwiftUI
import UIKit

/// The window around the playback screen, as measured from inside its navigation stack: what `PlayerSplitLayout`
/// decides the landscape split from (#5490). The screen's size there is inside its safe area, and the navigation bar is
/// part of the top inset, so the whole window is the size plus the insets.
struct PlaybackSplitWindow: Equatable {
    var width: CGFloat
    var height: CGFloat
    var leading: CGFloat
    var trailing: CGFloat
    var top: CGFloat
    var bottom: CGFloat

    /// Before the first layout: the stacked layout, as before.
    static let unknown = PlaybackSplitWindow(width: 0, height: 0, leading: 0, trailing: 0, top: 0, bottom: 0)

    var isMeasured: Bool { width > 0 && height > 0 }

    init(width: CGFloat, height: CGFloat, leading: CGFloat, trailing: CGFloat, top: CGFloat, bottom: CGFloat) {
        self.width = width
        self.height = height
        self.leading = leading
        self.trailing = trailing
        self.top = top
        self.bottom = bottom
    }

    init(size: CGSize, safeArea: EdgeInsets) {
        self.init(width: size.width + safeArea.leading + safeArea.trailing,
                  height: size.height + safeArea.top + safeArea.bottom,
                  leading: safeArea.leading, trailing: safeArea.trailing, top: safeArea.top, bottom: safeArea.bottom)
    }
}

extension DynamicTypeSize {
    /// Where the Margin rows and a friend's card stop growing in the landscape split's pane (#5490 Design ruling,
    /// 2026-12-21, Test Desk on 8f7361a and c1e4462): at accessibility5 an iPhone SE's pane cut the first Margin under
    /// the switch and broke "Skip to just before Ben" mid-word, and an iPhone 17's clipped "See more". xxxLarge is the cap
    /// the switch, the filter and Next Margin already stop at; a long press on a card's button shows its title full size.
    static let splitPaneTextCap = DynamicTypeSize.xxxLarge

    /// The range a view in the player's pane grows through: to `splitPaneTextCap` on its side, to the largest size
    /// upright and on an iPad.
    static func paneRange(onItsSide: Bool) -> PartialRangeThrough<DynamicTypeSize> {
        ...(onItsSide ? splitPaneTextCap : .accessibility5)
    }
}

extension EnvironmentValues {
    /// True inside the landscape split's controls column (#5490). The transport and the Margin buttons are a size
    /// smaller there, every target still 44 pt or more: in a 300 pt column portrait's 62 / 76 pt buttons and 52 pt
    /// Margin row took room the pane needs, and the owner calls the portrait controls "far too bulky" (Design/brief.md).
    @Entry var playerSplitColumn = false
    /// True where the transport draws the split column's smaller 44 / 56 pt buttons: the split's column, and the compact
    /// dock on Timeline and Margins (#5803). The Margin row keeps its own size in the compact dock.
    @Entry var playerCompactTransport = false
    /// The tallest a friend's card's words and buttons may be on the player: in the landscape split 75% of the pane,
    /// padding included (#5490 Design); upright, the room between the top of the panes and the dock (#5707). Both from
    /// `PlayerSplitLayout.pinnedCardMaxContentHeight`. Nil before the player is measured and outside it, where the card
    /// keeps its own cap.
    @Entry var pinnedCardCap: CGFloat?
    /// True when the landscape split's controls column shows the item's title, so the Margins pane leaves its own out
    /// (#5623). False upright, on an iPad, and while the column draws the show's compact line instead.
    @Entry var marginsPaneColumnNamesItem = false
    /// True in the landscape split's pane (#5490): the Margin rows and a friend's card stop growing at
    /// `DynamicTypeSize.splitPaneTextCap` there. False upright and on an iPad.
    @Entry var playerSplitPane = false
    /// On its side, the pinned card's fold (#5490 Design ruling, sixth amendment, 2026-12-22): whether the card offers to
    /// fold so the page shows under it, whether the listener folded it, and how a chevron changes that. Nil elsewhere.
    @Entry var pinnedCardFold: PinnedCardFold?
    /// Now's waiting text ("Preparing voice…", or why a start gave up, #5905) while it lasts, where the scrubber row draws
    /// it instead of the times: on its side (#5623 Design §5), and upright on an iPhone at accessibility sizes, where the
    /// bar is pinned and the chapter row can be scrolled out of the dock's view (#7196). Nil elsewhere.
    @Entry var playbackScrubberStatus: PlaybackScrubberStatus?
    /// The window the player opens in, read by `PlaybackScreenHost` in the same layout pass that draws the player, so
    /// the player's first frame already knows whether to split (#6098). `.unknown` where no host gives it (a test that
    /// mounts `PlaybackScreen` alone), and the player falls back to its own measurement.
    @Entry var playbackOpeningWindow = PlaybackSplitWindow.unknown
    /// Hears, on each evaluation of the player's body, whether it draws the split: a test's view of the player's first
    /// frame (#6098). Nil in the app.
    @Entry var playbackSplitProbe: PlaybackSplitProbe?
}

/// What `playbackSplitProbe` heard: one entry per evaluation of the player's body, true where it drew the split.
@MainActor
final class PlaybackSplitProbe {
    private(set) var drawsSplit: [Bool] = []
    init() {}
    func heard(_ split: Bool) { drawsSplit.append(split) }
}

/// The player as the app shows it: inside a `GeometryReader`, which hands the player its window during layout, before
/// the first frame is drawn (#6098). The player's own `onGeometryChange` reaches it only after that frame, so opening it
/// on its side drew the upright layout for about 130 ms and then cross-faded into the split (Test Desk on #6092).
struct PlaybackScreenHost: View {
    var body: some View {
        GeometryReader { geometry in
            PlaybackScreen()
                .environment(\.playbackOpeningWindow, PlaybackSplitWindow(size: geometry.size, safeArea: geometry.safeAreaInsets))
        }
    }
}

/// The start's status a scrubber row draws in place of its times (`playbackScrubberStatus`).
struct PlaybackScrubberStatus: Equatable {
    let text: String
    /// The start ended without sound: the line leads with a warning symbol and has the gave-up identifier.
    let gaveUp: Bool
    /// The status is fitted into the room the times keep under the bar, so nothing moves when it comes or goes (the
    /// pinned bar, #7196). False on its side, where it wraps under the bar as tall as it needs.
    var inTimesRoom = false
}

/// The landscape split's sizes for the controls column's buttons (#5490 Design, Default 11).
enum PlayerSplitControlSize {
    static let skipDiameter: CGFloat = 44
    static let playDiameter: CGFloat = 56
    static let marginRowHeight: CGFloat = 44
}

/// The item's title at the top of the landscape split's column (#5490 Design): `.title3` serif bold, up to two lines,
/// never cut off. It goes there only when it fits whole above the column's rows; otherwise it stays at the top of the
/// Now page. In practice that is the column at standard sizes and the Now page at accessibility sizes.
@MainActor
enum PlayerSplitColumnTitle {
    static let maxLines = 2
    static let titleFont = Font.system(.title3, design: .serif).weight(.bold)
    /// Space between the title block and the rows under it in the column.
    static let spacingBelow: CGFloat = 10

    /// The UIKit twin of `titleFont` at `size`, for measuring.
    static func measuringFont(_ size: DynamicTypeSize) -> UIFont {
        font(.title3, size: size, weight: .bold, serif: true)
    }

    static func font(_ style: UIFont.TextStyle, size: DynamicTypeSize, weight: UIFont.Weight, serif: Bool) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: PlaybackTitleFit.contentSizeCategory(size))
        let points = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).pointSize
        let base = UIFont.systemFont(ofSize: points, weight: weight).fontDescriptor
        return UIFont(descriptor: serif ? (base.withDesign(.serif) ?? base) : base, size: points)
    }

    /// The title block's height in the column, the space under it included, or nil when it can't be drawn whole there
    /// (#5623 Design): the title, the show's name under it for a podcast when `showLine` is given, and the sleep tag
    /// when a timer runs, at `width`. The full title is whole in at most `maxLines` lines. While a friend's card is
    /// pinned the title is one compact line (`PlaybackTitleMode.compactLine`), which is whole only when that line, as
    /// drawn, needs no truncation: a cut "The long road t…" names nothing.
    static func wholeHeight(text: String, showLine: String?, sleepTag: String?, width: CGFloat, size: DynamicTypeSize,
                            compact: Bool) -> CGFloat? {
        guard width > 0 else { return nil }
        var height: CGFloat
        if compact {
            let line = font(.subheadline, size: size, weight: .regular, serif: false)
            guard PlaybackTitleFit.lineCount(of: text, font: line, width: width) == 1 else { return nil }
            height = line.lineHeight
        } else {
            let titleFont = measuringFont(size)
            let titleLines = PlaybackTitleFit.lineCount(of: text, font: titleFont, width: width)
            guard titleLines > 0, titleLines <= maxLines else { return nil }
            height = CGFloat(titleLines) * titleFont.lineHeight
            if let showLine, !showLine.isEmpty {
                let footnote = font(.footnote, size: size, weight: .regular, serif: false)
                height += 4 + CGFloat(PlaybackTitleFit.lineCount(of: showLine, font: footnote, width: width)) * footnote.lineHeight
            }
        }
        if sleepTag != nil {
            height += 4 + font(.caption1, size: size, weight: .medium, serif: false).lineHeight
        }
        return (height + spacingBelow).rounded(.up)
    }
}

/// Remembers the last title heights, so the screen measures the title with TextKit only when something it depends on
/// changes, not on every playback tick that redraws the screen.
@MainActor
final class PlayerSplitColumnTitleHeights {
    struct Measured: Equatable {
        /// The title alone and with the show's name under it; nil when not whole, or with no show to add.
        var titleOnly: CGFloat?
        var titleWithShow: CGFloat?
    }

    private struct Key: Equatable {
        var text: String
        var showLine: String?
        var sleepTag: String?
        var width: CGFloat
        var size: DynamicTypeSize
        var compact: Bool
    }

    private var last: (key: Key, measured: Measured)?

    func measure(text: String, showLine: String?, sleepTag: String?, width: CGFloat, size: DynamicTypeSize,
                 compact: Bool) -> Measured {
        let key = Key(text: text, showLine: showLine, sleepTag: sleepTag, width: width.rounded(), size: size,
                      compact: compact)
        if let last, last.key == key { return last.measured }
        let titleOnly = PlayerSplitColumnTitle.wholeHeight(
            text: text, showLine: nil, sleepTag: sleepTag, width: key.width, size: size, compact: compact)
        let withShow = compact || showLine?.isEmpty ?? true ? nil : PlayerSplitColumnTitle.wholeHeight(
            text: text, showLine: showLine, sleepTag: sleepTag, width: key.width, size: size, compact: false)
        let measured = Measured(titleOnly: titleOnly, titleWithShow: titleOnly == nil ? nil : withShow)
        last = (key, measured)
        return measured
    }
}

/// The scrubber's row: the position label, the bar and the time-left label side by side; or the bar on its own line
/// with the two labels under it, one at each end. They go under it in the landscape split's column at accessibility
/// sizes, so the bar keeps the column's width (#5490 Design), and anywhere the labels at their widest would leave the
/// bar narrower than `PlaybackScrubberFit.minimumBarWidth` (#5957: upright on an iPhone SE at accessibility3 and 5 the
/// times broke mid-number, "−5:1" over "9"). The labels never shrink, wrap or truncate either way.
///
/// `widestLeading` and `widestTrailing` are the labels' widest text for the item (the duration on each side), so the
/// choice holds while the item plays; left out, the labels as shown decide.
struct PlaybackScrubberRow<Leading: View, Bar: View, Trailing: View>: View {
    let labelsUnderBar: Bool
    let widestLeading: String
    let widestTrailing: String
    let leading: Leading
    let bar: Bar
    let trailing: Trailing

    init(labelsUnderBar: Bool, widestLeading: String? = nil, widestTrailing: String? = nil,
         @ViewBuilder leading: () -> Leading, @ViewBuilder bar: () -> Bar, @ViewBuilder trailing: () -> Trailing) {
        self.labelsUnderBar = labelsUnderBar
        self.widestLeading = widestLeading ?? ""
        self.widestTrailing = widestTrailing ?? ""
        self.leading = leading()
        self.bar = bar()
        self.trailing = trailing()
    }

    @Environment(\.playbackScrubberStatus) private var status

    var body: some View {
        if let status, !status.inTimesRoom {
            // The status takes the times' place while it lasts (#5623 Design §5): the bar keeps the row's width, and the
            // words wrap under it rather than being cut ("Tap Play to try again" must stay, audit on 342df1f).
            VStack(spacing: 6) {
                bar
                PlaybackScrubberStatusLine(status: status)
            }
        } else {
            // With a status in the times' room, the times stay in the layout, unseen and unspoken.
            PlaybackScrubberRowLayout(labelsUnderBar: labelsUnderBar) {
                leading.opacity(status == nil ? 1 : 0).accessibilityHidden(status != nil)
                bar
                trailing.opacity(status == nil ? 1 : 0).accessibilityHidden(status != nil)
                // Measured only, never drawn or spoken: the labels' widest, in the row's own font.
                Text(widestLeading).hidden().accessibilityHidden(true)
                Text(widestTrailing).hidden().accessibilityHidden(true)
                if let status {
                    PlaybackScrubberTimesRoomStatus(status: status)
                }
            }
            // The times stop growing at accessibility3, where the dock's other small rows stop (#5970). At accessibility5
            // a 4-hour episode's two times took a line each under the bar on an iPhone SE, and with them the rows from
            // play/pause down no longer fitted, so Mark complete sat under the pane switch. At accessibility3 both fit
            // one line under the bar. The fit measure and the drawn labels sit under the same cap, so they agree; the
            // stacked form stays the fallback for narrower rows.
            .dynamicTypeSize(...PlaybackSecondaryControlsRow<EmptyView>.largestTypeSize)
        }
    }
}

/// The start's status in the times' place: the compact dock's words and style (`PlaybackCompactDock`), whole, centred.
struct PlaybackScrubberStatusLine: View {
    let status: PlaybackScrubberStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if status.gaveUp { Image(systemName: "exclamationmark.circle").accessibilityHidden(true) }
            Text(status.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(status.gaveUp ? "playback.startGaveUp.label" : "playback.starting.label")
        }
        .font(.subheadline)
        .foregroundStyle(AppColors.watchSecondary)
        .frame(maxWidth: .infinity)
    }
}

/// The start's status inside the times' room under the pinned bar (#7196): shrunk to fit, on a second line where one
/// would cut the longest words, rather than making the room taller, so nothing moves when it comes or goes.
struct PlaybackScrubberTimesRoomStatus: View {
    let status: PlaybackScrubberStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if status.gaveUp { Image(systemName: "exclamationmark.circle").accessibilityHidden(true) }
            Text(status.text)
                .accessibilityIdentifier(status.gaveUp ? "playback.startGaveUp.label" : "playback.starting.label")
        }
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.4)
        .font(.subheadline)
        .foregroundStyle(AppColors.watchSecondary)
        .accessibilityShowsLargeContentViewer { Text(status.text) }
    }
}

/// Lays out `PlaybackScrubberRow`: subviews are the leading label, the bar, the trailing label, then the two widest
/// texts, which are measured and never seen. The labels always get their one-line width. Each of the row's three
/// closures must give one view (a Text, the bar, a Text): an `if` or a `Group` in one would shift these places.
struct PlaybackScrubberRowLayout: Layout {
    let labelsUnderBar: Bool

    fileprivate static let sideSpacing = CGFloat(PlaybackScrubberFit.spacing)
    /// The slider's touch area reaches 4 pt past its row (`PlaybackPositionSlider.rowGapOverlap`): clear of the labels.
    private static let underSpacing: CGFloat = 6

    private struct Parts {
        let leading: CGSize
        let trailing: CGSize
        /// The labels' widest widths for the item, which decide the row's shape so it holds while the times tick.
        let leadingWidest: CGFloat
        let trailingWidest: CGFloat
        let under: Bool

        /// Under the bar, whether the two labels need a line each: where one line of the row can't hold both at their
        /// widest (a 4-hour episode at accessibility5 on an iPhone SE, a narrow iPad window), so they never overlap and
        /// the row doesn't grow a line partway through a listen.
        func labelsStack(in width: CGFloat) -> Bool {
            leadingWidest + PlaybackScrubberRowLayout.sideSpacing + trailingWidest > width
        }

        func underLabelsHeight(in width: CGFloat) -> CGFloat {
            labelsStack(in: width) ? leading.height + trailing.height : max(leading.height, trailing.height)
        }
    }

    private func parts(width: CGFloat?, subviews: Subviews) -> Parts {
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        let leadingWidest = max(leading.width, subviews.count > 3 ? subviews[3].sizeThatFits(.unspecified).width : 0)
        let trailingWidest = max(trailing.width, subviews.count > 4 ? subviews[4].sizeThatFits(.unspecified).width : 0)
        let under = labelsUnderBar || PlaybackScrubberFit.labelsGoUnderBar(
            rowWidth: width.map { Double($0) }, leadingWidth: Double(leadingWidest), trailingWidth: Double(trailingWidest))
        return Parts(leading: leading, trailing: trailing, leadingWidest: leadingWidest, trailingWidest: trailingWidest,
                     under: under)
    }

    private func sideBarWidth(_ width: CGFloat, _ parts: Parts) -> CGFloat {
        max(0, width - parts.leading.width - parts.trailing.width - 2 * Self.sideSpacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count >= 3 else { return .zero }
        let parts = parts(width: proposal.width, subviews: subviews)
        let labelsHeight = max(parts.leading.height, parts.trailing.height)
        if parts.under {
            let width = proposal.width
                ?? max(subviews[1].sizeThatFits(.unspecified).width, parts.leading.width + Self.sideSpacing + parts.trailing.width)
            let bar = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
            return CGSize(width: width, height: bar.height + Self.underSpacing + parts.underLabelsHeight(in: width))
        }
        let bar = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width.map { sideBarWidth($0, parts) }, height: nil))
        let width = proposal.width ?? parts.leading.width + bar.width + parts.trailing.width + 2 * Self.sideSpacing
        return CGSize(width: width, height: max(labelsHeight, bar.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 3 else { return }
        let parts = parts(width: bounds.width, subviews: subviews)
        for hidden in subviews.dropFirst(3).prefix(2) { hidden.place(at: bounds.origin, proposal: .zero) }
        // A sixth subview is the status in the times' room: the whole of the labels' place under the bar.
        if subviews.count > 5 {
            let barHeight = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            let top = parts.under ? bounds.minY + barHeight + Self.underSpacing : bounds.minY
            subviews[5].place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                              proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.maxY - top)))
        }
        if parts.under {
            let bar = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                              proposal: ProposedViewSize(width: bounds.width, height: bar.height))
            let top = bounds.minY + bar.height + Self.underSpacing
            if parts.labelsStack(in: bounds.width) {
                subviews[0].place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading, proposal: ProposedViewSize(parts.leading))
                subviews[2].place(at: CGPoint(x: bounds.maxX, y: top + parts.leading.height), anchor: .topTrailing,
                                  proposal: ProposedViewSize(parts.trailing))
                return
            }
            let lineMidY = top + max(parts.leading.height, parts.trailing.height) / 2
            subviews[0].place(at: CGPoint(x: bounds.minX, y: lineMidY), anchor: .leading, proposal: ProposedViewSize(parts.leading))
            subviews[2].place(at: CGPoint(x: bounds.maxX, y: lineMidY), anchor: .trailing, proposal: ProposedViewSize(parts.trailing))
            return
        }
        let barWidth = sideBarWidth(bounds.width, parts)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(parts.leading))
        subviews[1].place(at: CGPoint(x: bounds.minX + parts.leading.width + Self.sideSpacing, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: barWidth, height: nil))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(parts.trailing))
    }
}

/// The pinned card's fold on its side (#5490 Design ruling, sixth amendment, 2026-12-22). Only the listener's tap folds a
/// card; the player opens it again when the card leaves or its next Margin comes up.
struct PinnedCardFold {
    /// The page is hidden under this resting card because no row fits: the card offers "Show the text".
    var offersFold: Bool
    /// The listener folded the card to its one-line headline, and the page shows under it.
    var isFolded: Bool
    var setFolded: @MainActor (Bool) -> Void
}
