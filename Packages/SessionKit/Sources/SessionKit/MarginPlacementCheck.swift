import Foundation

/// Where a Margin's passage is in an item's text now (#5523).
public enum MarginPlacement: Equatable, Hashable, Sendable {
    /// At its saved place.
    case placed
    /// Its passage moved: it is shown and played at `offset`, a character offset into the text as it is now. The stored
    /// anchor is never rewritten.
    case moved(offset: Int)
    /// Its passage is not in this text, or is in it more than once: "Passage not in this text". It keeps its saved
    /// words (`anchorBefore` and `anchorAfter`), is kept off the Timeline and offers no "Go to this moment".
    case missing
}

/// Checks the listener's Margins on an item whose text was written over before #5523 (#5523, rule 5).
///
/// Until #5523 a revised Markdown or text file shared through the share sheet replaced the item's text in place, and its
/// Margins kept character offsets into the old text. Only items from that route are checked
/// (`appliesTo(externalReference:)`); every other item's Margins are `placed`, exactly as before. Pure and read-only.
///
/// The key is the first sentence of the Margin's `anchorAfter`, folded to letters and digits, or its first two sentences
/// when the first is under 20 folded characters. Placed: the key starts within `nearby` characters of the saved place.
/// Moved: otherwise, the key is in the text exactly once. Missing: it is not there, or is there more than once. A
/// Margin with no `anchorAfter`, or not on the text, is placed.
public enum MarginPlacementCheck {
    public static let sharedFilePrefix = "shared-file://share-sheet/"
    public static let nearby = 80
    static let minimumKeyLength = 20

    public static func appliesTo(externalReference: String?) -> Bool {
        externalReference?.hasPrefix(sharedFilePrefix) == true
    }

    /// The placement of each Margin that isn't simply `placed`, by Margin id. Empty for an item outside the share-sheet
    /// route, so its screens behave exactly as before.
    public static func placements(
        margins: [Interjection], text: String, externalReference: String?
    ) -> [String: MarginPlacement] {
        guard appliesTo(externalReference: externalReference) else { return [:] }
        let checked = margins.filter { $0.anchor.anchorType == .text && !$0.anchor.anchorAfter.isEmpty }
        guard !checked.isEmpty else { return [:] }
        let index = FoldedTextIndex(text)
        var result: [String: MarginPlacement] = [:]
        for margin in checked {
            let placement = placement(of: margin.anchor, in: index)
            if placement != .placed { result[margin.id] = placement }
        }
        return result
    }

    /// The placement of one Margin in `text`, for the engine as it plays the Margin's moment.
    public static func placement(of margin: Interjection, text: String, externalReference: String?) -> MarginPlacement {
        placements(margins: [margin], text: text, externalReference: externalReference)[margin.id] ?? .placed
    }

    /// A copy of `margin` whose anchor starts at `offset`, its length kept inside the text, and whose percent is worked
    /// out again when `textLength` is known. Never saved.
    public static func moved(_ margin: Interjection, to offset: Int, textLength: Int? = nil) -> Interjection {
        var copy = margin
        let length = max(0, margin.anchor.endChar - margin.anchor.startChar)
        copy.anchor.startChar = offset
        copy.anchor.endChar = textLength.map { min(offset + length, max(offset, $0)) } ?? offset + length
        if let textLength, textLength > 0 {
            copy.roughPercent = min(100, max(0, offset * 100 / textLength))
        }
        return copy
    }

    static func placement(of anchor: Anchor, in index: FoldedTextIndex) -> MarginPlacement {
        var key = TextFolding.folded(SentenceEdge.firstSentence(of: anchor.anchorAfter))
        if key.count < minimumKeyLength {
            key = TextFolding.folded(SentenceEdge.firstSentence(of: anchor.anchorAfter, sentences: 2))
        }
        guard !key.isEmpty else { return .placed }
        let found = index.rawOffsets(of: key)
        if found.contains(where: { abs($0 - anchor.startChar) <= nearby }) { return .placed }
        return found.count == 1 ? .moved(offset: found[0]) : .missing
    }
}

/// A text folded the way `TextFolding` folds it, with the character offset in the original text each folded character
/// came from, so a folded match can be placed back in the original text.
struct FoldedTextIndex {
    let folded: [Character]
    let rawOffsets: [Int]

    init(_ text: String) {
        var folded: [Character] = []
        var offsets: [Int] = []
        folded.reserveCapacity(text.count)
        offsets.reserveCapacity(text.count)
        var lastWasSpace = true
        for (offset, character) in text.enumerated() {
            if character.isLetter || character.isNumber {
                let pieces: String
                if character.isASCII {
                    pieces = String(character).lowercased()
                } else {
                    pieces = TextFolding.folded(String(character))
                }
                for piece in pieces {
                    folded.append(piece)
                    offsets.append(offset)
                }
                lastWasSpace = false
            } else if !lastWasSpace {
                folded.append(" ")
                offsets.append(offset)
                lastWasSpace = true
            }
        }
        self.folded = folded
        self.rawOffsets = offsets
    }

    /// Where each whole-word occurrence of a folded key starts, as offsets into the original text.
    func rawOffsets(of key: String) -> [Int] {
        let needle = Array(key)
        guard !needle.isEmpty, needle.count <= folded.count else { return [] }
        var found: [Int] = []
        var start = 0
        let last = folded.count - needle.count
        while start <= last {
            if folded[start] == needle[0], (start == 0 || folded[start - 1] == " ") {
                var matches = true
                for offset in 1..<needle.count where folded[start + offset] != needle[offset] {
                    matches = false
                    break
                }
                let end = start + needle.count
                if matches, end == folded.count || folded[end] == " " {
                    found.append(rawOffsets[start])
                }
            }
            start += 1
        }
        return found
    }
}
