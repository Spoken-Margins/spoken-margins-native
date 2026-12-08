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

extension EnvironmentValues {
    /// True inside the landscape split's controls column (#5490). The transport and the Margin buttons are a size
    /// smaller there, every target still 44 pt or more: in a 300 pt column portrait's 62 / 76 pt buttons and 52 pt
    /// Margin row took room the pane needs, and the owner calls the portrait controls "far too bulky" (Design/brief.md).
    @Entry var playerSplitColumn = false
    /// True where the transport draws the split column's smaller 44 / 56 pt buttons: the split's column, and the compact
    /// dock on Timeline and Margins (#5803). The Margin row keeps its own size in the compact dock.
    @Entry var playerCompactTransport = false
    /// In the landscape split, the tallest a friend's card's words and buttons may be: 75% of the pane, padding included
    /// (`PlayerSplitLayout.pinnedCardMaxContentHeight`, #5490 Design). Nil elsewhere, where the card keeps its own cap.
    @Entry var pinnedCardSplitCap: CGFloat?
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

    /// Whether the title block (the title, the show line under it for a podcast, and the sleep tag when a timer runs)
    /// fits whole in `room`, the column's height left above its rows, at `width`.
    static func fits(title: String, showLine: String?, sleepTag: String?, width: CGFloat, room: CGFloat,
                     size: DynamicTypeSize, compact: Bool = false) -> Bool {
        guard width > 0, room > 0 else { return false }
        if compact {
            // While a friend's card is pinned the title is today's one small line (`PlaybackTitleMode.compact`), cut to
            // one line by design with the full title read by VoiceOver, and no separate show line.
            var height = font(.subheadline, size: size, weight: .regular, serif: false).lineHeight
            if sleepTag != nil { height += 4 + font(.caption1, size: size, weight: .medium, serif: false).lineHeight }
            return PlayerSplitLayout.columnTitleFits(
                titleLines: 1, maxLines: maxLines, blockHeight: Double(height + spacingBelow), room: Double(room))
        }
        let titleFont = measuringFont(size)
        let titleLines = PlaybackTitleFit.lineCount(of: title, font: titleFont, width: width)
        var height = CGFloat(titleLines) * titleFont.lineHeight
        if let showLine, !showLine.isEmpty {
            let footnote = font(.footnote, size: size, weight: .regular, serif: false)
            height += 4 + CGFloat(PlaybackTitleFit.lineCount(of: showLine, font: footnote, width: width)) * footnote.lineHeight
        }
        if sleepTag != nil {
            height += 4 + font(.caption1, size: size, weight: .medium, serif: false).lineHeight
        }
        return PlayerSplitLayout.columnTitleFits(
            titleLines: titleLines, maxLines: maxLines, blockHeight: Double(height + spacingBelow), room: Double(room))
    }
}

/// Remembers the last title fit, so the screen measures the title with TextKit only when something it depends on
/// changes, not on every playback tick that redraws the screen.
@MainActor
final class PlayerSplitColumnTitleFitCache {
    private struct Key: Equatable {
        var title: String
        var showLine: String?
        var sleepTag: String?
        var width: CGFloat
        var room: CGFloat
        var size: DynamicTypeSize
        var compact: Bool
    }

    private var last: (key: Key, fits: Bool)?

    func fits(title: String, showLine: String?, sleepTag: String?, width: CGFloat, room: CGFloat,
              size: DynamicTypeSize, compact: Bool) -> Bool {
        // Whole points, so a half-point wobble in a measured height never flips the title between places.
        let key = Key(title: title, showLine: showLine, sleepTag: sleepTag, width: width.rounded(), room: room.rounded(),
                      size: size, compact: compact)
        if let last, last.key == key { return last.fits }
        let fits = PlayerSplitColumnTitle.fits(title: title, showLine: showLine, sleepTag: sleepTag, width: key.width,
                                               room: key.room, size: size, compact: compact)
        last = (key, fits)
        return fits
    }
}

/// The scrubber's row: the position label, the bar and the time-left label side by side, as always; or, in the
/// landscape split's column at accessibility sizes, the bar on its own line with the two labels under it, one at each
/// end, so the bar keeps the column's width (#5490 Design). The labels never shrink or truncate either way.
struct PlaybackScrubberRow<Leading: View, Bar: View, Trailing: View>: View {
    let labelsUnderBar: Bool
    let leading: Leading
    let bar: Bar
    let trailing: Trailing

    init(labelsUnderBar: Bool, @ViewBuilder leading: () -> Leading, @ViewBuilder bar: () -> Bar,
         @ViewBuilder trailing: () -> Trailing) {
        self.labelsUnderBar = labelsUnderBar
        self.leading = leading()
        self.bar = bar()
        self.trailing = trailing()
    }

    var body: some View {
        if labelsUnderBar {
            // The slider's touch area reaches 4 pt past its row (`PlaybackPositionSlider.rowGapOverlap`): clear of the labels.
            VStack(spacing: 6) {
                bar
                HStack(spacing: 8) {
                    leading
                    Spacer(minLength: 8)
                    trailing
                }
            }
        } else {
            HStack(spacing: 8) {
                leading
                bar
                trailing
            }
        }
    }
}
