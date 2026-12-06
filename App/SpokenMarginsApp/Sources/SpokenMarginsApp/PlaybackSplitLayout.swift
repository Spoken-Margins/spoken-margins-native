import SwiftUI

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
}

/// The landscape split's sizes for the controls column's buttons (#5490 Design, Default 11).
enum PlayerSplitControlSize {
    static let skipDiameter: CGFloat = 44
    static let playDiameter: CGFloat = 56
    static let marginRowHeight: CGFloat = 44
}
