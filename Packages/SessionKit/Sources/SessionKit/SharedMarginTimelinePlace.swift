import Foundation

/// Where a shared Margin (a friend's, or a stop an AI list placed) sits on the Timeline rail (#6191).
///
/// The place comes from the best thing the import knows, in this order:
/// 1. its time in the listener's copy (or, while it is being placed again, its old time, #872), when the item's length is known;
/// 2. its place in the text (`localStartChar`), when the item has text: an AI list's stops are placed by quote, with no time;
/// 3. the sender's rough percent;
/// 4. otherwise the end (100), as before.
/// `precisePosition` orders rows in reading order; it is nil only when the place is the rough percent or the end.
public struct SharedMarginTimelinePlace: Equatable, Sendable {
    public let position: Int
    public let precisePosition: Double?

    public init(position: Int, precisePosition: Double?) {
        self.position = position
        self.precisePosition = precisePosition
    }

    public static func place(
        mediaTimeMs: Int?,
        startChar: Int?,
        roughPercent: Int?,
        durationMs: Int?,
        sourceLength: Int?
    ) -> SharedMarginTimelinePlace {
        if let precise = TimelineRailSortKey.percent(position: mediaTimeMs, length: durationMs) {
            return SharedMarginTimelinePlace(position: rounded(precise), precisePosition: precise)
        }
        if let precise = TimelineRailSortKey.percent(position: startChar, length: sourceLength) {
            return SharedMarginTimelinePlace(position: rounded(precise), precisePosition: precise)
        }
        if let roughPercent {
            return SharedMarginTimelinePlace(position: max(0, min(100, roughPercent)), precisePosition: nil)
        }
        return SharedMarginTimelinePlace(position: 100, precisePosition: nil)
    }

    private static func rounded(_ percent: Double) -> Int {
        max(0, min(100, Int(percent.rounded())))
    }
}
