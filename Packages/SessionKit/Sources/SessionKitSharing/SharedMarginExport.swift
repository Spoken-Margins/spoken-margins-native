import Foundation
import SessionKit

/// Pure sender rules for reviewed Margin packets.
public enum SharedMarginExport {
    /// The one map a packet carries: the one the item plays (its resolved projection's), else the newest stored.
    /// Every stored proposal used to travel, one manifest descriptor each, and old Listening Edition revisions piled
    /// up in the store (#2118).
    ///
    /// `item` is the source the map describes: its model-written scene titles and summaries leave the device only
    /// when it carries a public-source mark (#3449, `MapTextDisclosure`). There is no overload without it.
    ///
    /// `mediaChapters` are the item's saved chapters: a map of on-device chapter summaries (#2060) never leaves the phone,
    /// so when it is the current map the packet carries none, and a friend gets the publisher's chapters as before.
    public static func mapProposals(
        _ proposals: [PortableListeningMapProposalArtifact], currentProposalID: String?, for item: Item,
        mediaChapters: [MediaTimelineChapter]
    ) -> [PortableListeningMapProposalArtifact] {
        mapProposals(sendable(proposals, currentProposalID: currentProposalID, mediaChapters: mediaChapters), for: item)
    }

    /// How many scenes of the map a packet would carry stay on this phone because the source is not marked public, for the
    /// share review's note (#3449). Counts exactly what `mapProposals(_:currentProposalID:for:)` strips.
    /// A chapter-summary map (#2060) is not counted: it never travels, so the review says nothing about it.
    public static func withheldSceneCount(
        _ proposals: [PortableListeningMapProposalArtifact], currentProposalID: String?, for item: Item,
        mediaChapters: [MediaTimelineChapter]
    ) -> Int {
        MapTextDisclosure.withheldSceneCount(
            sendable(proposals, currentProposalID: currentProposalID, mediaChapters: mediaChapters), for: item)
    }

    /// The current map, unless it is a chapter-summary map that stays on this phone (#2060).
    private static func sendable(
        _ proposals: [PortableListeningMapProposalArtifact], currentProposalID: String?, mediaChapters: [MediaTimelineChapter]
    ) -> [PortableListeningMapProposalArtifact] {
        guard let current = currentProposal(in: proposals, currentProposalID: currentProposalID),
              !ChapterFollowingMap.staysOnDevice(proposal: current, projection: nil, publisherChapters: mediaChapters)
        else { return [] }
        return [current]
    }

    private static func currentProposal(in proposals: [PortableListeningMapProposalArtifact], currentProposalID: String?) -> PortableListeningMapProposalArtifact? {
        proposals.first { $0.id == currentProposalID }
            ?? proposals.max { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    public static func mapProposals(_ proposals: [PortableListeningMapProposalArtifact], for item: Item) -> [PortableListeningMapProposalArtifact] {
        // The app exports reviewed Margins and textual map proposals, not the
        // local/imported Skim audio. Do not reference unselected voice assets.
        MapTextDisclosure.proposals(proposals, for: item).map { proposal in
            PortableListeningMapProposalArtifact(
                id: proposal.id, schemaVersion: proposal.schemaVersion,
                languageCode: proposal.languageCode, createdAt: proposal.createdAt,
                generator: proposal.generator,
                scenes: proposal.scenes.map { scene in
                    PortableListeningMapScene(
                        id: scene.id, order: scene.order, title: scene.title,
                        summaryText: scene.summaryText, summaryAssetId: nil,
                        summaryProvenance: scene.summaryProvenance,
                        eligibility: scene.eligibility, eligibilityReason: scene.eligibilityReason,
                        startAnchor: scene.startAnchor, endAnchor: scene.endAnchor
                    )
                }
            )
        }
    }

    public static func itemTransport(
        item: Item,
        identity: SharedItemIdentity,
        isAppAuthored: Bool,
        confirmsPrivateRights: Bool
    ) -> ReviewedItemTransportSelection {
        if identity.canonicalURL != nil {
            return .reference
        }
        let text = item.text ?? ""
        // A meeting transcript is never embedded, whatever the sender confirms (#2997).
        if SharedItemTransportRule.allowsEmbeddedText(item),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isAppAuthored || confirmsPrivateRights {
            return .embeddedText(
                text: text,
                originalMediaType: identity.itemType.rawValue,
                rightsBasis: isAppAuthored ? .appAuthored : .senderConfirmedPrivateRights
            )
        }
        return .recipientSupplied
    }

    public static func anchor(
        for interjection: Interjection,
        item: Item,
        isNativeAudio: Bool,
        mediaChapters: [MediaTimelineChapter],
        machineEvidenceAssetIds: [String]
    ) -> PortableAnchorEvidence {
        let text = item.text ?? ""
        var startChar = interjection.anchor.startChar
        var endChar = interjection.anchor.endChar
        let exactText: String?
        if !isNativeAudio, endChar > startChar, startChar >= 0, endChar <= text.count {
            exactText = PointAnchorSpan.slice(text, startChar..<endChar)
        } else if !isNativeAudio, endChar == startChar, startChar >= 0, startChar <= text.count,
                  [.text, .transcript].contains(interjection.anchor.anchorType),
                  let span = PointAnchorSpan.span(in: text, at: startChar) {
            // A point on the item's own text (read to the end, or during a narration aside or overview): it travels as
            // the sentence starting there (the last one at the very end), quote and offsets together, so any build places
            // it (#5558). The start sent is the point, so the friend's copy plays it no earlier than the sender made it.
            startChar = span.lowerBound
            endChar = span.upperBound
            exactText = PointAnchorSpan.slice(text, span)
        } else {
            exactText = nil
        }
        let chapter = mediaChapters.last {
            $0.startMs <= (interjection.anchor.mediaTimeMs ?? -1)
        }?.title
        return PortableAnchorEvidence(
            anchorType: interjection.anchor.anchorType,
            startChar: isNativeAudio ? nil : startChar,
            endChar: isNativeAudio ? nil : endChar,
            exactText: exactText,
            prefix: interjection.anchor.anchorBefore,
            suffix: interjection.anchor.anchorAfter,
            mediaTimeMs: interjection.anchor.mediaTimeMs,
            roughPercent: interjection.roughPercent,
            transcriptSegmentId: interjection.anchor.transcriptSegmentId,
            chapterTitle: chapter,
            machineEvidenceAssetIds: machineEvidenceAssetIds
        )
    }

    public static func fileName(_ value: String) -> String {
        let normalized = value.replacingOccurrences(
            of: #"[^A-Za-z0-9._-]+"#,
            with: "-",
            options: .regularExpression
        ).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return String((normalized.isEmpty ? "Spoken-Margins" : normalized).prefix(80))
    }
}
