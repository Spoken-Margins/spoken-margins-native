import Foundation

/// Where the player's two times go beside the progress bar (#5957).
///
/// Upright, the elapsed time, the bar and the time left share one row. At the largest text sizes on a small phone the
/// two times took so much of that row that SwiftUI broke them mid-number ("−5:1" over "9") to give the bar room. The
/// times now never shrink or wrap: when both at their widest, with the gaps, would leave the bar less than
/// `minimumBarWidth`, the bar takes the whole row and the times go under it, one at each end, as the landscape split's
/// column already does at accessibility sizes (#5490).
///
/// The widths passed in are the times' widest for the item (the whole duration on each side), not the current ones, so
/// the row doesn't change shape while it plays, when "−10:00" turns into "−9:59".
public enum PlaybackScrubberFit {
    /// The narrowest bar left beside the times. Narrower than this a drag along it moves too far per point to aim with,
    /// and at the standard text sizes on the narrowest iPhone (375 pt less the dock's 22 pt sides) a 4-hour episode
    /// still leaves the bar about 170 pt, so they never move there.
    public static let minimumBarWidth: Double = 120

    /// The gap between each time and the bar.
    public static let spacing: Double = 8

    /// Whether the times go under the bar in a row `rowWidth` wide. An unknown or non-finite width (an ideal-size
    /// measure) keeps them beside it.
    public static func labelsGoUnderBar(rowWidth: Double?, leadingWidth: Double, trailingWidth: Double) -> Bool {
        guard let rowWidth, rowWidth.isFinite else { return false }
        let bar = rowWidth - max(leadingWidth, 0) - max(trailingWidth, 0) - 2 * spacing
        return bar < minimumBarWidth
    }
}
