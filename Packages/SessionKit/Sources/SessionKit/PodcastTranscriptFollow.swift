import Foundation

/// Whether a podcast episode's words can follow its audio on Now, and what to say when they can't (#6800).
///
/// The Transcript card and the transcript's top row read one `State`, made from the stored transcript's kind, the last
/// report of the line-up (`LinkedPageTranscriptMapper`, #5712) and Speech Recognition. Every mapper status string has a
/// row in `UntimedTranscriptFollowTests`, so a new status can't fall through to the wrong words unnoticed.
public enum PodcastTranscriptFollow {
    /// What the item's stored transcript is, read from its newest timeline record without decoding it.
    public enum Kind: String, Codable, Equatable, Sendable {
        /// No transcript yet.
        case none
        /// A published transcript with no times: one block over the whole episode (`SourceTranscriptParsing`).
        case untimed
        /// Lined up from spot checks (#5712): sentences timed by the pace between checks, a few seconds out.
        case spotChecked
        /// Times from the publisher's captions or a full recognition.
        case timed

        public init(segmentCount: Int, firstSegmentId: String?) {
            guard segmentCount > 0 else { self = .none; return }
            let id = firstSegmentId ?? ""
            if segmentCount == 1, id.hasSuffix(SourceTranscriptParsing.untimedSegmentIdSuffix) {
                self = .untimed
            } else if id.hasPrefix(SpotCheckAligner.segmentIdPrefix) {
                self = .spotChecked
            } else {
                self = .timed
            }
        }

        /// Whether the words light and follow the audio.
        public var follows: Bool { self == .spotChecked || self == .timed }
    }

    /// The one step that fixes a state, offered as a button in the transcript's top row.
    public enum Fix: Equatable, Sendable {
        /// Ask for Speech Recognition, or open the app's page in Settings when it was refused before.
        case allowSpeechRecognition
        /// Run the line-up again.
        case tryAgain

        public var title: String {
            switch self {
            case .allowSpeechRecognition: "Allow"
            case .tryAgain: "Try again"
            }
        }
    }

    public enum State: Equatable, Sendable {
        case noTranscript
        case liningUp
        /// An untimed transcript that no line-up is working on: none started in this launch, or one ended without a
        /// timeline for a reason that isn't one of the others. Try again starts one.
        case notLinedUp
        /// Speech Recognition not allowed. `fixable` is false when Screen Time restricts it: no button can change that.
        case needsSpeechRecognition(fixable: Bool)
        case waitingForWiFi
        case noMatch
        /// The phone's speech recogniser failed on every check, so nothing is known about the words; tried again later.
        case recognitionFailed
        case failed
        /// The words follow; `approximate` for spot-checked times.
        case following(approximate: Bool)

        /// The words on the card and in the top row. Nil while following with real times: the card shows the sentence
        /// and the top row only Done.
        public var words: String? {
            switch self {
            case .noTranscript: "No transcript for this episode"
            case .liningUp: "Lining up the words with the audio…"
            case .notLinedUp: "The words aren't lined up with the audio yet"
            case .needsSpeechRecognition(let fixable):
                fixable
                    ? "Allow Speech Recognition so the words can follow the audio"
                    : "Speech Recognition is off in Screen Time, so the words can't follow"
            case .waitingForWiFi: "Follows along once you're on Wi-Fi"
            case .noMatch: "These words don't match this recording"
            case .recognitionFailed: "Speech recognition isn't working right now. It tries again later."
            case .failed: "Couldn't line up the words"
            case .following(let approximate): approximate ? "Timing is approximate" : nil
            }
        }

        /// The SF Symbol beside the words. Lining up draws a spinner instead (`ellipsis` under Reduce Motion).
        public var symbol: String? {
            switch self {
            case .noTranscript: nil
            case .liningUp: "ellipsis"
            case .notLinedUp: "text.alignleft"
            case .needsSpeechRecognition: "mic.badge.xmark"
            case .waitingForWiFi: "wifi"
            case .noMatch: "text.badge.xmark"
            case .recognitionFailed: "waveform.slash"
            case .failed: "arrow.clockwise"
            case .following(let approximate): approximate ? "waveform" : nil
            }
        }

        public var fix: Fix? {
            switch self {
            case .needsSpeechRecognition(let fixable): fixable ? .allowSpeechRecognition : nil
            case .failed, .recognitionFailed, .notLinedUp: .tryAgain
            default: nil
            }
        }

        /// The card shows the spoken sentence, not status words.
        public var showsSentence: Bool {
            if case .following = self { return true }
            return false
        }
    }

    /// The state for an episode. `mapperStatus` is the line-up's last report for this item in this launch, nil before
    /// any; `lining_up` is reported once Speech Recognition and the network checks pass.
    public static func state(kind: Kind, mapperStatus: String?, speech: SpeechRecognitionAccessState) -> State {
        switch kind {
        case .timed: return .following(approximate: false)
        case .spotChecked: return .following(approximate: true)
        case .none:
            // Only a run on a linked page reports while there's no transcript; its words aren't here to read yet.
            return mapperStatus == liningUpStatus ? .liningUp : .noTranscript
        case .untimed:
            break
        }
        switch speech {
        case .denied, .notDetermined: return .needsSpeechRecognition(fixable: true)
        case .restricted: return .needsSpeechRecognition(fixable: false)
        case .authorized: break
        }
        // No report means no line-up has started in this launch: "lining up" is said only while one runs (#6800 desk, a
        // Library row's Continue started none and the card said "Lining up" for six minutes).
        guard let status = mapperStatus else { return .notLinedUp }
        if status == "waiting_for_speech_recognition" { return .needsSpeechRecognition(fixable: true) }
        if status == "waiting_for_wifi" || status == "waiting_for_network" { return .waitingForWiFi }
        if status.hasPrefix(recognitionFailedPrefix) { return .recognitionFailed }
        if status.hasPrefix("no_match") || status == "skipped: no page lined up before" { return .noMatch }
        if status.hasPrefix("failed") || status == "skipped: no page could be read" { return .failed }
        // Lining up, a transcript that arrived meanwhile (the mapper runs again), or "attached:" before the item reloads.
        if status == liningUpStatus || status.hasPrefix("attached:") || status == arrivedMeanwhileStatus {
            return .liningUp
        }
        // Any other verdict ended the run without a timeline ("aligned(…)" never reaches here without "attached:").
        if status.hasPrefix("skipped:") { return .notLinedUp }
        return .noMatch
    }

    /// The words VoiceOver goes to when an open transcript starts following (#6826): only on the change into following, so
    /// a later report of a state that already follows never takes focus again. Nil with real times, whose top row draws no
    /// status words.
    public static func landedWords(from old: State, to new: State) -> String? {
        guard !old.showsSentence, new.showsSentence else { return nil }
        return new.words
    }

    /// The chapters an opened transcript is split into (#6800 desk). A podcast's Listening Map chapters are placeholders
    /// on its text (a publisher's chapters are saved as characters 0-1, 1-2, …: they are found by time, not by text), so
    /// the transcript split by them put every later sentence in the last chapter's one-character scene, and the view drew
    /// no rows. Its chapters here are the episode's own, each placed at the sentence playing at its start; none until
    /// the words have times.
    public static func textChapters(mediaChapters: [MediaTimelineChapter], starts: SegmentStarts?, textLength: Int) -> [Chapter] {
        guard let starts, textLength > 0 else { return [] }
        var placed: [(chapter: MediaTimelineChapter, start: Int)] = []
        for chapter in mediaChapters.sorted(by: { $0.startMs < $1.startMs }) {
            let start = min(textLength, max(0, starts.character(atMediaTimeMs: chapter.startMs) ?? 0))
            if let last = placed.last, last.start >= start { continue } // two chapters in one sentence: the first names it
            placed.append((chapter, start))
        }
        return placed.enumerated().map { index, entry in
            let end = index + 1 < placed.count ? placed[index + 1].start : textLength
            return Chapter(id: entry.chapter.id, title: entry.chapter.title, startChar: entry.start, endChar: end,
                           percent: entry.start * 100 / textLength)
        }
    }

    /// Where an opened transcript's words start on screen when this episode isn't playing its own words (#6800 desk: the
    /// transcript opened blank after a relaunch, because its scene is drawn only once moved, and only playback moved it).
    /// The playing sentence when there is one; else the sentence at the episode's last known time, once the words have
    /// times; else the top of the transcript.
    public static func openingOffset(playingOffset: Int?, starts: SegmentStarts?, mediaTimeMs: Int?) -> Int {
        if let playingOffset { return playingOffset }
        if let starts, let mediaTimeMs, let character = starts.character(atMediaTimeMs: mediaTimeMs) { return character }
        return 0
    }

    /// The start of the line-up's report when the recogniser, not the text, failed: the error's domain and code follow.
    public static let recognitionFailedPrefix = "failed: speech recognition: "

    /// What the line-up reports once it has passed its checks and starts hearing the episode.
    public static let liningUpStatus = "lining_up"
    /// A page run's outcome when a published transcript with no times was saved while it ran: its words are lined up by
    /// the next run, which the mapper starts itself (`runsAgain`).
    public static let arrivedMeanwhileStatus = "skipped: transcript arrived meanwhile"

    /// Whether the mapper starts another run as one ends (#6800 audit): when the run's input changed under it, because a
    /// transcript arrived meanwhile or the item was asked to line up again while it ran. Then a status that reads as
    /// "lining up" always has a run behind it. A request made while it ran wins over the run's verdict, which was about
    /// the old input (#6800 audit at 109f447: a page run ending "no_match" left the untimed transcript that arrived
    /// meanwhile never lined up). Otherwise a verdict never runs again on its own.
    public static func runsAgain(isVerdict: Bool, status: String, askedWhileRunning: Bool) -> Bool {
        askedWhileRunning || (!isVerdict && status == arrivedMeanwhileStatus)
    }

    /// How much earlier than a sentence's spot-checked start a play-from starts, so the sentence isn't cut off.
    public static let spotCheckedLeadInMs = 2_000

    /// How much before a friend's Margin a play-from on its sentence starts, so the Margin is crossed and plays (#6804).
    public static let friendMarginLeadInMs = 1_000

    /// Where a play-from on a sentence starts. `earliestSharedMs` is the time of the first friend's Margin marked on it:
    /// a sentence's start can land just past that Margin (the engine's 250 ms tolerance), and then it would never play.
    public static func jumpStartMs(segmentStartMs: Int, kind: Kind, earliestSharedMs: Int? = nil) -> Int {
        let start = max(0, segmentStartMs - (kind == .spotChecked ? spotCheckedLeadInMs : 0))
        guard let earliestSharedMs else { return start }
        return min(start, max(0, earliestSharedMs - friendMarginLeadInMs))
    }

    /// Where each segment of the stored transcript starts, in the item's text and in the audio, in text order.
    public struct SegmentStarts: Equatable, Sendable {
        public let characters: [Int]
        public let milliseconds: [Int]
        private let byTime: [TimedSegment]

        private struct TimedSegment: Equatable, Sendable {
            let start: Int
            let end: Int
            let character: Int
        }

        /// - Parameter endMilliseconds: where each segment's audio ends. Nil runs each one to the next one's start.
        public init(characters: [Int], milliseconds: [Int], endMilliseconds: [Int]? = nil) {
            let count = min(characters.count, milliseconds.count, endMilliseconds?.count ?? .max)
            let rows = (0..<count).map { (character: characters[$0], ms: milliseconds[$0], end: endMilliseconds?[$0]) }
                .sorted { $0.character < $1.character }
            self.characters = rows.map(\.character)
            self.milliseconds = rows.map(\.ms)
            let timed = rows.sorted { $0.ms == $1.ms ? $0.character < $1.character : $0.ms < $1.ms }
            byTime = timed.indices.map { index in
                TimedSegment(start: timed[index].ms,
                             end: timed[index].end ?? (index + 1 < timed.count ? timed[index + 1].ms : .max),
                             character: timed[index].character)
            }
        }

        /// The start time of the segment holding `character`: the last segment starting at or before it.
        public func startMs(atCharacter character: Int) -> Int? {
            guard let index = lastIndex(in: characters, atOrBefore: character) else { return nil }
            return milliseconds[index]
        }

        /// The start in the text of the segment playing at `mediaTimeMs`, for a Margin placed by its time: the segment the
        /// engine lights then, so before the first one (intro music) it is the first. Nil only with no segments.
        public func character(atMediaTimeMs mediaTimeMs: Int) -> Int? {
            MediaTimelineAnchorResolver.segmentIndex(containing: max(0, mediaTimeMs), in: byTime,
                                                     startMs: \.start, endMs: \.end).map { byTime[$0].character }
        }

        private func lastIndex(in values: [Int], atOrBefore target: Int) -> Int? {
            var lower = 0
            var upper = values.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if values[middle] <= target { lower = middle + 1 } else { upper = middle }
            }
            return lower == 0 ? nil : lower - 1
        }
    }
}

extension PlaybackLivePassage.Margin {
    /// An own Margin on a podcast, placed by its media time on the transcript (#6800): a Margin made while the words were
    /// one untimed block keeps that block's start as its text place, so its saved characters would put it at the top.
    public init?(own note: Interjection, itemID: String, starts: PodcastTranscriptFollow.SegmentStarts) {
        guard note.itemId == itemID, note.status == "active", note.targetType == .item, note.hasPlace,
              let mediaTimeMs = note.anchor.mediaTimeMs,
              let offset = starts.character(atMediaTimeMs: mediaTimeMs) else { return nil }
        self.init(id: "\(note.sessionId)::\(note.id)", offset: offset, origin: .own)
    }

    /// A friend's Margin on a podcast, at the sentence that is lit when it comes in (#6804). Nil with no time in this
    /// copy (placed in text only, plays after the others, can't play) and for a layer never offered while listening.
    public init?(prompt: ImportedCommentaryPrompt, itemID: String, starts: PodcastTranscriptFollow.SegmentStarts) {
        guard prompt.layer.itemId == itemID, prompt.layer.revealMode != .fresh, let mediaTimeMs = prompt.mediaTimeMs,
              let offset = starts.character(atMediaTimeMs: mediaTimeMs) else { return nil }
        let isApproximate = if case .roughly = prompt.plan { true } else { false }
        self.init(id: "shared::\(prompt.layer.id)::\(prompt.interjection.id)", offset: offset, origin: .shared,
                  isApproximate: isApproximate, mediaTimeMs: mediaTimeMs, announcementID: prompt.interjection.id,
                  order: "shared::" + SharedMarginPacketOrder.tieKey(prompt.interjection))
    }
}
