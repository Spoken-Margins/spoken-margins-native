import Foundation
import SessionKit
import SessionKitAudio
import UIKit

/// What hear it land keeps between the save and the cards (#4713). A holder of its own, not a stored property of
/// `Gate1AppModel` (a hot file at its ceiling), like `MarginEndPhraseStatus`. The rules are `HearItLandAftermath`, host-tested
/// in SessionKit.
@MainActor
final class HearItLandState {
    static let shared = HearItLandState()
    var aftermath = HearItLandAftermath()
    /// The save's playback start, which reads the Margins off the main thread first. Tests wait on it.
    var pendingStart: Task<Void, Never>?
    /// The save's banner was held back for a playback whose voice has not been heard yet (#6812).
    var savedNewsIsHeld = false
    /// The guided start's quiet end (#5873 Screen 6), set by the app: the first Margin was saved but won't be heard.
    var onFirstMarginLeftUnheard: (@MainActor () -> Void)?

    /// Back to nothing, for tests that share `shared`.
    func reset() { aftermath = HearItLandAftermath(); pendingStart?.cancel(); pendingStart = nil; savedNewsIsHeld = false }
}

/// Hear it land: right after a new listener saves a Margin, the app plays it back in place (spoken) or shows its card
/// (written). Whether is `HearItLand.order`; the playback is the ordinary Margin moment through `startMarginMoment`, so
/// nothing here is a player or a "should the source resume" flag. It sits in its own file so `Gate1AppModel` does not grow.
extension Gate1AppModel {
    static let marginSavedNews = "Margin saved. Transcription is continuing in the background."

    /// What else holds the screen or the microphone as the save finishes.
    private var hearItLandSurroundings: HearItLand.Surroundings {
        HearItLand.Surroundings(
            appInForeground: UIApplication.shared.applicationState == .active,
            recordingAgain: snapshot.isRecording || isRequestingRecordingPermission,
            anotherSheetUp: screen != .playback)
    }

    /// Whether this spoken save plays back, decided **before** the speech ask hears of the save (#4715 Design: the playback
    /// first, then the ask). `finishInterjection` passes the answer to `transcribeAndRecordSavedSpokenMargin`.
    /// `saved` is the Margin the save stored (`engine.lastStoredMargin`); one filed under another item (a week thought) plays nothing.
    func hearItLandWillPlayBack(hadSavedMarginBefore: Bool, heldVoice: Bool, saved: Interjection?) -> Bool {
        let heard = isOnboardingStepComplete(.heardFirstMargin)
        let sourcePlays = snapshot.status.isPlaybackActive
        let surroundings = hearItLandSurroundings
        let onPlayingItem = saved.map { $0.itemId == snapshot.itemId } ?? true
        let playsBack = HearItLand.order(
            kind: .spoken, heardFirstMargin: heard, hadSavedMarginBefore: hadSavedMarginBefore,
            savedOverHeldVoice: heldVoice, sourcePlaysAfterSave: sourcePlays, savedOnPlayingItem: onPlayingItem,
            surroundings: surroundings, pathEndingOwed: saved.map(firstRunPathOwes) ?? false).playsBack
        // A new listener's save that skips the playback says which input refused it, so a skip seen in Diagnostics or a
        // failing test names its cause instead of leaving it to inference (#5398). A returning listener writes nothing.
        // Each new listener's save overwrites it, so an earlier skip never stands in for this one.
        if !heard {
            let reasons: [String?] = [
                heldVoice ? "heldVoice" : nil, sourcePlays ? nil : "sourceNotPlaying",
                surroundings.appInForeground ? nil : "appNotActive", surroundings.recordingAgain ? "recordingAgain" : nil,
                surroundings.anotherSheetUp ? "anotherSheetUp" : nil, onPlayingItem ? nil : "savedOnAnotherItem",
            ]
            diagnostics["hearItLandSkipped"] = playsBack ? "no" : reasons.compactMap { $0 }.joined(separator: ",")
        }
        return playsBack
    }

    /// Called at the very end of a spoken save, after the engine's own resume, the held voice's resume and the speech queue's
    /// resume. The moment's seek back is the conductor's own `start()`; starting it before those would let their play call
    /// undo the seek (Design, "Playback uses the existing moment"). `willPlayBack` is `hearItLandWillPlayBack`'s answer; the
    /// speech card has been waiting for it, so when the playback can't start it is let go here.
    /// `saved` is the Margin the save stored (`engine.lastStoredMargin`), read from its own session, never the playing one's (#6409).
    func hearItLandAfterSpokenSave(willPlayBack: Bool, saved: Interjection?) {
        guard willPlayBack else { return }
        guard !snapshot.isRecording, let saved, let store, let itemId = snapshot.itemId else { return hearItLandPlaybackDidNotStart() }
        let savedId = saved.id, sessionId = saved.sessionId
        // The Margins are read off the main thread (#2256); only the start comes back here, under its own label.
        HearItLandState.shared.pendingStart = Task { [weak self] in
            let interjections = try? await Self.offMain { try store.loadInterjections(sessionId: sessionId) }
            guard let self, !Task.isCancelled else { return }
            hangTelemetry.labels.scoped("hearItLandStart") {
                startHearItLandPlayback(savedId: savedId, itemId: itemId, among: interjections)
            }
        }
    }

    /// The main-thread half of `hearItLandAfterSpokenSave`, once the Margins are read. The listener may have moved on while
    /// the read ran (a new recording, another item), which is the same as the playback not being able to start.
    private func startHearItLandPlayback(savedId: String, itemId: String, among interjections: [Interjection]?) {
        let clock = reviewSourceClock // the one Margin clock choice (#6775)
        guard !snapshot.isRecording, snapshot.itemId == itemId, let interjections,
              let playback = HearItLand.savedPlayback(
                savedId: savedId, among: interjections, now: Date(), clock: clock, targetMediaTimeMs: snapshot.currentMediaTimeMs,
                textForItem: { selectedItem.text(forItem: $0) ?? "" }),
              let path = playback.saved.audioPath, let voice = resolvedInterjectionAudioURL(for: path) else {
            return hearItLandPlaybackDidNotStart()
        }
        // A second save during the lead-in replaces the first playback. The first is forgotten quietly, so the speech ask
        // hears "the playback ended" once for the playback that runs, not again for the one it cut short.
        HearItLandState.shared.aftermath.replaced()
        endMarginMoment()
        HearItLandState.shared.aftermath.began(identity: playback.target.marginId, at: Date())
        startMarginMoment(
            sequence: HearItLand.sequence(itemId: playback.saved.itemId, target: playback.target, tickAdvanceLimitMs: clock.tickAdvanceLimitMs),
            voiceURLs: [playback.target.marginId: voice], title: "Your Margin", isApproximate: false, clock: clock)
        diagnostics["hearItLand"] = "playBack"
    }

    /// The playback the speech card waited for will not run. While an earlier playback still runs, the card keeps waiting for
    /// that one's end, which tells the speech ask itself.
    private func hearItLandPlaybackDidNotStart() {
        diagnostics["hearItLand"] = "playBackFailedToStart"
        sayHeldSavedNews()
        guard !HearItLandState.shared.aftermath.isPlaying else { return }
        SpeechAskController.shared.hearItLandEnded()
        firstMarginLeftUnheard()
    }

    /// Called when a written Margin is saved: the card shows, and the event "first Margin heard" fires (#4711, rule 2).
    /// `overHeldVoice`: a hands-free save over a friend's held voice (#6414), told to the plan as the spoken save tells it.
    func hearItLandAfterWrittenSave(itemId: String, atMs: Int?, overHeldVoice: Bool) {
        let plan = HearItLand.plan(
            kind: .written, heardFirstMargin: isOnboardingStepComplete(.heardFirstMargin),
            hadSavedMarginBefore: isOnboardingStepComplete(.firstInterjection), savedOverHeldVoice: overHeldVoice, sourcePlaysAfterSave: false,
            pathEndingOwed: firstRunPathOwesWritten(itemId: itemId))
        guard plan == .showWritten else { return }
        noteFirstRunPathWritten(itemId: itemId)
        HearItLandState.shared.aftermath.wrote(itemId: itemId, atMs: atMs, at: Date())
        noteMarginHeard(MarginHearing(isListenersOwn: true, kind: .written, outcome: .savedAndShown))
        diagnostics["hearItLand"] = "showWritten"
        objectWillChange.send()
    }

    /// Hear it land's voice has played long enough to count as heard (#5701), so the held banner is dropped. A voice
    /// that only started is not enough: an item change just after would leave no sign that the Margin was saved.
    func hearItLandVoiceHeard(_ identity: String) {
        guard hearItLandRun(forMomentTarget: identity) == .hearItLand else { return }
        HearItLandState.shared.savedNewsIsHeld = false
    }

    /// Hear it land's voice couldn't play. Returns the warning that also says the Margin was saved, or nil when the voice
    /// wasn't hear it land's.
    func hearItLandVoiceUnavailableWarning(_ identity: String) -> String? {
        guard hearItLandRun(forMomentTarget: identity) == .hearItLand else { return nil }
        HearItLandState.shared.savedNewsIsHeld = false
        return "Margin saved, but its recording couldn't play, so listening continues."
    }

    /// An earlier Margin's transcription failure is covered by the next save's news (#3793). A held banner covers
    /// nothing, so the save takes it down itself.
    func withdrawTranscriptionFailureCoveredBySave() {
        if let event = feedbackEvent, event.origin?.work == .marginTranscription { dismissFeedback(id: event.id) }
    }

    /// The banner the save held back, once, for a playback that did not start (#6812). A transcription failure up by
    /// now is this Margin's own, and it stays: its Retry is what the listener needs.
    private func sayHeldSavedNews() {
        guard HearItLandState.shared.savedNewsIsHeld else { return }
        HearItLandState.shared.savedNewsIsHeld = false
        guard feedbackEvent?.origin?.work != .marginTranscription else { return }
        reportConfirmation(Self.marginSavedNews, savesMargin: true)
    }

    /// A moment's voice stopped. The friend's answer-saved window counts from here when it was hear it land's, and the
    /// speech card that waited for the playback may show (#4715).
    func hearItLandVoiceEnded(_ identity: String) {
        if HearItLandState.shared.aftermath.voiceEnded(identity: identity, at: Date()) { SpeechAskController.shared.hearItLandEnded() }
        objectWillChange.send()
    }

    /// The moment ended before its voice did (another item, a recording, leaving playback). Forgets the playback, so a later
    /// "Play this moment" of the Margin keeps the ordinary card, and lets the speech card show.
    func hearItLandPlaybackCancelled() {
        guard HearItLandState.shared.aftermath.cancelled() else { return }
        sayHeldSavedNews()
        SpeechAskController.shared.hearItLandEnded()
        firstMarginLeftUnheard()
    }

    /// The first Margin was saved but won't be heard (its voice stopped early, or hear it land's playback was cut or never
    /// started): the guided start ends at once, with no done line (#5873 Screen 6), not at its 120 s ceiling.
    func firstMarginLeftUnheard() {
        guard !isOnboardingStepComplete(.heardFirstMargin) else { return }
        HearItLandState.shared.onFirstMarginLeftUnheard?()
    }

    /// The card's run for the open moment: `.hearItLand` while hear it land's own Margin plays.
    func hearItLandRun(forMomentTarget identity: String) -> PinnedMarginCard.Run {
        HearItLandState.shared.aftermath.run(forMomentTarget: identity, now: Date())
    }

    /// The saved-card spot, on the item it was saved on: the kept card (#5554) first, then the written first Margin's card.
    var hearItLandWrittenCard: PinnedMarginCard? {
        HearItLandState.shared.aftermath.savedCard(now: Date(), itemId: snapshot.itemId)
    }
}
