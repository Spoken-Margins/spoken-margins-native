import Foundation

/// Where making a note's version with shorter pauses stands, as the control and Now show it (#4779).
public enum SpokenNoteCleanState: Equatable, Sendable {
    /// As recorded is chosen.
    case asRecorded
    /// Shorter pauses is chosen and the note hasn't been played since: its version is made (or found) when it plays.
    case untilPlayed
    /// Being made; `fraction` from 0 to 1. The note plays as recorded meanwhile.
    case making(fraction: Double)
    /// Being made, but stuck at `fraction` while the note plays, even after one fresh start (#5879): the listener is
    /// told to pause so it can finish. It goes on being made, and is `making` again as soon as it moves.
    case needsPause(fraction: Double)
    /// Made and playing: `recordedMs` long as recorded, `versionMs` long with shorter pauses.
    case ready(recordedMs: Int, versionMs: Int)
    /// No pause long enough to shorten: the note plays as recorded.
    case nothingToRemove
    /// Waiting while the phone is hot (thermal state serious or critical).
    case hot
    case failed(SpokenNoteCleanResult.Failure)

    /// What the job's saved result means for the control, for a note whose version is chosen.
    public static func from(result: SpokenNoteCleanResult, recordedMs: Int, versionMs: Int) -> SpokenNoteCleanState {
        switch result {
        case .made: return .ready(recordedMs: recordedMs, versionMs: versionMs)
        case .nothingToRemove: return .nothingToRemove
        case .failed(let failure): return .failed(failure)
        case .interrupted: return .making(fraction: 0)
        }
    }

    /// Whether the control offers Try again.
    public var offersTryAgain: Bool {
        if case .failed = self { return true }
        return false
    }

    /// One of each state the caption can show, at its longest (100%, the longest lengths), for the room the caption keeps
    /// whatever state it is in (#6479). A state added to the enum must be added here: `SpokenNoteCleanWordsTests` checks.
    public static let everyCaptionShape: [SpokenNoteCleanState] = [
        .asRecorded, .untilPlayed, .making(fraction: 1), .needsPause(fraction: 1),
        .ready(recordedMs: 35_999_000, versionMs: 35_999_000), .nothingToRemove, .hot, .failed(.noSpace), .failed(.other),
    ]
}

/// Every word the note's audio control and the line on Now say, in one table, so the note screen, Listening options
/// and Now say the same thing (#4779). PR 0 landed on branch C: the version shortens long pauses and keeps ums, so it
/// is called "Shorter pauses".
public enum SpokenNoteCleanWords {
    public static let controlLabel = "Note audio"

    public static func segment(_ version: SpokenNoteAudioVersion) -> String {
        switch version {
        case .asRecorded: return "As recorded"
        case .shorterPauses: return "Shorter pauses"
        case .withoutUms: return ShareCleanupWords.withoutUms
        }
    }

    public static let tryAgain = "Try again"

    /// The caption under the control: one line, and a second for a version that is ready. `version` is the one chosen;
    /// Without ums (#5342) says what the Margins cleanup says it removes.
    public static func caption(_ state: SpokenNoteCleanState, version: SpokenNoteAudioVersion = .shorterPauses) -> (line: String, second: String?) {
        if version == .withoutUms { return withoutUmsCaption(state) }
        switch state {
        case .asRecorded:
            return ("Plays your note exactly as you recorded it.", nil)
        case .untilPlayed:
            return ("Long pauses are shortened when the note plays. Your recording stays as it is.", nil)
        case .making(let fraction):
            return ("Shortening long pauses… \(percent(fraction))%. Playing as recorded until it's ready.", nil)
        case .needsPause(let fraction):
            return ("Shortening long pauses is stuck at \(percent(fraction))% while the note plays. Pause to let it finish. Playing as recorded until then.", nil)
        case .ready(let recordedMs, let versionMs):
            return (
                "Long pauses are shortened. Your recording stays as it is.",
                "\(length(recordedMs)) as recorded, \(length(versionMs)) with shorter pauses."
            )
        case .nothingToRemove:
            return ("No long pauses to shorten in this note, so it plays as recorded.", nil)
        case .hot:
            return ("Paused while your iPhone cools down. Playing as recorded.", nil)
        case .failed(.noSpace):
            return ("There isn't enough free space on this iPhone to make the version with shorter pauses. It plays as recorded.", nil)
        case .failed(.other):
            return ("Couldn't shorten the pauses in this note, so it plays as recorded. Your recording is unchanged.", nil)
        }
    }

    private static func withoutUmsCaption(_ state: SpokenNoteCleanState) -> (line: String, second: String?) {
        switch state {
        case .asRecorded:
            return caption(state)
        case .untilPlayed:
            return ("Long pauses are shortened, and the ums it catches taken out, when the note plays. Your recording stays as it is.", nil)
        case .making(let fraction):
            return ("Removing ums… \(percent(fraction))%. Playing as recorded until it's ready.", nil)
        case .needsPause(let fraction):
            return ("Removing ums is stuck at \(percent(fraction))% while the note plays. Pause to let it finish. Playing as recorded until then.", nil)
        case .ready(let recordedMs, let versionMs):
            return (
                "Long pauses are shortened, and the ums it caught are taken out. Your recording stays as it is.",
                "\(length(recordedMs)) as recorded, \(length(versionMs)) without ums."
            )
        case .nothingToRemove:
            return ("No ums or long pauses to remove in this note, so it plays as recorded.", nil)
        case .hot:
            return caption(state)
        case .failed(.noSpace):
            return ("There isn't enough free space on this iPhone to make the version without ums. It plays as recorded.", nil)
        case .failed(.other):
            return ("Couldn't remove the ums in this note, so it plays as recorded. Your recording is unchanged.", nil)
        }
    }

    /// The line on Now, under the title. Nil when there is none: As recorded is chosen, or there was nothing to shorten.
    public static func nowLine(_ state: SpokenNoteCleanState, version: SpokenNoteAudioVersion = .shorterPauses) -> String? {
        if version == .withoutUms {
            switch state {
            case .making(let fraction): return "Removing ums… \(percent(fraction))%"
            case .needsPause: return "Pause to finish removing ums"
            case .ready(let recordedMs, let versionMs): return "\(ShareCleanupWords.withoutUms) · \(shorter(savedMs: recordedMs - versionMs))"
            default: break
            }
        }
        switch state {
        case .asRecorded, .untilPlayed, .nothingToRemove:
            return nil
        case .making(let fraction):
            return "Shortening pauses… \(percent(fraction))%"
        case .needsPause:
            return "Pause to finish shortening pauses"
        case .ready(let recordedMs, let versionMs):
            return "Shorter pauses · \(shorter(savedMs: recordedMs - versionMs))"
        case .hot, .failed:
            return "As recorded for now"
        }
    }

    // MARK: Number rules

    /// In steps of 5, rounded down.
    public static func percent(_ fraction: Double) -> Int {
        let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
        return Int((clamped * 100).rounded(.down)) / 5 * 5
    }

    /// To the nearest minute; under a minute, in seconds ("45 s").
    public static func length(_ ms: Int) -> String {
        let seconds = Int((Double(max(0, ms)) / 1_000).rounded())
        guard seconds >= 60 else { return "\(seconds) s" }
        return "\(Int((Double(seconds) / 60).rounded())) min"
    }

    /// The time saved, to the nearest minute; under 60 s, "under a minute shorter".
    public static func shorter(savedMs: Int) -> String {
        guard savedMs >= 60_000 else { return "under a minute shorter" }
        return "\(Int((Double(savedMs) / 60_000).rounded())) min shorter"
    }
}
