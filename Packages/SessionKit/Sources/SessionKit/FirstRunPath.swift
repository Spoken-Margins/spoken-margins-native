import Foundation

/// #6008: the four pictures the first screen shows, in reading order. Tapping one starts that person's path, and each
/// path owes one ending, on the screen already built for it, after the first Margin of theirs that fits.
public enum FirstRunPath: String, CaseIterable, Codable, Identifiable, Sendable {
    /// "Grow your notes" (#6004).
    case notes
    /// "Write your essay" (#6007).
    case essay
    /// "Give feedback" (#5603).
    case feedback
    /// "Keep in touch" (#4672's person step).
    case touch

    public var id: String { rawValue }

    /// The one word label under the picture, as the drawings name them.
    public var title: String {
        switch self {
        case .notes: "Grow your notes"
        case .essay: "Write your essay"
        case .feedback: "Give feedback"
        case .touch: "Keep in touch"
        }
    }

    /// What VoiceOver adds after the label: what the picture shows.
    public var pictureHint: String {
        switch self {
        case .notes: "Someone answers a podcast out loud, and the thought joins their notes."
        case .essay: "A student talks back to the reading, and writes the essay from what they said."
        case .feedback: "A teacher talks through a student's paper, and the student reads the comments."
        case .touch: "Two friends far apart answer each other inside the same episode."
        }
    }

    /// Essay and feedback go straight to their files; the others (and Just listen) show something to hear.
    public var opensFiles: Bool { self == .essay || self == .feedback }

    public enum Ending: Equatable, Sendable {
        /// #6004's "your note" screen, with the words of that Margin.
        case grownNote
        /// "Your page has begun".
        case essayPage
        /// Nothing rises: pausing shows "Send the paper back" (#5603), and that counts.
        case sendPaperBack
        /// The person step, with "Send this Margin" (#4672).
        case sendToSomeone
    }

    public var ending: Ending {
        switch self {
        case .notes: .grownNote
        case .essay: .essayPage
        case .feedback: .sendPaperBack
        case .touch: .sendToSomeone
        }
    }

    /// The facts about one of the listener's own Margins that decide whether it fits a path's ending.
    public struct MarginFacts: Equatable, Sendable {
        /// Its item was kept together on the essay path.
        public var onEssayItem: Bool
        /// Its item is marked "Their paper".
        public var onTheirPaper: Bool
        /// `MarginPlacePresentation.offersShare`, and not a Margin on the welcome piece.
        public var canBeShared: Bool

        public init(onEssayItem: Bool = false, onTheirPaper: Bool = false, canBeShared: Bool = false) {
            self.onEssayItem = onEssayItem
            self.onTheirPaper = onTheirPaper
            self.canBeShared = canBeShared
        }
    }

    public func fits(_ margin: MarginFacts) -> Bool {
        switch self {
        case .notes: true
        case .essay: margin.onEssayItem
        case .feedback: margin.onTheirPaper
        case .touch: margin.canBeShared
        }
    }
}

/// What the app keeps about the picked path, on this phone only (never in a packet, export or sync).
public struct FirstRunPathStore {
    static let pathKey = "firstRun.path"
    static let shownKey = "firstRun.pathEndingShown"
    static let essayItemsKey = "firstRun.pathEssayItems"
    static let essayCollectionKey = "firstRun.pathEssayCollection"
    static let friendPlayableKey = "firstRun.picturesFriendPlayable"
    static let heardMarginKey = "firstRun.pathHeardMargin"
    /// Set when a launch decides it is a new listener's; cleared when the four are used, skipped or closed. While set,
    /// the four are still owed, whatever else has happened (killed on them, or a friend's file came first).
    public static let picturesOwedKey = "firstRun.picturesOwed"
    /// The friend's item that came first: the four wait until its Margins have been heard.
    static let friendItemKey = "firstRun.picturesFriendItem"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: The four

    public var picturesOwed: Bool {
        get { defaults.bool(forKey: Self.picturesOwedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.picturesOwedKey) }
    }

    public var friendItemId: String? {
        get { defaults.string(forKey: Self.friendItemKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.friendItemKey) }
    }

    /// The four were used, skipped or closed: they don't come back by themselves.
    public func spendPictures() {
        picturesOwed = false
        friendItemId = nil
        defaults.removeObject(forKey: Self.friendPlayableKey)
    }

    /// The friend's item had a Margin that could play, seen on any visit: hearing them all is what counts then.
    public var friendHadPlayable: Bool {
        get { defaults.bool(forKey: Self.friendPlayableKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.friendPlayableKey) }
    }

    // MARK: The path and its ending

    public var path: FirstRunPath? {
        defaults.string(forKey: Self.pathKey).flatMap(FirstRunPath.init(rawValue:))
    }

    public var endingsShown: Set<FirstRunPath> {
        Set((defaults.stringArray(forKey: Self.shownKey) ?? []).compactMap(FirstRunPath.init(rawValue:)))
    }

    /// The path whose ending is still to come. Nil with no path, or once that path's ending has shown.
    public var owedPath: FirstRunPath? {
        path.flatMap { endingsShown.contains($0) ? nil : $0 }
    }

    public func choose(_ path: FirstRunPath) {
        forget()
        defaults.set(path.rawValue, forKey: Self.pathKey)
    }

    /// Back, Skip, Just listen, or the essay's files added separately.
    public func forget() {
        defaults.removeObject(forKey: Self.pathKey)
        defaults.removeObject(forKey: Self.essayItemsKey)
        defaults.removeObject(forKey: Self.essayCollectionKey)
        defaults.removeObject(forKey: Self.heardMarginKey)
    }

    /// The essay path's files were added separately: there is no page, so today's question comes instead.
    public func essayFilesSeparated() {
        if path == .essay, essayItemIds.isEmpty { forget() }
    }

    /// Marking a paper as "Their paper" on another path switches the path to Give feedback.
    public func markedTheirPaper() {
        guard let owed = owedPath, owed != .feedback else { return }
        choose(.feedback)
    }

    public var essayItemIds: [String] {
        get { defaults.stringArray(forKey: Self.essayItemsKey) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Self.essayItemsKey) }
    }

    public var essayCollectionId: String? {
        get { defaults.string(forKey: Self.essayCollectionKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.essayCollectionKey) }
    }

    /// The newest own Margin heard back (or written and shown) while an ending was owed. The presenter reads this one,
    /// never just the newest Margin.
    public var heardMarginId: String? {
        get { defaults.string(forKey: Self.heardMarginKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.heardMarginKey) }
    }

    /// The ending has shown, or was closed: it is not asked again.
    public func markShown(_ path: FirstRunPath) {
        let shown = endingsShown.union([path])
        defaults.set(shown.map(\.rawValue).sorted(), forKey: Self.shownKey)
    }

    /// The ending's sheet has closed: nothing reads the heard Margin after it.
    public func clearHeardMargin() {
        defaults.removeObject(forKey: Self.heardMarginKey)
    }
}

/// A friend who arrived by link or file finishes what they were sent first, and then sees the four (#6008).
public enum FirstRunFriendPictures {
    /// - Parameters:
    ///   - playableFriendMargins: the friend's Margins on their item that can play at their place.
    ///   - unheardPlayableMargins: those of them not heard yet.
    ///   - itemFinished: the listener finished the friend's item.
    public static func isDue(
        playableFriendMargins: Int,
        unheardPlayableMargins: Int,
        itemFinished: Bool,
        somethingPlaying: Bool,
        arrivedOnLibrary: Bool,
        somethingElseDue: Bool
    ) -> Bool {
        let heardThemAll = playableFriendMargins > 0 && unheardPlayableMargins == 0
        return (heardThemAll || itemFinished) && !somethingPlaying && arrivedOnLibrary && !somethingElseDue
    }
}
