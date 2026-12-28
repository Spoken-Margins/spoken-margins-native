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

        public init(isMoving: Bool, onScreen: Set<Int>, row: Row?, pageHeight: Double) {
            self.isMoving = isMoving
            self.onScreen = onScreen
            self.row = row
            self.pageHeight = pageHeight
        }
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

    public init(maximumTries: Int = usualTries) { self.maximumTries = maximumTries }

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
        if reading.row?.isInView(pageHeight: reading.pageHeight) == true { return .done }
        guard tries < maximumTries else { return .done }
        tries += 1
        last = nil
        return .scrollAgain
    }
}
