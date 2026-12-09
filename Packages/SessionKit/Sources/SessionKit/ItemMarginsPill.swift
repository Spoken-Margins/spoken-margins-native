import Foundation

/// The item screen's Margins pill (#5533): the listener's own Margins from every listen, in the Library row's words.
/// While a friend's intro counts Margins that play, the pill stays hidden, so two counts with different meanings never
/// sit side by side (#3788).
public enum ItemMarginsPill {
    public static func text(ownCount: Int, friendIntroShowing: Bool) -> String? {
        guard !friendIntroShowing else { return nil }
        return LibraryRowWording.marginCountLine(ownCount)
    }
}
