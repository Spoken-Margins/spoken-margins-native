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
    public static let spokenSuffix = "\n\n" + spokenEnding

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

    /// What telling an opening from its whole article takes: a Library row or summary gives it.
    public struct Copy: Equatable, Sendable {
        public var id: String
        public var openingOnly: Bool?
        public var characterCount: Int?
        public var addresses: FriendEndTasters.ItemAddresses
        public var isDeleted: Bool

        public init(id: String, openingOnly: Bool?, characterCount: Int?,
                    addresses: FriendEndTasters.ItemAddresses, isDeleted: Bool = false) {
            self.id = id
            self.openingOnly = openingOnly
            self.characterCount = characterCount
            self.addresses = addresses
            self.isDeleted = isDeleted
        }

        public init(_ row: LibraryItemRow) {
            self.init(id: row.id, openingOnly: row.openingMark, characterCount: row.openingLength,
                      addresses: .init(reference: row.sourceReference, sourceURL: row.sourceURL))
        }
    }

    /// The whole article beside a cut opening at the same page address: checked with no cut found, not in Recently
    /// Deleted and at least 20% longer. An item never checked does not count, so an old opening can't pass as the whole.
    public static func wholeArticle(for opening: Copy, in copies: [Copy]) -> Copy? {
        guard opening.openingOnly == true, let length = opening.characterCount else { return nil }
        return copies.first { other in
            other.id != opening.id && other.openingOnly == false && !other.isDeleted
                && Double(other.characterCount ?? 0) >= Double(length) * 1.2
                && opening.addresses.web.contains { other.addresses.isPage($0) }
        }
    }

    /// The opening a whole article completes, if the Library holds one.
    public static func opening(completedBy whole: Copy, in copies: [Copy]) -> Copy? {
        copies.first { wholeArticle(for: $0, in: [whole]) != nil }
    }

    // MARK: - The sheet

    public static let sheetTitle = "Get the whole article"
    public static let openInSafari = "Open in Safari"
    public static let notThere = "Not there?"
    public static let stillOnlyStep = "Still only the opening. Sign in first."
    public static let gotWhole = "You have the whole article"
    public static let wholeIsHere = "The whole article is in your Library"
    public static let playOpening = "Play the opening"
    public static let listenToWhole = "Listen to the whole article"
    public static let listen = "Listen"
    public static let play = "Play"
    public static let pillPrefix = "Opening · "

    /// The site in "Sign in to <site>": the page's host without "www.".
    public static func siteName(of address: String) -> String {
        let host = URLComponents(string: address)?.host?.lowercased() ?? ""
        if host.isEmpty { return "the site" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The three steps. The second is Safari's own share tap on this device.
    public static func steps(site: String, isPad: Bool) -> [String] {
        ["Sign in to \(site)", isPad ? SaveFromSafariCoach.iPadFirstStep : SaveFromSafariCoach.steps[0], "Tap Spoken Margins"]
    }

    /// The address the sheet opens. Substack's app-link file leaves `#skip_deep_link` out of opening its app, so the
    /// page opens in Safari, where the listener signs in and shares it.
    public static func safariAddress(_ address: String) -> URL? {
        guard var components = URLComponents(string: address),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else { return nil }
        let host = components.host?.lowercased() ?? ""
        if components.fragment == nil, host.hasSuffix(".substack.com") || components.path.hasPrefix("/p/") {
            components.fragment = "skip_deep_link"
        }
        return components.url
    }

    /// Marks `item` cut. A recorded file made before the mark would leave out what is said at the end, so the item lets
    /// go of it and reads its text as speech again.
    static func markingCut(_ item: Item) -> Item {
        var item = item
        item.openingOnly = true
        if item.media?.sourceType == .generatedTTSPrerendered { item.media = nil }
        return item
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
