import Foundation
import SessionKit
import SessionKitAudio

/// #4715 / #5016: carries `SpeechRecognitionAsk`'s decisions out. It keeps the listener's answer and the waiting list in
/// UserDefaults, says whether the card is up and where, closes iOS's prompt until Yes, and on an answer transcribes (or
/// settles) the Margins that waited. It is its own object, not state on `Gate1AppModel`, so the model does not grow: the
/// model calls it from the save, the failure path and the screens that reach for text.
@MainActor
final class SpeechAskController: ObservableObject {
    /// Where the card is drawn. A re-ask shows where the listener reached for text (Design section 2).
    enum Surface: Equatable {
        case now, margins, detail
    }

    /// Tests swap it for one with their own defaults and access, and put the real one back.
    static var shared = SpeechAskController()

    private let defaults: UserDefaults
    private let access: () -> SpeechRecognitionAccessState
    private let isSuppressed: () -> Bool
    /// iOS's own prompt. Injected so tests never raise it.
    private let askSystem: @Sendable () async -> Void
    private(set) var ask: SpeechRecognitionAsk
    private(set) var waiting: SpeechAskWaitingList
    /// Transcription work that met the hold, other than a player Margin's (the waiting list has those). Allow runs each
    /// retry; a no drops them. The live-session sweep covers every live-session, Watch and Shortcut Margin at once; the
    /// spoken-note sweep every note's takes with no words. A sweep's launch record is forgotten only once it ran to the
    /// end, so a kill right after Allow keeps it for the next launch.
    private(set) lazy var heldRetries = HeldTranscriptionRetries(
        liveSessionSweep: { await LiveSessionSpokenMargins.transcribeMissing(); return true },
        spokenNoteSweep: { await SpokenNoteHeldTranscripts.transcribeMissingAndWait() },
        sweepFinished: { [defaults = self.defaults] key in defaults.removeObject(forKey: key) }
    )
    private var reAskShownThisLaunch = false
    private var announcedForThisAsk = false
    /// Nil while no card is due. The slot and the list draw it only on their own surface.
    @Published private(set) var cardSurface: Surface?

    init(
        defaults: UserDefaults = .standard,
        access: @escaping () -> SpeechRecognitionAccessState = { SpeechRecognitionAccess.state },
        isSuppressed: @escaping () -> Bool = { Gate1AppModel.isRunningUnitTests || UITestingHooks.suppressesFirstRun },
        askSystem: @escaping @Sendable () async -> Void = { _ = await SpeechAuthorizationAsk.requestFromSystem() }
    ) {
        self.defaults = defaults
        self.access = access
        self.isSuppressed = isSuppressed
        self.askSystem = askSystem
        let waiting = SpeechAskWaitingList(stored: defaults.stringArray(forKey: SpeechAskWaitingList.storageKey))
        self.waiting = waiting
        let stored = defaults.string(forKey: SpeechRecognitionAsk.storageKey)
        let carried = SpeechRecognitionAsk.answerToCarryIntoLaunch(stored: stored, access: access())
        if carried != stored { defaults.removeObject(forKey: SpeechRecognitionAsk.storageKey) }
        ask = SpeechRecognitionAsk(storedAnswer: carried, hasSavedSpokenMargin: waiting.hasWaitingMargin)
        // A live-session, Watch or Shortcut Margin, or a spoken note, held in an earlier run (perhaps in the
        // background): owed again, and swept after Allow.
        for (key, purpose) in HeldTranscription.heldAcrossLaunch where defaults.bool(forKey: key) {
            ask.transcriptionHeld(purpose)
            heldRetries.reported(purpose)
        }
        // An unanswered card comes back when the slot is free, including after a relaunch.
        if ask.isOwed(access: access()) { cardSurface = .now }
    }

    /// Closes iOS's prompt until the listener's Yes, for every transcription client at once. Called first thing at launch,
    /// before anything can transcribe. Reads the stored answer each time, so Yes opens it with no other step.
    nonisolated static func installGate() {
        // A Yes that iOS never answered (closed while its prompt was up) is dropped first, so the card returns and the
        // prompt cannot arrive in the middle of the next save.
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: SpeechRecognitionAsk.storageKey)
        if SpeechRecognitionAsk.answerToCarryIntoLaunch(stored: stored, access: SpeechRecognitionAccess.state) != stored {
            defaults.removeObject(forKey: SpeechRecognitionAsk.storageKey)
        }
        SpeechAuthorizationAsk.setMayAskSystem {
            SpeechRecognitionAsk(storedAnswer: UserDefaults.standard.string(forKey: SpeechRecognitionAsk.storageKey))
                .mayAskSystem(access: .notDetermined)
        }
        // Every hold comes here with what it held, from whichever caller and thread met it (#4715).
        SpeechAuthorizationAsk.setHoldSink { purpose in
            Task { @MainActor in
                MainThreadOperationLabels.shared.scoped("speechAsk.holdReported") { SpeechAskController.shared.holdReported(purpose) }
            }
        }
    }

    // MARK: What the screens ask

    /// Readable off the main actor (rows are plain values): the stored waiting list and iOS's answer, no controller state.
    /// `defaults` and `access` are injectable so a test never reads the real ones.
    nonisolated static func marginIsWaitingForAnswer(
        _ marginIdentity: String,
        defaults: UserDefaults = .standard,
        access: SpeechRecognitionAccessState = SpeechRecognitionAccess.state
    ) -> Bool {
        SpeechAskWaitingList(stored: defaults.stringArray(forKey: SpeechAskWaitingList.storageKey))
            .isWaiting(marginIdentity, access: access)
    }

    /// The cheap answer comes first and `slotIsFree` is lazy: the Now pane redraws on every playback tick, and building the
    /// pinned card is not free, so nothing is read while no card is due.
    func isCardShowing(on surface: Surface = .now, slotIsFree: @autoclosure () -> Bool) -> Bool {
        cardSurface == surface && !isSuppressed() && access() == .notDetermined && slotIsFree()
    }

    /// The first card is owed and unanswered: iOS undecided, a spoken Margin saved or a friend's packet held, no answer yet. It holds through a
    /// relaunch (the waiting list arms it). #4672's sheet waits on `holdsOtherAsks`, which also covers iOS's prompt after Yes.
    var isOutstanding: Bool { ask.isOwed(access: access()) }

    /// #4672's sheet waits on this: the card is owed, or Yes was tapped and iOS's prompt is up until the listener answers it.
    var holdsOtherAsks: Bool { ask.holdsOtherAsks(access: access()) }

    /// Whether this Margin is a spoken one still waiting for the listener's answer: it reads "No transcript yet.".
    func isWaiting(marginIdentity: String) -> Bool {
        waiting.isWaiting(marginIdentity, access: access())
    }

    // MARK: What the app tells it

    /// A spoken Margin was saved (a written one brings no card).
    /// `hearItLandWillRun`: the save plays back in place first (#4713), so the card waits for `hearItLandEnded()`.
    func spokenMarginSaved(isWritten: Bool, hearItLandWillRun: Bool = false) {
        guard let moment = SpeechRecognitionAsk.Moment.forSavedMargin(isWritten: isWritten, hearItLandWillRun: hearItLandWillRun) else { return }
        if ask.cardDue(at: moment, access: access(), shownThisLaunchForReAsk: false) { cardSurface = .now }
    }

    /// Hear it land's playback is over: its voice ended or was skipped, or it was cancelled or could not start. The card
    /// that waited for it is due now.
    func hearItLandEnded() {
        if ask.cardDue(at: .hearItLandEnded, access: access(), shownThisLaunchForReAsk: false) { cardSurface = .now }
    }

    /// The Margin's transcription met the hold: it waits for the answer. `marginIdentity` is `Gate1AppModel.marginIdentity`.
    /// A hold met before the answer but reported after it was settled is settled now, through `model`.
    func marginIsWaiting(marginIdentity: String, model: Gate1AppModel? = nil) {
        guard waiting.add(marginIdentity) else { return }
        defaults.set(waiting.stored, forKey: SpeechAskWaitingList.storageKey)
        if SpeechAskSettling.settlesOnReport(access: access()) { return reconcile(model: model) }
        // A relaunch arms the card from this list; this launch is armed by the save, but a Margin that arrives here alone
        // (a retry) arms it too. The save's own transcription lands here during its hear it land playback, so the card
        // waits for that playback's end (#5423).
        if cardSurface == nil, ask.answer == .unanswered {
            ask.transcriptionHeld(.playerMargin)
            if ask.mayShowOwedCard(access: access()) { cardSurface = .now }
        }
    }

    /// The gate held work for `purpose` (`SpeechAuthorizationAsk.setHoldSink`, installed with the gate). The one place a
    /// hold arms the card: a spoken Margin from any surface, a spoken note or a friend's packet makes it owed
    /// (`HeldTranscription`), and a live-session, Watch or Shortcut Margin or a spoken note is recorded for the next
    /// launch and swept after Allow, so the `try?` that met the hold loses nothing.
    func holdReported(_ purpose: HeldTranscription) {
        ask.transcriptionHeld(purpose)
        heldRetries.reported(purpose)
        // Recorded before a late Allow starts the sweep too: the sweep forgets it when it ends.
        let answer = access()
        if let key = purpose.retry.heldAcrossLaunchKey, answer == .notDetermined || answer == .authorized {
            defaults.set(true, forKey: key)
        }
        if settleLateHold() { return }
        if cardSurface == nil, ask.mayShowOwedCard(access: access()) { cardSurface = .now }
    }

    /// Transcription work met the hold (`HeldTranscription`): `retry` runs on Allow, whatever bookkeeping the caller kept.
    /// The card itself is armed by the gate's report (`holdReported`); this keeps the caller's retry, and arms the card
    /// too for a caller that waits without reaching the gate (the publisher text map).
    func transcriptionHeld(_ kind: HeldTranscription, key: String, retry: @escaping @MainActor () -> Void) {
        heldRetries.hold(kind, key: key, retry: retry)
        ask.transcriptionHeld(kind)
        if settleLateHold() { return }
        if cardSurface == nil, ask.mayShowOwedCard(access: access()) { cardSurface = .now }
    }

    /// A hold the listener's answer has already overtaken (it was met while iOS was undecided and reached here after the
    /// answer was settled, as the gate's report does through its main-actor hop): settled now, retried on Allow and dropped
    /// on a no, not left for the next time the app comes forward. A waiting Margin's source window still waits for the
    /// Margin's own retry. True when it settled.
    private func settleLateHold() -> Bool {
        let access = access()
        guard SpeechAskSettling.settlesOnReport(access: access) else { return false }
        heldRetries.drop(.sourceWindow, keys: Set(waiting.ids))
        heldRetries.settle(access: access)
        return true
    }

    /// The listener tapped Get Transcript on a Margin that waits. It is a direct request, so it always gets somewhere while
    /// iOS is undecided: Yes already said (iOS's prompt lost) asks iOS again; otherwise the card shows right here, whatever
    /// the once-per-launch limit on re-asks says. Once iOS has decided it settles the waiting Margins.
    func getTranscript(on surface: Surface, model: Gate1AppModel?) {
        switch ask.getTranscriptStep(access: access()) {
        case .askSystem: _ = yes(model: model)
        case .showCard: cardSurface = surface
        case .settle: reconcile(model: model)
        }
    }

    /// The listener reached for text: searched their Margins, copied one as text, or tapped Get Transcript. A re-ask shows
    /// once per launch at most, where they are.
    func reachedForText(on surface: Surface) {
        let wasNotNow = ask.answer == .notNow
        guard ask.cardDue(at: .reachedForText, access: access(), shownThisLaunchForReAsk: reAskShownThisLaunch) else { return }
        if wasNotNow { reAskShownThisLaunch = true }
        cardSurface = surface
    }

    /// The listener left the Margins tab or the Margin's screen where the card was drawn without answering. It goes back to
    /// Now, which is the one surface that always draws it, so it can't vanish for the rest of the launch.
    func surfaceLeft(_ surface: Surface) {
        guard cardSurface == surface, surface != .now,
              ask.cardStaysOnNowAfterSurfaceLeft(access: access()) else { return }
        cardSurface = .now
    }

    /// True once per ask: VoiceOver hears the card when it first appears, not again each time the slot frees up. A Not now
    /// that is re-asked later is a new ask.
    func shouldAnnounceCard() -> Bool {
        defer { announcedForThisAsk = true }
        return !announcedForThisAsk
    }

    // MARK: What the listener taps

    func notNow() {
        record(.notNow)
    }

    /// Yes: the app has asked, so iOS may now. Allow transcribes what waited; Don't Allow leaves it reading as #268 says.
    @discardableResult
    func yes(model: Gate1AppModel?) -> Task<Void, Never> {
        record(.yes)
        return Task { [weak self, weak model, askSystem] in
            await askSystem()
            guard let self else { return }
            MainThreadOperationLabels.shared.scoped("speechAsk.yes") { self.reconcile(model: model) } // so a slow settle names its step (#2256)
        }
    }

    private func record(_ answer: SpeechRecognitionAsk.Answer) {
        ask.answered(answer)
        announcedForThisAsk = false
        defaults.set(ask.storedAnswer, forKey: SpeechRecognitionAsk.storageKey)
        cardSurface = nil
    }

    /// Settles the waiting list against iOS's answer now: allowed, so each waiting Margin is transcribed, oldest first;
    /// decided no, so the list is cleared and they read as #268 says. Undecided leaves it alone. Runs on Yes and when the
    /// Now pane appears, so a Margin that waited through a relaunch, or an answer given in iOS Settings, is settled too.
    func reconcile(model: Gate1AppModel?) {
        switch access() {
        case .notDetermined:
            return
        case .authorized:
            let identities = waiting.ids
            guard !identities.isEmpty || !heldRetries.isEmpty else { return }
            // A waiting Margin gets its source window after its own transcription, never before it.
            heldRetries.drop(.sourceWindow, keys: Set(identities))
            // The list is cleared only once its retries were scheduled, and only of those: with no store yet, or a read
            // that failed, the Margins stay listed (and stored) for the next settle instead of being forgotten.
            if !identities.isEmpty, let retrying = model?.retryWaitingTranscriptions(identities: identities) {
                Task { [weak self] in
                    guard await retrying.value, let self else { return }
                    setWaiting(SpeechAskSettling.waiting(waiting, afterSettling: identities))
                }
            }
            heldRetries.settle(access: .authorized)
        case .denied, .restricted:
            heldRetries.settle(access: access())
            forgetHeldAcrossLaunch()
            guard waiting.hasWaitingMargin else { return }
            clearWaiting()
            model?.refreshMarginRowsInBackground()
        }
        cardSurface = nil
    }

    /// A decided no clears the waiting list and the sweeps' records: their retries were dropped together. Allow never
    /// comes here; each sweep forgets its own record when it ends.
    private func clearWaiting() {
        setWaiting(SpeechAskWaitingList(stored: nil))
        forgetHeldAcrossLaunch()
    }

    private func setWaiting(_ list: SpeechAskWaitingList) {
        waiting = list
        if list.hasWaitingMargin {
            defaults.set(list.stored, forKey: SpeechAskWaitingList.storageKey)
        } else {
            defaults.removeObject(forKey: SpeechAskWaitingList.storageKey)
        }
    }

    private func forgetHeldAcrossLaunch() {
        for (key, _) in HeldTranscription.heldAcrossLaunch { defaults.removeObject(forKey: key) }
    }
}
