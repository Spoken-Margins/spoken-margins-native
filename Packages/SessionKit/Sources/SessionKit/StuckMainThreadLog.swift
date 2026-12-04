import Foundation

/// A main thread that stopped answering and had not answered yet, with the frames it was in (#5611).
///
/// On Build 39 the owner's app froze on Share and was killed by the watchdog 27 s later. The hang probe reports a hang
/// only when it ends, so his Diagnostics held nothing after the tap, and MetricKit's crash report named no app frame
/// above `main`. A stall that passes the probe's stuck marks is written here from the probe's own thread, with the
/// main thread's frames, and the next launch (or the next return to the front) moves it into the event log as one
/// `main.stuck` record per report, so a freeze that ends in a kill still says where the main thread was.
///
/// It holds a wait in milliseconds, a fixed operation label, and frame names: a system library's exported symbol, or
/// the app's own image with an offset to look up in the build's symbols. No titles, text or ids.
public struct StuckMainThreadReport: Codable, Equatable, Sendable {
    public let waitedMs: Int
    public let operation: String
    public let report: Int
    public let frames: [String]
    /// The screen and playback status when the stall began, as `main.hang` gives them.
    public let context: [String: String]

    public init(waitedMs: Int, operation: String, report: Int, frames: [String], context: [String: String] = [:]) {
        self.waitedMs = waitedMs
        self.operation = operation
        self.report = report
        self.frames = frames
        self.context = context
    }

    /// The `main.stuck` record's fields. Frames are innermost first, joined by ` | `. Past `maxFramesField` characters
    /// the middle goes, not the end: the innermost frames say what the main thread is stuck in, and the outermost ones
    /// hold the app's own frames that led there, which a deep SwiftUI or UIKit stack would otherwise push out.
    public var fields: [String: String] {
        var fields = context
        fields["waitedMs"] = String(waitedMs)
        fields["operation"] = operation.isEmpty ? "none" : operation
        fields["report"] = String(report)
        fields["frames"] = Self.framesField(frames)
        fields["frameCount"] = String(frames.count)
        return fields
    }

    static func framesField(_ frames: [String]) -> String {
        guard !frames.isEmpty else { return "none" }
        let separator = " | "
        let whole = frames.joined(separator: separator)
        if whole.count <= maxFramesField { return whole }
        let gap = "\(separator)…\(separator)"
        let half = (maxFramesField - gap.count) / 2
        func fitting(_ list: [String]) -> [String] {
            var kept: [String] = []
            var length = 0
            for frame in list {
                let added = frame.count + (kept.isEmpty ? 0 : separator.count)
                if length + added > half { break }
                kept.append(frame)
                length += added
            }
            return kept
        }
        let inner = fitting(frames)
        let outer = fitting(Array(frames.dropFirst(inner.count).reversed())).reversed()
        return inner.joined(separator: separator) + gap + outer.joined(separator: separator)
    }

    public static let maxFramesField = 3_000
}

/// Where stuck reports wait between the probe's thread and the event log. Safe from any thread: each call reads and
/// writes the file under one lock, and nothing here touches the main thread, which may be the one stuck.
public final class StuckMainThreadLog: @unchecked Sendable {
    /// One stall gives at most `MainThreadHangProbe.stuckReportsAfterMs.count` reports; a few stalls between launches
    /// are kept, the newest last.
    public static let maxReports = 6

    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Adds `report`, dropping the oldest past `maxReports`.
    public func append(_ report: StuckMainThreadReport) {
        lock.lock()
        defer { lock.unlock() }
        var reports = read()
        reports.append(report)
        if reports.count > Self.maxReports { reports.removeFirst(reports.count - Self.maxReports) }
        guard let data = try? JSONEncoder().encode(reports) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Every waiting report, oldest first, and the file emptied. Unreadable contents are dropped.
    public func takeAll() -> [StuckMainThreadReport] {
        lock.lock()
        defer { lock.unlock() }
        let reports = read()
        try? FileManager.default.removeItem(at: fileURL)
        return reports
    }

    private func read() -> [StuckMainThreadReport] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([StuckMainThreadReport].self, from: data)) ?? []
    }
}
