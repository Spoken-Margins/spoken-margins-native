import Foundation

/// What kind of card a Timeline row is drawn as (#4778). Chapters and the Beginning are compact headers, a page's links,
/// pictures, embeds and tables are compact children, and every row that carries content (passages, footnotes, scenes,
/// Margins, replies, turns) keeps its full card. The app maps each `TimelineRailEntry.Action` case to one of these with a
/// switch that names every case, so a new kind of row has to choose.
public enum TimelineRowRole: Equatable, Sendable {
    case chapter
    case beginning
    case sourceElement(kind: SourceElement.Kind, linkHost: String?)
    /// Adjacent links drawn as one card (#5537): its header counts them and names the host they share, if any.
    case linkRun(count: Int, sharedHost: String?)
    /// A chapter inside a reply (#5624): drawn as a compact header like an item's chapter, but it never folds and isn't a
    /// heading, so the headings rotor walks only the item's own chapters.
    case turnChapter
    case full
}

/// The words, icons and VoiceOver strings of a compact Timeline row and its fold control (#4778), so the view only lays
/// them out. The Design's rules: a chapter shows its type once (an icon, and "Chapter:" to VoiceOver) and its place once
/// (the corner); a folded chapter's hidden count lives on the fold control, never as a line of its own; a link folds its
/// host into its kind line.
public struct TimelineRowLines: Equatable, Sendable {
    /// False only for `full` rows, which keep today's card.
    public let isCompact: Bool
    /// The symbol before a header's title: `list.bullet` for a chapter, `backward.end` for the Beginning.
    public let leadingSystemImage: String?
    /// A child row's first line: "Link · x.com", "Link", "Picture", "Embed" or "Table".
    public let kindLine: String?
    public let kindSystemImage: String?
    /// A chapter is a heading, so VoiceOver's headings rotor jumps between chapters.
    public let isHeader: Bool

    public init(role: TimelineRowRole) {
        switch role {
        case .chapter:
            isCompact = true
            leadingSystemImage = "list.bullet"
            kindLine = nil
            kindSystemImage = nil
            isHeader = true
        case .beginning:
            isCompact = true
            leadingSystemImage = "backward.end"
            kindLine = nil
            kindSystemImage = nil
            isHeader = false
        case .turnChapter:
            isCompact = true
            leadingSystemImage = "list.bullet"
            kindLine = nil
            kindSystemImage = nil
            isHeader = false
        case .sourceElement(let kind, let linkHost):
            isCompact = true
            leadingSystemImage = nil
            kindLine = Self.kindLine(kind: kind, linkHost: linkHost)
            kindSystemImage = Self.kindSystemImage(kind)
            isHeader = false
        case .linkRun(let count, let sharedHost):
            isCompact = true
            leadingSystemImage = nil
            kindLine = Self.linkRunHeader(count: count, sharedHost: sharedHost)
            kindSystemImage = Self.kindSystemImage(.link)
            isHeader = false
        case .full:
            isCompact = false
            leadingSystemImage = nil
            kindLine = nil
            kindSystemImage = nil
            isHeader = false
        }
    }

    /// The one name of each kind of page element, shared by the row, its sheet's title and VoiceOver.
    public static func kindName(_ kind: SourceElement.Kind) -> String {
        switch kind {
        case .link: "Link"
        case .picture: "Picture"
        case .embed: "Embed"
        case .table: "Table"
        }
    }

    public static func kindSystemImage(_ kind: SourceElement.Kind) -> String {
        switch kind {
        case .link: "link"
        case .picture: "photo"
        case .embed: "play.rectangle"
        case .table: "tablecells"
        }
    }

    static func kindLine(kind: SourceElement.Kind, linkHost: String?) -> String {
        if kind == .link, let linkHost, !linkHost.isEmpty { return "Link · \(linkHost)" }
        return kindName(kind)
    }

    /// A link run's header (#5537): "4 links · anthropic.com" when every link shares the host, else "2 links". At accessibility
    /// sizes the host moves into every row, so the header is the count alone.
    public static func linkRunHeader(count: Int, sharedHost: String?, accessibilitySize: Bool = false) -> String {
        let counted = count == 1 ? "1 link" : "\(count) links"
        guard !accessibilitySize, let sharedHost, !sharedHost.isEmpty else { return counted }
        return "\(counted) · \(sharedHost)"
    }

    /// What VoiceOver reads for one row of a link run: the words, then the whole destination with its host
    /// ("of, anthropic.com/glasswing"). The row's `.isLink` trait adds "link".
    public static func linkRunRowLabel(words: String, fullDestination: String) -> String {
        "\(words), \(fullDestination)"
    }

    /// The row that opens a folded run: "3 more links".
    public static func linkRunMoreTitle(hidden: Int) -> String {
        hidden == 1 ? "1 more link" : "\(hidden) more links"
    }

    /// The same row as VoiceOver reads it: "Show 3 more links".
    public static func linkRunMoreSpoken(hidden: Int) -> String {
        "Show \(linkRunMoreTitle(hidden: hidden))"
    }

    /// The title a row shows: a chapter with no title says "Untitled chapter" rather than nothing.
    public static func displayTitle(role: TimelineRowRole, title: String) -> String {
        if role == .chapter || role == .turnChapter, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Untitled chapter"
        }
        return title
    }

    /// A full card's kind as VoiceOver reads it (#5624): "My Margin in AI Response 2" for a row nested under a reply, which
    /// the row itself shows only by its indent and the reply above it.
    public static func fullCardKind(kind: String, nestedIn: String?) -> String {
        guard let nestedIn, !nestedIn.isEmpty else { return kind }
        return "\(kind) in \(nestedIn)"
    }

    /// A PDF passage or figure row's words (#5624): the excerpt without the label its kind line already shows, so
    /// "Table 2" over "Table 2. Mass loss…" reads "Table 2" over "Mass loss…". The label must end where a word ends
    /// ("Table 2" never strips "Table 20"), and the punctuation and spaces after it go too. An excerpt that is only its
    /// label leaves nothing, so the row draws no words line.
    public static func contentTitle(label: String?, excerpt: String) -> String {
        guard let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty,
              let range = excerpt.range(of: label, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) else {
            return excerpt
        }
        let rest = excerpt[range.upperBound...]
        let scalars = Array(rest.unicodeScalars.prefix(2))
        if let next = scalars.first, CharacterSet.alphanumerics.contains(next) { return excerpt }
        // "Table 2.5" or "Figure 3,4" is another label, not "Table 2" and its full stop.
        if scalars.count == 2, ".,".unicodeScalars.contains(scalars[0]), CharacterSet.decimalDigits.contains(scalars[1]) {
            return excerpt
        }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".:;,-\u{2013}\u{2014}"))
        return String(String.UnicodeScalarView(rest.unicodeScalars.drop(while: { separators.contains($0) })))
    }

    /// The icon on a PDF passage or figure row's kind line (#5624 Design, B).
    public static func sourceRoleSystemImage(_ role: StructuredDocument.Role) -> String {
        switch role {
        case .caption: "text.below.photo"
        case .table: "tablecells"
        case .footnote: "text.append"
        case .reference: "books.vertical"
        case .figureText: "photo"
        default: "doc.text"
        }
    }

    /// What VoiceOver reads for a compact row, or nil for a `full` row, which keeps today's label.
    /// - Parameters:
    ///   - spokenPosition: the corner as VoiceOver reads it ("48 percent", "about 65 percent", "1 hour, 7 minutes, 30 seconds").
    ///   - currentSpoken: the current line with its separators read as pauses ("Current chapter, 51%"); nil when the row
    ///     isn't current.
    ///   - containsCurrent: the chapter is folded and the playhead is on one of its hidden rows.
    ///   - detail: the Beginning's overview excerpt, read after its place; ignored for every other role.
    ///   - nestedIn: the reply a `turnChapter` row sits under ("AI Response 2"), said once since the row doesn't write it.
    public static func spokenLabel(role: TimelineRowRole, title: String, spokenPosition: String, currentSpoken: String?,
                                   containsCurrent: Bool, detail: String = "", nestedIn: String? = nil) -> String? {
        let shownTitle = displayTitle(role: role, title: title)
        switch role {
        case .full:
            return nil
        case .chapter:
            if let currentSpoken {
                return "\(currentSpoken). \(shownTitle). Starts at \(spokenPosition)."
            }
            let base = "Chapter: \(shownTitle), \(spokenPosition)."
            return containsCurrent ? "\(base) Playing in this chapter." : base
        case .turnChapter:
            let reply = nestedIn.flatMap { $0.isEmpty ? nil : $0 }
            if let currentSpoken {
                // "Current chapter in AI Response 2. Salvage rights. Starts at 40 percent." The reply goes after the state
                // words, before any position the current line adds ("Current chapter in AI Response 2, 51%").
                var state = currentSpoken
                if let reply {
                    let lead = "Current chapter"
                    state = state.hasPrefix(lead) ? lead + " in \(reply)" + state.dropFirst(lead.count) : "\(state) in \(reply)"
                }
                return "\(state). \(shownTitle). Starts at \(spokenPosition)."
            }
            return "\(reply.map { "Chapter in \($0)" } ?? "Chapter"): \(shownTitle), \(spokenPosition)."
        case .beginning:
            var parts: [String] = []
            if let currentSpoken { parts.append("\(currentSpoken).") }
            parts.append("Beginning, \(spokenPosition).")
            if !detail.isEmpty { parts.append(detail) }
            return parts.joined(separator: " ")
        case .linkRun(let count, _):
            // The card's first element: its count, place and phrase (passed as the title, without ellipses).
            let base = "\(linkRunHeader(count: count, sharedHost: nil)), \(spokenPosition). \(shownTitle)"
            return currentSpoken.map { "\($0). \(base)" } ?? base
        case .sourceElement(let kind, let linkHost):
            let lead: String
            if kind == .link, let linkHost, !linkHost.isEmpty {
                lead = "Link to \(linkHost)"
            } else {
                lead = kindName(kind)
            }
            let base = "\(lead): \(shownTitle), \(spokenPosition)."
            return currentSpoken.map { "\($0). \(base)" } ?? base
        }
    }

    /// The fold control's VoiceOver label: short, so the chapter's title isn't read twice in a row.
    public static func foldLabel(isFolded: Bool) -> String {
        isFolded ? "Expand" : "Collapse"
    }

    /// The fold control's VoiceOver value: "3 rows hidden", "3 rows hidden, new inside", or "Expanded".
    public static func foldValue(summary: TimelineChapterFolding.HiddenSummary?) -> String {
        summary?.text ?? "Expanded"
    }

    /// What Voice Control accepts for the fold control: "Expand", "Expand chapter", "Expand <title>".
    public static func foldInputLabels(isFolded: Bool, title: String) -> [String] {
        let verb = foldLabel(isFolded: isFolded)
        let shownTitle = displayTitle(role: .chapter, title: title)
        return [verb, "\(verb) chapter", "\(verb) \(shownTitle)"]
    }

    /// The chapter row's own named action, so VoiceOver can fold or open it without finding the control.
    public static func rowFoldActionName(isFolded: Bool) -> String {
        isFolded ? "Expand chapter" : "Collapse chapter"
    }
}
