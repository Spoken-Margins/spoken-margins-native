import Foundation
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// Feedback reporting and banner replacement, moved unchanged from the model (#982).
extension Gate1AppModel {
    func reportSuccess(_ message: String) {
        statusMessage = message
        lastError = nil
        diagnostics["lastStatus"] = message
        diagnostics["recentFailure"] = "none"
    }

    /// Records a successful outcome and presents it only when the result is not
    /// otherwise apparent from the current interface. `answersRetryTap` marks the outcome of a Retry the listener just
    /// tapped, which may cover an older Retry banner (#5418).
    func reportConfirmation(_ message: String, action: UserFeedbackEvent.Action? = nil, savesMargin: Bool = false, answersRetryTap: Bool = false, naming: String? = nil, wholeSentence: String? = nil, spoken: String? = nil, fileID: String = #fileID, line: Int = #line) {
        reportSuccess(message)
        var event = UserFeedbackEvent(kind: .success, message: message, action: action, savesMargin: savesMargin, answersRetryTap: answersRetryTap, wholeSentence: wholeSentence).naming(naming)
        event.spokenMessage = spoken
        presentFeedback(event, fileID: fileID, line: line)
    }

    /// Presents degraded-but-successful behavior without styling it as either a
    /// normal confirmation or a failure.
    func reportWarning(_ message: String, action: UserFeedbackEvent.Action? = nil, origin: FeedbackOrigin? = nil, savesMargin: Bool = false, answersRetryTap: Bool = false, naming: String? = nil, fileID: String = #fileID, line: Int = #line) {
        statusMessage = message
        lastError = nil
        presentFeedback(UserFeedbackEvent(kind: .warning, message: message, action: action, origin: origin, savesMargin: savesMargin, answersRetryTap: answersRetryTap).naming(naming), fileID: fileID, line: line)
        diagnostics["lastStatus"] = message
        diagnostics["recentFailure"] = "none"
    }

    func reportFailure(_ error: Error, context: String? = nil, itemId: String? = nil, retry: UserFeedbackEvent.Retry? = nil, fileID: String = #fileID, line: Int = #line) {
        let message: String
        let rawMessage: String
        if let urlError = error as? URLError {
            message = Self.userFacingMessage(for: urlError)
            rawMessage = message
        } else {
            message = ListenerErrorText.message(for: error)
            if let localized = error as? LocalizedError, let description = localized.errorDescription {
                rawMessage = description
            } else {
                rawMessage = String(describing: error)
            }
        }
        reportFailure([context, message].compactMap { $0 }.joined(separator: ": "), itemId: itemId, retry: retry, fileID: fileID, line: line)
        // Bug reports keep the raw text (#1965); the banner and the item's failure line show the plain one.
        diagnostics["recentFailure"] = [context, rawMessage].compactMap { $0 }.joined(separator: ": ")
    }

    func reportFailure(_ message: String, itemId: String? = nil, retry: UserFeedbackEvent.Retry? = nil, action: UserFeedbackEvent.Action? = nil, feedbackMessage: String? = nil, origin: FeedbackOrigin? = nil, fileID: String = #fileID, line: Int = #line) {
        statusMessage = "Error"
        lastError = message
        presentFeedback(UserFeedbackEvent(kind: .error, message: feedbackMessage ?? message, retry: retry, action: action, origin: origin), fileID: fileID, line: line)
        itemFailures.record(message, itemId: itemId, visibleItemId: screen == .item ? selectedItem.id : screen == .playback ? snapshot.itemId ?? "" : "")
        diagnostics["recentFailure"] = message
    }

    /// The one place a banner is put on screen. It also records a `feedback.shown` playback event (or
    /// `feedback.suppressed` when a banner already showing refuses the replacement), with no text (#3344).
    /// `fileID` and `line` default to the caller's, so a call site names itself without changing.
    func presentFeedback(_ event: UserFeedbackEvent, fileID: String = #fileID, line: Int = #line) {
        // A collection import's files report to it, and it shows one line when it is done (#3769).
        if libraryCollections.importCapture?.holds(event) == true { return }
        let replaced = feedbackEvent != nil
        // A banner whose one button is already done says nothing the screen doesn't (#6208): Cole's pasted podcast showed
        // "Added … Play now" over its own playing episode.
        let alreadyDone = event.action?.isDone?() == true
        let accepted = !alreadyDone && (feedbackEvent?.mayBeReplaced(by: event) ?? true)
        recordDeveloperDiagnostic(
            FeedbackShownEvent.kind(suppressed: !accepted),
            FeedbackShownEvent.fields(
                kind: event.kind, fileID: fileID, line: line, message: event.message,
                hasAction: event.action != nil || event.retry != nil, replaced: replaced, suppressed: !accepted
            )
        )
        guard accepted else { return }
        // A success line with no button would be drawn over the title of an assistant's question on the card (#6345). The
        // status line has it, VoiceOver says it, and the banner it would have replaced still goes. Warnings always show.
        if event.kind == .success, event.action == nil, event.retry == nil, questionCardIsOnScreen {
            feedbackEvent = nil
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: event.spoken)
            #endif
            return
        }
        feedbackEvent = event
    }

    /// An assistant's question is on the card and the card can be seen: the playback screen's Now pane, or the fresh one
    /// that opens on Now after a Margin screen (as `savedCardIsOnScreen`).
    private var questionCardIsOnScreen: Bool {
        let panes = PlaybackPaneVisibility.shared
        guard screen == .playback, writtenMarginDraft == nil, !snapshot.isRecording,
              panes.screenShowing ? panes.nowShowing : true else { return false }
        return pinnedMarginCard?.decision != nil
    }

    /// What the listener has in front of them, for a banner's done test (#6208).
    var feedbackSurroundings: FeedbackBannerSurroundings.Context {
        FeedbackBannerSurroundings.Context(
            nowPlayingIsEmpty: nowPlayingIsEmpty,
            playingItemId: snapshot.itemId,
            openItemId: screen == .item ? selectedItem.id : screen == .playback ? snapshot.itemId : nil)
    }

    /// Whether the banner on screen has a button that is now done. The root watches it and dismisses that banner (#6208).
    var feedbackActionIsDone: Bool { feedbackEvent?.action?.isDone?() == true }

    /// Drops the current event when it is about this item's own listen (a summary or a Margin transcription),
    /// so its Retry can't outlive the item when it moves to Recently Deleted or is deleted for good (#430).
    func withdrawFeedback(aboutItem itemId: String) {
        withdrawFeedback(aboutItems: [itemId])
    }

    func withdrawFeedback(aboutItems itemIds: [String]) {
        if let origin = feedbackEvent?.origin, itemIds.contains(origin.itemId) { feedbackEvent = nil }
    }

    /// The current event as the playback screen's one-line tag, or nil when it belongs in the top banner (#430).
    var playbackFeedbackTag: (event: UserFeedbackEvent, tag: PlaybackFeedbackTag)? {
        guard let event = feedbackEvent,
              let tag = PlaybackFeedbackTag(
                kind: event.kind,
                origin: event.origin,
                offersRetry: event.retry != nil,
                playbackScreenVisible: screen == .playback,
                playingItemId: snapshot.itemId,
                playingSessionId: snapshot.sessionId
              ) else { return nil }
        return (event, tag)
    }
}

extension Gate1AppModel {
    /// The sleep timer has paused playback: the banner and one soft tap, for a listener whose phone is face down (#1978).
    /// End of Item gets the banner and no tap: the item ended on its own, and a tap could wake the sleeper (#5736).
    func sleepTimerExpired(_ mode: SleepTimerMode) {
        if mode != .endOfItem { AppHaptics.play(.ended) }
        reportConfirmation(SleepTimerPolicy.expiryConfirmation(mode: mode, noun: sleepTimerNoun))
    }
}

extension Gate1AppModel {
    /// Rewords the banner a report just posted and puts `action` on it, before it is drawn, so the listener sees one
    /// banner whose timer and VoiceOver announcement count the button (#6406). `reword` gets the report's words; the
    /// status line or last error follows it. Call it in the same main-actor stretch as the report. Returns false, changing
    /// nothing, when that banner isn't on screen (`FeedbackBannerPolicy.mayTakeButton`).
    @discardableResult
    func reworkBannerJustPosted(reword: (String) -> String, action: UserFeedbackEvent.Action?) -> Bool {
        guard let event = feedbackEvent, FeedbackBannerPolicy.mayTakeButton(
            kind: event.kind, message: event.message, offersRetry: event.retry != nil, offersAction: event.action != nil,
            reported: (statusMessage, lastError)) else { return false }
        let words = reword(event.message)
        if words != event.message {
            if event.kind == .error { lastError = words } else { statusMessage = words; diagnostics["lastStatus"] = words }
            feedbackEvent?.message = words
        }
        if let action { feedbackEvent?.action = action }
        return true
    }
}
