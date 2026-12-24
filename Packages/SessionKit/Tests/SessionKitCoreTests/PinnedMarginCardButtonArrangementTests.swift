import XCTest
@testable import SessionKit

/// The rows the pinned Margin card may draw its buttons in (#5707): flattest first, so the view can pick the first in which
/// every title is whole. Before this the card had one row only, and a friend's run-up cut "Skip to Sam now" and "Start a
/// minute earlier" to "Skip t…" and "Start…".
final class PinnedMarginCardButtonArrangementTests: XCTestCase {
    private let sam = PinnedMarginCard.Subject.friend("Sam")

    private func card(
        _ stage: PinnedMarginCard.Stage, run: PinnedMarginCard.Run = .review, press: NextMarginPress = .unavailable,
        subject: PinnedMarginCard.Subject? = nil, chains: Bool = false, startEarlier: Bool = true
    ) -> PinnedMarginCard {
        PinnedMarginCard(
            subject: subject ?? sam, stage: stage, voiceTime: "0:04 of 0:42", nextPress: press, run: run,
            chainsWithoutLeadIn: chains, canStartEarlier: startEarlier)
    }

    private func titles(_ card: PinnedMarginCard, large: Bool = false) -> [[[String]]] {
        card.buttonArrangements(atAccessibility3OrLarger: large).map { $0.map { $0.map(\.title) } }
    }

    func testAReviewRunUpTriesOneRowThenTheMainButtonWithItsExitThenOneButtonARow() {
        let runUp = card(.comingUp(msRemaining: 18_000), press: .playMarginNow)
        XCTAssertEqual(titles(runUp), [
            [["Skip to Sam now", "Start a minute earlier", "Stop Margins"]],
            [["Skip to Sam now", "Stop Margins"], ["Start a minute earlier"]],
            [["Skip to Sam now"], ["Start a minute earlier"], ["Stop Margins"]],
        ])
    }

    func testAPlainMomentRunUpDoesTheSameWithKeepListening() {
        let runUp = card(.comingUp(msRemaining: 18_000), run: .moment)
        XCTAssertEqual(titles(runUp), [
            [["Skip to Sam now", "Start a minute earlier", "Keep listening"]],
            [["Skip to Sam now", "Keep listening"], ["Start a minute earlier"]],
            [["Skip to Sam now"], ["Start a minute earlier"], ["Keep listening"]],
        ])
    }

    func testAReviewFarOffHasTheHopAndStopInOneRowOrTwo() {
        let farOff = card(.comingUp(msRemaining: 100_000), press: .seekToLeadIn(mediaTimeMs: 60_000))
        XCTAssertEqual(titles(farOff), [
            [["Skip to just before Sam", "Stop Margins"]],
            [["Skip to just before Sam"], ["Stop Margins"]],
        ])
    }

    func testWhileTheVoiceSpeaksStartAMinuteEarlierTakesTheSecondRow() {
        let speaking = card(.speaking, press: .skipVoice)
        XCTAssertEqual(titles(speaking), [
            [["Skip this Margin", "Start a minute earlier"]],
            [["Skip this Margin"], ["Start a minute earlier"]],
        ])
    }

    func testRetryAndSkipHaveTwoArrangements() {
        XCTAssertEqual(titles(card(.failed)), [[["Retry", "Skip this Margin"]], [["Retry"], ["Skip this Margin"]]])
    }

    func testAQuietButtonAloneHasOneArrangement() {
        XCTAssertEqual(titles(card(.silentHere(words: "Sam's note", isApproximate: false), run: .none)), [[["Dismiss"]]])
    }

    func testOneButtonHasOneArrangementAndNoButtonsHaveNone() {
        XCTAssertEqual(titles(card(.loading)), [[["Skip this Margin"]]])
        XCTAssertEqual(card(.lastMargin(senders: 1)).buttonArrangements(atAccessibility3OrLarger: false), [])
    }

    func testEveryArrangementHoldsEachShownButtonOnce() {
        let stages: [PinnedMarginCard] = [
            card(.comingUp(msRemaining: 18_000), press: .playMarginNow),
            card(.comingUp(msRemaining: 18_000), run: .moment),
            card(.speaking, press: .skipVoice),
            card(.speaking, chains: true),
            card(.failed),
            card(.waitingForTap, run: .none),
            card(.caughtUp(stillNew: 0, allReplies: false, shareText: "Thanks"), run: .none),
        ]
        for card in stages {
            for large in [false, true] {
                let shown = card.shownActions(atAccessibility3OrLarger: large).map(\.title)
                for rows in card.buttonArrangements(atAccessibility3OrLarger: large) {
                    XCTAssertEqual(rows.flatMap { $0 }.map(\.title).sorted(), shown.sorted(), "\(card.stage)")
                    XCTAssertFalse(rows.contains { $0.isEmpty }, "\(card.stage): an empty row")
                }
            }
        }
    }

    func testAtAccessibility3NoArrangementHoldsStartAMinuteEarlier() {
        let runUp = card(.comingUp(msRemaining: 18_000), press: .playMarginNow)
        XCTAssertEqual(titles(runUp, large: true), [
            [["Skip to Sam now", "Stop Margins"]],
            [["Skip to Sam now"], ["Stop Margins"]],
        ])
        XCTAssertEqual(titles(card(.speaking, press: .skipVoice), large: true), [[["Skip this Margin"]]])
    }
}
