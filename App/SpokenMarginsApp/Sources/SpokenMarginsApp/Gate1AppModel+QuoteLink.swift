import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
#if canImport(UIKit)
import UIKit
#endif

/// A quote link from the listener's AI (#6376, `docs/quote-links.md`): `https://spokenmargins.com/q#episode=…&quote=…`.
/// The episode opens paused on the player, cued at the quote, with the card (`QuoteLinkCard`) in the Now tab's Nearby
/// Margins slot; the phone listens for the quote and moves the cue to it; Keep stores the link's notes as a stop layer.
///
/// Behind `SM_QUOTE_LINKS` (on in Debug, off in Release until the lawyer answers on public links): a build without it
/// hands the link to the web listener, so the link still works (Default taken 8); the rest compiles in both, and only
/// `openQuoteLink` reads the setting. The logic is in SessionKit
/// (`QuoteLink`, `QuoteSearchPlan`, `QuoteHeardMatch`, `QuoteLinkCardState`, `QuoteLinkStops`); this only wires it.
extension Gate1AppModel {
    /// The web listener's page for a quote link, the fragment kept (Design "Flow" 7).
    static let quoteLinkWebPage = "https://app.spokenmargins.com/q"

    func openQuoteLink(_ url: URL) {
        #if SM_QUOTE_LINKS
        switch QuoteLink.parse(url) {
        case .failure(let refusal):
            // The failure banner, not the packet failure sheet (Design addendum on #6376, point 1).
            reportFailure("Couldn't open this link. \(refusal.words)")
        case .success(let link):
            startQuoteLinkArrival(link)
        }
        #else
        openQuoteLinkOnTheWeb(url)
        #endif
    }

    /// A build without quote links: the same link in the web listener. `app.spokenmargins.com` is not one of the app's
    /// associated domains, so this opens Safari rather than coming back here.
    func openQuoteLinkOnTheWeb(_ url: URL) {
        guard var page = URLComponents(string: Self.quoteLinkWebPage) else { return }
        page.percentEncodedFragment = url.fragment(percentEncoded: true)
        guard let web = page.url else { return }
        #if canImport(UIKit)
        UIApplication.shared.open(web)
        #endif
    }

    /// Two links tapped quickly each open their episode, and the reads finish in any order: only the newest tap's
    /// arrival shows its card and moves the player (`QuoteLinkArrival.beginArrival`).
    private func startQuoteLinkArrival(_ link: QuoteLink) {
        // A new link replaces the card and stops the last link's listening at once.
        let arrival = hangTelemetry.labels.scoped("quoteLink.open") { quoteLink.beginArrival() }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let opening = await openQuoteLinkEpisode(link) else { return }
            guard quoteLink.isNewest(arrival) else { return }
            hangTelemetry.labels.scoped("quoteLink.cue") { showQuoteLinkArrival(link, opening, arrival: arrival) }
        }
    }

    private struct QuoteLinkOpening: Sendable {
        var itemId: String
        var title: String
        var audioURL: URL?
        var durationMs: Int?
        var estimateMs: Int
        var isKept: Bool
        /// The session the cue opens paused: the one a Play would continue, else a new one saved paused at the estimate
        /// (`SessionEngine.pausedMediaSession`). Nil when the item is already the open one, or has no audio of its own.
        var sessionToCue: Session?
    }

    /// Adds the episode (or finds it in the Library) the way a pasted episode link is, and reads where to cue it. Fetches
    /// only the episode the link names. Nil when it can't be opened (the banner said why).
    private func openQuoteLinkEpisode(_ link: QuoteLink) async -> QuoteLinkOpening? {
        let failed = "Couldn't open this link. Couldn't open this episode."
        guard let store else {
            reportFailure(failed)
            return nil
        }
        let itemId: String
        do {
            guard let added = try await importSourceLinkInBackground(SourceLinkHandoff(
                id: "quote-link-\(Int(Date().timeIntervalSince1970))",
                inputURL: link.episode.absoluteString,
                sourceSurface: "quote_link",
                startSession: false
            ), episodeOnly: true) else {
                reportFailure(failed)
                return nil
            }
            itemId = added
        } catch {
            // One wording for every episode that won't open (Design addendum, point 1).
            reportFailure(failed)
            return nil
        }
        let first = link.stops.first
        let alreadyOpen = hasActiveSession && snapshot.itemId == itemId
        do {
            return try await StoreReader(store).read(priority: .userInitiated) { store in
                let item = try store.loadItem(id: itemId)
                // Text first: the quote's place in a transcript the episode already has, else the AI's guess (`at`).
                let transcript = try first?.quote == nil ? nil : store.loadTranscriptTimeline(itemId: itemId)?.timeline
                let estimate = QuoteSearchPlan.estimate(quote: first?.quote, transcript: transcript, guessMs: first?.atMs)
                let isKept = try QuoteLinkStops.isKept(link: link, itemId: itemId, store: store)
                var sessionToCue: Session?
                if !alreadyOpen {
                    switch PlayRule.startAction(sessions: try store.loadSessions(itemId: itemId), addedAgainAt: item.addedAgainAt) {
                    case .resume(let continuation):
                        sessionToCue = continuation
                    case .startNew:
                        sessionToCue = SessionEngine.pausedMediaSession(for: item, atMediaTimeMs: estimate.ms, now: Date())
                        if let sessionToCue { try store.saveSession(sessionToCue) }
                    }
                }
                return QuoteLinkOpening(
                    itemId: itemId,
                    title: item.title,
                    audioURL: item.media?.url.flatMap(URL.init(string:)),
                    durationMs: item.media?.durationMs,
                    estimateMs: estimate.ms,
                    isKept: isKept,
                    sessionToCue: sessionToCue)
            }
        } catch {
            reportFailure(failed)
            return nil
        }
    }

    /// Shows the card, cues the episode paused at the estimate and starts listening for the quote.
    private func showQuoteLinkArrival(_ link: QuoteLink, _ opening: QuoteLinkOpening, arrival: Int) {
        let itemId = opening.itemId
        let card = QuoteLinkArrival.Card(
            link: link, itemId: itemId, estimateMs: opening.estimateMs,
            state: QuoteLinkCardState(link: link, finding: QuoteLinkCardState.opening(link, estimateMs: opening.estimateMs),
                                      isKept: opening.isKept))
        quoteLink.show(card)

        // A Margin recording or a live session keeps going: the episode is added, the card waits for it at the guess,
        // and nothing is cued under the recording (Design addendum, point 2). Nothing was listened to, so the card says
        // the plain "About here.", never "I couldn't hear these words". A new episode's saved paused session
        // (`openQuoteLinkEpisode`) is at the guess, so opening it later cues it there.
        // A card that can't listen says "About here" at once rather than "Finding" for ever.
        func aboutHere(listened: Bool = true) {
            quoteLink.settle(itemId: itemId, .aboutHere(atMs: opening.estimateMs, listened: listened))
        }
        if recordingNavigationIsLocked || LiveSessionSpokenMargins.isRecordingOnPhone {
            if card.state.finding == .finding { aboutHere(listened: false) }
            // Another episode, whatever place it had, is cued at the guess the next time it starts (`applyHeldQuoteLinkCue`,
            // from `startItem`). The episode being recorded on keeps the listener's place (Design addendum 2).
            let isRecordedOn = hasActiveSession && snapshot.itemId == itemId
            if !isRecordedOn { quoteLink.holdCue(itemId: itemId, atMs: opening.estimateMs) }
            reportConfirmation("Added \(opening.title). Open it after this Margin to hear the quote.", naming: opening.title)
            return
        }
        guard cueQuoteLinkItem(itemId: itemId, atMs: opening.estimateMs, session: opening.sessionToCue) else {
            if card.state.finding == .finding { aboutHere() }
            return
        }
        guard card.state.finding == .finding else { return }
        // The downloaded copy first, as the Margin context window reads it: a local file is listened to on any network,
        // Low Data Mode included (`QuoteLinkFinder`), and costs no data.
        let localURL = importedPodcastRecipientLocalURLs[itemId] ?? podcastDownloadCoordinator?.validatedLocalURL(for: itemId)
        guard let quote = link.stops.first?.quote, let audioURL = localURL ?? opening.audioURL else { return aboutHere() }
        let transcriber = sourceTranscriptionClient
        quoteLink.listen(Task { @MainActor [weak self] in
            let result = await QuoteLinkFinder.find(
                quote: quote, audioURL: audioURL, itemId: itemId, durationMs: opening.durationMs,
                estimateMs: opening.estimateMs, transcriber: transcriber,
                hearing: { [weak self] window in
                    guard let self, quoteLink.isNewest(arrival) else { return }
                    quoteLink.nowHearing(window, itemId: itemId)
                })
            guard !Task.isCancelled, let self, quoteLink.isNewest(arrival) else { return }
            hangTelemetry.labels.scoped("quoteLink.heard") { quoteLinkHeard(result, itemId: itemId) }
        })
    }

    /// Cues the item on the player, paused at `atMs`, skipping the item screen's Play/Skip choice. A link cues and never
    /// plays (Design "Flow"): `session` (read and, when new, saved off the main thread) is opened the way a launch restores
    /// one, with `openSession`: no audio, no audio session taken from the listener's other app, and no Terms gate that
    /// could start it later. It is never started and then paused. An item already open is only paused and cued. False
    /// when the item could not be opened (the banner said why).
    private func cueQuoteLinkItem(itemId: String, atMs: Int, session: Session?) -> Bool {
        if hasActiveSession, snapshot.itemId == itemId {
            if snapshot.status.isPlaybackActive { pause() }
        } else if let session {
            openSession(session)
        } else {
            reportFailure("Couldn't open this link. Couldn't open this episode.")
            return false
        }
        guard hasActiveSession, snapshot.itemId == itemId else { return false }
        seekMedia(toMediaTimeMs: atMs)
        screen = .playback
        return true
    }

    private func quoteLinkHeard(_ result: QuoteLinkFinder.Result, itemId: String) {
        guard let card = quoteLink.card, card.itemId == itemId, card.state.finding == .finding else { return }
        switch result {
        case .found(let startMs):
            // Nothing jumps once the listener is listening (Default taken 5).
            let stillCued = snapshot.itemId == itemId && !snapshot.status.isPlaybackActive
            if stillCued, !recordingNavigationIsLocked {
                seekMedia(toMediaTimeMs: startMs, byListener: false)
                quoteLink.settle(itemId: itemId, .found(startMs: startMs))
            } else {
                quoteLink.settle(itemId: itemId, .aboutHere(atMs: card.estimateMs))
            }
        case .aboutHere:
            quoteLink.settle(itemId: itemId, .aboutHere(atMs: card.estimateMs))
        }
    }

    /// Keep: the link's notes become a stop layer on the episode, with an Undo that removes only that layer.
    func keepQuoteLinkNotes() {
        guard let card = quoteLink.card, card.state.keep == .keep, let store else { return }
        let first: QuoteLinkStops.Place
        if case .found(let startMs) = card.state.finding {
            first = QuoteLinkStops.Place(mediaTimeMs: startMs, heard: true)
        } else {
            first = QuoteLinkStops.Place(mediaTimeMs: card.estimateMs, heard: false)
        }
        let link = card.link
        let itemId = card.itemId
        Task { [weak self] in
            let result: QuoteLinkStops.KeepResult
            do {
                result = try await StoreReader(store).read(priority: .userInitiated) { store in
                    let identity = SharedItemIdentityBuilder.localIdentity(for: try store.loadItem(id: itemId))
                    return try QuoteLinkStops.keep(link: link, itemId: itemId, identity: identity, first: first, store: store, now: Date())
                }
            } catch {
                self?.reportFailure(error, context: "Couldn't keep the link's notes", itemId: itemId)
                return
            }
            guard let self else { return }
            hangTelemetry.labels.scoped("quoteLink.kept") { refreshAfterQuoteLinkNotesChange(itemId: itemId) }
            switch result {
            case .added(let layerId, let count), .restored(let layerId, let count):
                self.quoteLink.dismiss()
                self.reportConfirmation(QuoteLinkCardState.keptBanner(count: count), action: UserFeedbackEvent.Action(
                    title: "Undo", accessibilityLabel: "Undo keeping the link's notes", identifier: "quoteLink.undoKeep",
                    perform: { [weak self] in self?.undoKeepQuoteLinkNotes(layerId: layerId, itemId: itemId) }))
            case .alreadyThere:
                self.quoteLink.markKept()
            }
        }
    }

    private func undoKeepQuoteLinkNotes(layerId: String, itemId: String) {
        guard let store else { return }
        Task { [weak self] in
            try? await StoreReader(store).read(priority: .userInitiated) { store in
                try QuoteLinkStops.remove(layerId: layerId, store: store, now: Date())
            }
            guard let self else { return }
            hangTelemetry.labels.scoped("quoteLink.undoKeep") { refreshAfterQuoteLinkNotesChange(itemId: itemId) }
        }
    }

    private func refreshAfterQuoteLinkNotesChange(itemId: String) {
        if activeItemId == itemId { refreshSelectedItemInBackground() }
        refreshMarginRowsInBackground(forItem: itemId)
    }

    /// ✕: the card and its notes go from this listen; the episode stays. A link note's card it raised goes too.
    func dismissQuoteLinkCard() {
        if let landing = silentMarginLanding, QuoteLinkNotes.isArrivingId(landing.marginId) {
            silentMarginLanding = nil
        }
        quoteLink.dismiss()
    }

    /// The open item's link notes (#6505): the card's before Keep, for this listen only, and the kept layers'.
    func linkNotes(itemId: String) -> [QuoteLinkNotes.Note] {
        guard selectedItem.id == itemId else { return QuoteLinkArrival.notes(quoteLink.card, itemId: itemId) }
        let kept = QuoteLinkNotes.partition(
            layers: selectedItem.importedCommentaryLayers, records: selectedItem.importedCommentaryInterjections).linkNotes
        return QuoteLinkNotes.combined(arriving: QuoteLinkArrival.notes(quoteLink.card, itemId: itemId), kept: kept)
    }

    /// Notes 2 to 5 reached in play (#6376 screen 9; after Keep, every kept note): the silent-stop card, "Link note · about
    /// 31:05" over the note, for 30 s of the episode. Nothing is read aloud and no tone sounds (`StopCues` offers no link
    /// note). Only in play: a seek or a Skim past a note raises nothing. A friend's Margin waiting or sounding keeps the
    /// slot (one Next Margin is only counting down to does not, #7083), and Margins off for this listen raises nothing.
    func observeLinkNoteCrossing(previous: SessionSnapshot, current: SessionSnapshot) {
        guard current.status.isPlaybackActive, let itemId = current.itemId, itemId == selectedItem.id,
              previous.itemId == itemId,
              !SharedMarginOfferQueue.isPlayheadJump(previous: previous, current: current),
              playingImportedCommentary == nil, pendingImportedCommentary == nil, QuoteLinkNotes.mayShow(during: marginMoment),
              allowsAutomaticMargin(itemId: itemId) else { return }
        let notes = linkNotes(itemId: itemId)
        guard !notes.isEmpty,
              let note = QuoteLinkNotes.crossed(notes, previousMs: previous.currentMediaTimeMs, currentMs: current.currentMediaTimeMs),
              // Never over a friend's or an AI stop's card still up: it keeps the slot. A dismissed card, or another link
              // note's, gives way, so no note's card is lost (#6653 audit).
              QuoteLinkNotes.mayRaise(over: silentMarginLanding, playheadMs: current.currentMediaTimeMs ?? 0),
              let landing = QuoteLinkNotes.landing(note, itemId: itemId) else { return }
        silentMarginLanding = landing
    }

    /// Called by `startItem` once the item has started: a link that came in during a recording cues it at the guess.
    func applyHeldQuoteLinkCue(itemId: String) {
        // Only once the item really started: a start the offline or Terms gate blocked keeps the cue for the next one.
        guard hasActiveSession, snapshot.itemId == itemId, let atMs = quoteLink.takeCue(for: itemId) else { return }
        seekMedia(toMediaTimeMs: atMs)
    }
}
