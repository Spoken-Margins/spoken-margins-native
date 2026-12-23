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
        guard activeItemId == itemId || selectedItem.id == itemId || snapshot.itemId == itemId, let store else { return }
        LinkedPageTranscriptMapper.lineUpAgain(
            itemId: itemId, services: linkedPageTranscriptServices(itemId: itemId, store: store))
    }

    /// An episode starts its line-up however it came up (#6800 desk), not only from its row's open: a Library row's
    /// Continue, the resume pill, a queue advance, a collection's play, Siri or a Shortcut. Each either selects the item
    /// or starts it playing, so the two hooks (selection, playing item) cover them. The mapper itself decides whether
    /// there is anything to line up, off the main thread, runs at most once at a time per item, and not again after a
    /// verdict (`LinkedPageTranscriptMapper.resume`). A selection that is known not to be a podcast with an untimed
    /// transcript skips the call.
    func lineUpUntimedTranscriptIfNeeded(itemId: String?, kind: PodcastTranscriptFollow.Kind? = nil) {
        guard let itemId, !itemId.isEmpty, let store else { return }
        if kind == nil || kind == PodcastTranscriptFollow.Kind.none { // no transcript yet: a Substack show's feed may have one
            resumeSubstackFeedTranscript(itemId: itemId, store: store)
        }
        guard kind == nil || kind == .untimed else { return }
        resumeLinkedPageTranscript(itemId: itemId, store: store)
    }

    /// The listener's Try again or Allow (#6800): runs again for the episode on screen, whether or not it was opened from
    /// its row.
    func lineUpPodcastTranscriptAgain(itemId: String) {
        guard let store else { return }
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
