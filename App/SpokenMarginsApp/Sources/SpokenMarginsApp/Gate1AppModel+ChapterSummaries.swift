import Foundation
import SessionKit
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Chapter summaries (#2060): the item screen's Chapters card asks here what its button shows and which sentence each
/// chapter row carries, and its tap starts the private episode map in chapter mode. The rules are SessionKit's
/// (`ChapterSummaryButtonState`, `ChapterFollowingMap`); the run is `EpisodeMapPreparer`'s.
extension Gate1AppModel {
    var chapterSummaryButtonState: ChapterSummaryButtonState {
        let itemId = selectedItem.id
        return ChapterSummaryButtonState.state(
            isPodcastEpisode: selectedItem.isNativeAudio,
            mediaChapters: selectedItem.mediaChapters,
            modelAvailable: localFoundationModelAvailable,
            followsChapters: selectedItem.listeningMapFollowsChapters,
            savedSummaries: selectedItem.chapterSummaries,
            progress: episodeMapPreparer.chapterProgress[itemId],
            downloadState: podcastDownloadRecords[itemId]?.state,
            isWaitingForDownload: pendingMapGenerationItemId == itemId,
            savedStop: selectedItem.chapterSummariesSavedStop,
            canDownload: selectedItem.chapterSummariesMediaCanDownload
                || podcastDownloadRecords[itemId]?.state == .availableOffline
        )
    }

    /// How much of the episode has downloaded, for the ring while the button reads Downloading. Nil when unknown.
    var chapterSummaryDownloadFraction: Double? {
        guard let record = podcastDownloadRecords[selectedItem.id], let expected = record.expectedBytes, expected > 0 else {
            return nil
        }
        return Double(record.bytesWritten) / Double(expected)
    }

    /// Each chapter's sentence to show now: the saved ones, with the run's newest ones over them as they arrive.
    var chapterSummariesShown: [String: String] {
        let inFlight = episodeMapPreparer.chapterProgress[selectedItem.id]?.summaries ?? [:]
        return selectedItem.chapterSummaries.merging(inFlight) { _, newest in newest }
    }

    /// The line under a chapter's title: the publisher's own description wins, then the sentence (Defaults taken 9).
    func chapterDetailLine(_ chapter: MediaTimelineChapter) -> String? {
        ChapterFollowingMap.detailLine(for: chapter, summaries: chapterSummariesShown)
    }

    /// The Summarize (or Try again) tap: the same preparer the While Charging pass runs, so the two can't disagree.
    func summarizeChapters() {
        guard chapterSummaryButtonState.isTappable else { return }
        prepareEpisodeMap(itemId: selectedItem.id, policy: .explicit, trigger: .listenerRequest)
    }

    /// The listener left the item: a stopped run's reason line goes with the screen.
    func leaveChapterSummaries(itemId: String) {
        episodeMapPreparer.clearChapterStop(itemId: itemId)
    }

    /// A chapter run finished for the item on screen: one announcement, never one per row.
    func announceChapterSummariesIfDone(itemId: String) {
        guard episodeMapPreparer.chapterProgress[itemId]?.stage == .done else { return }
        #if canImport(SwiftUI)
        AccessibilityNotification.Announcement(ChapterSummaryButtonState.readyAnnouncement).post()
        #endif
    }
}
