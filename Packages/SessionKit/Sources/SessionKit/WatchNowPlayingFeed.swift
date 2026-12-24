import Foundation

/// What the phone tells the Watch about the item it has loaded, and when it says it again (#3494 slice 2). Pure, so the
/// rules are tested on the host; `PlayerRunController.note` calls them on each player snapshot.
public enum WatchNowPlayingFeed {
    /// The position may drift from its prediction by this much before the board is sent again.
    public static let positionTolerance: TimeInterval = 5
    /// The longest title sent. The board travels as an application context, which is small.
    public static let maxTitleLength = 120
    /// Said when the item has no title.
    public static let untitled = "This episode"

    /// The item the player has loaded, as the Watch shows it, or nil when nothing is loaded. Loaded means an item that is
    /// starting, playing, paused, or paused under a Margin being recorded on the phone; an idle or failed player is not.
    /// `mediaFile` is the file the engine plays, which the snapshot doesn't carry (#4779).
    public static func nowPlaying(from snapshot: SessionSnapshot, at now: Date, mediaFile: String? = nil) -> WatchNowPlaying? {
        guard let itemId = snapshot.itemId?.trimmingCharacters(in: .whitespacesAndNewlines), !itemId.isEmpty else { return nil }
        switch snapshot.status {
        case .starting, .playing, .paused, .recording: break
        case .idle, .failed: return nil
        }
        let title = (snapshot.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Text read aloud has no media time: its position never moves on the Watch's clock, so it is sent with rate 0
        // and the Watch neither counts it up nor needs a new board every few seconds to correct it.
        let hasMediaTime = snapshot.currentMediaTimeMs != nil
        return WatchNowPlaying(
            itemId: itemId,
            title: title.isEmpty ? untitled : String(title.prefix(maxTitleLength)),
            isPlaying: snapshot.status.isPlaybackActive,
            positionMs: max(0, snapshot.currentMediaTimeMs ?? 0),
            positionAt: now,
            rate: hasMediaTime ? (snapshot.playbackRate.isFinite && snapshot.playbackRate > 0 ? snapshot.playbackRate : 1) : 0,
            mediaFile: mediaFile
        )
    }

    /// Whether `next` is worth sending, given what was last sent: a different item, title, play state, rate or file, or a
    /// position off where the Watch will predict it by more than `positionTolerance` (a seek, a skip, a stall). Steady
    /// playback never sends again, because the Watch moves the position on by itself.
    public static func shouldPublish(previous: WatchNowPlaying?, next: WatchNowPlaying?) -> Bool {
        switch (previous, next) {
        case (nil, nil): return false
        case (nil, _?), (_?, nil): return true
        case let (before?, after?):
            if before.itemId != after.itemId || before.title != after.title || before.isPlaying != after.isPlaying || before.rate != after.rate
                || before.mediaFile != after.mediaFile {
                return true
            }
            let predicted = before.position(at: after.positionAt)
            return abs(after.positionMs - predicted) > Int(positionTolerance * 1_000)
        }
    }
}

extension WatchTransport {
    /// The compact command the phone runs for it, the same path as the Lock Screen and the Live Activity.
    /// Nil for a mark, which changes nothing that is playing.
    public var compactCommand: CompactControlCommand? {
        switch self {
        case .play: return .play
        case .pause: return .pause
        case .skipBack: return .skipBack
        case .skipForward: return .skipForward
        case .markPlace: return nil
        }
    }
}

extension WatchEnvelope {
    /// The transport command to run now, if this envelope carries one that is still fresh by the phone's clock.
    public func transportToRun(now: Date) -> WatchTransport? {
        guard case .transport(let transport) = message, transportIsFresh(now: now) else { return nil }
        return transport
    }
}

extension WatchBoard {
    /// This board with the player's item on it.
    public func with(nowPlaying: WatchNowPlaying?) -> WatchBoard {
        var board = self
        board.nowPlaying = nowPlaying
        return board
    }
}
