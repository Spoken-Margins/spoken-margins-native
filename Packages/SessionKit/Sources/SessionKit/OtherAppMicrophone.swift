import Foundation

/// Whether another app is recording, read from the shared audio route (#4412).
///
/// iOS has no "another app is recording" flag, but the route is shared by every app. While our own session plays
/// (category Playback), it never asks for a microphone, so a route with an input port, or with a Bluetooth HFP
/// output (the headset's call-and-microphone profile; playback alone uses A2DP), was opened by another app's
/// recording session. The owner's export on build 39 shows exactly that: every Playback-category reading had an
/// A2DP output and no input, except the two moments another app started dictation, which read `BluetoothHFP`.
/// While our own session records, the route is ours and says nothing about other apps.
public enum OtherAppMicrophone {
    /// `AVAudioSession.Port.bluetoothHFP.rawValue`.
    public static let bluetoothHFP = "BluetoothHFP"

    public static func holdsMicrophone(
        inputPortTypes: [String],
        outputPortTypes: [String],
        ownSessionRecords: Bool
    ) -> Bool {
        guard !ownSessionRecords else { return false }
        return !inputPortTypes.isEmpty || outputPortTypes.contains(bluetoothHFP)
    }
}
