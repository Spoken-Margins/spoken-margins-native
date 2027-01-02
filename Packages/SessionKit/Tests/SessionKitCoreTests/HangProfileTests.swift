import XCTest
@testable import SessionKit

/// #5741: a hang's `profile` says where its time went, by the app's innermost frame and the system call it was in.
final class HangProfileTests: XCTestCase {
    private let tail = ["#7 UIKitCore UIApplicationMain + 3", "#8 SpokenMarginsApp+0x1"]

    func testStacksInTheSamePlaceAtAnotherDepthCountTogetherAndTheLargestComesFirst() {
        var profile = HangProfile()
        profile.note(["#0 SwiftUI layout + 9", "#1 SpokenMarginsApp+0x20"] + tail)
        profile.note(["#0 libdispatch wait + 1", "#1 MediaPlayer -[MPNowPlayingInfoCenter nowPlayingInfo] + 8", "#2 SpokenMarginsApp+0x10", "#3 SpokenMarginsApp+0x20"] + tail)
        profile.note(["#0 MediaPlayer -[MPNowPlayingInfoCenter nowPlayingInfo] + 44", "#1 SpokenMarginsApp+0x10"] + tail)
        XCTAssertEqual(profile.field, "samples=3 | SpokenMarginsApp+0x10 > MediaPlayer -[MPNowPlayingInfoCenter nowPlayingInfo]=2 | SpokenMarginsApp+0x20 > SwiftUI layout=1")
    }

    func testTheAppsMainIsNotAPlaceAndAStackWithoutAppCodeSaysWhichImageItWasIn() {
        XCTAssertEqual(HangProfile.name(of: ["#0 CoreText shape + 1", "#1 SwiftUI size + 2"] + tail), "no app code > CoreText")
        XCTAssertEqual(HangProfile.name(of: ["#0 0x1234"]), "no app code > 0x1234")
    }

    /// A loop in the app's own code is at another address on every read; it must still count as one place.
    func testAppCodeBusyInItselfCountsAsOnePlace() {
        var profile = HangProfile()
        for offset in ["12f010", "12f4a8", "12ff00"] {
            profile.note(["#0 SpokenMarginsApp+0x\(offset)", "#1 SwiftUI body + 3", "#2 SpokenMarginsApp+0x20"] + tail)
            profile.note(["#0 SpokenMarginsApp+0x\(offset)", "#1 SpokenMarginsApp+0x30"] + tail)
            profile.note(["#0 SpokenMarginsApp.debug.dylib foo + \(offset.count)"] + tail)
        }
        XCTAssertEqual(profile.field, "samples=9 | SpokenMarginsApp+0x12f000 > itself=3 | SpokenMarginsApp+0x30 > app code=3 | SpokenMarginsApp.debug.dylib foo > itself=3")
    }

    func testTheFieldStaysSmallAndStopsCountingAtItsLimit() {
        var profile = HangProfile()
        profile.note([])
        XCTAssertEqual(profile.samples, 0, "a read that found nothing is not a sample")
        for index in 0..<(HangProfile.maxSamples + 5) {
            profile.note(["#0 SwiftUI \(String(repeating: "x", count: 400)) + 1", "#1 SpokenMarginsApp+0x\(index)"])
        }
        XCTAssertEqual(profile.samples, HangProfile.maxSamples)
        XCTAssertTrue(profile.field.hasSuffix("other=\(HangProfile.maxSamples - HangProfile.maxNames)"))
        XCTAssertLessThan(profile.field.count, 1_200)
    }
}
