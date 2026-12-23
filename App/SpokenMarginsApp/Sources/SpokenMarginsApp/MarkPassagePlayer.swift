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

    func play(_ lines: [MarkLine], mediaURL: URL?) {
        stop()
        if let start = lines.first?.startMs, let end = lines.last?.endMs, let mediaURL {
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
