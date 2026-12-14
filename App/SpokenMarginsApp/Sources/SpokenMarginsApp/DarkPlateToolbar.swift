import SwiftUI

extension ToolbarContent {
    /// A top-bar item on an always-dark plate (the player, a running live session) draws straight on the bar's own
    /// background, with no Liquid Glass pill behind it (#6022).
    ///
    /// The glass under a bar button samples and adapts on its own: on the player it sometimes turned pale while the screen
    /// stayed dark green, mostly at accessibility5, and the lime Back, Share and ⋯ fell to 1.26 to 3.17 to 1 against it.
    /// `.toolbarColorScheme(.dark, for: .navigationBar)` was already set and didn't hold it. What triggers the pale state
    /// isn't known and can't be produced on demand, so the fix takes the glass away rather than chase the trigger: the items
    /// then sit on the bar's fixed listening background (`.toolbarBackground(.visible)`), lime on dark green at about 9.5 to 1
    /// in light and dark mode alike, since both colours are fixed.
    ///
    /// `scripts/tests/test_dark_plate_toolbar_glass.py` checks that every top-bar item of a forced-dark bar carries this.
    func onDarkPlate(_ isDark: Bool = true) -> some ToolbarContent {
        sharedBackgroundVisibility(isDark ? .hidden : .automatic)
    }
}
