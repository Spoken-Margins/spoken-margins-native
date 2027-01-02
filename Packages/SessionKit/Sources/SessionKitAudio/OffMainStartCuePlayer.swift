#if canImport(AVFoundation)
import AVFoundation
import Foundation
import SessionKit

/// Plays the start chime and the waiting sound (#357) without holding the main thread while the audio system answers.
///
/// Building and starting the two `AVAudioPlayer`s took about 300 ms of the main thread, 0.8 s into a silent start, just
/// as the listener was looking at the player (#5741). Here that happens on one serial queue and the caller awaits the
/// outcome.
///
/// A start can resolve while its sound is still being made. `stop` and `fadeOut` therefore also cancel whatever is being
/// made: it is dropped before it plays or, if it had just begun, stopped at once. A player is handed to the stopping
/// side only once `play` has returned, so the two sides never use one player at the same time.
public final class OffMainStartCuePlayer: @unchecked Sendable {
    /// Runs on the cue queue before a sound is made: nil to go ahead, or the reason to stay silent.
    public typealias SessionGate = @Sendable () -> String?

    /// The outcome when the start resolved while its sound was being made.
    public static let dropped = "dropped:start_resolved"

    private let queue = DispatchQueue(label: "spoken-margins.start-cue", qos: .userInitiated)
    private let sessionGate: SessionGate
    private let lock = NSLock()
    /// Guarded by `lock`. Counts stops: a sound asked for before the latest one must not play.
    private var stops = 0
    private var chime: AVAudioPlayer?
    private var waiting: AVAudioPlayer?

    /// How many players were ever told to play (tests): a dropped sound must not be among them.
    private(set) var startsAsked = 0

    private enum Slot { case chime, waiting }

    public init(sessionGate: @escaping SessionGate = OffMainStartCuePlayer.playbackSessionGate) {
        self.sessionGate = sessionGate
    }

    /// The cue never configures the audio session: it plays only when the start has already made it `.playback`.
    public static let playbackSessionGate: SessionGate = {
        #if os(iOS)
        guard AVAudioSession.sharedInstance().category == .playback else { return "skipped:session_not_playback" }
        #endif
        return nil
    }

    /// Plays the chime now. Returns "played", "skipped:<why>" or `dropped`.
    @MainActor public func playChime() async -> String {
        await sound(.chime, outcome: "played") {
            let player = try AVAudioPlayer(data: PlaybackStartChime.wavData())
            player.volume = 1
            return (player, { player.play() })
        }
    }

    /// Schedules the repeating waiting sound on the audio clock, `delay` from when its player is ready, so it still
    /// sounds with the app in the background. Returns "scheduled", "skipped:<why>" or `dropped`.
    @MainActor public func scheduleWaitingSound(after delay: TimeInterval) async -> String {
        await sound(.waiting, outcome: "scheduled") {
            let player = try AVAudioPlayer(data: PlaybackWaitingCue.wavData())
            player.numberOfLoops = -1
            player.volume = 1
            player.prepareToPlay()
            return (player, { player.play(atTime: player.deviceCurrentTime + delay) })
        }
    }

    /// Stops both kept sounds before it returns, a repetition that is scheduled but hasn't begun included. A sound still
    /// being made is dropped, and one whose `play` is running right now stops as soon as that call returns.
    public func stop() {
        for player in takePlayers() { player.stop() }
    }

    /// As `stop`, but a sound already playing fades out over `seconds` first. Returns whether there was one.
    public func fadeOut(over seconds: TimeInterval) -> Bool {
        let sounding = takePlayers()
        guard !sounding.isEmpty else { return false }
        for player in sounding { player.setVolume(0, fadeDuration: seconds) }
        nonisolated(unsafe) let fading = sounding
        queue.asyncAfter(deadline: .now() + seconds + 0.01) { for player in fading { player.stop() } }
        return true
    }

    /// The chime's player while it is kept (tests).
    public var chimePlayer: AVAudioPlayer? { lock.withLock { chime } }
    /// The waiting sound's player while it is kept (tests).
    public var waitingPlayer: AVAudioPlayer? { lock.withLock { waiting } }

    private func takePlayers() -> [AVAudioPlayer] {
        lock.withLock {
            stops += 1
            defer { chime = nil; waiting = nil }
            return [chime, waiting].compactMap { $0 }
        }
    }

    /// On the main actor, as the caller is, so the stop count is read before anything else can run there: a stop that
    /// comes after the ask always counts.
    @MainActor private func sound(
        _ slot: Slot,
        outcome: String,
        make: @escaping @Sendable () throws -> (AVAudioPlayer, () -> Bool)
    ) async -> String {
        let asked = lock.withLock { stops }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: soundNow(slot, outcome: outcome, asked: asked, make: make)) }
        }
    }

    private func soundNow(
        _ slot: Slot,
        outcome: String,
        asked: Int,
        make: () throws -> (AVAudioPlayer, () -> Bool)
    ) -> String {
        if let reason = sessionGate() { return reason }
        do {
            let (player, start) = try make()
            guard lock.withLock({ stops == asked }) else { return Self.dropped }
            lock.withLock { startsAsked += 1 }
            guard start() else { return "skipped:player_refused" }
            let kept = lock.withLock { () -> Bool in
                guard stops == asked else { return false }
                switch slot {
                case .chime: chime = player
                case .waiting: waiting = player
                }
                return true
            }
            guard kept else {
                player.stop()
                return Self.dropped
            }
            return outcome
        } catch {
            return "skipped:\(SafeErrorText.describe(error))"
        }
    }
}
#endif
