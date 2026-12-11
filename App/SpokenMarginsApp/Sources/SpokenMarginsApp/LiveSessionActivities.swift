import ActivityKit
import Foundation
import os
import SessionKit

/// The live session's Lock Screen card (#2481), kept in step with the session: running with a clock and a Mark
/// button, then after End "Ended 14:05 · Resume" for the Resume window (#2883), then gone.
///
/// An ended card is the same running activity given an ended state and a `staleDate` at the end of the window, not an
/// ended activity: iOS can't update an ended activity, so a Resume tapped on it could never turn it back into the
/// running card. The system marks the card stale when the window closes, so its button goes even if the app never runs
/// again; `endExpired` then removes it whenever the app next runs.
enum LiveSessionActivities {
    typealias State = LiveSessionActivityAttributes.ContentState

    /// Posted when the live session's card has been ended, removed or turned into "Ended · Resume", so the item's
    /// Live Activity, held back while the session ran (#2962), comes back without waiting for its state to change.
    static let cardsChanged = Notification.Name("LiveSessionActivities.cardsChanged")

    /// What the last start did, for the diagnostics export (#2962): iOS gives no say in which of an app's cards it
    /// shows first, so the export has to say what the app asked for.
    private static let startOutcomeStore = OSAllocatedUnfairLock(initialState: "none")
    static var lastStartOutcome: String { startOutcomeStore.withLock { $0 } }
    private static func noteStartOutcome(_ outcome: String) { startOutcomeStore.withLock { $0 = outcome } }

    static func runningState(for session: LiveSession, markCount: Int, lastMarkAt: Date?, now: Date = Date()) -> State {
        State(
            markCount: markCount, lastMarkAt: lastMarkAt,
            clockOrigin: LiveSessionClock.origin(of: session, now: now), clockTitle: LiveSessionClock.title(for: session.kind),
            sessionId: session.id,
            offersPhoto: LiveSessionPhotoMargin.offers(session.kind) ? true : nil // absent reads as no Photo (#2708)
        )
    }

    /// The running card, as a state `current` can change into: its Marks stay, and the ended fields go.
    static func endedState(from current: State, plan: LiveSessionEndedActivity) -> State {
        var state = current
        state.sessionId = plan.sessionId
        state.endedAt = plan.stoppedAt
        state.resumeUntil = plan.resumeUntil
        state.isRecordingMargin = nil // an ended card never says it records (#3499)
        return state
    }

    /// A running card goes stale at the session's 8-hour mark (#5628), so it reads "Ended automatically" even when the
    /// app never runs again to say so.
    static func runningStaleDate(startedAt: Date) -> Date {
        startedAt.addingTimeInterval(WatchContract.autoEndAfter)
    }

    /// The card once the session ended itself: "Ended automatically at 11:48", with no Mark, Finish or Resume.
    static func autoEndedState(from current: State, sessionId: String, stoppedAt: Date) -> State {
        var state = current
        state.sessionId = sessionId
        state.endedAt = stoppedAt
        state.resumeUntil = nil
        state.isRecordingMargin = nil
        state.endedAutomatically = true
        return state
    }

    /// How long the "Ended automatically" card stays before it goes (#5628 Design, Default 11): the Resume window's length.
    static let autoEndedCardKept: TimeInterval = WatchContract.resumeWindow

    /// True for a card that belongs to `sessionId`, or that an earlier build started and so names no session.
    private static func isCard(_ activity: Activity<LiveSessionActivityAttributes>, for sessionId: String) -> Bool {
        activity.content.state.sessionId.map { $0 == sessionId } ?? true
    }

    static func start(for session: LiveSession, markCount: Int = 0) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            noteStartOutcome("disabled")
            return
        }
        // An "Ended · Resume" card left from the last session goes: a new session replaces it, and it must not turn
        // into this session's running card on the next update.
        Task {
            for activity in Activity<LiveSessionActivityAttributes>.activities where activity.content.state.hasEnded && !isCard(activity, for: session.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        // The Lock Screen Mark is a convenience; the session works without it.
        do {
            _ = try Activity<LiveSessionActivityAttributes>.request(
                attributes: LiveSessionActivityAttributes(sessionStartedAt: session.startedAt),
                content: ActivityContent(
                    state: runningState(for: session, markCount: markCount, lastMarkAt: nil),
                    staleDate: runningStaleDate(startedAt: session.startedAt)
                ),
                pushType: nil
            )
        } catch {
            noteStartOutcome("failed:\(SafeErrorText.describe(error))")
            return
        }
        // The live session takes the Lock Screen (#2962). iOS decides which of an app's cards shows first, and a
        // listener's podcast card, paused or playing, was staying on top of the session's. The item's card goes while
        // the session runs; `Gate2LiveActivityController` holds it back and puts it up again after the session.
        Task {
            let ended = await endItemCards()
            noteStartOutcome("started; ended \(ended) player card(s)")
        }
    }

    /// Ends the playing item's Live Activity cards, whatever they say. Returns how many went.
    @discardableResult
    static func endItemCards() async -> Int {
        var ended = 0
        for activity in Activity<Gate2LiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
            ended += 1
        }
        return ended
    }

    /// Shows the running card for `session`: the source's clock (#2834) and the kind follow the session, an ended card
    /// turns back into the running one, and with no card on screen `startIfNone` puts a new one up (a Resume after the
    /// listener swiped the old one away; iOS only allows that while the app is in front).
    static func showRunning(_ session: LiveSession, startIfNone: Bool = false) async {
        let activities = Activity<LiveSessionActivityAttributes>.activities.filter { isCard($0, for: session.id) }
        if activities.isEmpty {
            if startIfNone { start(for: session, markCount: session.margins.filter(\.isBlindMark).count) }
            return
        }
        for activity in activities {
            let current = activity.content.state
            var state = runningState(for: session, markCount: current.markCount, lastMarkAt: current.lastMarkAt)
            state.isRecordingMargin = current.isRecordingMargin // a sync pass must not wipe "Recording" (#3499)
            await activity.update(ActivityContent(state: state, staleDate: runningStaleDate(startedAt: session.startedAt)))
        }
    }

    /// Makes the running card say a spoken Margin is recording, with a Finish button, or go back to Mark (#3499).
    /// `isRecording` is read at the moment of each write, so the card always follows what the screen holds now, even
    /// when a start and a stop land close together. No "already that" shortcut: a stop would skip a start's write that
    /// has not landed yet.
    @MainActor
    static func showRecording(isRecording: @MainActor () -> Bool, sessionId: String) async {
        for activity in Activity<LiveSessionActivityAttributes>.activities where isCard(activity, for: sessionId) {
            var state = activity.content.state
            guard !state.hasEnded else { continue }
            state.isRecordingMargin = LiveSessionCardRecording.flag(isRunning: true, isRecordingSpoken: isRecording())
            await activity.update(ActivityContent(state: state, staleDate: runningStaleDate(startedAt: activity.attributes.sessionStartedAt)))
        }
    }

    /// Turns the card into "Ended 14:05 · Resume" until the window closes.
    static func showEnded(_ plan: LiveSessionEndedActivity) async {
        for activity in Activity<LiveSessionActivityAttributes>.activities where isCard(activity, for: plan.sessionId) {
            let state = endedState(from: activity.content.state, plan: plan)
            await activity.update(ActivityContent(state: state, staleDate: plan.resumeUntil))
        }
        NotificationCenter.default.post(name: cardsChanged, object: nil)
    }

    /// Turns the card for `sessionId` into "Ended automatically" and lets iOS take it away after `autoEndedCardKept`
    /// (#5628). Not through `LiveSessionEndedActivity.plan`, which has no Resume window to offer and would remove it at
    /// once. A card already ended this way is left as it is, and only a card that names the session is touched, so the
    /// Library's refresh never turns another session's card.
    static func showAutoEnded(sessionId: String, stoppedAt: Date, now: Date = Date()) async {
        var changed = false
        for activity in Activity<LiveSessionActivityAttributes>.activities
        where activity.activityState == .active && activity.content.state.sessionId == sessionId
            && activity.content.state.endedAutomatically != true {
            let state = autoEndedState(from: activity.content.state, sessionId: sessionId, stoppedAt: stoppedAt)
            let content = ActivityContent(state: state, staleDate: nil)
            await activity.update(content)
            await activity.end(content, dismissalPolicy: .after(now.addingTimeInterval(autoEndedCardKept)))
            changed = true
        }
        if changed { NotificationCenter.default.post(name: cardsChanged, object: nil) }
    }

    static func endAll() async {
        for activity in Activity<LiveSessionActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        NotificationCenter.default.post(name: cardsChanged, object: nil)
    }

    /// Removes the card for `sessionId`; a card from an earlier build, which names none, goes too.
    static func end(sessionId: String) async {
        for activity in Activity<LiveSessionActivityAttributes>.activities where isCard(activity, for: sessionId) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        NotificationCenter.default.post(name: cardsChanged, object: nil)
    }

    /// Removes ended cards whose Resume window has closed.
    static func endExpired(now: Date = Date()) async {
        var ended = false
        for activity in Activity<LiveSessionActivityAttributes>.activities {
            guard let until = activity.content.state.resumeUntil, until <= now else { continue }
            await activity.end(nil, dismissalPolicy: .immediate)
            ended = true
        }
        if ended { NotificationCenter.default.post(name: cardsChanged, object: nil) }
    }
}

/// Resume from anywhere on the phone (#2883): the Lock Screen card, the Live row and the session screen. The rules
/// are the Watch's (`LiveSessionWatchSessions.resume`), applied on the worker; this puts the card, the Library row and
/// the Watch's board right afterwards.
enum LiveSessionResumer {
    static let refusedWords = "This session can't be resumed: more than 10 minutes have passed since you ended it, or another session has started."

    /// Reopens `id` as asked at `at`. Returns the running session, or nil when the rules refuse (the card is removed).
    /// Asking for a session that already runs returns it unchanged.
    @MainActor
    @discardableResult
    static func resume(id: String, at: Date = Date(), files: LiveSessionFileWorker = .shared) async -> LiveSession? {
        let result = await files.applyResumes([.init(sessionId: id, at: at)])
        guard let resumed = result.resumed.first else {
            if let stored = await files.session(id: id), stored.endedAt == nil, stored.savedItemId == nil { return stored }
            await LiveSessionActivities.end(sessionId: id)
            return nil
        }
        await settle(resumed)
        return resumed
    }

    /// The card, the Live row and the Watch after a session ran again.
    @MainActor
    static func settle(_ resumed: LiveSession) async {
        OutsideBookBridge.resumed(resumed)
        await LiveSessionActivities.showRunning(resumed, startIfNone: true)
        WatchMarginReceiver.shared.processInbox() // the pass sends the Watch its board
        NotificationCenter.default.post(name: LiveSessionSpokenMargins.changedOnDisk, object: nil)
    }
}
