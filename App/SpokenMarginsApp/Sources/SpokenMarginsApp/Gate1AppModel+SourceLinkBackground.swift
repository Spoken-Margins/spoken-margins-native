import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// Background source-link import and its persistence (#979), moved unchanged out of the central model.
extension Gate1AppModel {
    /// `listenerAdded` is stated by each caller: false when the listener did not ask for this episode (a packet's
    /// podcast, #4241), so an episode they finished stays finished.
    func persistResolvedSourceLinkInBackground(
        request: LinkResolutionRequest,
        result: LinkResolutionResult,
        listenerAdded: Bool
    ) throws -> Item? {
        guard let item = try writeResolvedSourceLinkInBackground(request, result: result, listenerAdded: listenerAdded) else {
            return nil
        }
        refreshLibraryRowsInBackground(mustPublish: true) // adding a link: a whole-Library read on main hung each add (#2505)
        return finishResolvedSourceLink(item, result: result)
    }

    /// `persistResolvedSourceLinkInBackground` for a caller that is already in a `Task` (a packet's podcast, #2256): the
    /// Library read after the write runs off the main thread and is awaited, so the rows are on screen when this returns.
    func persistResolvedSourceLinkInBackgroundReloadingOffMain(
        request: LinkResolutionRequest,
        result: LinkResolutionResult,
        listenerAdded: Bool
    ) async throws -> Item? {
        guard let item = try writeResolvedSourceLinkInBackground(request, result: result, listenerAdded: listenerAdded) else {
            return nil
        }
        try await reloadLibraryRowsOffMain(store: try requireStore())
        return finishResolvedSourceLink(item, result: result)
    }

    private func writeResolvedSourceLinkInBackground(
        _ request: LinkResolutionRequest, result: LinkResolutionResult, listenerAdded: Bool
    ) throws -> Item? {
        let store = try requireStore()
        if engine == nil {
            installEngine(try makeEngine(store: store))
        }
        guard let engine else { return nil }
        return try engine.importResolvedSourceLinkInBackground(request, result: result, listenerAdded: listenerAdded)
    }

    private func finishResolvedSourceLink(_ item: Item, result: LinkResolutionResult) -> Item {
        diagnostics["lastBackgroundSourceLinkImport"] = item.id
        markOnboardingSteps([.addedOwnSource, .addedPodcast])
        schedulePodcastDownloadIfNeeded(itemId: item.id)
        recordImportedArtwork(itemId: item.id, candidate: result.selectedCandidate)
        scheduleSourceTranscriptImportIfAvailable(
            result.selectedCandidate?.transcriptLinks ?? result.candidates.flatMap(\.transcriptLinks),
            itemId: item.id
        )
        return item
    }

    /// The episode's and the show's pictures the resolved link named go to the new item (#6025), so its row shows them
    /// whatever the import route and whether or not the show is followed. Nothing is fetched; it runs after the save.
    /// `fallback`: a feed entry's own pictures, read with the feed, for an import that resolved only its bare audio link.
    func recordImportedArtwork(itemId: String?, candidate: LinkResolutionCandidate?, fallback: ItemArtworkStore.ImportedArt? = nil) {
        guard let art = ItemArtworkStore.ImportedArt(candidate, fallback: fallback) else { return }
        let coordinator = followedSourceCoordinator
        Task { await ItemArtworkModel.shared.recordImported(itemId: itemId, art: art, using: coordinator) }
    }

    @discardableResult
    /// `listenerAdded: false` only for Following's "Add every new item" (#4178, `SessionEngine.importResolvedSourceLinkInBackground`).
    /// `episodeOnly: true` for an episode found by search (#5449): a link that doesn't resolve to audio fails rather than
    /// importing the Apple page as an article.
    /// `artwork`: the episode's and show's pictures from a feed the caller already read, for a bare audio link (#6025).
    func importSourceLinkInBackground(_ handoff: SourceLinkHandoff, feedEntry: FeedEntry? = nil, subscription: FeedSubscription? = nil, declaredAudio: Bool = false, listenerAdded: Bool = true, episodeOnly: Bool = false, artwork: ItemArtworkStore.ImportedArt? = nil, onOutcome: ((ImportOutcome) -> Void)? = nil) async throws -> String? {
        let trimmed = handoff.inputURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if handoff.sourceSurface == "share_sheet_pdf_file",
           let fileURL = URL(string: trimmed),
           fileURL.isFileURL {
            let handoffStore = try SourceLinkHandoffStore.appGroup()
            guard handoffStore.isManagedPDFURL(fileURL) else {
                throw SessionKitError.persistenceFailed("The shared PDF is no longer available to import.")
            }
            let itemId = try await importLocalSharedPDFInBackground(
                url: fileURL, webAddress: handoff.sourceAddress, onOutcome: onOutcome) // #6520
            // The handed-off folder is removed off the main actor (#2510).
            await Task.detached(priority: .utility) { handoffStore.deleteManagedPDF(at: fileURL) }.value
            return itemId
        }
        // Plain http is fetched over https (#6533); a feed's own entry keeps the address the feed gave.
        guard let shared = URL(string: trimmed),
              let scheme = shared.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let link = SecureWebLink(shared) else {
            throw SessionKitError.persistenceFailed("This share does not contain a valid podcast, RSS, or audio URL.")
        }
        let url = ArxivPaperLink.openingURL(for: feedEntry == nil ? link.url : shared) // #5049
        if Self.isRemotePDFHandoff(handoff) {
            return try await importRemotePDFInBackground(url: url, onOutcome: onOutcome)
        }
        // A Google Doc is tried once as a Word export (#2998). Never for a feed item or a search result.
        if feedEntry == nil, !episodeOnly, let doc = GoogleDocLink.parse(link.url.absoluteString) {
            return try await importGoogleDocInBackground(doc)
        }
        if feedEntry == nil {
            try await SecureAudioProbe.check(link, sharedAsPlainHTTP: handoff.sharedAsPlainHTTP == true)
        }
        let request = LinkResolutionRequest(
            id: handoff.id,
            inputURL: url.absoluteString,
            sourceSurface: handoff.sourceSurface,
            createdAt: Date(),
            declaredAudio: declaredAudio
        )
        let fetched = FetchedPageMemo() // the voiceover lookup reads the post page from here (#810)
        let resolution = try await LinkArticleFallback.resolve(
            request, url: url, resolver: sourceLinkResolver, remembering: fetched, allowsArticle: feedEntry == nil && !episodeOnly,
            using: listenerReadablePageExtractor, record: { diagnostics["lastSourceLinkArticleFallback"] = $0 }
        )
        guard case .podcast(let result) = resolution else {
            if case .article(let article) = resolution {
                var page = article
                if listenerAdded { // a paper's PDF is only ever asked for on the listener's own add (#7201)
                    switch await paperInstead(of: article) {
                    case .paper(let itemId, let outcome):
                        onOutcome?(outcome)
                        return itemId
                    case .page(let kept):
                        page = kept
                    }
                }
                let itemId = try await importBrowserTextInBackgroundReloadingOffMain(page, listenerAdded: listenerAdded)
                PageOnlyPaperAdds.note(itemId, text: page.text)
                rememberSharedLinkVoiceover(sharedURL: url, article: page, itemId: itemId, fetched: fetched)
                return itemId
            }
            return nil
        }
        guard result.status == .playable else {
            if feedEntry == nil, !episodeOnly, result.isPDFDocument {
                return try await importRemotePDFInBackground(url: url, onOutcome: onOutcome) // #758
            }
            let provider = result.originalLink.provider ?? result.candidates.first?.sourceLink.provider
            diagnostics["lastSourceLinkFailureCategory"] = result.failureReason
                ?? result.status.rawValue
            throw SourceLinkNotPlayableError(SourceLinkFailureMessage.text(
                status: result.status.rawValue,
                reason: result.failureReason,
                provider: provider
            ))
        }

        let store = try requireStore()
        if engine == nil {
            installEngine(try makeEngine(store: store))
        }
        // A feed entry's own title, GUID and show go with it, so the engine can tell whether this episode is already
        // here from search or a link (#5449). The new-item path writes the same fields from the entry below anyway.
        let engineResult = feedEntry.map { FeedEntryEpisodeIdentity.attach($0, showTitle: subscription?.source.title, to: result) } ?? result
        guard let engine,
              let item = try engine.importResolvedSourceLinkInBackground(
                request,
                result: engineResult,
                sourceIdentity: feedEntry.map { "\($0.subscriptionId):\($0.id)" },
                listenerAdded: listenerAdded
              ) else {
            throw SessionKitError.persistenceFailed("The shared podcast did not expose playable audio.")
        }
        if let feedEntry {
            var identified = item
            let title = feedEntry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { identified.title = title }
            identified.sourceTitle = subscription?.source.title ?? identified.sourceTitle
            identified.sourceURL = subscription?.source.canonicalURL ?? identified.sourceURL
            identified.externalReference = feedEntry.canonicalURL
            identified.author = feedEntry.author ?? identified.author
            let wasBlocked = identified.publisherBlocked == true
            // An entry's "no block" lifts one only on the listener's own add, never on an automatic add (#6109).
            feedEntry.fillEpisodeIdentity(of: &identified, showTitle: subscription?.source.title, liftsFeedBlock: listenerAdded)
            let identifiedItem = identified
            try await StoreReader(store).read { try $0.saveItem(identifiedItem) } // off the main actor (#2509)
            // The playing copy takes a lift too, so no later save of it puts the block back (#6109).
            if wasBlocked, identifiedItem.publisherBlocked != true { engine.heldItemTookFeedBlockLift(itemId: identifiedItem.id) }
            if item.media?.url == result.selectedCandidate?.audioURL,
               try store.listeningMapId(itemId: item.id) == nil, // whether there is one, not the map (#2506)
               // The notes as the feed wrote them first (#6304); an entry stored before keeps the one-line summary.
               let chapters = feedEntry.descriptionChapters ?? feedEntry.summary.flatMap(TimestampedDescriptionChapterParser.parse) {
                try await PublisherChaptersAttach.attach(chapters, itemId: item.id, engine: engine, model: self) // store work off main (#2509)
            }
            diagnostics["sourceEntryImport:\(feedEntry.id)"] = "item:\(item.id),subscription:\(feedEntry.subscriptionId),title:feed_entry"
        }
        try await reloadLibraryRowsOffMain(store: store) // the rows are on screen when this returns, as before (#2505)
        diagnostics["lastBackgroundSourceLinkImport"] = item.id
        markOnboardingSteps([.addedOwnSource, .addedPodcast])
        schedulePodcastDownloadIfNeeded(itemId: item.id)
        recordImportedArtwork(itemId: item.id, candidate: engineResult.selectedCandidate, fallback: artwork) // a friend's packet too (#6025)
        // `engineResult`: a followed entry's feed transcript links ride on it, not on the bare audio's result (#6159).
        if item.media?.url == engineResult.selectedCandidate?.audioURL, item.transcriptId == nil {
            scheduleSourceTranscriptImportIfAvailable(
                engineResult.selectedCandidate?.transcriptLinks ?? engineResult.candidates.flatMap(\.transcriptLinks),
                itemId: item.id
            )
        }
        return item.id
    }

    static func isRemotePDFHandoff(_ handoff: SourceLinkHandoff) -> Bool { handoff.isRemotePDF }

    /// A shared or pasted Substack post keeps its voiceover beside the article (#810). Runs after the import,
    /// so a slow page never holds up the share.
    /// `articleFeed` is true only on the listener's open or play of an article with no provider address (#4640): its own
    /// feed is asked, through the Follow check's discovery, and nothing else is sent.
    func rememberSharedLinkVoiceover(sharedURL: URL, article: BrowserTextHandoff, itemId: String, fetched: FetchedPageMemo, articleFeed: Bool = false) {
        let voiceover = sharedLinkVoiceover
        guard let store = try? requireStore() else { return }
        // An import whose address has no provider route sends nothing, so it doesn't claim the item for the launch:
        // the item's first open can still ask its feed (#4640).
        let hasProviderRoute = [sharedURL, URL(string: article.source.url)].compactMap { $0 }
            .contains { VoiceoverLookupDecision.providerRoute(for: $0) != nil }
        if articleFeed || hasProviderRoute {
            guard voiceover.claim(itemId: itemId) else { return }
        }
        let transcriber = sourceTranscriptionClient
        var articleFeedAudio: SharedPostVoiceoverLookup.ArticleFeedAudio?
        if articleFeed {
            let coordinator = requireFollowedSourceCoordinator(store: store)
            articleFeedAudio = { page in
                // The word count is the stored article's, read off the main actor. The membership rule is the Follow
                // check's for the same item, so the two share one discovery of the page.
                let read = try? await StoreReader(store).read { store -> (words: Int?, hasSourceURL: Bool) in
                    let item = try store.loadItem(id: itemId)
                    return (item.text.map(PublisherAudioDetector.wordCount), item.sourceURL != nil)
                }
                return await coordinator.articleFeedAudio(pageURL: page, bodyWordCount: read?.words ?? nil,
                                                          requiringItemMembership: !(read?.hasSourceURL ?? false))
            }
        }
        // Typed apart from the call: inferred inside it, the closure in a conditional left the compiler unable to
        // type-check the call on Swift 6.4.
        var status: (@MainActor (String) -> Void)?
        if articleFeed {
            status = { [weak self] value in self?.diagnostics["articleFeedAudio"] = "\(itemId): \(value)" }
        }
        let feedAudio = articleFeedAudio
        Task { [weak self, status] in
            await voiceover.remember(
                sharedURL: sharedURL, article: article, itemId: itemId, fetched: fetched, store: store, transcriber: transcriber,
                articleFeedAudio: feedAudio, status: status
            ) { result in
                guard let self else { return }
                self.hangTelemetry.labels.scoped("sharedLinkVoiceover") { self.diagnostics["sharedLinkVoiceover"] = result }
            }
        }
    }
}
