import Foundation

/// What a followed feed entry knows about its episode, put on the resolved candidate before Following imports it
/// (#5449), including the feed's transcript links (#6159). Following resolves the entry's bare audio address, which carries no title, GUID or show, so without these
/// the engine could not tell that the episode is already in the Library from search or a pasted link.
public enum FeedEntryEpisodeIdentity {
    public static func attach(_ entry: FeedEntry, showTitle: String?, to result: LinkResolutionResult) -> LinkResolutionResult {
        guard var candidate = result.selectedCandidate else { return result }
        if let title = nonEmpty(entry.title) { candidate.title = title }
        if nonEmpty(candidate.episodeGUID) == nil { candidate.episodeGUID = nonEmpty(entry.episodeGUID) }
        if nonEmpty(candidate.showTitle) == nil { candidate.showTitle = nonEmpty(showTitle) }
        // The bare audio address resolves with no transcript; the feed's own links go with it (#6159).
        if candidate.transcriptLinks.isEmpty, let links = entry.transcriptLinks, !links.isEmpty {
            candidate.transcriptLinks = links
        }
        var result = result
        result.selectedCandidate = candidate
        return result
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
