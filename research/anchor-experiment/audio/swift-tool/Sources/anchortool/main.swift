import Foundation

struct Heard: Codable { var startMs: Int; var endMs: Int; var ms: [Int]; var words: [String] }
struct Request: Codable {
    var id: Int
    var op: String
    var quote: String?
    var text: String?
    var windows: [Heard]?
    var estimateMs: Int?
    var durationMs: Int?
    var sender: String?
    var listener: String?
    var times: [Int]?
}

func emit(_ object: [String: Any]) {
    FileHandle.standardOutput.write(try! JSONSerialization.data(withJSONObject: object) + Data([10]))
}

func decodeMP3(_ bytes: [UInt8]) throws -> [Float] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
    try Data(bytes).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["ffmpeg", "-v", "quiet", "-i", url.path, "-ac", "1", "-ar", "8000", "-f", "f32le", "-"]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

@Sendable func reader(_ path: String) -> LandmarkStreamPlacer.Fetch {
    { range in
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        return [UInt8](try handle.read(upToCount: range.count) ?? Data())
    }
}

func size(_ path: String) -> Int { (try! FileManager.default.attributesOfItem(atPath: path)[.size] as! NSNumber).intValue }

while let line = readLine() {
    let r = try! JSONDecoder().decode(Request.self, from: Data(line.utf8))
    switch r.op {
    case "quote":
        // QuoteLinkFinder's loop: add a window's words, ask again, stop at the first answer.
        var heard: [QuoteHeardMatch.Word] = []
        var answer: [String: Any] = ["id": r.id, "outcome": "notHeard", "used": r.windows!.count]
        for (index, window) in r.windows!.enumerated() {
            heard += zip(window.ms, window.words).map { QuoteHeardMatch.Word($1, startMs: $0) }
            let outcome = QuoteHeardMatch.find(quote: r.quote!, in: heard.sorted { $0.startMs < $1.startMs })
            if case .notHeard = outcome { continue }
            answer["used"] = index + 1
            switch outcome {
            case .found(let ms, let score): answer["outcome"] = "found"; answer["ms"] = ms; answer["score"] = score
            case .ambiguous(let all): answer["outcome"] = "ambiguous"; answer["all"] = all
            default: answer["outcome"] = "tooShort"
            }
            break
        }
        emit(answer)
    case "plan":
        let plan = QuoteSearchPlan(estimateMs: r.estimateMs!, durationMs: r.durationMs, network: .wifi)
        emit(["id": r.id, "windows": plan.windows.map { [$0.startMs, $0.lengthMs] }])
    case "firstpass":
        emit(["id": r.id, "starts": SpotCheckAligner.firstPassStarts(durationMs: r.durationMs!)])
    case "spot":
        let windows = r.windows!.map { w in
            SpotCheckWindow(startMs: w.startMs, endMs: w.endMs, timeline: TranscriptTimeline(
                segments: zip(w.ms, w.words).enumerated().map { i, pair in
                    MediaTimelineSegment(id: "\(i)", startMs: pair.0, endMs: i + 1 < w.ms.count ? max(pair.0 + 1, w.ms[i + 1]) : pair.0 + 300, text: pair.1)
                }, chapters: [], durationMs: r.durationMs))
        }
        let result = SpotCheckAligner.align(articleText: r.text!, windows: windows, durationMs: r.durationMs!)
        emit(["id": r.id, "next": result.nextWindowStarts, "anchored": result.alignment.anchoredWindows,
              "segments": (result.alignment.timeline?.segments ?? []).map { [$0.startChar!, $0.endChar!, $0.startMs, $0.endMs] }])
    case "land":
        let sender = r.sender!, listener = r.listener!
        var requests: [LandmarkPlacementRequest] = []
        for (i, t) in r.times!.enumerated() {
            guard let pair = await LandmarkClipRecorder.record(atMs: t, totalBytes: size(sender), fetch: reader(sender), decode: { try decodeMP3($0) }) else { continue }
            requests.append(LandmarkPlacementRequest(
                marginId: "\(i)", senderMediaTimeMs: t, clipStartMs: pair.clip.clipStartMs, clipEndMs: pair.clip.clipEndMs,
                hashes: LandmarkFingerprint.decode(pair.clip.hashes)!,
                after: pair.after.map { .init(clipStartMs: $0.clipStartMs, clipEndMs: $0.clipEndMs, hashes: LandmarkFingerprint.decode($0.hashes)!) }))
        }
        let report = await LandmarkStreamPlacer(totalBytes: size(listener), fetch: reader(listener), decode: { try decodeMP3($0) }).place(requests)
        emit(["id": r.id, "recorded": requests.count, "bytes": report.bytesFetched, "stop": report.stopReason ?? "",
              "placed": Dictionary(uniqueKeysWithValues: report.outcomes.map { ($0.key, $0.value.listenerMediaTimeMs ?? -1) }),
              "why": Dictionary(uniqueKeysWithValues: report.outcomes.compactMap { k, v -> (String, String)? in
                  if case .notPlaced(let why) = v { return (k, why) } else { return nil } })])
    default: fatalError(r.op)
    }
}
