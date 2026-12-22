import Foundation

/// A stop layer (#5475): the stops a listener's AI, or a person, marked on a long article, stored as an imported layer
/// of silent written Margins so Skim, the Margins pane and the card take them as they take a friend's silent Margins
/// (#4934). Nothing in the database says so but the layer's `packageDigest`, which starts `ai-stops:` or
/// `person-stops:`; there is no new table, column or packet field.
///
/// These are the only readers of that prefix (a scan test fails on the literal anywhere else). Every friend path asks
/// `isStopLayer`: no reply is offered to a stop, a stop layer never goes into a packet, an export or a share link, its
/// read-aloud switch is hidden, "Margins off for this listen" leaves it on, and the item screen and the card name it as
/// stops, not as a friend.
extension ImportedCommentaryLayer {
    static let aiStopsDigestPrefix = "ai-stops:"
    static let personStopsDigestPrefix = "person-stops:"

    /// The digest prefix for a stop layer made by `maker`.
    public static func stopLayerDigestPrefix(_ maker: StopLayerReply.Maker) -> String {
        switch maker {
        case .ai: aiStopsDigestPrefix
        case .person: personStopsDigestPrefix
        }
    }

    /// Whether this layer holds stops rather than a friend's Margins.
    public var isStopLayer: Bool { stopMaker != nil }

    /// Who made this stop layer, or nil when it is a friend's layer.
    public var stopMaker: StopLayerReply.Maker? {
        if packageDigest.hasPrefix(Self.aiStopsDigestPrefix) { return .ai }
        if packageDigest.hasPrefix(Self.personStopsDigestPrefix) { return .person }
        return nil
    }

    /// The contributor's name as the stop layer shows it ("Claude"), "your AI" when the reply named nobody.
    public var stopContributorName: String {
        let label = displayLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !label.isEmpty { return label }
        return stopMaker == .person ? "a friend" : "your AI"
    }

    /// Whether this layer is live and switched on: a stop layer that Skim, the ticks and the card use.
    public var isLiveStopLayer: Bool { isStopLayer && deletedAt == nil && isEnabled }

    /// The stop set Find the good parts manages among an item's `layers`: the one whose card was tapped (`layerId`) while
    /// it is live, else the newest live set (the ⋯ row, or a tapped set removed since).
    public static func stopSetToManage(in layers: [ImportedCommentaryLayer], layerId: String?) -> ImportedCommentaryLayer? {
        let live = layers.filter(\.isLiveStopLayer)
        if let layerId, let tapped = live.first(where: { $0.id == layerId }) { return tapped }
        return live.max { $0.importedAt < $1.importedAt }
    }

    /// `isStopLayer` for the store's grouped reads, which count friends' Margins in SQL and never decode a layer: a
    /// condition on a layer row aliased `layer` that keeps only friends' layers. A layer with no digest is a friend's.
    public static let notAStopLayerSQL: String = {
        let digest = "COALESCE(CASE WHEN json_valid(layer.payload) THEN json_extract(layer.payload, '$.packageDigest') END, '')"
        return [aiStopsDigestPrefix, personStopsDigestPrefix]
            .map { "\n          AND substr(\(digest), 1, \($0.count)) <> '\($0)'" }
            .joined()
    }()
}

extension ImportedCommentaryInterjection {
    /// The scoped-id prefix of a stop the AI marked as heard before (#5872): `heard-stop-3`. Stop sets never travel, so
    /// the mark needs no column.
    public static let heardStopPrefix = "heard-"

    /// A stop the AI says repeats something the listener has already heard: an offer to skip, never a skip.
    public var isHeardStop: Bool { packageScopedId.hasPrefix(Self.heardStopPrefix) }

    /// The scoped-id prefix of a stop that marks where its source's useful part ends (#6468): `end-stop-4`. Like
    /// `heardStopPrefix`, it needs no column because stop sets never travel; an older build reads it as an ordinary stop.
    public static let endStopPrefix = "end-"

    /// Where the AI says the source's useful part ends: the rest repeats or drifts. The card offers to move on; it is
    /// never a place Next Stop or Skim goes to, and nothing skips by itself.
    public var isEndStop: Bool { packageScopedId.hasPrefix(Self.endStopPrefix) }
}

extension MarginReplyLink {
    /// A link whose parent is a stop (#5475). No reply is offered to a stop, and a packet never carries such a link: its
    /// digest is no packet's, and a recipient's reader refuses the whole packet for it.
    public var namesAStop: Bool {
        parentPackageDigest.hasPrefix(ImportedCommentaryLayer.aiStopsDigestPrefix)
            || parentPackageDigest.hasPrefix(ImportedCommentaryLayer.personStopsDigestPrefix)
    }
}

extension Array where Element == ImportedCommentaryLayer {
    /// The layers a friend sent: every layer but the stop layers. What goes into packets, exports, reply offers and the
    /// friend counts.
    public var friendLayers: [ImportedCommentaryLayer] { filter { !$0.isStopLayer } }
}
