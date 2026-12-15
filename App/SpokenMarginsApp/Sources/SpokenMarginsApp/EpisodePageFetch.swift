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
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https",
                  (http.mimeType ?? "text/html").lowercased().contains("html"),
                  http.expectedContentLength <= Int64(EpisodePageReader.maximumPageBytes) else { return nil }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > EpisodePageReader.maximumPageBytes { return nil }
            }
            let html = String(decoding: data, as: UTF8.self)
            return await Task.detached(priority: .utility) {
                EpisodePageReader.read(html: html, itemId: "page", durationMs: nil)
            }.value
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

extension Gate1AppModel {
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
