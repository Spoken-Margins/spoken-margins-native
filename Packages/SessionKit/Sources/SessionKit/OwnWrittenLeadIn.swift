import Foundation

/// Where a written Margin of your own starts when it is started from its lead-in ("Skip to your Margins", #5637): the
/// moment's lead-in before its media time, never before 0:00. Nil for a spoken Margin (its moment already starts at the
/// lead-in) and for one with no place or no media time.
public enum OwnWrittenLeadIn {
    public static func startMs(_ margin: Interjection) -> Int? {
        guard !margin.isSpokenItemMargin, margin.hasPlace, let ms = margin.anchor.mediaTimeMs else { return nil }
        return max(0, ms - MarginMomentSequence.defaultLeadInMs)
    }
}
