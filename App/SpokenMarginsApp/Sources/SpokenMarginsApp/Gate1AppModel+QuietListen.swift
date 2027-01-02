import Foundation
import SessionKit

/// "Margins off for this listen" (#5689) on the model: where it is kept, and the one question every automatic path asks.
/// The rules are `QuietListen` in SessionKit; this reads and writes it and tells the screens. It sits in its own file
/// so `Gate1AppModel` does not grow.
///
/// Automatic paths that ask `allowsAutomaticMargin(itemId:)`: the shared-Margin tick (`reconcileImportedCommentary`,
/// through `QuietListen.offer`: its auto-play, tone, prompt and card), the Live Activity's "Shared Margin" entries,
/// the pinned card's up-next and landing cards, the "New Margins to hear" offer on Continue, the playback screen
/// opening on its Margins pane, and Skim's Margin stops (`skimStopList`).
///
/// Ends: an explicit Margin start (`endQuietListenOnExplicitStart`, called from each explicit go-to), the pill, the end
/// of the item (`endQuietListenIfReachedEnd`), Mark complete, and Replay from the item screen.
extension Gate1AppModel {
    /// Whether `itemId` is in a quiet listen now.
    func isQuietListen(itemId: String) -> Bool {
        QuietListenStore.shared.value.isQuiet(itemId: itemId, now: Date())
    }

    /// Whether an automatic path may put a Margin to the listener on `itemId`: false only while it is quiet.
    func allowsAutomaticMargin(itemId: String) -> Bool {
        QuietListenStore.shared.value.allowsAutomaticMargin(itemId: itemId, now: Date())
    }

    /// The tick's gate as a value, for `QuietListen.offer`.
    var quietListen: QuietListen { QuietListenStore.shared.value }

    /// "Episode first, Margins later" or the pill's segment: Margins off for this listen of `itemId`.
    func startQuietListen(itemId: String) {
        guard !itemId.isEmpty else { return }
        sleepTimerFade.sourceHold.note(.listener(.stoppedVoice)) // a voice it cuts gives the source back, as before the timer (#6391)
        objectWillChange.send()
        QuietListenStore.shared.update { $0.start(itemId: itemId, at: Date()); return true }
        // A friend's Margin waiting on its card, or already counting down to play, gives way: nothing rises while off.
        if pendingImportedCommentary.map({ $0.layer.itemId == itemId }) ?? false { dismissPendingImportedCommentary() }
        // Margins crossed together behind that card stop waiting: no tick drains them while off, so turning Margins on
        // later would offer one crossed minutes before.
        sharedMarginOffers.clearWaiting()
        // A Margin moment under way on this item (a "Skip to …" review, Play this moment, the Margins after one of yours)
        // stops too, or it would go on playing the next Margin it reaches while the pill says "Margins off". The item
        // stays where it is: a review is not sent back to where it started (which, from the end of the item, would end
        // the quiet listen at once). A voice sounding now is cut, and the item it was holding paused carries on.
        if let conductor = marginMomentConductor, conductor.sequence.itemId == itemId {
            let voiceWasSounding = conductor.isPlayingVoice && !conductor.isVoicePaused
            endMarginMomentKeepingSourcePlace()
            if voiceWasSounding { resumePlayback(returningFromMargin: true) }
        }
        diagnostics["quietListen"] = "on"
        noteCompactTimelineChanged() // the Lock Screen's "Shared Margin" entries go
    }

    /// Ends the quiet listen of `itemId`, for `reason`. Nothing happens unless it was quiet.
    func endQuietListen(itemId: String, reason: QuietListen.EndReason) {
        guard isQuietListen(itemId: itemId) else {
            QuietListenStore.shared.update { $0.end(itemId: itemId, reason: reason, now: Date()) } // tidies an expired one
            return
        }
        objectWillChange.send()
        QuietListenStore.shared.update { $0.end(itemId: itemId, reason: reason, now: Date()) }
        diagnostics["quietListen"] = "off:\(reason.rawValue)"
        noteCompactTimelineChanged()
    }

    /// The listener started a Margin themselves: a row's jump, "Skip to …", "Hear them in order", "Play this moment".
    func endQuietListenOnExplicitStart(itemId: String?) {
        sleepTimerFade.sourceHold.note(.listener(.startedMargin)) // and ends a sleep timer's hold on the source (#6391)
        guard let itemId, !itemId.isEmpty else { return }
        endQuietListen(itemId: itemId, reason: .explicitMarginStart)
    }

    /// The player reached the end of the item, playing or scrubbed there. The tick calls this after the shared-Margin
    /// gate, so a friend's Margin that plays "after the others" never sounds as the quiet listen ends.
    func endQuietListenIfReachedEnd(_ current: SessionSnapshot) {
        guard let itemId = current.itemId, !current.stoppedByWaitOrFailure, // a dead stream is not the end (#7196)
              QuietListen.reachedEnd(progressPercent: current.currentPlaybackProgressPercent),
              isQuietListen(itemId: itemId) else { return }
        endQuietListen(itemId: itemId, reason: .endReached)
    }

    /// A snapshot change with the player stopped on both sides: a scrub to the end while paused. A change that stops
    /// playback is the tick's, which ends the quiet listen after its gate.
    func noteQuietListenSnapshot(from oldValue: SessionSnapshot) {
        guard !oldValue.status.isPlaybackActive, !snapshot.status.isPlaybackActive else { return }
        endQuietListenIfReachedEnd(snapshot)
    }
}

/// The quiet listens, read from `UserDefaults` once and kept in memory: the gate is asked on every playback tick and
/// while views build, so it never reads the defaults there. Writes go straight back.
@MainActor
final class QuietListenStore {
    static let shared = QuietListenStore()

    private(set) var value: QuietListen
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var read = QuietListen(stored: defaults.dictionary(forKey: QuietListen.defaultsKey))
        read.prune(now: Date())
        value = read
    }

    /// Applies `change`; writes when it says something changed.
    @discardableResult
    func update(_ change: (inout QuietListen) -> Bool) -> Bool {
        var next = value
        let changed = change(&next)
        guard next != value else { return changed }
        value = next
        if next.startedAt.isEmpty {
            defaults.removeObject(forKey: QuietListen.defaultsKey)
        } else {
            defaults.set(next.stored, forKey: QuietListen.defaultsKey)
        }
        return changed
    }
}
