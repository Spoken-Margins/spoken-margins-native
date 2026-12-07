import AVFoundation
import Foundation
import PhononTTS

// welcome-render --models <phonon bundle dir> --text <welcome-piece.md> --wav <out.wav> --timings <out.json>
//                [--voice Alfie] [--sentence-pause 0.05] [--paragraph-pause 0.6] [--chapter-pause 1.4]
//
// Speaks each paragraph of the Markdown script with Phonon, joins them with silence, and writes one mono WAV plus
// the start of every chapter and paragraph in milliseconds. `# ` is the title and is not spoken; `## ` starts a
// chapter, whose heading is not spoken either. Sentences are spoken one at a time, so each keeps Phonon's own lead-in
// and tail (about 0.2 s): Phonon reads at about 200 words a minute, brisk for someone's first two minutes with the app.

struct Paragraph: Codable {
    let chapter: Int
    let startMs: Int
    let endMs: Int
    let text: String
}

struct Chapter: Codable {
    let title: String
    let startMs: Int
}

struct Timings: Codable {
    let voice: String
    let sampleRate: Int
    let durationMs: Int
    let chapters: [Chapter]
    let paragraphs: [Paragraph]
}

func argument(_ name: String, default fallback: String? = nil) -> String {
    let args = CommandLine.arguments
    if let index = args.firstIndex(of: name), index + 1 < args.count { return args[index + 1] }
    guard let fallback else {
        FileHandle.standardError.write(Data("missing \(name)\n".utf8))
        exit(2)
    }
    return fallback
}

let models = URL(fileURLWithPath: argument("--models"))
let script = try String(contentsOfFile: argument("--text"), encoding: .utf8)
let wavURL = URL(fileURLWithPath: argument("--wav"))
let timingsURL = URL(fileURLWithPath: argument("--timings"))
let voice = argument("--voice", default: "Alfie")
let sentencePause = Double(argument("--sentence-pause", default: "0.05"))!
let paragraphPause = Double(argument("--paragraph-pause", default: "0.6"))!
let chapterPause = Double(argument("--chapter-pause", default: "1.4"))!

var chapterTitles: [String] = []
var pending: [(chapter: Int, text: String)] = []
for line in script.components(separatedBy: .newlines) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("## ") {
        chapterTitles.append(String(trimmed.dropFirst(3)))
    } else if !trimmed.isEmpty, !trimmed.hasPrefix("# ") {
        guard !chapterTitles.isEmpty else { fatalError("text before the first chapter: \(trimmed)") }
        pending.append((chapterTitles.count - 1, trimmed))
    }
}

let rate = Int(Phonon.sampleRate)
let phonon = try await Phonon.load(models: models, language: .english)
try await phonon.setVoice(voice)

var samples: [Float] = []
var paragraphs: [Paragraph] = []
var chapterStarts: [Int: Int] = [:]
func ms(_ count: Int) -> Int { count * 1000 / rate }

for (index, item) in pending.enumerated() {
    if index > 0 {
        let pause = item.chapter != pending[index - 1].chapter ? chapterPause : paragraphPause
        samples += [Float](repeating: 0, count: Int(pause * Double(rate)))
    }
    if chapterStarts[item.chapter] == nil { chapterStarts[item.chapter] = ms(samples.count) }
    let start = samples.count
    let sentences = item.text.replacing(/([.!?])\s+/) { $0.output.1 + "\n" }.split(separator: "\n").map(String.init)
    for (number, sentence) in sentences.enumerated() {
        if number > 0 { samples += [Float](repeating: 0, count: Int(sentencePause * Double(rate))) }
        let spoken = try await phonon.synthesize(sentence)
        guard !spoken.isEmpty, spoken.allSatisfy({ $0.isFinite }) else { fatalError("bad audio for: \(sentence)") }
        samples += spoken
    }
    paragraphs.append(Paragraph(chapter: item.chapter, startMs: ms(start), endMs: ms(samples.count), text: item.text))
    FileHandle.standardError.write(Data("\(ms(samples.count)) ms  \(item.text.prefix(48))\n".utf8))
}
// A short tail so the last word is not clipped by the encoder.
samples += [Float](repeating: 0, count: rate / 2)

let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
buffer.frameLength = AVAudioFrameCount(samples.count)
samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
try? FileManager.default.removeItem(at: wavURL)
let file = try AVAudioFile(forWriting: wavURL, settings: format.settings)
try file.write(from: buffer)
// Top-level globals are never deinitialised, so without this the WAV header keeps a length of zero.
file.close()

let timings = Timings(
    voice: voice,
    sampleRate: rate,
    durationMs: ms(samples.count),
    chapters: chapterTitles.indices.map { index in
        guard let start = chapterStarts[index] else { fatalError("chapter \(chapterTitles[index]) has no text") }
        return Chapter(title: chapterTitles[index], startMs: start)
    },
    paragraphs: paragraphs
)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(timings).write(to: timingsURL)
