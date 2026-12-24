import Foundation
import SessionKit

/// Next chapter (#569): moved out of `Gate1AppModel.swift` with the summary-first behaviour, to keep that
/// file under its size ceiling (scripts/hot_file_ratchet.py). The decision is `NextChapterSummaryRule`
/// in SessionKit; this is the wiring to the model's chapters and Skim bridge.
extension Gate1AppModel {
    var canJumpToNextChapter: Bool {
        let textChapter = nextPlaybackChapter
        let mediaChapter = textChapter == nil ? nextPlaybackMediaChapter : nil
        return !recordingNavigationIsLocked && playingImportedCommentary == nil
            && NextChapterSummaryRule.isAvailable(
                playing: playingSummaryForNextChapter,
                hasNextChapter: textChapter != nil || mediaChapter != nil,
                nextChapterStartMs: textChapter?.startChar ?? mediaChapter?.startMs,
                tolerance: nextChapterTolerance)
    }

    /// Text chapters are placed by character and media chapters by time, so the summary-first rule compares them in
    /// their own unit (#1471).
    private var nextChapterTolerance: Int {
        isTextReadingSnapshot ? NextChapterSummaryRule.alignmentToleranceChars : NextChapterSummaryRule.alignmentToleranceMs
    }

    /// Whether this item has Skim controls at all (a podcast with a ready map, or a Skim summary playing). The chapter
    /// row draws them either side of the title and keeps both in place, dimmed when there is nowhere to go (#1666).
    /// A mapped item keeps them even where neither direction can be pressed, so Next chapter is never mistaken for
    /// Skim there (#2185).
    ///
    /// An item with two or more chapters always shows the row, whatever Skim's inputs say, so an article, a PDF or a
    /// podcast gets the same arrows and a missing store or map can't hide them (#3865, `showsChapterRow`).
    var showsSkimRow: Bool {
        NextChapterSummaryRule.showsChapterRow(
            isSkimSource: isMediaPlaybackSnapshot || isTextReadingSnapshot,
            hasSkimAffordance: itemHasSkim,
            chapterCount: playingItemChapterCount)
    }

    /// Skim can go somewhere, a summary is playing, or the item has a map. Where it is false but the chapter row shows
    /// anyway (two or more chapters, #3865), Next chapter in Skim's slot is a plain chapter jump on an item with no Skim,
    /// so it never speaks or logs a Skim reason (`skimBridge.forwardUnavailableReason`) for a control that works.
    private var itemHasSkim: Bool {
        snapshot.canSkimBackward || snapshot.canSkimForward || snapshot.skimBridgeState != nil || skimBridge.itemHasMap
    }

    /// Why forward Skim can't be pressed, for the item that has Skim; nil on an item with none, where Next chapter in
    /// the slot has nothing to explain.
    var chapterRowSkimReason: SkimUnavailableReason? { itemHasSkim ? skimBridge.forwardUnavailableReason : nil }

    /// The playing item's chapters, counted the way Skim's stops are built: text chapters on a text item read aloud, the
    /// media chapters on a media item, or its Listening Map scenes where it has none (`skimStopList`).
    private var playingItemChapterCount: Int {
        guard snapshot.itemId == selectedItem.id else { return 0 }
        // The transcript's own sections are not chapters the listener sees (the chapter title, the bar and the locator
        // all leave them out), and an episode with only those sections still has its Listening Map's scenes, which the
        // title and the Timeline name (#4773, `chapterRowChapterCount`).
        return NextChapterSummaryRule.chapterRowChapterCount(
            isTextReading: isTextReadingSnapshot, textChapterCount: selectedItem.chapters.count,
            mediaChapters: playingMediaChapters, scenes: selectedItem.listeningMapScenes)
    }

    /// What the chapter row draws right of the title: forward Skim when it can be pressed, else Next chapter, else a
    /// dimmed Skim, so the slot is never empty. The Lock Screen and external commands go by `canJumpToNextChapter`,
    /// and the second press of #569 still works through Skim, which ends the playing summary the same way (#1666).
    var chapterRowForwardControl: NextChapterSummaryRule.ChapterRowControl {
        NextChapterSummaryRule.forwardControl(
            isAvailable: canJumpToNextChapter, skimRowShown: showsSkimRow, canSkimForward: snapshot.canSkimForward,
            hasQueuedNext: chapterRowQueuedNextId != nil, stopsLoading: skimBridge.forwardUnavailableReason == .loading,
            navigationLocked: recordingNavigationIsLocked || playingImportedCommentary != nil)
    }

    /// What the chapter row draws left of the title: Skim back, dimmed when there is nowhere to go.
    var chapterRowBackwardControl: NextChapterSummaryRule.ChapterRowControl {
        NextChapterSummaryRule.backwardControl(skimRowShown: showsSkimRow, canSkimBackward: snapshot.canSkimBackward)
    }

    private var playingSummaryForNextChapter: NextChapterSummaryRule.PlayingSummary? {
        snapshot.skimBridgeState.map { .init(direction: $0.direction, landsAtMs: $0.destinationMediaTimeMs) }
    }

    /// The chapter row's Next chapter button. Where it stands in for a Skim that can't be pressed, the press is logged
    /// as Skim's fallback with the reason, and the listener is told why it was a plain jump (#2185).
    func nextChapterFromChapterRow() {
        let standsInForSkim = chapterRowForwardControl == .nextChapterInSkimSlot && itemHasSkim
        let reason = skimBridge.forwardUnavailableReason ?? .noSceneSummary
        let title = nextChapterAnnouncementTitle
        jumpToNextChapter()
        guard standsInForSkim else { return }
        recordDeveloperDiagnostic(
            "skim.press", SkimPressOutcome.fellBackToChapter.diagnosticFields(direction: .forward, reason: reason.rawValue))
        // The reason is for Diagnostics: the listener hears where the jump went, not a stale reason (#3986).
        reportSuccess(["Next chapter", title].compactMap { $0 }.joined(separator: ", "))
    }

    /// Reads the summary of the chapter being left, when it has one, then lands at the next
    /// chapter; a second press during the summary skips it (#569, `NextChapterSummaryRule`).
    func jumpToNextChapter() {
        guard canJumpToNextChapter else { return }
        let textChapter = nextPlaybackChapter
        let mediaChapter = textChapter == nil ? nextPlaybackMediaChapter : nil
        // The playhead the summary is resolved from: a character offset on a text item, a media time otherwise (#1471).
        let playhead = textChapter != nil ? snapshot.currentTextStart : (mediaChapter != nil ? snapshot.currentMediaTimeMs : nil)
        let summary = snapshot.skimBridgeState == nil
            ? playhead.flatMap { resolvedSkimPlaybackPlan(direction: .forward, at: $0) } : nil
        switch NextChapterSummaryRule.press(
            playing: playingSummaryForNextChapter,
            hasNextChapter: textChapter != nil || mediaChapter != nil,
            nextChapterStartMs: textChapter?.startChar ?? mediaChapter?.startMs, summaryLandsAtMs: summary?.destinationMediaTimeMs,
            tolerance: nextChapterTolerance
        ) {
        case .skipSummary:
            sleepTimerFade.sourceHold.note(.listener(.command(.jumpToChapter, pausesPlayback: false))) // the press plays on after a sleep timer ended (#6391)
            completeSkimBridge()
        case .summaryThenJump(let landingMs):
            // Like the plain jump, playback carries on at the chapter start even if it was paused, and even after a
            // sleep timer ended: the source only plays when the summary ends, so the press itself ends the hold (#6391).
            sleepTimerFade.sourceHold.note(.listener(.command(.jumpToChapter, pausesPlayback: false)))
            if let summary { startSkimBridge(summary.landing(at: landingMs), continueAfterSummary: true) }
        case .unavailable: return
        case .jump:
            if let chapter = textChapter { jumpToChapter(chapter) }
            else if let chapter = mediaChapter {
                if playingMediaChapters.isEmpty { jumpToListeningMapScene(chapter) }
                else { jumpToMediaChapter(chapter) }
            }
        }
    }

    /// The Live Activity's Next chapter behaves like the app's: summary first, second press skips it (#569).
    /// True when it was that command and has been handled.
    func handlesLiveActivityNextChapter(_ command: CompactControlCommand, chapterId: String?) -> Bool {
        let nextChapterId = isTextReadingSnapshot ? nextPlaybackChapter?.id : nextPlaybackMediaChapter?.id
        guard command == .jumpToChapter, isMediaPlaybackSnapshot || isTextReadingSnapshot, canJumpToNextChapter,
              let chapterId, chapterId == nextChapterId else { return false }
        jumpToNextChapter()
        return true
    }
}
