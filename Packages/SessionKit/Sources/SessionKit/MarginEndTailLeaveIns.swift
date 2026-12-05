import Foundation

/// Tails the listener answered "Leave in" (#5593): kept in a side file beside the cut-short marks, never in the
/// database, so the previous build opens the store unchanged. A key names the Margin and the tail's own words, so a
/// tail whose words change (a Retry Transcription) is asked about again.
public final class MarginEndTailLeaveIns: @unchecked Sendable {
    public static let shared = MarginEndTailLeaveIns()

    private let lock = NSLock()
    private var fileURL: URL?
    private var keys: Set<String> = []

    public init(fileURL: URL? = nil) {
        if let fileURL { use(fileURL: fileURL) }
    }

    public static func standardFileURL(applicationSupport: URL) -> URL {
        applicationSupport.appending(path: "SpokenMargins", directoryHint: .isDirectory).appending(path: "margin-end-tail-leave-ins.json")
    }

    public static func key(sessionId: String, interjectionId: String, tailTokens: [String]) -> String {
        "\(sessionId)::\(interjectionId)|\(tailTokens.joined(separator: " "))"
    }

    public var isConfigured: Bool { lock.withLock { fileURL != nil } }

    /// Every key answered Leave in.
    public var all: Set<String> { lock.withLock { keys } }

    /// Points the store at its file and reads it, keeping any key set in memory. A missing or unreadable file means none.
    public func use(fileURL: URL) {
        lock.withLock {
            guard self.fileURL != fileURL else { return }
            self.fileURL = fileURL
            let stored = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            keys.formUnion(stored)
            save()
        }
    }

    public func leaveIn(sessionId: String, interjectionId: String, tailTokens: [String]) {
        lock.withLock {
            keys.insert(Self.key(sessionId: sessionId, interjectionId: interjectionId, tailTokens: tailTokens))
            save()
        }
    }

    // Callers hold the lock. A failed write keeps the answer for this launch.
    private func save() {
        guard let fileURL else { return }
        guard let data = try? JSONEncoder().encode(keys.sorted()) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
