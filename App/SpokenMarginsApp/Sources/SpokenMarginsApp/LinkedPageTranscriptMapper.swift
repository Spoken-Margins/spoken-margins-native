import AVFoundation
import Foundation
import Network
import SessionKit
import SessionKitAudio
import SessionKitFeeds
import SessionKitPersistence

/// Gives a podcast episode the words of the page it links, lined up with its audio (#5712): the article a narration
/// reads (ForeCast's "[Article]" episodes) or a post that holds the episode's text (a Substack voiceover).
///
/// It runs when the listener opens an episode that has no transcript yet and links a page that could hold its words
/// (`EpisodeLinkedTextPage`). It reads up to three such pages with the app's readable-page extractor, transcribes
/// 30-second windows of the episode on the device (`SpotCheckAligner.firstPassStarts`, then more where the pace is
/// off), and keeps the page whose sentences line up. The result is saved as the item's transcript, so the Timeline,
/// Skim and the Listening Map read the page's real sentences. When no page lines up, nothing changes.
///
/// A whole transcription of a two-hour narration is never made: 30 seconds every four minutes, plus refinements,
/// at most `SpotCheckAligner.maximumWindows` windows (owner, 2026-12-02: "could we just spot check and realign
/// instead of doing everything?"). A streamed episode is read only on Wi-Fi, as the publisher audio download is.
@MainActor
enum LinkedPageTranscriptMapper {
    private static var running = Set<String>()
    /// Items that got a verdict in this launch (no page lined up, or nothing to try), so opening them again doesn't
    /// read the pages again. A failure that isn't a verdict (offline, cellular, Speech Recognition not allowed yet)
    /// isn't recorded, and the next open tries again.
    private static var settled = Set<String>()
    /// The most refinement passes after the first.
    static let maximumRefinementPasses = 3

    struct Services {
        var store: SQLiteSessionStore
        var transcriber: any SourceTranscriptionClient
        var extractor: any ReadablePageExtracting
        /// Saves the timeline as the item's transcript, on the main actor.
        var attach: @MainActor (TranscriptTimeline, String) async -> Void
        var report: @MainActor (String) -> Void
    }

    static func resume(itemId: String, services: Services) {
        guard !running.contains(itemId), !settled.contains(itemId) else { return }
        running.insert(itemId)
        Task {
            let outcome = await run(itemId: itemId, services: services)
            running.remove(itemId)
            if outcome.isVerdict { settled.insert(itemId) }
            services.report(outcome.status)
        }
    }

    struct Outcome {
        var status: String
        var isVerdict: Bool
    }

    private static func run(itemId: String, services: Services) async -> Outcome {
        let reader = StoreReader(services.store)
        guard let item = try? await reader.read({ try $0.loadItem(id: itemId) }) else {
            return Outcome(status: "skipped: no item", isVerdict: true)
        }
        guard item.transcriptId == nil else { return Outcome(status: "skipped: has transcript", isVerdict: true) }
        guard let media = item.media, media.sourceType == .remoteStream || media.sourceType == .nativeMediaFile,
              let audioAddress = media.url, let audioURL = URL(string: audioAddress) else {
            return Outcome(status: "skipped: not an episode", isVerdict: true)
        }
        let pages = EpisodeLinkedTextPage.candidates(for: item)
        guard !pages.isEmpty else { return Outcome(status: "skipped: no linked page", isVerdict: true) }
        // Never prompt for Speech Recognition from here: the listener allows it elsewhere, and the next open tries.
        guard SpeechRecognitionAccess.isAuthorized else { return Outcome(status: "waiting_for_speech_recognition", isVerdict: false) }
        if !audioURL.isFileURL, await !NetworkPath.isUnmetered() {
            return Outcome(status: "waiting_for_wifi", isVerdict: false)
        }
        let durationMs: Int
        if let known = media.durationMs, known > 0 {
            durationMs = known
        } else if let seconds = try? await AVURLAsset(url: audioURL).load(.duration).seconds, seconds.isFinite, seconds > 0 {
            durationMs = Int(seconds * 1_000)
        } else {
            return Outcome(status: "failed: no duration", isVerdict: false)
        }

        // The pages first: a page that can't be read costs no transcription.
        var texts: [(page: URL, text: String)] = []
        for page in pages {
            guard let handoff = try? await services.extractor.extract(url: page) else { continue }
            let text = handoff.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { texts.append((page, text)) }
        }
        guard !texts.isEmpty else { return Outcome(status: "skipped: no page could be read", isVerdict: true) }

        var windows: [SpotCheckWindow] = []
        defer { removeWindowCaches(itemId: itemId, starts: windows.map(\.startMs)) }
        do {
            windows = try await transcribe(
                starts: SpotCheckAligner.firstPassStarts(durationMs: durationMs),
                audioURL: audioURL, itemId: itemId, durationMs: durationMs, transcriber: services.transcriber
            )
        } catch {
            if OfflineFailure.isConnectivity(error) { return Outcome(status: "waiting_for_network", isVerdict: false) }
            return Outcome(status: "failed: \(SafeErrorText.describe(error))", isVerdict: false)
        }

        // The page whose text the most windows were found in. Aligning is pure work on long text: off the main actor.
        let firstPass = windows
        let ranked = await Task.detached(priority: .utility) {
            texts.map { page in (page, SpotCheckAligner.align(articleText: page.text, windows: firstPass, durationMs: durationMs)) }
        }.value
        let best = ranked.compactMap { entry -> (text: String, result: SpotCheckAligner.Result, anchored: Int)? in
            guard case .aligned(_, let anchored, _) = entry.1.alignment else { return nil }
            return (entry.0.text, entry.1, anchored)
        }.max { $0.anchored < $1.anchored }
        guard var chosen = best else {
            let statuses = ranked.map(\.1.alignment.status).joined(separator: "; ")
            return Outcome(status: "no_match: \(statuses)", isVerdict: true)
        }

        // Realign where the pace between windows is off, a few passes at most.
        var result = chosen.result
        for _ in 0..<maximumRefinementPasses where !result.nextWindowStarts.isEmpty {
            do {
                windows += try await transcribe(
                    starts: result.nextWindowStarts,
                    audioURL: audioURL, itemId: itemId, durationMs: durationMs, transcriber: services.transcriber
                )
            } catch {
                break // the first pass already lined up; keep it rather than lose it to one failed window
            }
            let current = windows
            let text = chosen.text
            result = await Task.detached(priority: .utility) {
                SpotCheckAligner.align(articleText: text, windows: current, durationMs: durationMs)
            }.value
            chosen.result = result
        }
        guard let timeline = result.alignment.timeline, !timeline.segments.isEmpty else {
            return Outcome(status: result.alignment.status, isVerdict: true)
        }

        // A feed transcript or a full transcription may have landed meanwhile; it wins.
        if let latest = try? await reader.read({ try $0.loadItem(id: itemId) }), latest.transcriptId != nil {
            return Outcome(status: "skipped: transcript arrived meanwhile", isVerdict: true)
        }
        await services.attach(timeline, itemId)
        return Outcome(status: "attached: \(result.alignment.status)", isVerdict: true)
    }

    private nonisolated static func transcribe(
        starts: [Int],
        audioURL: URL,
        itemId: String,
        durationMs: Int,
        transcriber: any SourceTranscriptionClient
    ) async throws -> [SpotCheckWindow] {
        var windows: [SpotCheckWindow] = []
        for start in starts {
            try Task.checkCancellation()
            let end = min(durationMs, start + SpotCheckAligner.windowLengthMs)
            let timeline = try await transcriber.transcribeSourceAudioWindow(
                url: audioURL,
                itemId: itemId,
                anchorMediaTimeMs: start,
                durationMs: durationMs,
                windowBeforeMs: 0,
                windowAfterMs: end - start,
                for: .sourceWindow
            )
            windows.append(SpotCheckWindow(startMs: start, endMs: end, timeline: timeline))
        }
        return windows
    }

    /// The spot checks' audio is scratch: each window's folder goes once the map is made or abandoned. Other windows
    /// of the same item (a Margin's anchor evidence) are left alone.
    private static func removeWindowCaches(itemId: String, starts: [Int]) {
        guard let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) else { return }
        let directory = SourceTranscriptionCaches.directory(for: .windows, itemId: itemId, cachesDirectory: caches)
        for start in starts {
            try? FileManager.default.removeItem(at: directory.appending(path: "window-\(start)-v3", directoryHint: .isDirectory))
        }
    }
}

/// Whether the phone is on a network that isn't cellular, a personal hotspot or Low Data Mode, read once.
enum NetworkPath {
    static func isUnmetered() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let once = OnceFlag()
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && !path.isExpensive && !path.isConstrained)
            }
            monitor.start(queue: DispatchQueue(label: "linked-page-transcript.network-path"))
        }
    }

    private final class OnceFlag: @unchecked Sendable {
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
