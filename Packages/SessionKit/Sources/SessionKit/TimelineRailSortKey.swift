import Foundation

/// Sort before rounding the percentage used for display (#448).
public struct TimelineRailSortKey: Comparable, Equatable, Sendable {
    public let position: Int
    public let rank: Int
    /// Orders a conversation at one place on the rail, parent first (#473). 0 for everything else.
    public let threadOrder: Int
    public let id: String
    public let precisePosition: Double?

    public init(position: Int, rank: Int, threadOrder: Int = 0, id: String, precisePosition: Double? = nil) {
        self.position = position
        self.rank = rank
        self.threadOrder = threadOrder
        self.id = id
        self.precisePosition = precisePosition.flatMap { $0.isFinite ? $0 : nil }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        let left = lhs.precisePosition ?? Double(lhs.position)
        let right = rhs.precisePosition ?? Double(rhs.position)
        if left != right { return left < right }
        if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
        if lhs.threadOrder != rhs.threadOrder { return lhs.threadOrder < rhs.threadOrder }
        return lhs.id < rhs.id
    }

    public static func percent(position: Int?, length: Int?) -> Double? {
        guard let position, position >= 0, let length, length > 0 else { return nil }
        return min(100, Double(position) / Double(length) * 100)
    }

    /// Every publisher chapter id starts with this (`SessionEngine.publisherChapterId`).
    public static let publisherChapterIdPrefix = "ch-publisher-"

    /// The chapters whose `startChar` is a place in the text. A publisher chapter's is its index (#6892), so a reader that
    /// asks which chapter a character falls in must leave those out, or every character reads as the last one.
    public static func placedInText(_ chapters: [Chapter]) -> [Chapter] {
        chapters.filter { !$0.id.hasPrefix(publisherChapterIdPrefix) }
    }

    /// Where a chapter header sorts, on the same scale as the Margins around it (#6892). A podcast's Margins sort by their
    /// time, so its headers must too. A publisher chapter's percent copy has no place in the text at all: its `startChar`
    /// is only its index, which sorted all 15 headers of an episode ahead of almost every Margin, so they all fell under
    /// the last chapter. Such a chapter, and any chapter of an audio item, is placed by its exact start; with no exact
    /// start or no duration it is nil, and the row sorts by its own percent. Every other chapter sorts by its character.
    public static func chapterPercent(id: String, startChar: Int, sourceLength: Int, exactStartMs: Int?,
                                      durationMs: Int?, isAudio: Bool) -> Double? {
        if isAudio || id.hasPrefix(publisherChapterIdPrefix) {
            return percent(position: exactStartMs, length: durationMs)
        }
        return percent(position: startChar, length: sourceLength)
    }
}
