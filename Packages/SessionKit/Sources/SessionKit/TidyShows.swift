import Foundation

/// A link or a name as an AI brief may carry it. A brief is copied or shared into someone else's chat, so a link goes
/// only when `ShareableLinkPolicy` lets it leave the phone, as for every other export.
public enum AIBriefLink {
    /// `link` as a brief may carry it, or nil. There is no item here to ask about a Substack file, so one of those
    /// stays on the phone too (`ShareableLinkPolicy.needsFeedVerdict`).
    public static func sendable(_ link: String?) -> String? {
        guard let trimmed = link?.trimmingCharacters(in: .whitespacesAndNewlines),
              let shareable = ShareableLinkPolicy.shareableLink(trimmed),
              !ShareableLinkPolicy.needsFeedVerdict(shareable) else { return nil }
        return shareable
    }

    /// A title as a brief or the screen may say it. A title that reads as a web address (something saved with its link
    /// for a name) is said as its site, and so is a private link among other words.
    public static func name(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(where: \.isWhitespace) else { return isAddress(trimmed) ? site(trimmed) : title }
        let words = title.components(separatedBy: " ")
        let isPrivate = { (word: String) in isAddress(word) && ShareableLinkPolicy.shareableLink(withScheme(word)) == nil }
        guard words.contains(where: isPrivate) else { return title }
        return words.map { isPrivate($0) ? site($0) : $0 }.joined(separator: " ")
    }

    /// "https://…", or a site with a path or query and no scheme. "AC/DC", "9.5/10" and "St.Louis/Memphis" are not.
    private static func isAddress(_ text: String) -> Bool {
        text.contains("://") || text.range(of: #"^[^/?]+\.[a-z]{2,}(:\d+)?[/?]."#, options: .regularExpression) != nil
            // "Feeds.Example.Org/rss?key=…": capitals are fine in a site when the rest is plainly a query.
            || text.range(of: #"^[^/?\s]+\.[A-Za-z]{2,}(:\d+)?/[^?]*\?[^=]+=."#, options: .regularExpression) != nil
    }

    private static func withScheme(_ address: String) -> String {
        address.contains("://") ? address : "https://" + address
    }

    private static func site(_ address: String) -> String {
        let host = URLComponents(string: withScheme(address))?.host ?? ""
        return host.isEmpty ? "a private link" : host
    }
}

/// The followed shows as Tidy my shows sees them: which ones its brief lists, which ones stay on the phone because
/// their feed link is private, and the words that say so. The tile, the brief, the line under it and the cover picture
/// all read this one value, on the iPhone and on Android.
public struct TidyShows: Equatable, Sendable {
    /// The shows the brief lists, the most recently followed first, at most `AIBriefJob.maxTidyShows`.
    public let listed: [FeedSubscription]
    /// The names of the shows left out, the most recently followed first. Never their links.
    public let leftOut: [String]
    public let followCount: Int

    public static let allPrivate = "All your shows are private feeds"

    public init(subscriptions: [FeedSubscription]) {
        let recent = subscriptions.sorted { $0.createdAt > $1.createdAt }
        // Private shows go before the cap, so they never take a public show's place.
        let isPublic = { (show: FeedSubscription) in ShareableLinkPolicy.shareableLink(show.source.canonicalURL) != nil }
        listed = Array(recent.filter(isPublic).prefix(AIBriefJob.maxTidyShows))
        leftOut = recent.filter { !isPublic($0) }.map { AIBriefLink.name(FollowingShowRows.displayTitle(of: $0)) }
        followCount = subscriptions.count
    }

    /// The listed shows as the prompt writes them: each link is the feed exactly as the app follows it.
    public var shows: [AssistantSetupPrompt.Show] {
        listed.map { AssistantSetupPrompt.Show(title: FollowingShowRows.displayTitle(of: $0), url: $0.source.canonicalURL) }
    }

    /// The one brief that carries the listener's own data says so: "The brief lists the names and links of the 23 shows
    /// you follow.", or "… of 12 of the 13 shows you follow." when some stay behind.
    public var privacyLine: String {
        guard followCount > 0 else { return AIBriefJob.tidyNeedsFollows + "." }
        guard !listed.isEmpty else { return Self.allPrivate + "." }
        let what = listed.count == 1 ? "name and link" : "names and links"
        guard listed.count < followCount else { return "The brief lists the \(what) of the \(followCount) \(followCount == 1 ? "show" : "shows") you follow." }
        return "The brief lists the \(what) of \(listed.count) of the \(followCount) shows you follow."
    }

    /// "1 private feed is left out: its link works like a password.", or nil when nothing is.
    public var leftOutSentence: String? {
        switch leftOut.count {
        case 0: nil
        case 1: "1 private feed is left out: its link works like a password."
        default: "\(leftOut.count) private feeds are left out: their links work like a password."
        }
    }

    /// "Back Room", "Back Room and Supporters Hour", "Back Room, Supporters Hour and 2 more".
    public var leftOutNames: String {
        switch leftOut.count {
        case 0: ""
        case 1: leftOut[0]
        case 2: "\(leftOut[0]) and \(leftOut[1])"
        default: "\(leftOut[0]), \(leftOut[1]) and \(leftOut.count - 2) more"
        }
    }

    /// The iPhone's second line under the brief.
    public var leftOutLine: String? {
        leftOutSentence.map { "\($0) You can add \(leftOutNames) to the collection yourself." }
    }

    /// Android's note over the copy button, and whether there is anything to copy.
    public var note: (text: String, canCopy: Bool) {
        guard !listed.isEmpty else { return (privacyLine, false) }
        guard let leftOutSentence else { return (privacyLine, true) }
        return ("\(privacyLine) \(leftOutSentence) Left out: \(leftOutNames).", true)
    }
}
