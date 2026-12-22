import Foundation
import SessionKit

/// The preview a share link carries, made from the packet the sender is about to share (#487). Reading the verified
/// packet, not the draft on screen, keeps the link's page in step with what the friend's phone will import.
public enum ShareLinkPacketPreview {
    /// Words only: each Margin's approved transcript in the order they were made, the item's title and show, and the
    /// item's public web page when it has one. The packet's audio and any source text stay out.
    public static func preview(of package: VerifiedSpokenMarginsPackage) throws -> ShareLinkPreview {
        let item = package.manifest.item
        let texts = package.commentaryLayers
            .flatMap(\.interjections)
            .sorted { $0.createdAt < $1.createdAt }
            .map { $0.defaultRepresentation?.approvedTranscript ?? "" }
        return try ShareLinkPreviewBuilder.make(
            title: item.title,
            show: item.showTitle,
            pageURL: item.canonicalURL,
            enclosureURL: item.enclosureURL,
            marginTexts: texts
        )
    }

    /// What the sentence beside the link needs to know (#5264), from the same verified packet as the preview: the
    /// item's type, the Margins going (how many, and whether each is the sender's own voice), and whether the packet
    /// carries an audio address or the preview a public page.
    public static func facts(of package: VerifiedSpokenMarginsPackage, preview: ShareLinkPreview) -> ShareLinkMessage.Facts {
        let item = package.manifest.item
        let kinds = package.commentaryLayers
            .flatMap(\.interjections)
            .map { $0.defaultRepresentation?.kind }
        return ShareLinkMessage.Facts(
            itemType: item.itemType,
            notes: ShareLinkMessage.Notes(kinds: kinds),
            hasAudioOrPage: item.enclosureURL != nil || preview.source.url != nil
        )
    }

    /// Whether the `.spokenmargins` file goes in the same message as the link (owner, 2026-10-20): only when the friend
    /// has nothing to play from the link. A public web page is enough, and so is a public `https` audio address in the
    /// packet: the link's page plays an episode straight from its audio address, so an episode pasted from a feed with
    /// no page address of its own still goes as the link alone (#6206). The play check beside the sheet still says when
    /// that audio doesn't play, and Send as a file stays on the screen.
    ///
    /// The packet's audio address already passed the packet's own link check; it is judged again here, alone, so a
    /// doubt keeps the file in the message, never takes it out.
    public static func needsCompanionFile(of package: VerifiedSpokenMarginsPackage, preview: ShareLinkPreview) -> Bool {
        if preview.source.url != nil { return false }
        // Only an episode's page plays its audio address; any other item keeps the file (a doubt keeps it).
        let item = package.manifest.item
        guard item.itemType == .podcast else { return true }
        return !isPublicAudioAddress(item.enclosureURL)
    }

    /// A public `https` audio address the link's page can play: no access secret by the shared link check, no user,
    /// password or port, and a host anyone on the internet can look up (not `localhost`, a bare name, an IP address
    /// or a `.local` or home-network name, which a friend elsewhere can't reach).
    static func isPublicAudioAddress(_ value: String?) -> Bool {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              ShareableLinkPolicy.shareableLink(value) != nil,
              let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.port == nil,
              MapTextDisclosure.isPublicInternetHost(host) else { return false }
        return true
    }

    /// The words on the card Messages draws for the link (#5625): from the same verified packet, so the card counts
    /// every Margin going and names the sender the packet names.
    public static func card(of package: VerifiedSpokenMarginsPackage, preview: ShareLinkPreview) -> ShareLinkCard {
        let kinds = package.commentaryLayers.flatMap(\.interjections).map { $0.defaultRepresentation?.kind }
        return ShareLinkCard.make(
            preview: preview,
            marginCount: kinds.count,
            voiceCount: kinds.filter(ShareLinkMessage.Notes.isSendersVoice).count,
            senderName: package.manifest.senderDisplayLabel
        )
    }

    /// Reads the packet file once and builds its preview and the sentence's facts. The audio is extracted into
    /// `scratch` and left for the caller to delete.
    public static func read(ofPackageAt url: URL, scratch: URL) throws -> (preview: ShareLinkPreview, facts: ShareLinkMessage.Facts) {
        let package = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: scratch)
        let preview = try preview(of: package)
        return (preview, facts(of: package, preview: preview))
    }

    /// Reads the packet file and builds its preview. The audio is extracted into `scratch` and left for the caller
    /// to delete.
    public static func preview(ofPackageAt url: URL, scratch: URL) throws -> ShareLinkPreview {
        try read(ofPackageAt: url, scratch: scratch).preview
    }
}
