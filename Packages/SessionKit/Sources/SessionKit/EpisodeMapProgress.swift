import Foundation

/// Where one chapter-summary run stands (#2060), for the item screen's Chapters card. `EpisodeMapPreparer` keeps one
/// per item it ran or tried to run, and the card turns it into a label with `ChapterSummaryButtonState`. The map itself
/// is still saved once, at the end of the run; the sentences here show before that.
public struct EpisodeMapProgress: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// The episode is downloading before the run can start.
        case downloading
        /// Fingerprinting, transcribing, or waiting for the Speech Recognition answer: listeners don't need the difference.
        case transcribing
        /// The model is writing; `decided` of `total` chapters are done.
        case writing
        /// The phone is warm; the run resumes by itself.
        case paused
        /// The run stopped and won't go on without a tap (or can't go on at all).
        case stopped(StopReason)
        /// The map is saved.
        case done
    }

    /// Why a run stopped, typed so the card can say it in plain words.
    public enum StopReason: String, Equatable, Sendable {
        case download
        case cannotDownload
        case busy
        case language
        case speechPermission
        case tooLittleSpeech
        case other
    }

    public let itemId: String
    public var stage: Stage
    public var decided: Int
    public var total: Int
    /// Accepted sentences by publisher chapter id, shown as they arrive.
    public var summaries: [String: String]

    public init(itemId: String, stage: Stage, decided: Int = 0, total: Int = 0, summaries: [String: String] = [:]) {
        self.itemId = itemId
        self.stage = stage
        self.decided = max(0, decided)
        self.total = max(0, total)
        self.summaries = summaries
    }

    /// A run is under way: the button can't be tapped.
    public var isWorking: Bool {
        switch stage {
        case .downloading, .transcribing, .writing, .paused: return true
        case .stopped, .done: return false
        }
    }

    /// The reason a finished run with no summary at all stopped (#2060): every chapter too short says so, anything
    /// else is "stopped before they finished".
    public static func reasonForNoSummaries(chapterWordCounts: [Int], minimumWords: Int) -> StopReason {
        chapterWordCounts.allSatisfy { $0 < minimumWords } ? .tooLittleSpeech : .other
    }
}

/// What the Chapters card's button shows (#2060): its label, glyph, the reason line under the heading, and the
/// VoiceOver words, from the item's chapters, the model's availability, the saved map and the run in flight.
/// Kept out of the view and the central model so every state is host-tested.
public struct ChapterSummaryButtonState: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// No button and no tag.
        case hidden
        case summarize
        case downloading
        case transcribing
        case writing(decided: Int, total: Int)
        case paused
        case tryAgain
        /// Every chapter is decided: the "✦ Summaries by on-device AI" tag shows in the button's place.
        case done
    }

    public let kind: Kind
    /// One line under the heading row, or nil.
    public let reasonLine: String?

    public init(kind: Kind, reasonLine: String? = nil) {
        self.kind = kind
        self.reasonLine = reasonLine
    }

    /// Fewer transcript words than this, and a chapter gets no sentence (Defaults taken 8).
    public static let minimumChapterWords = 40
    public static let tagText = "Summaries by on-device AI"
    public static let tagAccessibilityLabel = "Chapter summaries written by on-device AI"
    public static let readyAnnouncement = "Chapter summaries ready"
    /// The preparer's own heat status, kept word for word (`EpisodeMapRunGuard.pausedStatus`).
    public static let heatReason = "Paused while the phone is warm"

    public static func reason(_ stop: EpisodeMapProgress.StopReason) -> String {
        switch stop {
        case .download: return "The episode couldn't download. Check your connection."
        case .cannotDownload: return "This episode can't be downloaded, so it can't be summarized."
        case .busy: return "Another episode is being summarized. Try again when it's done."
        case .speechPermission: return "Speech recognition is off for Spoken Margins."
        case .language: return "Summaries aren't available in this episode's language."
        case .tooLittleSpeech: return "This episode has too little speech to summarize."
        case .other: return "Summaries stopped before they finished."
        }
    }

    /// A stop that can't be helped by trying again hides the button for this item.
    public static func hidesButton(_ stop: EpisodeMapProgress.StopReason) -> Bool {
        stop == .cannotDownload || stop == .language || stop == .tooLittleSpeech
    }

    /// - Parameters:
    ///   - isPodcastEpisode: a native file or a stream.
    ///   - mediaChapters: every saved chapter; transcript-made sections are left out here.
    ///   - modelAvailable: Apple's on-device model can run now. When it can't, for any reason, there is no button.
    ///   - followsChapters: the saved local map has one scene per publisher chapter (`ChapterFollowingMap.follows`).
    ///   - savedSummaries: the saved sentences by chapter id.
    ///   - progress: this item's run in flight or its last stop, if any.
    ///   - downloadState: the episode's download, read while the run waits for it: a failed download stops the run.
    ///   - isWaitingForDownload: the preparer still holds this item's request for when the download lands. A request it
    ///     dropped (a transcript failure, another path that took the download) can't leave the button stuck on Downloading.
    ///   - savedStop: what the saved chapter map says about missing sentences (`ChapterFollowingMap.savedStop`).
    ///   - canDownload: the episode is on the phone or its address can be fetched (`ChapterSummaryDownload.canDownload`).
    ///     Worked out without a run, so "can't be downloaded" outlives a relaunch.
    public static func state(
        isPodcastEpisode: Bool,
        mediaChapters: [MediaTimelineChapter],
        modelAvailable: Bool,
        followsChapters: Bool,
        savedSummaries: [String: String],
        progress: EpisodeMapProgress?,
        downloadState: PodcastDownloadState? = nil,
        isWaitingForDownload: Bool = true,
        savedStop: EpisodeMapProgress.StopReason? = nil,
        canDownload: Bool = true
    ) -> ChapterSummaryButtonState {
        let chapters = ChapterFollowingMap.publisherChapters(mediaChapters)
        guard isPodcastEpisode, !chapters.isEmpty, modelAvailable else { return .init(kind: .hidden) }
        if let progress {
            switch progress.stage {
            case .downloading:
                switch downloadState {
                case .streamingOnly: return .init(kind: .hidden, reasonLine: reason(.cannotDownload))
                // Waiting for Wi-Fi is what an offline tap leaves: say so rather than spin (Design: "Download failed or offline").
                case .failed, .evicted, .waitingForWiFi, nil: return .init(kind: .tryAgain, reasonLine: reason(.download))
                case .downloading, .availableOffline:
                    guard isWaitingForDownload else { return .init(kind: .tryAgain, reasonLine: reason(.other)) }
                    return .init(kind: .downloading)
                }
            case .transcribing: return .init(kind: .transcribing)
            case .writing: return .init(kind: .writing(decided: progress.decided, total: progress.total))
            case .paused: return .init(kind: .paused, reasonLine: heatReason)
            case .stopped(let stop):
                if hidesButton(stop) { return .init(kind: .hidden, reasonLine: reason(stop)) }
                return .init(kind: .tryAgain, reasonLine: reason(stop))
            case .done:
                // The run saved at least one sentence; the screen's reload of the saved map may not have landed yet.
                return .init(kind: .done)
            }
        }
        let withOwnDescription = chapters.filter { ($0.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty == false }
        if withOwnDescription.count == chapters.count { return .init(kind: .hidden) }
        if followsChapters {
            // A chapter the model never decided keeps the retry, whatever else was written.
            if savedStop == .other { return .init(kind: .tryAgain, reasonLine: reason(.other)) }
            // A run that saved no sentence at all earns no tag.
            if savedSummaries.isEmpty, withOwnDescription.isEmpty {
                if let savedStop, hidesButton(savedStop) { return .init(kind: .hidden, reasonLine: reason(savedStop)) }
                return .init(kind: .tryAgain, reasonLine: reason(.other))
            }
            return .init(kind: .done)
        }
        guard canDownload else { return .init(kind: .hidden, reasonLine: reason(.cannotDownload)) }
        return .init(kind: .summarize)
    }

    /// The button's words, exactly as the Design gives them. Nil for the tag and for no button.
    public var label: String? {
        switch kind {
        case .hidden, .done: return nil
        case .summarize: return "Summarize"
        case .downloading: return "Downloading"
        case .transcribing: return "Transcribing"
        case .writing(let decided, let total): return "Writing \(min(total, decided + 1)) of \(total)"
        case .paused: return "Paused"
        case .tryAgain: return "Try again"
        }
    }

    public var accessibilityLabel: String? {
        switch kind {
        case .hidden: return nil
        case .done: return Self.tagAccessibilityLabel
        case .summarize: return "Summarize chapters"
        case .downloading: return "Downloading the episode to summarize its chapters"
        case .transcribing: return "Transcribing the episode to summarize its chapters"
        case .writing(let decided, let total): return "Writing chapter summaries, \(min(total, decided + 1)) of \(total)"
        case .paused: return "Chapter summaries paused"
        case .tryAgain: return "Try summarizing chapters again"
        }
    }

    /// Only Summarize and Try again can be tapped.
    public var isTappable: Bool { kind == .summarize || kind == .tryAgain }

    /// A run is under way: the ring shows and the label updates.
    public var isWorking: Bool {
        switch kind {
        case .downloading, .transcribing, .writing, .paused: return true
        default: return false
        }
    }

    /// How full the ring is: the download fraction while downloading, chapters decided while writing, nil to spin.
    public func ringFraction(downloadFraction: Double?) -> Double? {
        switch kind {
        case .downloading: return downloadFraction.map { min(1, max(0, $0)) }
        case .writing(let decided, let total): return total > 0 ? Double(decided) / Double(total) : nil
        default: return nil
        }
    }
}

/// Small text rules a chapter run uses (#2060).
public enum ChapterSummaryText {
    /// Words in a chapter's transcript, counted as the validator counts them.
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
    }

    /// The publisher chapter a chapter-mode scene was made from: its id is the chapter's id with "-scene-1" after it.
    public static func chapterId(ofSceneId sceneId: String) -> String {
        sceneId.hasSuffix("-scene-1") ? String(sceneId.dropLast("-scene-1".count)) : sceneId
    }
}

/// Whether a chapter run can fetch the episode at all (#2060): only a web address can be downloaded.
public enum ChapterSummaryDownload {
    public static func canDownload(mediaURL: String?) -> Bool {
        guard let mediaURL, let url = URL(string: mediaURL), let scheme = url.scheme?.lowercased() else { return false }
        return url.isFileURL || scheme == "http" || scheme == "https"
    }
}

/// The words VoiceOver reads for a chapter row (#2060): "Ana Ferreira, starts at 31 minutes 5 seconds. The co-op's treasurer…".
public enum ChapterRowSpeech {
    public static func label(title: String, startMs: Int, detail: String?) -> String {
        let start = "\(title), starts at \(spokenTime(startMs))."
        guard let detail, !detail.isEmpty else { return start }
        return "\(start) \(detail)"
    }

    public static func spokenTime(_ milliseconds: Int) -> String {
        let total = max(0, milliseconds / 1_000)
        let hours = total / 3_600, minutes = (total % 3_600) / 60, seconds = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if seconds > 0 || parts.isEmpty { parts.append("\(seconds) second\(seconds == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }
}
