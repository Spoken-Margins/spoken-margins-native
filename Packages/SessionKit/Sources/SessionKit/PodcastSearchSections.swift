import Foundation

/// A section of the drawer's search results (#5449).
public enum PodcastSearchSection: String, Hashable, Sendable {
    case shows
    case episodes
}

/// How the drawer lays out one search answer (#5449 Design §2): up to two sections, Shows and Episodes, in the order
/// the answer says matched better. When both have results, Shows shows 3 and Episodes 5, each ending in "Show all N"
/// when there are more, until the listener expands it. A section alone shows everything. An empty section is left out.
public enum PodcastSearchSections {
    public static let showsCap = 3
    public static let episodesCap = 5

    public struct Section: Equatable, Sendable, Identifiable {
        public var kind: PodcastSearchSection
        public var shows: [SourceCandidate]
        public var episodes: [EpisodeSearchResult]
        /// "Show all N shows" or "Show all N episodes" when some rows are held back; nil otherwise.
        public var showAllTitle: String?

        public var id: PodcastSearchSection { kind }
        public var header: String { kind == .shows ? "Shows" : "Episodes" }
    }

    public static func sections(_ results: PodcastSearchResults, expanded: Set<PodcastSearchSection>) -> [Section] {
        let capped = !results.shows.isEmpty && !results.episodes.isEmpty
        var sections: [Section] = []
        if !results.shows.isEmpty {
            let limit = capped && !expanded.contains(.shows) ? showsCap : results.shows.count
            sections.append(Section(
                kind: .shows,
                shows: Array(results.shows.prefix(limit)),
                episodes: [],
                showAllTitle: results.shows.count > limit ? "Show all \(results.shows.count) shows" : nil
            ))
        }
        if !results.episodes.isEmpty {
            let limit = capped && !expanded.contains(.episodes) ? episodesCap : results.episodes.count
            sections.append(Section(
                kind: .episodes,
                shows: [],
                episodes: Array(results.episodes.prefix(limit)),
                showAllTitle: results.episodes.count > limit ? "Show all \(results.episodes.count) episodes" : nil
            ))
        }
        return results.showsFirst ? sections : sections.reversed()
    }
}
