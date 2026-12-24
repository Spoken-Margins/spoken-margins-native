import Foundation
import SessionKit
import SessionKitFeeds
import SessionKitPersistence

/// Reads an episode's own web page for what its feed left out (#6304): a chapter list, and a published transcript.
///
/// The Cognitive Revolution's feed gives neither a transcript link nor chapter tags, while each episode page lists the
/// chapters and carries a full timed transcript. The page is read when the listener opens the episode, never in the
/// background (product rule, 2026-10-21): no cookies, a ten-second limit, and a download that stops at
/// `EpisodePageReader.maximumPageBytes`; a redirect is followed only to another https page. A page read is kept for
/// the launch; a failed read is not, so the next open tries again.
@MainActor
enum EpisodePageFetch {
    private static var read: [URL: EpisodePageExtras] = [:]
    private static var running: [URL: Task<EpisodePageExtras?, Never>] = [:]
    /// Pages kept this launch; older ones are dropped first.
    static let maximumKept = 64
    private static var order: [URL] = []

    static func extras(for url: URL) async -> EpisodePageExtras? {
        if let done = read[url] { return done }
        if let task = running[url] { return await task.value }
        let task = Task<EpisodePageExtras?, Never> { await fetch(url) }
        running[url] = task
        let result = await task.value
        running[url] = nil
        if let result {
            read[url] = result
            order.append(url)
            if order.count > maximumKept { read[order.removeFirst()] = nil }
        }
        return result
    }

    nonisolated private static func fetch(_ url: URL) async -> EpisodePageExtras? {
        guard let data = await download(url, accept: "text/html", type: "html",
                                        maximumBytes: EpisodePageReader.maximumPageBytes) else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        return await Task.detached(priority: .utility) {
            EpisodePageReader.read(html: html, itemId: "page", durationMs: nil)
        }.value
    }

    /// One https GET under the page read's limits, nil for any failure, another content type or a longer body.
    nonisolated static func download(_ url: URL, accept: String, type: String, maximumBytes: Int) async -> Data? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20 // the whole read, so a page sent a byte at a time ends too
        let session = URLSession(configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("SpokenMargins/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https",
                  (http.mimeType ?? type).lowercased().contains(type),
                  http.expectedContentLength <= Int64(maximumBytes) else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maximumBytes { return nil }
            }
            return data
        } catch {
            return nil
        }
    }
}

/// Follows a redirect only to another https page, so a page read never leaves https on the way.
private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme?.lowercased() == "https" ? request : nil
    }
}

private struct EpisodeState: Sendable {
    var summary: LibraryItemSummary
    var hasChapters: Bool
}

/// The podcast feeds already asked this launch for an episode's transcript, so one open does not ask twice.
@MainActor
enum SubstackTranscriptLookups {
    static var asked: Set<String> = []
}

extension Gate1AppModel {
    /// An episode of a Substack show added from its post, or followed through the publication's post feed, has no
    /// transcript link; the show's podcast feed has it (`SubstackPodcastTranscript`). Asked when the listener opens or
    /// plays the episode, never in the background. A failed read is asked again at the next open.
    func resumeSubstackFeedTranscript(itemId: String, store: SQLiteSessionStore) {
        // Not while the item's own feed transcript is still on its way.
        guard diagnostics["sourceTranscriptDiscovery:\(itemId)"]?.hasPrefix("scheduled") != true,
              SubstackTranscriptLookups.asked.insert(itemId).inserted else { return }
        publisherTranscriptHold.begin(itemId) // the line-up waits for what the feed has (#6883)
        Task { [weak self, hold = publisherTranscriptHold] in
            defer { hold.end(itemId) }
            guard let summary = try? await StoreReader(store).read({ try $0.loadItemSummary(id: itemId) }),
                  let lookup = SubstackPodcastTranscript.lookup(for: summary) else {
                SubstackTranscriptLookups.asked.remove(itemId) // nothing was sent; a later change may give a page
                return
            }
            guard let page = await EpisodePageFetch.download(
                lookup.page, accept: "text/html", type: "html", maximumBytes: EpisodePageReader.maximumPageBytes) else {
                SubstackTranscriptLookups.asked.remove(itemId)
                return
            }
            let feeds = await Task.detached(priority: .utility) {
                SubstackPodcastTranscript.feedURLs(pageHTML: String(decoding: page, as: UTF8.self), postId: lookup.postId)
            }.value
            var links: [SourceTranscriptLink] = []
            for feed in feeds where links.isEmpty {
                guard let data = await EpisodePageFetch.download(
                    feed, accept: "application/rss+xml", type: "xml",
                    maximumBytes: FeedParserLimits.defaultMaximumBytes) else {
                    SubstackTranscriptLookups.asked.remove(itemId)
                    continue
                }
                links = await Task.detached(priority: .utility) {
                    SubstackPodcastTranscript.transcriptLinks(feedData: data, postId: lookup.postId)
                }.value
            }
            guard let self else { return }
            self.hangTelemetry.labels.scoped("substackFeedTranscript") {
                self.diagnostics["substackFeedTranscript"] = "\(itemId): \(links.count) from the podcast feed"
                self.scheduleSourceTranscriptImportIfAvailable(links, itemId: itemId)
            }
        }
    }

    /// Opening an episode with no chapters reads its page's chapter list (#6304): an episode added before Following
    /// kept show-notes chapters, and shows that list chapters only on the page, get them this way.
    func resumeEpisodePageChapters(itemId: String, store: SQLiteSessionStore) {
        Task { [weak self] in
            let reader = StoreReader(store)
            let found = try? await reader.read { stored -> EpisodeState? in
                guard let summary = try stored.loadItemSummary(id: itemId) else { return nil }
                return EpisodeState(summary: summary, hasChapters: try stored.listeningMapId(itemId: itemId) != nil)
            }
            guard let state = found, !state.hasChapters,
                  let page = EpisodePageReader.pageToRead(for: state.summary, hasChapters: state.hasChapters) else { return }
            guard let chapters = await EpisodePageFetch.extras(for: page)?.chapters else {
                self?.diagnostics["episodePageChapters"] = "\(itemId): none on the page"
                return
            }
            guard let self, let engine = self.engine else { return }
            do {
                // Another source may have given chapters while the page was read; it wins.
                guard try await reader.read({ try $0.listeningMapId(itemId: itemId) }) == nil else { return }
                try await PublisherChaptersAttach.attach(chapters, itemId: itemId, engine: engine, model: self)
                self.diagnostics["episodePageChapters"] = "\(itemId): attached \(chapters.chapters.count)"
            } catch {
                self.diagnostics["episodePageChapters"] = "\(itemId): failed \(SafeErrorText.describe(error))"
            }
        }
    }
}
