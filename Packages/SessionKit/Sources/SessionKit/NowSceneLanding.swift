import Foundation

/// Whether a scroll to the playing sentence on Now got there, and whether to scroll again (#7055).
///
/// The scene's rows are built only near the screen, so a scroll to a far row aims at a guess of where it is. As the rows
/// on the way are built at their real heights the guess goes stale, and the scroll comes to rest short of the sentence,
/// past it, or never sets off. The view reads the screen a few times after each scroll of its own and asks here what to
/// do. It ends once the sentence is in view at rest, or after `maximumTries` more scrolls, so it can't go on for ever.
public struct NowSceneLanding: Equatable, Sendable {
    /// Where the playing sentence's row is, in points from the top of the visible part of the page.
    public struct Row: Equatable, Sendable {
        public let top: Double
        public let bottom: Double

        public init(top: Double, bottom: Double) {
            self.top = top
            self.bottom = bottom
        }

        /// At least half of the row shows, or it fills at least half of the page (a long sentence at a large text size).
        public func isInView(pageHeight: Double) -> Bool {
            let height = min(bottom - top, pageHeight)
            guard height > 0 else { return false }
            return min(bottom, pageHeight) - max(top, 0) >= height / 2
        }
    }

    /// One look at the screen.
    public struct Reading: Equatable, Sendable {
        /// The page is still scrolling, by itself or under a finger.
        public let isMoving: Bool
        /// The sentences on screen, by id: two looks that differ are not at rest yet.
        public let onScreen: Set<Int>
        /// The playing sentence's row; nil when it isn't built.
        public let row: Row?
        public let pageHeight: Double

        /// The list can't scroll any further down.
        public let isAtEnd: Bool

        public init(isMoving: Bool, onScreen: Set<Int>, row: Row?, pageHeight: Double, isAtEnd: Bool = false) {
            self.isMoving = isMoving
            self.onScreen = onScreen
            self.row = row
            self.pageHeight = pageHeight
            self.isAtEnd = isAtEnd
        }
    }

    /// What counts as having got there.
    public enum Goal: Equatable, Sendable {
        /// The row is in view (`Row.isInView`): Now's playing sentence.
        case inView
        /// The row's top is at the top of the page, or the list is at its end with the row's top in view: the note a
        /// Margins tap asked for (#7101).
        case atTop
    }

    public enum Step: Equatable, Sendable {
        case lookAgain
        case scrollAgain
        case done
    }

    public static let usualTries = 5

    public let maximumTries: Int
    private var last: Reading?
    public private(set) var tries = 0

    private let goal: Goal

    public init(maximumTries: Int = usualTries, goal: Goal = .inView) {
        self.maximumTries = maximumTries
        self.goal = goal
    }

    public mutating func next(_ reading: Reading) -> Step {
        guard !reading.isMoving else {
            last = nil
            return .lookAgain
        }
        // At rest is two looks alike.
        guard reading == last else {
            last = reading
            return .lookAgain
        }
        if hasLanded(reading) { return .done }
        guard tries < maximumTries else { return .done }
        tries += 1
        last = nil
        return .scrollAgain
    }

    private func hasLanded(_ reading: Reading) -> Bool {
        guard let row = reading.row else { return false }
        switch goal {
        case .inView: return row.isInView(pageHeight: reading.pageHeight)
        case .atTop: return abs(row.top) <= 2 || (reading.isAtEnd && row.top >= -0.5 && row.top < reading.pageHeight)
        }
    }
}
