import Foundation
import SessionKit

/// The iPhone app's playback rules, for the Android player (core/player).
enum PlayerHandlers {
    struct Rules: Encodable {
        let mediaStepBackMs: Int, finishedPercent: Int, atEndPercent: Int
        /// The two-note chime before a friend's Margin, as a WAV file.
        let chimeWav: String
    }
    struct Sentence: Codable { let text: String; let offset: Int }
    struct Offset: Codable { let offset: Int }
    struct Pause: Codable { let pausedMs: Int }
    struct Step: Codable { let stepBackMs: Int }
    struct Sleep: Decodable {
        /// Set for a minutes timer.
        let remainingMs: Int?
        /// Set for End of Chapter: the chapter it was armed in, and every chapter's start in order.
        let chapter: Int?
        let chapterStartsMs: [Int]
        let positionMs: Int
    }
    struct Phase: Codable {
        /// "running", "warning", "fading" or "ended".
        let phase: String
        let volume: Double
    }

    /// Kotlin counts UTF-16 units; `MarginRejoin` counts Characters.
    static func sentenceStart(in text: String, utf16Offset: Int) -> Int {
        let clamped = max(0, min(utf16Offset, text.utf16.count))
        let index = String.Index(utf16Offset: clamped, in: text)
        // Never past the last character, as `MarginRejoin.preparedNarrationResume` reads it.
        let characters = min(text.distance(from: text.startIndex, to: index), max(0, text.count - 1))
        let start = MarginRejoin.textResumeOffset(pausedAt: characters, in: text)
        return text.index(text.startIndex, offsetBy: start).utf16Offset(in: text)
    }

    static func sleepPhase(_ input: Sleep, now: Date = Date()) -> Phase {
        let chapters = input.chapterStartsMs.enumerated().map { index, start in
            MediaTimelineChapter(id: String(index), title: "", startMs: start, transcriptSegmentId: "")
        }
        let state: SleepTimerState
        if let remaining = input.remainingMs {
            state = .armed(mode: .minutes15, deadline: now.addingTimeInterval(Double(remaining) / 1_000), chapterId: nil)
        } else {
            state = .armed(mode: .endOfChapter, deadline: nil, chapterId: input.chapter.map(String.init))
        }
        switch SleepTimerPolicy.phase(state: state, now: now, currentMediaTimeMs: input.positionMs, chapters: chapters) {
        case .inactive, .running: return Phase(phase: "running", volume: 1)
        case .warning: return Phase(phase: "warning", volume: 1)
        case .fading(let factor): return Phase(phase: "fading", volume: factor)
        case .ended: return Phase(phase: "ended", volume: 1)
        }
    }

    static let table: [String: CoreHandler] = [
        "player.rules": method { (_: Nothing) in
            Rules(mediaStepBackMs: MarginRejoin.mediaStepBackMs, finishedPercent: ItemFinishedRule.listenedPercent,
                  atEndPercent: ItemFinishedRule.atEndPercent, chimeWav: SharedMarginCue.doubleChimeWAVData().base64EncodedString())
        },
        "player.sentenceStart": method { (input: Sentence) in
            Offset(offset: sentenceStart(in: input.text, utf16Offset: input.offset))
        },
        "player.interruptionStepBack": method { (input: Pause) in
            Step(stepBackMs: InterruptionRewind.rewindMs(pausedForSeconds: Double(input.pausedMs) / 1_000))
        },
        "player.sleepPhase": method { (input: Sleep) in sleepPhase(input) },
    ]
}
