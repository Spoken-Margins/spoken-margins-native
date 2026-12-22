import Foundation

public enum SourceIdentityKind: String, Codable, Equatable, Sendable {
    case podcastFeed = "podcast_feed"
    case articleFeed = "article_feed"
    case website
}

public struct SourceIdentity: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: SourceIdentityKind
    public var canonicalURL: String
    public var host: String
    public var title: String?

    public init(id: String, kind: SourceIdentityKind, canonicalURL: String, host: String, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.canonicalURL = canonicalURL
        self.host = host
        self.title = title
    }
}

public struct SourceCandidateEvidence: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var source: SourceIdentity
    public var evidenceURL: String
    public var relation: String
    public var confidence: Double

    public init(id: String, source: SourceIdentity, evidenceURL: String, relation: String, confidence: Double) {
        self.id = id
        self.source = source
        self.evidenceURL = evidenceURL
        self.relation = relation
        self.confidence = confidence
    }
}

public enum FeedSubscriptionState: String, Codable, Equatable, Sendable {
    case active
    case muted
}

public struct FeedSubscription: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var source: SourceIdentity
    public var state: FeedSubscriptionState
    public var etag: String?
    public var lastModified: String?
    public var lastRefreshAt: Date?
    public var createdAt: Date
    /// Nil (every subscription saved before #466) means `.letMePick`. Build 29 ignores the key.
    public var newItemPolicy: FeedNewItemPolicy?

    public init(id: String, source: SourceIdentity, state: FeedSubscriptionState = .active, etag: String? = nil, lastModified: String? = nil, lastRefreshAt: Date? = nil, createdAt: Date = Date(), newItemPolicy: FeedNewItemPolicy? = nil) {
        self.id = id
        self.source = source
        self.state = state
        self.etag = etag
        self.lastModified = lastModified
        self.lastRefreshAt = lastRefreshAt
        self.createdAt = createdAt
        self.newItemPolicy = newItemPolicy
    }
}

public enum FeedEntryState: String, Codable, Equatable, Sendable {
    case unseen
    case seen
    case dismissed
    case imported
}

public struct FeedEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var subscriptionId: String
    public var canonicalURL: String
    public var audioURL: String?
    public var title: String
    public var author: String?
    public var summary: String?
    public var publishedAt: Date?
    public var state: FeedEntryState
    /// Full feed text retained for confirmed narration; Build 29 ignores the optional keys.
    public var fullBody: String?
    /// Feed generator used to limit provider metadata lookups to that provider.
    public var publisherPlatform: String?
    /// Affirmative evidence from the current post, never inferred from transcript length.
    public var publisherNarrationConfirmed: Bool?
    /// True when the confirmed narration is Substack's automatic voice, not the author's voiceover (#1616).
    /// Nil for entries saved before; Build 29 and 30 ignore the key.
    public var publisherNarrationGenerated: Bool?
    public var bodyWordCount: Int?
    public var audioDurationMs: Int?
    /// The feed's GUID as written; nil for entries saved before #177 until refresh.
    public var episodeGUID: String?
    /// When this app first saw the entry (#1589). The entries a feed already had when it was followed
    /// carry the follow moment itself, so even one with no publish date reads as back catalogue
    /// (`FollowBaseline`). Nil for entries saved before; Build 29 and 30 ignore the key.
    public var firstSeenAt: Date?
    /// The feed blocks this episode or its whole show from directories (`<itunes:block>Yes</itunes:block>`, #5340).
    /// True or nil; nil for entries saved before, until the next refresh. Builds 34 and 36 ignore the key.
    public var publisherBlocked: Bool? = nil
    /// The entry came from a feed whose own address holds an access secret (#168, #5340), so its audio link is that
    /// subscriber's even when it looks ordinary. True or nil. Builds 34 and 36 ignore the key.
    public var fromPrivateFeed: Bool? = nil
    /// The episode's `<podcast:transcript>` links from the feed (#6159), passed on when the episode is added, since its
    /// bare audio address resolves with none. Nil for entries saved before, until a refresh that finds the feed changed
    /// (a 304 keeps the stored entries); older builds ignore the key.
    public var transcriptLinks: [SourceTranscriptLink]? = nil
    /// The chapters the episode's show notes list, read from the notes as the feed wrote them (#6304), since `summary`
    /// is stored on one line. Nil for entries saved before, until a refresh that finds the feed changed; older builds
    /// ignore the key.
    public var descriptionChapters: PublisherChapterCollection? = nil

    public init(id: String, subscriptionId: String, canonicalURL: String, audioURL: String? = nil, title: String, author: String? = nil, summary: String? = nil, publishedAt: Date? = nil, state: FeedEntryState = .unseen, bodyWordCount: Int? = nil, fullBody: String? = nil, publisherPlatform: String? = nil, publisherNarrationConfirmed: Bool? = nil, publisherNarrationGenerated: Bool? = nil, audioDurationMs: Int? = nil, episodeGUID: String? = nil, firstSeenAt: Date? = nil) {
        self.id = id
        self.subscriptionId = subscriptionId
        self.canonicalURL = canonicalURL
        self.audioURL = audioURL
        self.title = title
        self.author = author
        self.summary = summary
        self.publishedAt = publishedAt
        self.state = state
        self.fullBody = fullBody
        self.publisherPlatform = publisherPlatform
        self.publisherNarrationConfirmed = publisherNarrationConfirmed
        self.publisherNarrationGenerated = publisherNarrationGenerated
        self.bodyWordCount = bodyWordCount
        self.audioDurationMs = audioDurationMs
        self.episodeGUID = episodeGUID
        self.firstSeenAt = firstSeenAt
    }

    /// Fills the episode identity an item added from this entry is missing: the GUID, the followed
    /// show's title, the publish date, the feed's description and, for recorded audio, the feed's stated length
    /// (#4186). Values the item already has are kept; a stored 0 counts as no length.
    ///
    /// `liftsFeedBlock`: only the listener's own add from a followed show may take a feed block off (#6109, Design
    /// default 4). Every other caller (an automatic add, recovering a friend's episode, tasters) leaves a block on.
    public func fillEpisodeIdentity(of item: inout Item, showTitle: String?, liftsFeedBlock: Bool = false) {
        if item.episodeGUID == nil { item.episodeGUID = Self.nonEmpty(episodeGUID) }
        if item.showTitle == nil { item.showTitle = Self.nonEmpty(showTitle) }
        if item.publishedAt == nil, let publishedAt {
            item.publishedAt = ISO8601DateFormatter().string(from: publishedAt)
        }
        if item.descriptionText == nil { item.descriptionText = ItemMetadata.plainDescription(from: summary) }
        if item.episodeLinks == nil {
            // An episode with no link of its own carries its audio address as the link (#179): that isn't a page.
            let pageLink = canonicalURL == audioURL ? nil : canonicalURL
            item.episodeLinks = EpisodeLinkedTextPage.episodeLinks(pageLink: pageLink, descriptionHTML: summary)
        }
        // A private feed only ever adds (#5340). A feed block is the publisher's to take off: on the listener's own
        // add, an entry from a read of the feed that found no block (an explicit false, written since #6109) lifts it;
        // an entry with no answer, as stored before, keeps it.
        if publisherBlocked == true {
            item.publisherBlocked = true
        } else if publisherBlocked == false, liftsFeedBlock {
            item.publisherBlocked = nil
        }
        if fromPrivateFeed == true { item.fromPrivateFeed = true }
        if let media = item.media, PlayableLength.ms(media: media) == nil,
           media.sourceType == .nativeMediaFile || media.sourceType == .remoteStream,
           let stated = audioDurationMs, stated > 0 {
            item.media?.durationMs = stated
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

public enum FeedRefreshStatus: String, Codable, Equatable, Sendable {
    case idle
    case refreshing
    case notModified = "not_modified"
    case succeeded
    case failed
}

public struct FeedRefreshState: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var subscriptionId: String
    public var status: FeedRefreshStatus
    public var checkedAt: Date
    public var redactedHost: String
    public var errorCode: String?

    public init(id: String, subscriptionId: String, status: FeedRefreshStatus, checkedAt: Date = Date(), redactedHost: String, errorCode: String? = nil) {
        self.id = id
        self.subscriptionId = subscriptionId
        self.status = status
        self.checkedAt = checkedAt
        self.redactedHost = redactedHost
        self.errorCode = errorCode
    }
}

public enum SourceSuggestionDecisionKind: String, Codable, Equatable, Sendable {
    case prompted
    case accepted
    case notNow = "not_now"
    case neverSuggest = "never_suggest"
}

public struct SourceSuggestionDecision: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var sourceId: String
    public var decision: SourceSuggestionDecisionKind
    public var decidedAt: Date
    public var suppressUntil: Date?
    public var lastPromptAt: Date?

    public init(id: String, sourceId: String, decision: SourceSuggestionDecisionKind, decidedAt: Date = Date(), suppressUntil: Date? = nil, lastPromptAt: Date? = nil) {
        self.id = id
        self.sourceId = sourceId
        self.decision = decision
        self.decidedAt = decidedAt
        self.suppressUntil = suppressUntil
        self.lastPromptAt = lastPromptAt
    }

    /// One decision per source, so its id comes from the source id.
    public init(sourceId: String, decision: SourceSuggestionDecisionKind, decidedAt: Date = Date(), suppressUntil: Date? = nil, lastPromptAt: Date? = nil) {
        self.init(id: "suggestion-\(sourceId)", sourceId: sourceId, decision: decision, decidedAt: decidedAt, suppressUntil: suppressUntil, lastPromptAt: lastPromptAt)
    }
}

/// When an item offers Follow, and what its Follow action says (B2 M1, #243, #280).
///
/// Follow is offered only once feed discovery has found a feed. Deciding from the item alone
/// showed Follow for things that can't be followed: a file from the phone, a site with no feed.
/// And the label changed when the suggestion card later named the publication.
public enum ManualFollowPolicy {
    /// Items that came from the listener's own files or from the app itself. Even when a file
    /// names a web source (a Markdown `source:` line), the item is the file, not a feed entry.
    static let nonFollowableReferenceTypes: Set<String> = [
        "file", "epub", "audiobook", "manual", "guided_onboarding", "spoken_margins_package", TranscriptItemText.referenceType
    ]

    /// Whether to look for a feed for this item. This never shows Follow by itself: see ``offer``.
    public static func shouldDiscoverFeed(
        itemId: String,
        mediaType: String,
        sourceURL: String?,
        sourceReference: String?,
        sourceReferenceType: String?
    ) -> Bool {
        guard ["podcast", TargetType.transcriptBackedMedia.rawValue, "text"].contains(mediaType.lowercased()) else {
            return false
        }
        // A Listening Edition is a prepared copy of a source, not the source (#280).
        if itemId.hasPrefix(ListeningEdition.itemIDPrefix) { return false }
        if let type = sourceReferenceType?.lowercased(), nonFollowableReferenceTypes.contains(type) { return false }
        return [sourceURL, sourceReference].contains { value in
            guard let value, let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
            return url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
        }
    }

    /// The link to discover a feed from, or nil when the item isn't worth a lookup.
    public static func discoveryURL(for item: some LibraryItemFields) -> URL? {
        guard shouldDiscoverFeed(
            itemId: item.id, mediaType: item.mediaType, sourceURL: item.sourceURL,
            sourceReference: item.externalReference, sourceReferenceType: item.externalReferenceType
        ), let reference = item.sourceURL ?? item.externalReference,
              let url = URL(string: reference), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// The Follow action for an item once discovery has run. Nil, so no Follow, when no feed was found.
    public static func offer(itemId: String, mediaType: String, candidates: [SourceCandidateEvidence]) -> FollowOffer? {
        guard !candidates.isEmpty else { return nil }
        // One feed: name it exactly as the suggestion card does, so the label never changes under
        // the listener (#280). Several feeds open a chooser, so name the kind instead.
        let noun = mediaType.lowercased() == "text" ? "Publication" : "Podcast"
        let label = candidates.count == 1 ? candidates[0].displayName : noun
        return FollowOffer(
            itemId: itemId,
            mediaType: mediaType,
            candidates: candidates,
            title: "Follow \(label)",
            followingTitle: "Following \(label)…",
            symbol: buttonSymbol(mediaType: mediaType)
        )
    }

    public static func buttonSymbol(mediaType: String) -> String {
        mediaType.lowercased() == "text" ? "newspaper" : "dot.radiowaves.left.and.right"
    }
}

/// A Follow action backed by at least one discovered feed.
public struct FollowOffer: Equatable, Sendable {
    public let itemId: String
    public let mediaType: String
    public let candidates: [SourceCandidateEvidence]
    public let title: String
    public let followingTitle: String
    public let symbol: String
}

public extension SourceCandidateEvidence {
    /// A Substack profile's primary publication. A writer can run several, so it is an
    /// "Is this it?" candidate (I1) that the listener confirms even when it is the only one.
    static let substackProfileRelation = "substack_profile_primary"

    /// How Follow names this feed: its title, or its host when the feed has no usable title.
    var displayName: String {
        let title = source.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? source.host : title
    }

    /// Confirm before following, even as the only candidate.
    var needsConfirmation: Bool { relation == Self.substackProfileRelation }

    /// The suggestion card shows this feed's address under its name when another candidate has the
    /// same title, so the listener can tell the two apart (#3817).
    func showsFeedURL(among candidates: [SourceCandidateEvidence]) -> Bool {
        candidates.filter { $0.source.title == source.title }.count > 1
    }
}
