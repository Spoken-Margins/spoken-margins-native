import Foundation

/// Counts the sentences a voice has spoken to their end, from the source offset of each word as it starts, so the
/// sleep timer can stop the system voice between sentences (#7107). A start, a move or a restart counts nothing: only
/// the voice itself carrying on from one sentence into the next does.
public struct SpokenSentenceEnds: Sendable {
    private var text = ""
    /// Worked out from `text` when first asked for, so an item read without a sleep timer pays nothing.
    private var starts: [Int]?
    private var previousWord: Int?
    private var latestWord: Int?
    private var ends = 0

    public init() {}

    public mutating func prepare(_ text: String) {
        self.text = text
        starts = nil
        started()
    }

    /// The voice was told to speak from somewhere.
    public mutating func started() {
        previousWord = nil
        latestWord = nil
    }

    /// The voice is starting the word at `offset`, in Characters of the source text.
    public mutating func spoke(at offset: Int) {
        previousWord = latestWord
        latestWord = offset
        if let starts, let previousWord, Self.crosses(starts, from: previousWord, to: offset) { ends += 1 }
    }

    /// Sentences finished since the first call, which starts the counting.
    public mutating func count() -> Int {
        if starts == nil { starts = SentenceBounds.ranges(in: Array(text)).map(\.lowerBound) }
        return ends
    }

    private static func crosses(_ starts: [Int], from previous: Int, to offset: Int) -> Bool {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= previous { low = middle + 1 } else { high = middle }
        }
        return low < starts.count && starts[low] <= offset
    }
}
