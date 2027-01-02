import Foundation
import FoundationNetworking
// Real downloads; the bytes arrive once the whole body has, not as it streams.
extension URLSession {
    public struct AsyncBytes: AsyncSequence, Sendable {
        public typealias Element = UInt8
        let data: Data; public let task: URLSessionDataTask
        public struct AsyncIterator: AsyncIteratorProtocol { var i: Data.Iterator; public mutating func next() async throws -> UInt8? { i.next() } }
        public func makeAsyncIterator() -> AsyncIterator { .init(i: data.makeIterator()) }
    }
    public func bytes(for r: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (AsyncBytes, URLResponse) {
        let box = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let t = dataTask(with: r) { d, p, e in if let d, let p { c.resume(returning: (AsyncBytes(data: d, task: box.task!), p)) } else { c.resume(throwing: e ?? URLError(.unknown)) } }
                box.task = t; t.resume()
            }
        } onCancel: { box.task?.cancel() }
    }
    public func bytes(from u: URL, delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (AsyncBytes, URLResponse) { try await bytes(for: URLRequest(url: u), delegate: delegate) }
}
private final class TaskBox: @unchecked Sendable { var task: URLSessionDataTask? }
/// One folder a process for each app group.
private let groups = FileManager.default.temporaryDirectory.appendingPathComponent("AppGroups-\(ProcessInfo.processInfo.processIdentifier)")
extension FileManager { public func containerURL(forSecurityApplicationGroupIdentifier i: String) -> URL? { let u = groups.appendingPathComponent(i); try? createDirectory(at: u, withIntermediateDirectories: true); return u }; public func startDownloadingUbiquitousItem(at: URL) throws { throw CocoaError(.featureUnsupported) }; public func url(forUbiquityContainerIdentifier: String?) -> URL? { nil }; public func isUbiquitousItem(at: URL) -> Bool { false } }
public let NSURLSessionDownloadTaskResumeData = "NSURLSessionDownloadTaskResumeData", NSURLErrorFailingURLErrorKey = "NSErrorFailingURLKey"
// Settings Linux's loader has no use for.
extension URLRequest { public var allowsExpensiveNetworkAccess: Bool { get { true } set {} }; public var allowsConstrainedNetworkAccess: Bool { get { true } set {} } }
extension URLSessionConfiguration { public static func standInBackground(withIdentifier: String) -> URLSessionConfiguration { .default }; public var allowsExpensiveNetworkAccess: Bool { get { true } set {} }; public var allowsConstrainedNetworkAccess: Bool { get { true } set {} }; public var sessionSendsLaunchEvents: Bool { get { true } set {} }; public var waitsForConnectivity: Bool { get { false } set {} } }
extension URLSession { public var allTasks: [URLSessionTask] { get async { await withCheckedContinuation { c in getAllTasks { c.resume(returning: $0) } } } } }
