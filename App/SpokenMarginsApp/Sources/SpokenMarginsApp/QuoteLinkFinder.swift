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
    private var listening: Task<Void, Never>?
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
    }

    /// Play before the quote was found (Default taken 5): listening stops and the episode plays from the estimate.
    func playbackStarted(itemId: String?) {
        guard let card, card.itemId == itemId, card.state.finding == .finding else { return }
        listening?.cancel()
        listening = nil
        self.card?.state.finding = .aboutHere(atMs: card.estimateMs)
    }

    func markKept() { card?.state.isKept = true }

    /// ✕, Keep, or another link: the card goes; the episode stays.
    func dismiss() {
        listening?.cancel()
        listening = nil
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
        transcriber: any SourceTranscriptionClient, forwardOnly: Bool = false
    ) async -> Result {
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
