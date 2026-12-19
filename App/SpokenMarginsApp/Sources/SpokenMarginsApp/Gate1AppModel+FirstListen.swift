import Foundation
import SessionKit

/// What the first-run drawer's Done plays (#2851), kept out of `Gate1AppModel.swift`.
extension Gate1AppModel {
    /// The first pick's newest episode or latest post, else the Welcome sample. The play goes through
    /// `importFollowedSourceEntry`, the same path as ▶ on a Following row, so the Terms sheet and any
    /// download appear in the flow and resume the play; nothing the listener picked is undone by them.
    ///
    /// `allowsWelcomeSample` is false when a friend's file held the first-run drawer back (#3796): then a pick that
    /// can't start plays nothing, and the friend's episode stays what the listener sees.
    func startFirstListen(pickedSourceIds: [String], allowsWelcomeSample: Bool = true) async {
        guard !listenerAlreadyChoseAPlay else { return } // a Start tapped while the sheet closed wins (#5547)
        if !pickedSourceIds.isEmpty {
            reportConfirmation("Getting your first listen ready.")
            var entry = await firstListenEntry(pickedSourceIds: pickedSourceIds)
            if entry == nil {
                // A follow whose refresh was skipped (one was already running) has no entries yet. A refresh
                // asked for while another runs does nothing, so let the running one finish first.
                for _ in 0..<150 where isRefreshingFollowedSources { try? await Task.sleep(for: .milliseconds(100)) }
                await performFollowedSourceRefresh(force: true, trigger: .afterFollow)
                entry = await firstListenEntry(pickedSourceIds: pickedSourceIds)
            }
            if let entry {
                guard !listenerAlreadyChoseAPlay else { return } // the waits above give the listener time to tap Start
                importFollowedSourceEntry(entry, playWhenFinished: true)
                return
            }
        }
        guard allowsWelcomeSample else { return }
        guard libraryItems.contains(where: { $0.id == Self.welcomeSampleItemId }), !listenerAlreadyChoseAPlay else { return }
        startItem(id: Self.welcomeSampleItemId)
    }

    /// Listen on a show the listener follows (#5602, #6005), and the drawer import's ending: the newest episode of one
    /// followed show, through the same path as ▶ on a Following row. False when the show has nothing to play, so the
    /// drawer can say so and stay. A show nobody follows plays through `addNewestUnfollowedEpisode` instead.
    func startGuidedListen(sourceId: String) async -> Bool {
        var entry = await firstListenEntry(pickedSourceIds: [sourceId])
        if entry == nil {
            // As above: a follow whose refresh was skipped has no entries yet.
            for _ in 0..<150 where isRefreshingFollowedSources { try? await Task.sleep(for: .milliseconds(100)) }
            await performFollowedSourceRefresh(force: true, trigger: .afterFollow)
            entry = await firstListenEntry(pickedSourceIds: [sourceId])
        }
        guard let entry else { return false }
        importFollowedSourceEntry(entry, playWhenFinished: true)
        return true
    }

    /// A play the listener chose since Done: one waiting on the Terms sheet, or one already playing (#5547).
    private var listenerAlreadyChoseAPlay: Bool {
        FirstListenPickOrder.listenerAlreadyChose(
            playWaitingOnTerms: pendingPlaybackAfterTerms != nil, somethingPlaying: snapshot.status.isPlaybackActive)
    }

    private func firstListenEntry(pickedSourceIds: [String]) async -> FeedEntry? {
        guard let store else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let subscriptions = (try? store.loadFeedSubscriptions()) ?? []
            let entries = subscriptions.flatMap { (try? store.loadFeedEntries(subscriptionId: $0.id)) ?? [] }
            return FirstRunListenChoice.entry(forPickedSourceIds: pickedSourceIds, subscriptions: subscriptions, entries: entries)
        }.value
    }

    // Moved out of Gate1AppModel.swift unchanged (#4934), to make room for the Margin the listener went to.
    func makeAppOverviewSample() throws -> (Item, ListeningMap) {
        try WelcomeSample.make(itemId: Self.welcomeSampleItemId)
    }
}
