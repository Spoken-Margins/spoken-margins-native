import Combine
import Foundation
import Network
import SessionKit

/// A quote link's card on the player (#6376, Design "Screens"): which link, which item, and what the card says. Its own
/// object, not more `@Published` on `Gate1AppModel`, so the card redraws without the whole model. The words and the
/// rules are `QuoteLinkCardState` in SessionKit.
@MainActor
final class QuoteLinkArrival: ObservableObject {
    struct Card: Equatable {
        let link: QuoteLink
        let itemId: String
        /// Where the episode was cued before any listening: a transcript's place, else `at`, else 0.
        let estimateMs: Int
        var state: QuoteLinkCardState
    }

    @Published private(set) var card: Card?
    /// The stretch being listened to while the card says "Finding these words…": a soft band on the bar (#6505).
    @Published private(set) var hearing: Hearing?
    /// One tap on a "Link note" button or the card's "More" line: the player opens its Margins tab at the note (#6505).
    /// One value, so a tab already on screen gets the note with the tap and never an older one (#7101).
    struct LinkNotesRequest: Equatable {
        let number: Int
        /// The note asked for; nil for "More" on a link with no other note.
        let note: QuoteLinkNotes.Requested?
    }

    /// Never set back to nil: the player opens Margins on every value.
    @Published private(set) var linkNotesRequest: LinkNotesRequest?
    /// The last request the Margins tab answered, so a tab opened later scrolls once and a redraw never again.
    private(set) var linkNotesRequestsHandled = 0
    private var listening: Task<Void, Never>?

    struct Hearing: Equatable {
        let itemId: String
        let window: QuoteSearchPlan.Window
    }

    /// For views that draw the card's notes without observing this object (`onReceive`).
    var cardUpdates: Published<Card?>.Publisher { $card }
    var hearingUpdates: Published<Hearing?>.Publisher { $hearing }
    var linkNotesRequestUpdates: Published<LinkNotesRequest?>.Publisher { $linkNotesRequest }

    /// The card's link notes for `itemId` before Keep (`QuoteLinkNotes.arriving`): none for another item or no card.
    static func notes(_ card: Card?, itemId: String) -> [QuoteLinkNotes.Note] {
        guard let card, card.itemId == itemId else { return [] }
        return QuoteLinkNotes.arriving(
            link: card.link, finding: card.state.finding, estimateMs: card.estimateMs, isKept: card.state.isKept)
    }

    /// The Margins tab opens at `note`, or without one at the first link note.
    func showLinkNotes(_ note: QuoteLinkNotes.Requested? = nil) {
        linkNotesRequest = LinkNotesRequest(number: (linkNotesRequest?.number ?? 0) &+ 1, note: note)
    }

    /// Whether the Margins tab still owes request `number` its scroll; true once per request.
    func takeLinkNotesRequest(_ number: Int) -> Bool {
        guard linkNotesRequestsHandled != number else { return false }
        linkNotesRequestsHandled = number
        return true
    }

    /// The listener left the tab or changed what it lists: an unanswered request is forgotten.
    func dropLinkNotesRequest() {
        linkNotesRequestsHandled = linkNotesRequest?.number ?? 0
    }

    /// The finder is listening to `window` of `itemId` (nil: between windows, or done).
    func nowHearing(_ window: QuoteSearchPlan.Window?, itemId: String) {
        guard isFinding, card?.itemId == itemId else { return hearingStopped() }
        let next = window.map { Hearing(itemId: itemId, window: $0) }
        if hearing != next { hearing = next }
    }

    private func hearingStopped() {
        if hearing != nil { hearing = nil }
    }
    /// The newest tapped link's number. Each tap opens its episode on its own task and those finish in any order, so an
    /// arrival shows its card, cues the player and settles only while it is still the newest.
    private var arrival = 0

    /// A link was tapped: the last link's card goes, its listening stops, and the returned number is this link's.
    func beginArrival() -> Int {
        dismiss()
        arrival &+= 1
        return arrival
    }

    func isNewest(_ arrival: Int) -> Bool { arrival == self.arrival }

    func show(_ card: Card) {
        listening?.cancel()
        listening = nil
        hearingStopped()
        self.card = card
    }

    /// Starts `work` as the card's listening; a new card, ✕ or Keep cancels it.
    func listen(_ work: Task<Void, Never>) {
        listening?.cancel()
        listening = work
    }

    func settle(itemId: String, _ finding: QuoteLinkCardState.Finding) {
        guard card?.itemId == itemId else { return }
        card?.state.finding = finding
        listening = nil
        hearingStopped()
    }

    /// Play before the quote was found (Default taken 5): listening stops and the episode plays from the estimate.
    func playbackStarted(itemId: String?) {
        guard let card, card.itemId == itemId, card.state.finding == .finding else { return }
        listening?.cancel()
        listening = nil
        hearingStopped()
        self.card?.state.finding = .aboutHere(atMs: card.estimateMs)
    }

    func markKept() { card?.state.isKept = true }

    /// ✕, Keep, or another link: the card goes; the episode stays.
    func dismiss() {
        listening?.cancel()
        listening = nil
        hearingStopped()
        card = nil
        pendingCue = nil
    }

    /// A link that came in during a recording (Design addendum, point 2): where its episode is cued the next time the
    /// listener starts it, whatever place it had before. Cleared by ✕, the next link, or once used.
    private(set) var pendingCue: (itemId: String, atMs: Int)?

    func holdCue(itemId: String, atMs: Int) { pendingCue = (itemId, atMs) }

    /// The held cue for `itemId`, taken once.
    func takeCue(for itemId: String) -> Int? {
        guard let cue = pendingCue, cue.itemId == itemId, card?.itemId == itemId else { return nil }
        pendingCue = nil
        return cue.atMs
    }

    var isFinding: Bool { card?.state.finding == .finding }
}

/// Listens for a quote link's first quote in the listener's own copy (#6376, `docs/quote-links.md` "How far to
/// listen"): 30-second windows from `QuoteSearchPlan`, transcribed on the phone with the same window transcription the
/// linked-page mapper uses (#5712), matched with `QuoteHeardMatch` after each window. Stops at the first place found,
/// when the plan runs out, or when cancelled. Only the first stop is listened for (Default taken 3). An ad-shifted
/// podcast taster listens the same way, forward only (#6608).
@MainActor
enum QuoteLinkFinder {
    enum Result: Equatable {
        case found(startMs: Int)
        /// Not heard, said twice (Default taken 10), no reach (Low Data Mode), no Speech Recognition, or cancelled.
        case aboutHere
    }

    static let errorsInARowToGiveUp = 2

    static func find(
        quote: String, audioURL: URL, itemId: String, durationMs: Int?, estimateMs: Int,
        transcriber: any SourceTranscriptionClient, forwardOnly: Bool = false,
        hearing: @MainActor (QuoteSearchPlan.Window?) -> Void = { _ in }
    ) async -> Result {
        // The band goes whenever the listening ends, found or not (#6505).
        defer { hearing(nil) }
        // A link or taster tap never raises the Speech Recognition prompt (Design "Device conditions").
        guard SpeechRecognitionAccess.isAuthorized else { return .aboutHere }
        let network: QuoteSearchPlan.Network = audioURL.isFileURL ? .wifi : await QuoteLinkNetwork.current()
        let plan = QuoteSearchPlan(estimateMs: estimateMs, durationMs: durationMs, network: network, forwardOnly: forwardOnly)
        guard !plan.windows.isEmpty else { return .aboutHere }
        let caches = LinkedPageTranscriptMapper.WindowCaches(itemId: itemId)
        defer { caches.removeTheOnesThisRunMade() }
        var heard: [QuoteHeardMatch.Word] = []
        var errorsInARow = 0
        for window in plan.windows {
            guard !Task.isCancelled else { return .aboutHere }
            caches.willTranscribe(start: window.startMs)
            hearing(window) // the band on the bar covers the stretch being heard (#6505)
            let timeline: TranscriptTimeline
            do {
                timeline = try await transcriber.transcribeSourceAudioWindow(
                    url: audioURL, itemId: itemId, anchorMediaTimeMs: window.startMs, durationMs: durationMs,
                    windowBeforeMs: 0, windowAfterMs: window.lengthMs, for: .sourceWindow)
            } catch {
                // A window the transcriber can't read (music or an ad break comes back `source_audio_chunk_empty`) is
                // skipped; two in a row is offline or a copy it can't read at all: stop, "about here".
                errorsInARow += 1
                if errorsInARow >= Self.errorsInARowToGiveUp || Task.isCancelled { return .aboutHere }
                continue
            }
            errorsInARow = 0
            guard !Task.isCancelled else { return .aboutHere }
            heard += QuoteHeardMatch.words(of: timeline) // absolute times: the window's offset is in the timeline
            let words = heard
            // Windows go after, before, after…: the matcher reads the words in time order. Off the main actor.
            let outcome = await Task.detached(priority: .userInitiated) {
                QuoteHeardMatch.find(quote: quote, in: words.sorted { $0.startMs < $1.startMs })
            }.value
            switch outcome {
            case .found(let startMs, _): return .found(startMs: startMs)
            case .ambiguous, .tooShort: return .aboutHere
            case .notHeard: continue
            }
        }
        return .aboutHere
    }
}

/// The network a quote link listens on, read once: Low Data Mode or no network is `constrained` (no listening),
/// cellular or a hotspot is `cellular`, anything else `wifi`.
enum QuoteLinkNetwork {
    static func current() async -> QuoteSearchPlan.Network {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let once = Once()
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                // One read: the handler holds the monitor, so clear it as well as cancelling, or the pair never goes.
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                let network: QuoteSearchPlan.Network
                if path.status != .satisfied || path.isConstrained {
                    network = .constrained
                } else if path.isExpensive {
                    network = .cellular
                } else {
                    network = .wifi
                }
                continuation.resume(returning: network)
            }
            monitor.start(queue: DispatchQueue(label: "quote-link.network-path"))
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.withLock {
                defer { claimed = true }
                return !claimed
            }
        }
    }
}
