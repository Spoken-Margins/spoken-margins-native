import Foundation

extension FeedEntry {
    /// The ids of the Library items that could be this entry's episode when a pending packet is recovered from a
    /// feed (#454), judged from their summaries alone (#2506), in the summaries' order. The audio link names the
    /// episode. A GUID alone does not (some feeds reuse short ones), so it needs the title beside it. A summary has
    /// no GUID, so any item with the same title passes when the entry has a GUID, and the caller loads just those
    /// items to compare the GUID. Never leaves out an item the full rule keeps.
    public func recoveryCandidateItemIDs(among summaries: [LibraryItemSummary]) -> [String] {
        summaries.filter { summary in
            if let audioURL, summary.media?.url == audioURL { return true }
            guard episodeGUID != nil else { return false }
            return Self.recoveryTitlesAgree(summary.title, title)
        }.map(\.id)
    }

    /// Recovery's title rule: the same title, trimmed and lowercased, whole or as a packet cuts it (`SharedItemTitle`),
    /// so an item added from a packet with a cut title is the feed entry with the full one.
    public static func recoveryTitlesAgree(_ first: String, _ second: String) -> Bool {
        SharedItemTitle.agree(first, second) { one, other in
            one.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                == other.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }
}
