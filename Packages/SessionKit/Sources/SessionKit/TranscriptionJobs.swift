/// A Margin's words as a transcription job found them. A job's answer is written only while the Margin still has
/// exactly these, so a transcript that lands late never replaces words the listener fixed or a tidy version they
/// approved meanwhile (#7241). Compares stored fields only; nothing new is kept.
public struct MarginWordsBasis: Equatable, Sendable {
    private let transcript: String?
    private let cleanedTranscript: String?
    private let tidyDecision: MarginTidyDecision?

    /// A Margin no job has answered yet: what a first transcription starts from.
    public static let untranscribed = MarginWordsBasis()

    private init() {
        transcript = nil
        cleanedTranscript = nil
        tidyDecision = nil
    }

    public init(_ margin: Interjection) {
        transcript = margin.transcript
        cleanedTranscript = margin.cleanedTranscript
        tidyDecision = margin.tidyDecision
    }

    /// Whether an answer for `margin` (as stored now) is too late. With no `basis` the caller can't say when its job
    /// started, so any answer the listener gave about the words (fixed, tidied or kept) keeps them.
    static func isStale(_ basis: MarginWordsBasis?, for margin: Interjection) -> Bool {
        guard let basis else { return margin.tidyDecision != nil }
        return MarginWordsBasis(margin) != basis
    }
}

/// The Margins with a transcription running, first save and Retry alike, so Retry can wait for it (#7241).
/// Counted, because a Margin can have two jobs at once. Keys are `MarginIdentity` strings.
public struct RunningMarginTranscriptions: Equatable, Sendable {
    private var jobs: [String: Int] = [:]

    public init() {}

    public func isRunning(_ identity: String) -> Bool { jobs[identity] != nil }

    public mutating func started(_ identity: String) { jobs[identity, default: 0] += 1 }

    public mutating func ended(_ identity: String) {
        guard let count = jobs[identity] else { return }
        jobs[identity] = count > 1 ? count - 1 : nil
    }
}
