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
/// (`EpisodeLinkedTextPage`), or whose transcript is a published one with no times (`text/plain`, as 80,000 Hours
/// publishes on Transistor), which is then lined up instead of any page. It reads up to three such pages with the app's readable-page extractor, transcribes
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
        /// The item's publisher transcript on its way: the run waits for it (#6883).
        var publisherTranscript: PublisherTranscriptHold
        /// A page's own published transcript, when it carries one (#6304): its words without the show notes and pulled
        /// quotes around them, which could line up with the wrong stretch of audio. Nil reads the page as before.
        var pageTranscriptText: @MainActor (URL) async -> String? = { _ in nil }
        /// A Debug build's stand-in for the recogniser (#6800): words heard elsewhere, for a simulator whose recogniser
        /// fails. Nil in every Release build and every ordinary launch.
        var wordsFixture: SpotCheckWordsFixture? = nil
    }

    /// Items asked to line up again while a run was going: their input changed under that run (#6800 audit).
    private static var rerunAfterRun = Set<String>()

    static func resume(itemId: String, services: Services) {
        guard !running.contains(itemId), !settled.contains(itemId) else { return }
        running.insert(itemId)
        Task {
            // The run starts after this main-actor turn, so a download or look-up scheduled in the same turn as the open
            // is seen; while one is on its way nothing is heard and no status says "lining up" (#6883).
            await services.publisherTranscript.wait(itemId)
            rerunAfterRun.remove(itemId) // the run below reads whatever changed while it waited
            services.report(PodcastTranscriptFollow.liningUpStatus) // a run is going from here until its outcome is reported
            let outcome = await run(itemId: itemId, services: services)
            running.remove(itemId)
            if outcome.isVerdict { settled.insert(itemId) }
            let asked = rerunAfterRun.remove(itemId) != nil
            // Every run that ends with its input changed starts the next itself: a status that says "lining up" (the
            // arrived-meanwhile one does, PodcastTranscriptFollow.state) is never left with no run behind it. An item
            // that settled meanwhile is not run again (`lineUpAgain` lifts the verdict for a new input).
            if PodcastTranscriptFollow.runsAgain(isVerdict: outcome.isVerdict, status: outcome.status, askedWhileRunning: asked) {
                services.report(outcome.status)
                settled.remove(itemId) // the verdict was on the old input
                resume(itemId: itemId, services: services)
                return
            }
            services.report(outcome.status)
        }
    }

    /// Lines the item up again, past a verdict from earlier in this launch: a published transcript with no times was just
    /// saved (`finishDiscoveredSourceTranscript`), so "no linked page" no longer holds; or the listener allowed Speech
    /// Recognition, came back to Wi-Fi or tapped Try again on the Transcript card (#6800). A run already going is left.
    static func lineUpAgain(itemId: String, services: Services) {
        settled.remove(itemId)
        // A run already going read the old input: it is run again once it ends, so the new input is lined up (#6800 audit:
        // an untimed transcript saved during a page run was left at "Lining up" with nothing running).
        if running.contains(itemId) { rerunAfterRun.insert(itemId) }
        resume(itemId: itemId, services: services)
    }

    struct Outcome {
        var status: String
        var isVerdict: Bool
    }

    private static func run(itemId: String, services: Services) async -> Outcome {
        let reader = StoreReader(services.store)
        guard let item = try? await reader.read({ try $0.loadItem(id: itemId) }) else {
            return Outcome(status: "skipped: not in the library", isVerdict: true)
        }
        // A published transcript with no times (80,000 Hours' `transcript.txt`) is the episode's own words in one block
        // that spans the whole episode, so nothing can follow it while it plays. It is lined up like a page, and wins
        // over every page: it is the publisher's transcript, with no show notes around it, and costs no page read.
        var publishedText: String?
        if item.transcriptId != nil {
            guard let untimed = (try? await reader.read({ try $0.untimedPublishedTranscriptText(itemId: itemId) })) ?? nil else {
                return Outcome(status: "skipped: has transcript", isVerdict: true)
            }
            publishedText = untimed
        }
        guard let media = item.media, media.sourceType == .remoteStream || media.sourceType == .nativeMediaFile,
              let audioAddress = media.url, let audioURL = URL(string: audioAddress) else {
            return Outcome(status: "skipped: not an episode", isVerdict: true)
        }
        let pages = publishedText == nil ? EpisodeLinkedTextPage.candidates(for: item) : [PublishedTranscript.verdictKey]
        guard !pages.isEmpty else { return Outcome(status: "skipped: no linked page", isVerdict: true) }
        // A launch before already found that none of these pages is the episode's text: hear nothing again.
        if NoMatchVerdicts.holds(itemId: itemId, pages: pages) {
            return Outcome(status: "skipped: no page lined up before", isVerdict: true)
        }
        // Never prompt for Speech Recognition from here: the listener allows it elsewhere, and the next open tries.
        guard SpeechRecognitionAccess.isAuthorized || services.wordsFixture != nil else { return Outcome(status: "waiting_for_speech_recognition", isVerdict: false) }
        if !audioURL.isFileURL, await !NetworkPath.isUnmetered() {
            return Outcome(status: "waiting_for_wifi", isVerdict: false)
        }
        // The player's Transcript card says the words are being lined up from here (#6800).
        services.report(PodcastTranscriptFollow.liningUpStatus)
        let durationMs: Int
        if let known = media.durationMs, known > 0 {
            durationMs = known
        } else if let seconds = try? await AVURLAsset(url: audioURL).load(.duration).seconds, seconds.isFinite, seconds > 0 {
            durationMs = Int(seconds * 1_000)
        } else {
            return Outcome(status: "failed: no duration", isVerdict: false)
        }

        // The pages first: a page that can't be read costs no transcription.
        var readTexts: [(page: URL, text: String)] = []
        if let publishedText { readTexts.append((PublishedTranscript.verdictKey, publishedText)) }
        for page in pages where publishedText == nil {
            if let transcript = await services.pageTranscriptText(page) {
                readTexts.append((page, transcript))
                continue
            }
            guard let handoff = try? await services.extractor.extract(url: page) else { continue }
            let text = handoff.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { readTexts.append((page, text)) }
        }
        // Sent to detached work below, so a constant, not the var the reads built.
        let texts = readTexts
        guard !texts.isEmpty else { return Outcome(status: "skipped: no page could be read", isVerdict: true) }

        var windows: [SpotCheckWindow] = []
        let windowCaches = WindowCaches(itemId: itemId)
        defer { windowCaches.removeTheOnesThisRunMade() }
        let transcriber = services.transcriber
        let wordsFixture = services.wordsFixture
        func collect(_ starts: [Int]) async throws -> [SpotCheckWindow] {
            try await SpotCheckAligner.collectWindows(
                starts: starts,
                durationMs: durationMs,
                stopsTheRun: { OfflineFailure.isConnectivity($0) },
                attempted: { windowCaches.willTranscribe(start: $0) }
            ) { start, lengthMs in
                // A look-up or download can start under a run already going (a restored episode asks its feed only once
                // it plays): nothing more is heard until it ends, and nothing at all if it brought the words (#6883).
                if services.publisherTranscript.isHeld(itemId) {
                    await services.publisherTranscript.wait(itemId)
                    if await arrivedMeanwhile(reader, itemId: itemId, publishedText: publishedText) != nil {
                        throw CancellationError()
                    }
                }
                if let wordsFixture { return wordsFixture.timeline(startMs: start, lengthMs: lengthMs, durationMs: durationMs) }
                return try await transcriber.transcribeSourceAudioWindow(
                    url: audioURL, itemId: itemId, anchorMediaTimeMs: start, durationMs: durationMs,
                    windowBeforeMs: 0, windowAfterMs: lengthMs, for: .sourceWindow
                )
            }
        }
        // A few windows first: when no page holds any of their words, the page isn't the episode's text, and the rest
        // of the first pass is never transcribed.
        let firstPassStarts = SpotCheckAligner.firstPassStarts(durationMs: durationMs)
        let probeStarts = SpotCheckAligner.probeStarts(from: firstPassStarts)
        do {
            windows = try await collect(probeStarts)
            let probe = windows
            let anyPageHeard = await Task.detached(priority: .utility) {
                texts.contains { SpotCheckAligner.align(articleText: $0.text, windows: probe, durationMs: durationMs).alignment.anchoredWindows > 0 }
            }.value
            guard anyPageHeard else {
                // Every window failed to transcribe (the simulator's recogniser, #6800): not a verdict on the text.
                // Only the error's domain and code (`SpotCheckAligner.failureName`), never its text.
                if let domainAndCode = SpotCheckAligner.recognitionFailure(in: probe) {
                    return Outcome(status: "\(PodcastTranscriptFollow.recognitionFailedPrefix)\(domainAndCode)", isVerdict: false)
                }
                let unheard = probe.filter { !$0.heardWords }.count
                return noMatch(
                    status: "no_match: no page holds the first \(probe.count) windows\(unheard > 0 ? "; \(unheard) heard nothing" : "")",
                    verdict: SpotCheckAligner.probeNoMatchVerdict(probe: probe), itemId: itemId, pages: pages
                )
            }
            let probed = Set(probeStarts)
            windows += try await collect(firstPassStarts.filter { !probed.contains($0) })
        } catch {
            if let arrived = await arrivedMeanwhile(reader, itemId: itemId, publishedText: publishedText) { return arrived }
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
            if let domainAndCode = SpotCheckAligner.recognitionFailure(in: firstPass) {
                return Outcome(status: "\(PodcastTranscriptFollow.recognitionFailedPrefix)\(domainAndCode)", isVerdict: false)
            }
            let statuses = ranked.map(\.1.alignment.status).joined(separator: "; ")
            let heard = firstPass.filter(\.heardWords).count
            let bestAnchored = ranked.map(\.1.alignment.anchoredWindows).max() ?? 0
            return noMatch(
                status: "no_match: \(statuses); \(heard) of \(firstPass.count) windows heard words",
                verdict: SpotCheckAligner.firstPassNoMatchVerdict(windows: firstPass, bestAnchoredWindows: bestAnchored),
                itemId: itemId, pages: pages
            )
        }

        // Realign where the pace between windows is off, a few passes at most.
        var result = chosen.result
        for _ in 0..<maximumRefinementPasses where !result.nextWindowStarts.isEmpty {
            do {
                windows += try await collect(result.nextWindowStarts)
            } catch {
                break // offline or cancelled: the first pass already lined up, so keep it
            }
            let current = windows
            let text = chosen.text
            let refined = await Task.detached(priority: .utility) {
                SpotCheckAligner.align(articleText: text, windows: current, durationMs: durationMs)
            }.value
            // New windows in an unread stretch (an aside, an ad) can drop the share found below the line; the pass
            // that lined up is kept then, never thrown away.
            guard refined.alignment.timeline != nil else { break }
            result = refined
            chosen.result = result
        }
        guard let timeline = result.alignment.timeline, !timeline.segments.isEmpty else {
            return Outcome(status: result.alignment.status, isVerdict: true)
        }

        if let arrived = await arrivedMeanwhile(reader, itemId: itemId, publishedText: publishedText) { return arrived }
        await services.attach(timeline, itemId)
        let source = publishedText == nil ? "" : "published transcript "
        return Outcome(status: "attached: \(source)\(result.alignment.status)", isVerdict: true)
    }

    /// A feed transcript or a full transcription that landed while a run was going; it wins. A published transcript lined
    /// up by the run is replaced only while it is still the untimed one the run read. Nil when nothing landed.
    private static func arrivedMeanwhile(_ reader: StoreReader, itemId: String, publishedText: String?) async -> Outcome? {
        guard let latest = try? await reader.read({ try $0.loadItem(id: itemId) }), latest.transcriptId != nil else { return nil }
        let stillUntimed = (try? await reader.read({ try $0.untimedPublishedTranscriptText(itemId: itemId) })) ?? nil
        if let publishedText, stillUntimed == publishedText { return nil }
        // An untimed published transcript that landed meanwhile is lined up by the next run, not settled.
        let untimedArrived = publishedText == nil && stillUntimed != nil
        return Outcome(status: PodcastTranscriptFollow.arrivedMeanwhileStatus, isVerdict: !untimedArrived)
    }

    /// No page lined up. That settles the item for this launch whatever the windows heard, so music or a failed read
    /// isn't transcribed again on every open; only a verdict no unheard window could have changed is kept for good.
    private static func noMatch(status: String, verdict: SpotCheckNoMatchVerdict, itemId: String, pages: [URL]) -> Outcome {
        switch verdict {
        case .acrossLaunches:
            NoMatchVerdicts.record(itemId: itemId, pages: pages)
            return Outcome(status: status, isVerdict: true)
        case .thisLaunch:
            return Outcome(status: "\(status); this launch only", isVerdict: true)
        }
    }

    /// The episode's own untimed published transcript, standing where a page would in a no-match verdict.
    enum PublishedTranscript {
        nonisolated static let verdictKey = URL(string: "spokenmargins-published-transcript:untimed")!
    }

    /// Items whose linked pages were heard and none lined up, kept across launches with the pages tried, so the same
    /// pages are never transcribed against the episode again. A new page link (the feed changed) tries again.
    enum NoMatchVerdicts {
        static let defaultsKey = "linkedPageTranscript.noMatchVerdicts"
        /// The most verdicts kept; past it one is dropped to make room (a dropped item is only heard again once).
        static let limit = 500

        static func signature(_ pages: [URL]) -> String { pages.map(\.absoluteString).joined(separator: "\n") }

        static func holds(itemId: String, pages: [URL], defaults: UserDefaults = .standard) -> Bool {
            let stored = defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
            return stored[itemId] == signature(pages)
        }

        static func record(itemId: String, pages: [URL], defaults: UserDefaults = .standard) {
            var stored = defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
            if stored.count >= limit, stored[itemId] == nil, let drop = stored.keys.sorted().first { stored[drop] = nil }
            stored[itemId] = signature(pages)
            defaults.set(stored, forKey: defaultsKey)
        }
    }

    /// The spot checks' audio is scratch, deleted once the map is made or abandoned. A window folder that was already
    /// there (a Margin's anchor evidence at the same moment) is left alone.
    @MainActor
    final class WindowCaches {
        private let directory: URL?
        private var made: [URL] = []

        init(itemId: String) {
            directory = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
                .map { SourceTranscriptionCaches.directory(for: .windows, itemId: itemId, cachesDirectory: $0) }
        }

        func willTranscribe(start: Int) {
            guard let folder = directory?.appending(path: "window-\(start)-v3", directoryHint: .isDirectory),
                  !FileManager.default.fileExists(atPath: folder.path) else { return }
            made.append(folder)
        }

        /// Deletes off the main thread: a window folder holds audio, and removing it is file work.
        func removeTheOnesThisRunMade() {
            let folders = made
            made = []
            guard !folders.isEmpty else { return }
            Task.detached(priority: .utility) {
                for folder in folders { try? FileManager.default.removeItem(at: folder) }
            }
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
