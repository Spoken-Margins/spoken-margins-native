import AVFoundation
import SessionKit

/// "Hear the passage" (#6854): the source from the first line kept to the last, then silence. It has its own player,
/// so what is open in the app keeps its place; it never plays a Margin.
@MainActor
final class MarkPassagePlayer: ObservableObject {
    /// The questions screen that owns this has closed. Read by work that finishes after it.
    var screenGone = false

    private var player: AVPlayer?
    private let speech = AVSpeechSynthesizer()

    func play(_ lines: [MarkLine], mediaURL: URL?, tappedAtMs: Int? = nil) {
        stop()
        // With no words yet, the audio around the tap: 40 seconds before it and 5 after.
        let start = lines.first?.startMs ?? (lines.isEmpty ? tappedAtMs.map { max(0, $0 - 40_000) } : nil)
        let end = lines.last?.endMs ?? (lines.isEmpty ? tappedAtMs.map { $0 + 5_000 } : nil)
        if let start, let end, let mediaURL {
            let item = AVPlayerItem(url: mediaURL)
            item.forwardPlaybackEndTime = CMTime(value: CMTimeValue(end), timescale: 1_000)
            let player = AVPlayer(playerItem: item)
            player.seek(to: CMTime(value: CMTimeValue(start), timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
            self.player = player
        } else {
            speech.speak(AVSpeechUtterance(string: lines.map(\.text).joined(separator: " ")))
        }
    }

    func stop() {
        player?.pause()
        player = nil
        speech.stopSpeaking(at: .immediate)
    }
}
