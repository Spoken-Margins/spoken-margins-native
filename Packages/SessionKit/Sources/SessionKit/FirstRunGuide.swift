import Foundation

/// #5602: whether a launch opens on "What do you want to hear first?". The pick replaces the drawer that used to open
/// by itself on a fresh install: the podcast tile opens that drawer now.
///
/// Only a new listener's launch owes it: the store opened and was empty before the Welcome sample was seeded
/// (`libraryWasEmptyAtLaunch`, false when the Library could not be opened at all), with no follows. An upgrade maps the
/// old drawer's keys: a drawer already seen means the pick is seen; a drawer held back by a friend's file means a
/// friend's item reached the Library, so the pick is spent; a drawer owed after a friend's file failed means the pick
/// is owed, but only while the Library still holds nothing but the seeded items (the failed file added none) and
/// nothing is followed. A seeded item list that is empty means the store wasn't read, so it never counts as new.
/// `hasRunBefore` (a first Margin heard, which the first-run migration marks on every upgrade, or Terms accepted) means
/// this install has been used: a listener who emptied their Library is not new (the audit on PR #5678).
public enum FirstRunPickPolicy {
    public static func owed(
        libraryWasEmptyAtLaunch: Bool,
        hasRunBefore: Bool,
        libraryItemIds: [String],
        seededItemIds: Set<String>,
        followedSourceCount: Int,
        pickSeen: Bool,
        drawerSeen: Bool,
        heldBackByFriendFile: Bool,
        owedAfterFailure: Bool,
        picturesOwed: Bool = false
    ) -> Bool {
        // #6008: once a launch decided this listener is new, the four stay owed until used, skipped or closed, even
        // though that launch seeded the Welcome sample and may have accepted Terms.
        if picturesOwed, !pickSeen { return true }
        guard !pickSeen, !drawerSeen, !hasRunBefore, followedSourceCount == 0 else { return false }
        if owedAfterFailure {
            return !libraryItemIds.isEmpty && libraryItemIds.allSatisfy(seededItemIds.contains)
        }
        return libraryWasEmptyAtLaunch && !heldBackByFriendFile
    }
}

/// #5602: the three steps of the guided start (pick, listen, Margin), and the small eyebrow that says this is a guide.
/// The app stores `step` (`firstRun.guideStep`). With nothing stored there is no guide: an existing install never sees
/// the eyebrow.
public struct FirstRunGuide: Equatable, Sendable {
    public enum Step: String, Equatable, Sendable {
        case pick
        case listen
        case margin
        case done
    }

    /// The four tiles of the pick screen, in reading order.
    public enum Tile: String, CaseIterable, Identifiable, Equatable, Sendable {
        case podcast
        case article
        case document
        case howItWorks

        public var id: String { rawValue }
    }

    public static let stepCount = 3

    public private(set) var step: Step?

    /// - Parameter stored: the stored step's raw value; nil or unknown means no guide.
    public init(stored: String?) {
        step = stored.flatMap(Step.init(rawValue:))
    }

    /// The pick screen has shown: the guide starts at step 1.
    public static var started: FirstRunGuide {
        var guide = FirstRunGuide(stored: nil)
        guide.step = .pick
        return guide
    }

    public var storedValue: String? { step?.rawValue }

    /// The step's number, 1 to 3, while the guide runs; nil before it starts and once it is done.
    public var number: Int? {
        switch step {
        case .pick: 1
        case .listen: 2
        case .margin: 3
        case .done, nil: nil
        }
    }

    /// Whether Now Playing shows the eyebrow: once a tile has reached sound, until the guide is done.
    public var showsOnNowPlaying: Bool { step == .listen || step == .margin }

    /// "Guided start · 2 of 3", or "2 of 3" at accessibility text sizes. Nil when no step shows.
    public func eyebrow(accessibilitySize: Bool) -> String? {
        guard let number else { return nil }
        let count = "\(number) of \(Self.stepCount)"
        return accessibilitySize ? count : "Guided start · \(count)"
    }

    /// What VoiceOver reads for the eyebrow.
    public var accessibilityLabel: String? {
        number.map { "Guided start, step \($0) of \(Self.stepCount)" }
    }

    /// The words shown for a moment when the first Margin heard back ends the guide (#5873; it was the save).
    public static let doneLine = "Guided start done"

    /// Whether a hearing ends the guide quietly, with no done line (#5873 Screen 6): the listener's own spoken Margin
    /// stopped early or couldn't play, so the first Margin was saved but not heard. A hear-it-land playback that is
    /// still running (a second save replaced the stopped one) keeps the guide waiting for that one's end.
    public static func endsQuietly(after hearing: MarginHearing, playbackStillRunning: Bool) -> Bool {
        guard hearing.isListenersOwn, hearing.kind == .spoken, !playbackStillRunning else { return false }
        return hearing.outcome == .stoppedEarly || hearing.outcome == .couldNotPlay
    }

    // MARK: Transitions. Each returns whether the step changed, so the app writes the key only then.

    /// Sound started from a tile.
    @discardableResult
    public mutating func soundStarted() -> Bool { move(from: [.pick], to: .listen) }

    /// The first-Margin prompt showed.
    @discardableResult
    public mutating func promptShown() -> Bool { move(from: [.listen], to: .margin) }

    /// A Margin was saved, the prompt was dismissed, or the listener tapped Skip.
    @discardableResult
    public mutating func finish() -> Bool { move(from: [.pick, .listen, .margin], to: .done) }

    private mutating func move(from: Set<Step>, to next: Step) -> Bool {
        guard let step, from.contains(step) else { return false }
        self.step = next
        return true
    }
}
