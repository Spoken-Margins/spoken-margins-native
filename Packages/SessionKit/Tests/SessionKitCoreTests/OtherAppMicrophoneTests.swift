import XCTest
@testable import SessionKit

/// #4412: reading "another app is recording" from the shared route. Port names are `AVAudioSession.Port` raw values.
final class OtherAppMicrophoneTests: XCTestCase {
    private func holds(_ inputs: [String], _ outputs: [String], ownRecords: Bool = false) -> Bool {
        OtherAppMicrophone.holdsMicrophone(inputPortTypes: inputs, outputPortTypes: outputs, ownSessionRecords: ownRecords)
    }

    func testPlaybackRoutesWithNoMicrophoneAreClear() {
        XCTAssertFalse(holds([], ["BluetoothA2DPOutput"]), "AirPods playing: the owner's export, every normal reading")
        XCTAssertFalse(holds([], ["Speaker"]))
        XCTAssertFalse(holds([], ["Headphones"]))
        XCTAssertFalse(holds([], ["CarPlay"]))
        XCTAssertFalse(holds([], ["AirPlay"]))
        XCTAssertFalse(holds([], []), "no route at all")
    }

    func testAnotherAppRecordingIsSeen() {
        XCTAssertTrue(holds([], ["BluetoothHFP"]), "the owner's export: dictation through AirPods, our category Playback")
        XCTAssertTrue(holds(["BluetoothHFP"], ["BluetoothHFP"]))
        XCTAssertTrue(holds(["MicrophoneBuiltIn"], ["Speaker"]), "dictation on the phone's own microphone")
        XCTAssertTrue(holds(["MicrophoneBuiltIn"], ["BluetoothA2DPOutput"]), "phone microphone, AirPods output")
        XCTAssertTrue(holds(["MicrophoneWired"], ["Headphones"]))
        XCTAssertTrue(holds(["CarAudio"], ["CarAudio"]))
    }

    func testOurOwnRecordingIsNotAnotherApp() {
        XCTAssertFalse(holds(["BluetoothHFP"], ["BluetoothHFP"], ownRecords: true))
        XCTAssertFalse(holds(["MicrophoneBuiltIn"], ["Speaker"], ownRecords: true))
    }

    func testThePortNameMatchesExactly() {
        XCTAssertFalse(holds([], ["bluetoothhfp"]), "AVAudioSession's raw values are case-exact")
        XCTAssertFalse(holds([], ["BluetoothLE"]))
        XCTAssertTrue(holds([], ["BluetoothA2DPOutput", "BluetoothHFP"]), "any output in a multi-port route")
    }
}
