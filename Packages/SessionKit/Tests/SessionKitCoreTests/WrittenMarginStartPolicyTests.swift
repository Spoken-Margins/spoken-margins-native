import XCTest
@testable import SessionKit

/// #6414: a written Margin from Siri or a Shortcut never cuts a friend's voice off or moves the app's screen; the
/// in-app pencil keeps the #6157 Reply path. Every entry crossed with every kind of sounding audio.
final class WrittenMarginStartPolicyTests: XCTestCase {
    private typealias Policy = WrittenMarginStartPolicy

    func testHandsFreeOverAFriendsMarginHoldsHerVoiceAndAnswersHer() {
        XCTAssertEqual(Policy.plan(entry: .handsFree, sounding: .friendsMargin(isStop: false), replyAlreadyChosen: false), .holdVoiceAndReply)
    }

    func testThePencilOverAFriendsMarginKeepsTheReplyPath() {
        XCTAssertEqual(Policy.plan(entry: .onScreen, sounding: .friendsMargin(isStop: false), replyAlreadyChosen: false), .replyOnScreen)
    }

    func testOnlyAHandsFreeStartOverAFriendsMarginEverHoldsAVoice() {
        let soundings: [Policy.Sounding] = [.source, .friendsMargin(isStop: false), .friendsMargin(isStop: true), .ownMargin, .marginMoment, .skimSummary]
        for entry in [Policy.Entry.onScreen, .handsFree] {
            for sounding in soundings {
                for chosen in [false, true] {
                    let plan = Policy.plan(entry: entry, sounding: sounding, replyAlreadyChosen: chosen)
                    let label = "\(entry) \(sounding) chosen=\(chosen)"
                    // A hands-free start never navigates.
                    if entry == .handsFree { XCTAssertNotEqual(plan, .replyOnScreen, label) }
                    if plan == .holdVoiceAndReply {
                        XCTAssertEqual(entry, .handsFree, label)
                        XCTAssertEqual(sounding, .friendsMargin(isStop: false), label)
                        XCTAssertFalse(chosen, label)
                    }
                }
            }
        }
    }

    func testTheOtherVoicesKeepTheirStartForBothEntries() {
        for entry in [Policy.Entry.onScreen, .handsFree] {
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .source, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .source, replyAlreadyChosen: true), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .ownMargin, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .marginMoment, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .skimSummary, replyAlreadyChosen: false), .refuse)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .friendsMargin(isStop: true), replyAlreadyChosen: false), .refuse)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .friendsMargin(isStop: false), replyAlreadyChosen: true), .refuse)
        }
    }
}
