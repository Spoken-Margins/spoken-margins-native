import Foundation

/// The narrowest a title can be drawn on at most two lines broken only between words (#6771): a button beside Dismiss gives
/// up width before it gives up a word. The widths are measured by the caller.
public enum TwoLineTitle {
    /// `words` are the title's words' widths in order, `space` the width of a space. A one-word title is its own width.
    public static func narrowestWidth(words: [Double], space: Double) -> Double {
        func line(_ words: ArraySlice<Double>) -> Double {
            words.reduce(0, +) + space * Double(max(words.count - 1, 0))
        }
        guard words.count > 1 else { return words.first ?? 0 }
        return (1..<words.count).map { max(line(words[..<$0]), line(words[$0...])) }.min() ?? 0
    }
}
