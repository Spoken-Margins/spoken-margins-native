import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What one try at a Doc's Word export ended with (#2998).
public enum GoogleDocExportResult: Sendable {
    /// The export, saved at `fileURL` (a fresh file the caller owns), named `name`.
    case file(fileURL: URL, name: String)
    case needsSignIn
    case unavailable
    case tooLarge
    /// No answer: offline, timed out or cancelled. The caller keeps the link to try later, or shows its network banner.
    case failed(any Error)
}

/// Fetches a Doc's Word export the way the 2026-10-21 rule allows: once, on the listener's share or tap, straight to
/// Google, with no cookies, no cache and no credentials, never through our server (#2998).
///
/// Redirects are followed only to Google Docs and `*.googleusercontent.com` over `https`
/// (`GoogleDocExportOutcome.followsRedirect`); a refused hop ends the fetch and `GoogleDocExportOutcome.classify` reads it.
/// The body is written to disk as it streams and the download stops past `GoogleDocLink.maximumExportBytes`, with or
/// without a `Content-Length`. A refusal's body is never read.
///
/// Foundation-only: the share extension compiles this file by path, as the app links it through SessionKit.
public enum GoogleDocExportFetcher {
    /// - Parameters:
    ///   - link: the Doc.
    ///   - directory: where the export is written. It is created if missing.
    ///   - timeout: the longest the whole fetch may take (20 s in the app; the share card stops waiting sooner).
    public static func fetch(_ link: GoogleDocLink, into directory: URL, timeout: TimeInterval = 20) async -> GoogleDocExportResult {
        let delegate = Download(directory: directory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: link.exportURL)
        request.httpShouldHandleCookies = false
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(continuation: continuation, task: task)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let directory: URL
        private let lock = NSLock()
        private var continuation: CheckedContinuation<GoogleDocExportResult, Never>?
        private var redirectHosts: [String] = []
        private var lastURL: URL?
        private var decided: GoogleDocExportResult?
        private var fileName = GoogleDocExportOutcome.fallbackFileName
        private var fileURL: URL?
        private var handle: FileHandle?
        private var written = 0

        init(directory: URL) { self.directory = directory }

        func start(continuation: CheckedContinuation<GoogleDocExportResult, Never>, task: URLSessionDataTask) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
            task.resume()
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let url = request.url {
                lock.lock()
                redirectHosts.append(url.host ?? "")
                lastURL = url
                lock.unlock()
                if GoogleDocExportOutcome.followsRedirect(to: url) {
                    completionHandler(request)
                    return
                }
            }
            // Not followed: the 3xx itself arrives as the response, and the refused hop is the answer.
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                decide(.unavailable)
                completionHandler(.cancel)
                return
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String { headers[key] = value }
            }
            lock.lock()
            let hosts = redirectHosts
            let finalURL = lastURL ?? http.url
            lock.unlock()
            let outcome = GoogleDocExportOutcome.classify(
                status: http.statusCode, redirectHosts: hosts, finalURL: finalURL,
                contentType: http.mimeType, headers: headers)
            switch outcome {
            case .file(let name):
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let url = directory.appendingPathComponent("google-doc-\(UUID().uuidString).download")
                    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let handle = try FileHandle(forWritingTo: url)
                    lock.lock()
                    fileName = name
                    fileURL = url
                    self.handle = handle
                    lock.unlock()
                    completionHandler(.allow)
                } catch {
                    decide(.failed(error))
                    completionHandler(.cancel)
                }
            case .needsSignIn:
                decide(.needsSignIn)
                completionHandler(.cancel)
            case .unavailable:
                decide(.unavailable)
                completionHandler(.cancel)
            case .tooLarge:
                decide(.tooLarge)
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            written += data.count
            let over = written > GoogleDocLink.maximumExportBytes
            let handle = self.handle
            lock.unlock()
            if over {
                decide(.tooLarge)
                dataTask.cancel()
                return
            }
            do { try handle?.write(contentsOf: data) } catch {
                decide(.failed(error))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            lock.lock()
            try? handle?.close()
            handle = nil
            let decided = self.decided
            let fileURL = self.fileURL
            let name = fileName
            lock.unlock()
            let result: GoogleDocExportResult
            if let decided {
                result = decided
            } else if let error {
                result = .failed(error)
            } else if let fileURL {
                result = .file(fileURL: fileURL, name: name)
            } else {
                result = .unavailable
            }
            if case .file = result {} else if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
            finish(result)
        }

        private func decide(_ result: GoogleDocExportResult) {
            lock.lock()
            if decided == nil { decided = result }
            lock.unlock()
        }

        private func finish(_ result: GoogleDocExportResult) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(returning: result)
        }
    }
}
