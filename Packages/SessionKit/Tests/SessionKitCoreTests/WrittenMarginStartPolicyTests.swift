import XCTest
@testable import SessionKit

/// #6414: a written Margin from Siri or a Shortcut never cuts a friend's voice off or moves the app's screen; the
/// in-app pencil keeps the #6157 Reply path; both answer her by one rule. Every entry crossed with every kind of
/// sounding audio.
final class WrittenMarginStartPolicyTests: XCTestCase {
    private typealias Policy = WrittenMarginStartPolicy
    private static let friendHere = Policy.Sounding.friendsMargin(isStop: false, place: .inPlayingItem)
    private static let allSoundings: [Policy.Sounding] = {
        var all: [Policy.Sounding] = [.source, .ownMargin, .marginMoment, .skimSummary]
        for isStop in [false, true] {
            for place in [Policy.FriendsPlace.inPlayingItem, .inAnotherItem, .none, .notInLibrary] {
                all.append(.friendsMargin(isStop: isStop, place: place))
            }
        }
        return all
    }()

    func testHandsFreeOverAFriendsMarginHoldsHerVoiceAndAnswersHer() {
        XCTAssertEqual(Policy.plan(entry: .handsFree, sounding: Self.friendHere, replyAlreadyChosen: false), .holdVoiceAndReply)
    }

    func testThePencilOverAFriendsMarginKeepsTheReplyPath() {
        XCTAssertEqual(Policy.plan(entry: .onScreen, sounding: Self.friendHere, replyAlreadyChosen: false), .replyOnScreen)
        XCTAssertEqual(
            Policy.plan(entry: .onScreen, sounding: .friendsMargin(isStop: false, place: .inAnotherItem), replyAlreadyChosen: false),
            .replyOnScreen, "the pencil opens her item")
    }

    /// One rule for both entries: a reply goes at her place in your copy, or not at all.
    func testBothEntriesRefuseAFriendsMarginWithNoPlaceTheSameWay() {
        for entry in [Policy.Entry.onScreen, .handsFree] {
            XCTAssertEqual(
                Policy.plan(entry: entry, sounding: .friendsMargin(isStop: false, place: .none), replyAlreadyChosen: false),
                .refuse(.noPlaceForReply), "\(entry)")
            XCTAssertEqual(
                Policy.plan(entry: entry, sounding: .friendsMargin(isStop: false, place: .notInLibrary), replyAlreadyChosen: false),
                .refuse(.sourceNotInLibrary), "\(entry)")
        }
    }

    func testHandsFreeNeverChangesWhatThePlayerHolds() {
        XCTAssertEqual(
            Policy.plan(entry: .handsFree, sounding: .friendsMargin(isStop: false, place: .inAnotherItem), replyAlreadyChosen: false),
            .refuse(.returnToSource))
    }

    func testOnlyAHandsFreeStartOverAFriendsMarginHereEverHoldsAVoice() {
        for entry in [Policy.Entry.onScreen, .handsFree] {
            for sounding in Self.allSoundings {
                for chosen in [false, true] {
                    let plan = Policy.plan(entry: entry, sounding: sounding, replyAlreadyChosen: chosen)
                    let label = "\(entry) \(sounding) chosen=\(chosen)"
                    if entry == .handsFree { XCTAssertNotEqual(plan, .replyOnScreen, "a hands-free start never navigates: \(label)") }
                    if plan == .holdVoiceAndReply {
                        XCTAssertEqual(entry, .handsFree, label)
                        XCTAssertEqual(sounding, Self.friendHere, label)
                        XCTAssertFalse(chosen, label)
                    }
                }
            }
        }
    }

    /// #6777: Write instead over a held voice writes where the source stands, and neither stops the voice nor refuses.
    func testAVoiceAlreadyKeptForWritingIsLeftAsItIs() {
        for entry in [Policy.Entry.onScreen, .handsFree] {
            for isStop in [false, true] {
                XCTAssertEqual(
                    Policy.plan(entry: entry, sounding: .friendsMargin(isStop: isStop, place: .inPlayingItem),
                                replyAlreadyChosen: false, voiceKeptForWriting: true),
                    .writeAtSource, "\(entry) stop=\(isStop)")
            }
            XCTAssertEqual(
                Policy.plan(entry: entry, sounding: .skimSummary, replyAlreadyChosen: false, voiceKeptForWriting: true),
                .refuse(.returnToSource))
        }
    }

    func testTheOtherVoicesKeepTheirStartForBothEntries() {
        for entry in [Policy.Entry.onScreen, .handsFree] {
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .source, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .source, replyAlreadyChosen: true), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .ownMargin, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .marginMoment, replyAlreadyChosen: false), .writeAtSource)
            XCTAssertEqual(Policy.plan(entry: entry, sounding: .skimSummary, replyAlreadyChosen: false), .refuse(.returnToSource))
            for place in [Policy.FriendsPlace.inPlayingItem, .inAnotherItem, .none, .notInLibrary] {
                XCTAssertEqual(
                    Policy.plan(entry: entry, sounding: .friendsMargin(isStop: true, place: place), replyAlreadyChosen: false),
                    .refuse(.returnToSource), "a stop's Margin answers no one")
            }
            XCTAssertEqual(Policy.plan(entry: entry, sounding: Self.friendHere, replyAlreadyChosen: true), .refuse(.returnToSource))
        }
    }
}
