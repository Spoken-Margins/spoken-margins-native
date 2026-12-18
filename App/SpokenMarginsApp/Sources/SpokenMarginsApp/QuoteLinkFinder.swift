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
    }

    var isFinding: Bool { card?.state.finding == .finding }
}

/// Listens for a quote link's first quote in the listener's own copy (#6376, `docs/quote-links.md` "How far to
/// listen"): 30-second windows from `QuoteSearchPlan`, transcribed on the phone with the same window transcription the
/// linked-page mapper uses (#5712), matched with `QuoteHeardMatch` after each window. Stops at the first place found,
/// when the plan runs out, or when cancelled. Only the first stop is listened for (Default taken 3).
@MainActor
enum QuoteLinkFinder {
    enum Result: Equatable {
        case found(startMs: Int)
        /// Not heard, said twice (Default taken 10), no reach (Low Data Mode), no Speech Recognition, or cancelled.
        case aboutHere
    }

    static func find(
        quote: String, audioURL: URL, itemId: String, durationMs: Int?, estimateMs: Int,
        transcriber: any SourceTranscriptionClient
    ) async -> Result {
        // A link tap never raises the Speech Recognition prompt (Design "Device conditions").
        guard SpeechRecognitionAccess.isAuthorized else { return .aboutHere }
        let network: QuoteSearchPlan.Network = audioURL.isFileURL ? .wifi : await QuoteLinkNetwork.current()
        let plan = QuoteSearchPlan(estimateMs: estimateMs, durationMs: durationMs, network: network)
        guard !plan.windows.isEmpty else { return .aboutHere }
        let caches = LinkedPageTranscriptMapper.WindowCaches(itemId: itemId)
        defer { caches.removeTheOnesThisRunMade() }
        var heard: [QuoteHeardMatch.Word] = []
        for window in plan.windows {
            guard !Task.isCancelled else { return .aboutHere }
            caches.willTranscribe(start: window.startMs)
            let timeline: TranscriptTimeline
            do {
                timeline = try await transcriber.transcribeSourceAudioWindow(
                    url: audioURL, itemId: itemId, anchorMediaTimeMs: window.startMs, durationMs: durationMs,
                    windowBeforeMs: 0, windowAfterMs: window.lengthMs, for: .sourceWindow)
            } catch {
                // Offline, or a window the transcriber can't read: stop, "about here".
                return .aboutHere
            }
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
