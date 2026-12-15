import SessionKit
import SessionKitPersistence

extension Gate1AppModel {
    /// Opening an episode looks for the page that holds its words and lines it up with the audio (#5712).
    func resumeLinkedPageTranscript(itemId: String, store: SQLiteSessionStore) {
        LinkedPageTranscriptMapper.resume(itemId: itemId, services: .init(
            store: store,
            transcriber: sourceTranscriptionClient,
            extractor: listenerReadablePageExtractor,
            attach: { [weak self] timeline, itemId in
                await self?.attachSourceTranscriptTimelineOffMain(timeline, itemId: itemId)
            },
            report: { [weak self] status in
                self?.diagnostics["linkedPageTranscript"] = "\(itemId): \(status)"
            },
            pageTranscriptText: { await EpisodePageFetch.extras(for: $0)?.transcriptText }
        ))
    }
}
