import Foundation
import SessionKit

/// The iPhone's rules for a recording in progress: is audio really arriving (#937), has "stop margin" been said
/// (#3940), is there anything to keep, and the sounds that say what happened. One recording at a time.
enum MarginCaptureHandlers {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var supervisor = MarginCaptureSupervisor(beganAtMs: 0)
        var phrase = MarginEndPhraseDecider()
    }
    private static let state = State()

    struct At: Decodable { let nowMs: Int }
    struct Observe: Decodable { let nowMs: Int; let running: Bool; let capturedMs: Int }
    struct Observed: Encodable {
        /// starting, capturing or notCapturing.
        let health: String
        let restart: Bool
    }
    struct Verdict: Decodable { let nowMs: Int; let capturedMs: Int; let running: Bool; let interrupted: Bool }
    struct PhraseStart: Decodable {
        let switchedOn: Bool
        let speechAvailable: Bool
        let languageCode: String
        let thermalSerious: Bool
    }
    struct Hear: Decodable {
        let words: [MarginHandlers.Word]
        let isFinal: Bool
        let sinceStartMs: Int
        let resultStartMs: Int?
    }
    struct Cue: Decodable { let name: String }
    struct Sound: Encodable { let wav: Data; let repeats: Bool }

    static let table: [String: CoreHandler] = [
        "margins.capture.begin": method { (input: At) in
            state.lock.withLock { state.supervisor = MarginCaptureSupervisor(beganAtMs: input.nowMs) }
            return Nothing()
        },
        "margins.capture.observe": method { (input: Observe) in
            state.lock.withLock {
                let action = state.supervisor.observe(
                    RecordingCaptureReading(recorderRunning: input.running, capturedMs: input.capturedMs), nowMs: input.nowMs)
                return observed(restart: action == .restartCapture)
            }
        },
        "margins.capture.restarted": method { (input: At) in
            state.lock.withLock { state.supervisor.captureRestarted(nowMs: input.nowMs) }
            return Nothing()
        },
        "margins.capture.restartFailed": method { (_: Nothing) in
            state.lock.withLock {
                state.supervisor.restartFailed()
                return observed(restart: false)
            }
        },
        "margins.capture.retry": method { (input: At) in
            state.lock.withLock {
                guard !state.supervisor.hasKeepableAudio else { return false }
                state.supervisor.listenerRetry(nowMs: input.nowMs)
                return true
            }
        },
        // save, save_cut_short or discard_empty.
        "margins.capture.verdict": method { (input: Verdict) in
            state.lock.withLock {
                if input.interrupted { return state.supervisor.interruptionVerdict(nowMs: input.nowMs).rawValue }
                return state.supervisor.saveVerdict(
                    reading: RecordingCaptureReading(recorderRunning: input.running, capturedMs: input.capturedMs),
                    nowMs: input.nowMs).rawValue
            }
        },
        // Whether this recording listens for "stop margin". The phrase is English.
        "margins.phrase.begin": method { (input: PhraseStart) in
            state.lock.withLock { state.phrase = MarginEndPhraseDecider() }
            return MarginEndPhraseAvailability.decide(
                isSwitchedOn: input.switchedOn, speech: input.speechAvailable ? .authorized : .denied,
                languageCode: input.languageCode, thermalIsSeriousOrWorse: input.thermalSerious) == .available
        },
        // unchanged, listening, finishing or end. Called with no words as time passes.
        "margins.phrase.hear": method { (input: Hear) in
            state.lock.withLock {
                let step: MarginEndPhraseDecider.Step
                if input.words.isEmpty && input.resultStartMs == nil {
                    step = state.phrase.tick(sinceStartMs: input.sinceStartMs)
                } else {
                    step = state.phrase.receive(
                        input.words.map { MarginEndPhraseWord(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) },
                        isFinal: input.isFinal, sinceStartMs: input.sinceStartMs, resultStartMs: input.resultStartMs)
                }
                switch step {
                case .unchanged: return "unchanged"
                case .listening: return "listening"
                case .finishing: return "finishing"
                case .end: return "end"
                }
            }
        },
        "margins.cue": method { (input: Cue) in
            guard let cue = MarginOutcomeCue(rawValue: input.name) else {
                throw CoreFailure("unknown_cue", "No cue named \(input.name)")
            }
            return Sound(wav: cue.wavData(), repeats: cue.repeats)
        },
    ]

    private static func observed(restart: Bool) -> Observed {
        let health = switch state.supervisor.health {
        case .starting: "starting"
        case .capturing: "capturing"
        case .notCapturing: "notCapturing"
        }
        return Observed(health: health, restart: restart)
    }
}
