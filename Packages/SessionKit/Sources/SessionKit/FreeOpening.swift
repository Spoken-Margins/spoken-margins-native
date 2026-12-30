import Foundation

/// A web article whose page gave only its free opening (#7148): the words every surface says, and the rules for
/// telling a cut article from the whole one. `Item.openingOnly` holds the mark: true cut, false checked and no cut
/// found, nil not checked (a feed body with no mark, or an item from an earlier build). The mark is read from the page
/// itself (`openingOnly` in `Tools/BrowserExtraction/browserExtractionCore.mjs`) and never written to a packet or export.
public enum FreeOpening {
    public static let addedMessage = "Added the free opening. The rest is for subscribers."
    public static let stillMessage = "Still only the free opening. The rest is for subscribers."
    public static let wholeArrivedMessage = "The whole article is in your Library."
    public static let restIsForSubscribers = "The rest is for subscribers"
    public static let getTheRest = "Get the rest"
    public static let rowLabel = "Opening only"
    /// What the narration says after the opening's last sentence: a queue moves on by itself, and a listener with the
    /// phone in a pocket never sees the cut edge.
    public static let spokenEnding = "That's the end of the free opening. The rest is for subscribers."

    public static func addedSpokenMessage(title: String) -> String {
        "Added the free opening of \(title). The rest is for subscribers."
    }

    public static func getTheRestAccessibilityLabel(title: String) -> String { "\(getTheRest) of \(title)" }

    /// The closing part as it is appended to the text a play speaks.
    static let spokenSuffix = "\n\n" + spokenEnding

    /// `spoken` without the closing part, when it ends with it. The text is the same either side of normalizing:
    /// only the white space before the sentence may differ.
    static func withoutSpokenEnding(_ spoken: String) -> String? {
        guard spoken.hasSuffix(spokenEnding) else { return nil }
        var body = Substring(spoken).dropLast(spokenEnding.count)
        while body.last?.isWhitespace == true { body.removeLast() }
        return String(body)
    }

    /// The source a play speaks without the closing part, when it was added to `articleText` (#292's suffix rules).
    public static func sourceWithoutSpokenEnding(_ source: String, articleText: String) -> String {
        guard source.hasSuffix(spokenSuffix), !articleText.hasSuffix(spokenSuffix) else { return source }
        return String(source.dropLast(spokenSuffix.count))
    }

    // MARK: - A feed's own body

    /// A cut Substack feed body ends with a link to the post itself with the words "Read more" (64 of 64 posts known to
    /// be gated, 0 of 57 known free). Returns the body without it, or nil when the body doesn't end that way.
    public static func feedBodyWithoutReadMore(_ body: String, postAddress: String) -> String? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"),
              let open = trimmed.range(of: "[Read more](", options: .backwards) else { return nil }
        let address = String(trimmed[open.upperBound...].dropLast())
        let post = FriendEndTasters.ItemAddresses(reference: postAddress, sourceURL: nil)
        guard !address.contains(")"), post.isPage(address) else { return nil }
        return trimmed[..<open.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - The whole article

    /// The whole article beside a cut opening at the same page address: checked with no cut found, not in Recently
    /// Deleted and at least 20% longer. An item never checked does not count, so an old opening can't pass as the whole.
    public static func wholeArticle<Fields: LibraryItemFields>(for opening: Fields, in items: [Fields]) -> Fields? {
        guard opening.openingOnly == true, let length = opening.textCharacterCount else { return nil }
        let addresses = addresses(of: opening)
        return items.first { other in
            other.id != opening.id && other.openingOnly == false && other.deletedAt == nil
                && Double(other.textCharacterCount ?? 0) >= Double(length) * 1.2
                && addresses.web.contains { Self.addresses(of: other).isPage($0) }
        }
    }

    public static func addresses<Fields: LibraryItemFields>(of item: Fields) -> FriendEndTasters.ItemAddresses {
        FriendEndTasters.ItemAddresses(reference: item.externalReference, sourceURL: item.sourceURL)
    }

    /// What adding a cut page means when its address is already in the Library (no second opening is made).
    enum Again {
        /// The whole article is here: add nothing.
        case whole(Item)
        /// An opening is here (marked, or unchecked and about this long): keep it and its text.
        case opening(Item)
        /// An unchecked item much longer than this: leave it alone.
        case longer(Item)
    }

    /// `existing` are the items at the page's address. Nil: add it as usual (which also brings back the same words from
    /// Recently Deleted).
    static func addingAgain(cutText text: String, existing: [Item]) -> Again? {
        let live = existing.filter { $0.deletedAt == nil && $0.mediaType == "text" }
        let length = Double(text.count)
        func count(_ item: Item) -> Double { Double(item.text?.count ?? 0) }
        if let whole = live.first(where: { $0.openingOnly == false && count($0) >= length * 1.2 }) { return .whole(whole) }
        if let opening = live.first(where: { $0.openingOnly == true }) { return .opening(opening) }
        if let same = live.first(where: { $0.openingOnly == nil && abs(count($0) - length) <= length * 0.2 }) {
            return .opening(same)
        }
        if let longer = live.first(where: { $0.openingOnly == nil && count($0) > length * 1.2 }) { return .longer(longer) }
        return nil
    }
}
