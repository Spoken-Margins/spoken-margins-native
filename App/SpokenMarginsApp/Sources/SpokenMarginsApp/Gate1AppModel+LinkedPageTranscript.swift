import SessionKit
import SessionKitPersistence

extension Gate1AppModel {
    /// Opening an episode looks for the page that holds its words and lines it up with the audio (#5712).
    func resumeLinkedPageTranscript(itemId: String, store: SQLiteSessionStore) {
        LinkedPageTranscriptMapper.resume(itemId: itemId, services: linkedPageTranscriptServices(itemId: itemId, store: store))
    }

    /// Lines the open episode up again, as its open would (#5712): a published transcript with no times just landed, or
    /// the listener fixed what held the line-up (Speech Recognition, Wi-Fi, Try again; #6800).
    func lineUpArrivedUntimedTranscript(itemId: String) {
        guard activeItemId == itemId, let store else { return }
        LinkedPageTranscriptMapper.lineUpAgain(
            itemId: itemId, services: linkedPageTranscriptServices(itemId: itemId, store: store))
    }

    private func linkedPageTranscriptServices(itemId: String, store: SQLiteSessionStore) -> LinkedPageTranscriptMapper.Services {
        .init(
            store: store,
            transcriber: sourceTranscriptionClient,
            extractor: listenerReadablePageExtractor,
            attach: { [weak self] timeline, itemId in
                await self?.attachSourceTranscriptTimelineOffMain(timeline, itemId: itemId)
            },
            report: { [weak self] status in
                self?.diagnostics["linkedPageTranscript"] = "\(itemId): \(status)"
                PodcastTranscriptFollowStore.shared.report(status, itemId: itemId)
            },
            pageTranscriptText: { await EpisodePageFetch.extras(for: $0)?.transcriptText },
            wordsFixture: UITestingHooks.spotCheckWordsFixture
        )
    }
}
