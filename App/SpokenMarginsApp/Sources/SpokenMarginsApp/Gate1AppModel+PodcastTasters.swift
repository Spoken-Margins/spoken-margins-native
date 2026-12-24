import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence
import SessionKitSharing

/// A pack's episode taster (#6491), kept out of `Gate1AppModel.swift`: the episode the catalog names (feed and GUID) is
/// added without following its show, its passage is found by the quote in the episode's own published transcript, and
/// one silent AI stop is stored there. Where ads can move the passage, the phone then listens for the quote in its own
/// copy and moves the stop to what it heard (#6608). `startTaster` then plays it and lands on the stop, as for an article taster.
/// The rules are SessionKit's (`PodcastTasterPlacement`, `PodcastTasterStops`); this only wires them.
extension Gate1AppModel {
    static let podcastTasterUnavailable = CatalogTasterFailure.episode
    /// A transcript file larger than this is not read for a taster: the stop falls back to "about here".
    nonisolated static let podcastTasterTranscriptMaxBytes = 4 * 1_024 * 1_024
    /// How long adding a taster waits to hear an ad-shifted passage, so that it can open exactly there. The listening
    /// goes on after it and moves the stop.
    static let podcastTasterHearingCeiling: Duration = .seconds(10)

    /// Adds the taster's episode (or finds it in the Library) and its one stop. Returns the item id; nothing starts.
    /// `addTaster` turns any failure into the row's one line.
    func addPodcastTaster(_ listing: CatalogTasterListing, episode: SourceCatalogTasterEpisode) async throws -> String {
        let taster = listing.taster
        guard let url = URL(string: episode.feedURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw SourceLinkNotPlayableError(Self.podcastTasterUnavailable)
        }
        let feed: ParsedFeed
        do {
            feed = try await SharedEpisodeFeedFetcher.fetch(url)
        } catch {
            diagnostics["lastTasterAdded"] = "\(listing.id):feed_failed"
            throw SourceLinkNotPlayableError(Self.podcastTasterUnavailable)
        }
        guard let feedItem = UnfollowedListenChoice.item(guid: episode.guid, in: feed),
              let entry = SharedEpisodeFeedEntry.entry(for: feedItem) else {
            // The show dropped the episode from its feed: `scripts/check_tasters.py` says so before a listener does.
            diagnostics["lastTasterAdded"] = "\(listing.id):episode_gone"
            throw SourceLinkNotPlayableError(Self.podcastTasterUnavailable)
        }
        let title = taster.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? feed.title : taster.source
        guard let itemId = try await addUnfollowedEpisode(
            entry, feedURL: url, showTitle: title, surface: "catalog_taster_episode",
            artwork: .init(itemImageURL: feedItem.imageURL, showImageURL: feed.imageURL)) else {
            throw SourceLinkNotPlayableError(Self.podcastTasterUnavailable)
        }
        // A feed that leaves out the length uses the catalog's minutes, so "about here" still lands near the passage.
        let durationMs = feedItem.durationMs ?? (taster.minutes > 0 ? taster.minutes * 60_000 : nil)
        let transcriptMs = await Self.podcastTasterTranscriptMs(
            quote: taster.quote, links: feedItem.transcriptLinks, itemId: itemId, durationMs: durationMs)
        let resolution = PodcastTasterPlacement.resolution(
            transcriptMs: transcriptMs, adsShiftTimes: episode.adsShiftTimes,
            durationMs: durationMs, startPercent: taster.startPercent)
        let stored = try await storePodcastTasterStop(itemId: itemId, taster: taster, resolution: resolution)
        if stored {
            refreshMarginRowsInBackground()
            if activeItemId == itemId { refreshSelectedItemInBackground() }
        }
        if episode.adsShiftTimes, let transcriptMs, let audio = entry.audioURL.flatMap(URL.init(string:)) {
            await hearPodcastTaster(listing: listing, itemId: itemId, audioURL: audio, fromMs: transcriptMs)
        }
        let placement = transcriptMs == nil ? "guess" : (episode.adsShiftTimes ? "about_here" : "transcript")
        diagnostics["lastTasterAdded"] = "\(listing.id):\(itemId):\(placement)"
        return itemId
    }

    /// Stores the taster's stop set, once: the same set tapped again is the same layer (put back if it was removed),
    /// and its stop moves only to a better place (`PodcastTasterPlacement.improves`). True when anything changed.
    private func storePodcastTasterStop(itemId: String, taster: SourceCatalogTaster, resolution: ImportedAnchorResolution) async throws -> Bool {
        let store = try requireStore()
        return try await StoreReader(store).read(priority: .userInitiated) { store in
            let digest = PodcastTasterStops.digest(itemId: itemId, taster: taster)
            if var same = try store.loadImportedCommentaryLayer(packageDigest: digest) {
                var changed = false
                if !same.isLiveStopLayer {
                    same.deletedAt = nil
                    same.isEnabled = true
                    changed = true
                }
                var stops = try store.loadImportedCommentaryInterjections(layerId: same.id)
                if let index = stops.indices.first, PodcastTasterPlacement.improves(resolution, on: stops[index].resolution) {
                    // The player places by the resolution; the anchor keeps the catalog's words and first guess.
                    stops[index].resolution = resolution
                    same.sourceResolutionStatus = .resolved
                    try store.saveImportedCommentaryInterjection(stops[index])
                    changed = true
                }
                guard changed else { return false }
                try store.saveImportedCommentaryLayer(same)
                return true
            }
            guard let identity = StopLayerPlan.identity(id: itemId, store: store) else { return false }
            let made = PodcastTasterStops.records(
                itemId: itemId, identity: identity, taster: taster, resolution: resolution,
                layerId: "stops-" + UUID().uuidString.lowercased(), now: Date())
            _ = try store.importCommentaryLayer(made.layer, interjections: made.stops)
            return true
        }
    }

    /// Listens for the taster's quote from its transcript time forward (#6376's matcher) and moves the stop to where
    /// it was heard. Returns when that is done or at the ceiling, whichever is first. Nothing is heard, and the stop
    /// stays "about here", without Speech Recognition already allowed, in Low Data Mode, or on no confident match.
    /// The player is never moved from here: a listener already playing stays where they are.
    private func hearPodcastTaster(listing: CatalogTasterListing, itemId: String, audioURL: URL, fromMs: Int) async {
        let taster = listing.taster
        // One listen a taster: two tasters can quote different passages of one episode.
        let task = PodcastTasterHearing.run(digest: PodcastTasterStops.digest(itemId: itemId, taster: taster)) { [weak self] in
            guard let self, let store = try? self.requireStore() else { return }
            let wanted = try? await StoreReader(store).read(priority: .userInitiated) { store in
                try PodcastTasterStops.awaitsHearing(itemId: itemId, taster: taster, store: store)
            }
            guard wanted == true else { return }
            // The downloaded copy first, as a quote link does: it costs no data.
            let localURL = importedPodcastRecipientLocalURLs[itemId] ?? podcastDownloadCoordinator?.validatedLocalURL(for: itemId)
            // No length: the feed's is shorter than a copy with ads in it, and would cut the search off.
            let result = await QuoteLinkFinder.find(
                quote: taster.quote, audioURL: localURL ?? audioURL, itemId: itemId, durationMs: nil,
                estimateMs: fromMs, transcriber: sourceTranscriptionClient, forwardOnly: true)
            guard case .found(let heardMs) = result else {
                diagnostics["lastTasterHeard"] = "\(listing.id):about_here"
                return
            }
            let moved = try? await StoreReader(store).read(priority: .userInitiated) {
                try PodcastTasterStops.moveToHeard(startMs: heardMs, itemId: itemId, taster: taster, store: $0)
            }
            diagnostics["lastTasterHeard"] = "\(listing.id):\(moved == true ? "heard" : "not_moved")"
            guard moved == true else { return }
            // Awaited, so a landing that follows reads the new time.
            await refreshMarginRowsAsync()
            if activeItemId == itemId { refreshSelectedItemInBackground() }
        }
        await PodcastTasterHearing.wait(for: task, ceiling: Self.podcastTasterHearingCeiling)
    }

    /// Where the quote starts in the episode's own published transcript: the timed files (VTT, SRT, JSON) in the
    /// feed's order of preference, the first that places it. Nil when none does, or none can be read.
    nonisolated static func podcastTasterTranscriptMs(
        quote: String, links: [SourceTranscriptLink], itemId: String, durationMs: Int?
    ) async -> Int? {
        let timed = SourceTranscriptParsing.prioritizedTranscriptLinks(links).filter { link in
            let kind = "\(link.type) \(link.url)".lowercased()
            return kind.contains("vtt") || kind.contains("srt") || kind.contains("subrip") || kind.contains("json")
        }
        for link in timed.prefix(2) {
            guard let data = try? await fetchTranscriptLink(link), data.count <= podcastTasterTranscriptMaxBytes else { continue }
            let found = await Task.detached(priority: .userInitiated) { () -> Int? in
                guard let timeline = try? SourceTranscriptParsing.transcriptTimeline(
                    from: data, link: link, itemId: itemId, durationMs: durationMs) else { return nil }
                return PodcastTasterPlacement.startMs(of: quote, in: timeline)
            }.value
            if let found { return found }
        }
        return nil
    }
}

/// The tasters being listened for now: one listen a taster, so a second tap waits on the first.
@MainActor
enum PodcastTasterHearing {
    private static var running: [String: Task<Void, Never>] = [:]

    static func run(digest: String, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let task = running[digest] { return task }
        let task = Task { @MainActor in
            await work()
            running[digest] = nil
        }
        running[digest] = task
        return task
    }

    /// Returns when `task` ends or after `ceiling`, whichever is first. The task keeps running.
    static func wait(for task: Task<Void, Never>, ceiling: Duration) async {
        let first = First()
        await withCheckedContinuation { continuation in
            first.waiting = continuation
            Task { @MainActor in
                await task.value
                first.resume()
            }
            Task { @MainActor in
                try? await Task.sleep(for: ceiling)
                first.resume()
            }
        }
    }

    @MainActor
    private final class First {
        var waiting: CheckedContinuation<Void, Never>?

        func resume() {
            waiting?.resume()
            waiting = nil
        }
    }
}
