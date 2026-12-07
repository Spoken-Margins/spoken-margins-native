import Foundation

/// Chapter summaries (#2060): an episode with publisher chapters gets one on-device sentence per chapter, kept in the
/// preparer's ordinary proposal as one scene per chapter. This is the one place that says which chapters are the
/// publisher's, whether a saved map follows them, and which sentence belongs to which chapter. The item screen's loader
/// and both export points call it, so they can't disagree.
public enum ChapterFollowingMap {
    /// The id every private episode map made on this phone has (`EpisodeMapPreparer`): the proposal id is fixed per item.
    public static let localProposalIdPrefix = "episode-map-proposal-"
    /// The reason a chapter-mode scene with too little speech carries, so the saved map still says why it has no
    /// sentence after a relaunch (#2060). It never leaves the phone: chapter maps are not exported.
    public static let tooLittleSpeechReason = "too_little_speech"
    /// The model was busy or not ready for this chapter on both tries: it is still undecided, so the button offers a retry.
    public static let modelFailedReason = "model_failed"
    /// The model can't work in the chapter's language.
    public static let unsupportedLanguageReason = "unsupported_language"

    /// What a saved chapter map says about why sentences are missing, so the card is right after a relaunch (#2060):
    /// a chapter the model never decided means Try again; no sentence at all because every chapter was too short, or
    /// because the model refused the language, hides the button with that reason. Nil when nothing is missing for a
    /// reason the card shows.
    public static func savedStop(_ proposal: PortableListeningMapProposalArtifact?) -> EpisodeMapProgress.StopReason? {
        guard let proposal, !proposal.scenes.isEmpty else { return nil }
        if proposal.scenes.contains(where: { $0.eligibilityReason == modelFailedReason }) { return .other }
        guard !proposal.scenes.contains(where: { $0.summaryText?.isEmpty == false }) else { return nil }
        if proposal.scenes.allSatisfy({ $0.eligibilityReason == tooLittleSpeechReason }) { return .tooLittleSpeech }
        if proposal.scenes.contains(where: { $0.eligibilityReason == unsupportedLanguageReason }) { return .language }
        return nil
    }

    /// A scene that starts within this of its chapter's start counts as starting with it.
    public static let startToleranceMs = 1_000

    /// Whether a chapter was made from the transcript rather than given by the publisher.
    public static func isTranscriptSection(_ chapter: MediaTimelineChapter) -> Bool {
        chapter.id.hasPrefix("ch-transcript-") || chapter.id.contains("-ch-transcript-")
    }

    /// The publisher's own chapters, in time order: transcript-made sections are left out.
    public static func publisherChapters(_ chapters: [MediaTimelineChapter]) -> [MediaTimelineChapter] {
        chapters.filter { !isTranscriptSection($0) }.sorted { $0.startMs < $1.startMs }
    }

    /// The private map this phone made for the item, never a friend's map.
    public static func localProposal(
        in proposals: [PortableListeningMapProposalArtifact]
    ) -> PortableListeningMapProposalArtifact? {
        proposals.first { $0.id.hasPrefix(localProposalIdPrefix) }
    }

    /// True when the map has exactly one scene per publisher chapter and each scene starts within a second of its
    /// chapter. A map an earlier build made on a chaptered episode (split scenes) fails, and so does one whose
    /// chapters moved in another edition.
    public static func follows(
        proposal: PortableListeningMapProposalArtifact?,
        projection: ResolvedListeningMapProjection?,
        publisherChapters rawChapters: [MediaTimelineChapter]
    ) -> Bool {
        let chapters = publisherChapters(rawChapters)
        guard let proposal, !chapters.isEmpty, proposal.scenes.count == chapters.count else { return false }
        // The local map is made on the very file the listener plays, so a scene's own start is its time on this copy;
        // a projection placed for that proposal is read when there is one.
        let sceneStarts = projection?.proposalId == proposal.id
            ? SceneStarts(scenes: proposal.scenes, projection: projection).sceneStarts
            : proposal.scenes.sorted { $0.order < $1.order }.map(\.startAnchor.mediaTimeMs)
        return zip(sceneStarts, chapters).allSatisfy { start, chapter in
            guard let start else { return false }
            return abs(start - chapter.startMs) <= startToleranceMs
        }
    }

    /// Each publisher chapter's sentence, by chapter id, matched by title and order, never by time: an edition with
    /// inserted ads moves the starts but keeps the titles. A chapter whose title isn't matched gets none.
    public static func summaries(
        proposal: PortableListeningMapProposalArtifact?,
        publisherChapters rawChapters: [MediaTimelineChapter]
    ) -> [String: String] {
        guard let proposal else { return [:] }
        let chapters = publisherChapters(rawChapters)
        var result: [String: String] = [:]
        var cursor = 0
        for scene in proposal.scenes.sorted(by: { $0.order < $1.order }) {
            guard let title = scene.title.map(normalisedTitle), !title.isEmpty else { continue }
            guard let index = chapters[cursor...].firstIndex(where: { normalisedTitle($0.title) == title }) else { continue }
            cursor = index + 1
            if scene.eligibility == .eligible,
               let summary = scene.summaryText?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                result[chapters[index].id] = summary
            }
            if cursor >= chapters.count { break }
        }
        return result
    }

    /// Whether `proposal` is a chapter map that must stay on this phone (#2060, Defaults taken 10): the local map of an
    /// item whose publisher chapters it follows. Exports and packets leave it out.
    public static func staysOnDevice(
        proposal: PortableListeningMapProposalArtifact,
        projection: ResolvedListeningMapProjection?,
        publisherChapters chapters: [MediaTimelineChapter]
    ) -> Bool {
        proposal.id.hasPrefix(localProposalIdPrefix)
            && follows(proposal: proposal, projection: projection, publisherChapters: chapters)
    }

    /// The text a chapter row shows under its title: the publisher's own description wins, then the on-device sentence.
    public static func detailLine(for chapter: MediaTimelineChapter, summaries: [String: String]) -> String? {
        if let own = chapter.description?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty { return own }
        return summaries[chapter.id]
    }

    static func normalisedTitle(_ title: String) -> String {
        title.precomposedStringWithCanonicalMapping
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
