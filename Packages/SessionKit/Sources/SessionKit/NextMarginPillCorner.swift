import Foundation

/// Upright on Now, Next Margin always leaves the pane's bottom left corner to the due link note's "1 note" button
/// (#7057), whether or not a note is due, so the pill never changes because a note came or went (#6478). Decided by the
/// window's width alone, with the pane and the device's way up, which pick whether this applies at all.
public struct NextMarginPillCorner: Equatable, Sendable {
    /// The button: this far from the pane's left edge and about this wide.
    public static let signLeading: Double = 8
    public static let signWidth: Double = 62
    /// Where the pill may start: past the button and a 6 pt gap.
    public static let pillLeading: Double = signLeading + signWidth + 6

    /// Under 400 pt the pill's words stop growing one size sooner, at xxLarge.
    public let capsAtXXLarge: Bool
    /// Under 360 pt (Display Zoom, a narrow iPad window) the full words don't fit: "Next in 12:46".
    public let shortensNextWords: Bool

    /// A width of 0 is a window not measured yet, which changes neither.
    public init(windowWidth: Double) {
        capsAtXXLarge = windowWidth > 0 && windowWidth < 400
        shortensNextWords = windowWidth > 0 && windowWidth < 360
    }
}
