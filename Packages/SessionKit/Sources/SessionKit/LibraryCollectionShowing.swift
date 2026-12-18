import Foundation

/// Which of a collection's items its own screen lists (#6026). Cole, 2026-12-08: "I just don't need to see all the things
/// that I finished in the collection … by default"; 2026-12-18 a 134-item collection said "1 unfinished" and nothing on
/// the screen led to it.
///
/// The screen opens on Unfinished, the Library's own rule (`LibraryQueryRow.staysInUnfinished`): not finished, or
/// finished with a friend's Margins still new (#4103). The list only hides rows: the collection's order and each row's
/// place number stay, and Continue, Add to Queue and a row's ▶ read `LibraryCollectionProgress`, never this.
public enum LibraryCollectionShowing: String, CaseIterable, Equatable, Sendable {
    case unfinished
    case finished
    case all

    /// The chip's and the menu's words.
    public var title: String {
        switch self {
        case .unfinished: return "Unfinished"
        case .finished: return "Finished"
        case .all: return "All"
        }
    }

    /// The chip's symbol: filled while it hides something, so the words and the shape both say so.
    public var symbol: String {
        self == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
    }

    /// Whether `entry` is listed.
    public func lists(_ entry: LibraryCollectionProgress.Entry) -> Bool {
        switch self {
        case .unfinished: return entry.row.staysInUnfinished
        case .finished: return entry.state == .finished
        case .all: return true
        }
    }

    /// The entries listed, in the collection's order, with their own place numbers.
    public func entries(of progress: LibraryCollectionProgress) -> [LibraryCollectionProgress.Entry] {
        progress.entries.filter(lists)
    }

    /// What VoiceOver reads for the chip: "Showing unfinished, 1 of 134".
    public func accessibilityValue(_ progress: LibraryCollectionProgress) -> String {
        "Showing \(title.lowercased()), \(entries(of: progress).count) of \(progress.itemCount)"
    }
}

/// What the collection screen draws around the listed rows (#6026): the line after the last row, and the card in place of
/// an empty list. Words live here so the app only styles them.
public struct LibraryCollectionShownList: Equatable, Sendable {
    public let showing: LibraryCollectionShowing
    public let entries: [LibraryCollectionProgress.Entry]
    /// Items the choice leaves out.
    public let hiddenCount: Int
    let itemCount: Int
    let isImporting: Bool

    public init(_ progress: LibraryCollectionProgress, showing: LibraryCollectionShowing) {
        self.showing = showing
        entries = showing.entries(of: progress)
        hiddenCount = progress.itemCount - entries.count
        itemCount = progress.itemCount
        isImporting = progress.isImporting
    }

    /// "133 finished hidden" after the last row; nil when nothing is hidden or nothing is listed (the card says it then).
    /// The Library's line has the same shape (#4698).
    public var hiddenLine: String? {
        guard hiddenCount > 0, !entries.isEmpty else { return nil }
        switch showing {
        case .unfinished: return "\(hiddenCount) finished hidden"
        case .finished: return "\(hiddenCount) unfinished hidden"
        case .all: return nil
        }
    }

    /// The tap after `hiddenLine` and on the empty card: it shows every item.
    public static let showAllWords = "Show all"

    /// The card in place of rows when the choice lists none of a collection that has items.
    public struct EmptyCard: Equatable, Sendable {
        public var symbol: String
        public var title: String
        public var detail: String
    }

    public var emptyCard: EmptyCard? {
        // While a folder or list is still arriving, "All N finished" would be wrong; the header says "Adding…".
        guard entries.isEmpty, itemCount > 0, !isImporting else { return nil }
        switch showing {
        case .unfinished:
            return EmptyCard(
                symbol: "checkmark.circle",
                title: itemCount == 1 ? "Finished" : "All \(itemCount) finished",
                detail: "Everything here is finished. Your Margins are all still here.")
        case .finished:
            return EmptyCard(symbol: "circle", title: "Nothing finished yet", detail: "What you finish stays here, in its place.")
        case .all:
            return nil
        }
    }
}

/// The listener's own pick for each collection, kept on the device (#6026). Only a pick the listener makes is kept; a
/// collection never picked opens on Unfinished.
public struct LibraryCollectionShowingStore {
    static let key = "libraryCollectionShowing"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func showing(for collectionID: String) -> LibraryCollectionShowing {
        let saved = defaults.dictionary(forKey: Self.key)?[collectionID] as? String
        return saved.flatMap(LibraryCollectionShowing.init(rawValue:)) ?? .unfinished
    }

    public func save(_ showing: LibraryCollectionShowing, for collectionID: String) {
        var saved = defaults.dictionary(forKey: Self.key) ?? [:]
        saved[collectionID] = showing.rawValue
        defaults.set(saved, forKey: Self.key)
    }
}
