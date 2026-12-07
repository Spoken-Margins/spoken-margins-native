#if canImport(AVFoundation) && os(iOS)
import AVFoundation
import SessionKit

extension InterruptionBackgroundHold.OtherAudioWatch {
    /// Reads the shared audio session for other apps' audio and microphone, and activates it before a resume
    /// (#1434, #4412).
    @MainActor
    public static var audioSession: Self {
        Self(
            probe: {
                let session = AVAudioSession.sharedInstance()
                let route = session.currentRoute
                return .init(
                    isPlaying: session.isOtherAudioPlaying,
                    secondaryShouldBeSilenced: session.secondaryAudioShouldBeSilencedHint,
                    otherAppHoldsMicrophone: OtherAppMicrophone.holdsMicrophone(
                        inputPortTypes: route.inputs.map(\.portType.rawValue),
                        outputPortTypes: route.outputs.map(\.portType.rawValue),
                        ownSessionRecords: session.category == .playAndRecord || session.category == .record
                    )
                )
            },
            activate: {
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    return nil
                } catch {
                    return SafeErrorText.describe(error)
                }
            }
        )
    }
}
#endif
