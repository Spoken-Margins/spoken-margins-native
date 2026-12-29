import SwiftUI
import SessionKit

/// Where the listener is now, for the current card's line (#3862): the clock and percent on media, the percent on text.
/// Built from the playback snapshot only while the Timeline's item is the one playing.
struct TimelineCurrentPosition: Equatable {
    var isMedia: Bool
    var ms: Int?
    var percent: Int?

    func line(for currentLabel: String) -> String {
        TimelinePositionLabel.currentLine(currentLabel: currentLabel, currentMs: ms, percent: percent, isMedia: isMedia)
    }
}

/// The canonical row list for standalone Timeline and its playback window (#448).
/// A chapter row folds and unfolds the rows under it (#3895); `folding` says which are folded.
///
/// A plain stack, never a lazy one (#6988; the screen that holds it says why), so every row up to `rowLimit` is built. What
/// a row must not do before the listener reaches it, such as fetching its picture, waits for the row to be on screen.
/// Equatable on what is drawn, so a playback tick that changes no words redraws nothing however long the rail is.
struct PlaybackTimelineListView<Details: View>: View, Equatable {
    let entries: [TimelineRailEntry]
    let currentIDs: Set<String>
    /// How many of the rows that aren't folded away to build, from the top.
    var rowLimit = Int.max
    var folding = TimelineChapterFolding()
    var toggleChapter: (String) -> Void = { _ in }
    /// Added to the current card's line, so the listener can compare their place with the cards' (#3862).
    var currentPosition: TimelineCurrentPosition? = nil
    /// The link runs opened past their first four rows, and the call that opens or closes one (#5537).
    var expandedLinkRuns: Set<String> = []
    var toggleLinkRun: (String) -> Void = { _ in }
    let perform: (TimelineRailEntry.Action) -> Void
    /// Opens the picture of a table or figure row at full screen (#3895).
    var openClip: (TimelineSourceContent.Entry) -> Void = { _ in }
    @ViewBuilder var details: (TimelineRailEntry.Action) -> Details
    @Environment(\.timelineClips) private var clips
    /// Saved live-session photos on the listener's own Margin cards (#4180). Named `photoIndex` because `index` is the
    /// row's position below.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared

    var body: some View {
        let rows = entries.map(\.foldingRow)
        let foldable = Set(TimelineChapterFolding.members(in: rows).keys)
        let visibleIDs = Set(folding.visibleRows(in: rows).map(\.id))
        let visible = entries.filter { visibleIDs.contains($0.id) }
        VStack(spacing: 0) {
            ForEach(Array(visible.prefix(rowLimit).enumerated()), id: \.element.id) { index, entry in
                let summary = folding.summary(forChapter: entry.id, in: rows, currentIDs: currentIDs)
                let canFold = foldable.contains(entry.id)
                // 8 pt between a chapter card and its fold control, so a near miss on the control doesn't jump playback (#4778).
                HStack(alignment: .top, spacing: 8) {
                    if case .linkRun(let run) = entry.action {
                        // A run is one card with its own controls (#5537): each row opens its link and carries that link's
                        // long-press menu and VoiceOver actions, so the card itself has none.
                        TimelineLinkRunRow(entry: entry, run: run, isFirst: index == 0, isLast: index == visible.count - 1,
                                           isExpanded: expandedLinkRuns.contains(run.id),
                                           open: { perform(.sourceElement($0)) },
                                           toggleExpanded: { toggleLinkRun(run.id) },
                                           menu: { details(.sourceElement($0)) })
                            .equatable()
                    } else {
                        TimelineRailRow(entry: entry, isCurrent: currentIDs.contains(entry.id),
                                        isFirst: index == 0, isLast: index == visible.count - 1,
                                        hidden: summary,
                                        clip: TimelineRowClip(entry: entry, in: clips),
                                        photo: ownMarginPhoto(entry),
                                        // Only the current card carries the position, so a playback tick redraws one row.
                                        currentLine: currentIDs.contains(entry.id) ? currentPosition?.line(for: entry.currentLabel) : nil,
                                        action: { perform(entry.action) },
                                        openClip: {
                                            if case .sourceText(let source) = entry.action { openClip(source) }
                                        })
                            .equatable()
                            .contextMenu { details(entry.action) }
                            // The same actions for VoiceOver and Switch Control, which can't long-press (#1917), and on a chapter
                            // that can fold, folding it without finding the control (#4778). One modifier, the chain the long-press
                            // menu had when it last dismissed normally (#4778).
                            .accessibilityActions {
                                details(entry.action)
                                if canFold {
                                    Button(TimelineRowLines.rowFoldActionName(isFolded: summary != nil)) { toggleChapter(entry.id) }
                                }
                            }
                            .accessibilityIdentifier(entry.accessibilityIdentifier)
                    }
                    if canFold {
                        ChapterFoldButton(title: entry.title, summary: summary) { toggleChapter(entry.id) }
                            .accessibilityIdentifier("timeline.chapter.fold.\(entry.id)")
                    }
                }
                .id(entry.id)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline.rail")
    }

    /// The closures are left out: they act on the screen's live state. The position counts only as the words it prints.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowLimit == rhs.rowLimit && lhs.currentIDs == rhs.currentIDs && lhs.folding == rhs.folding
            && lhs.expandedLinkRuns == rhs.expandedLinkRuns && lhs.entries == rhs.entries && lhs.currentLines == rhs.currentLines
    }

    nonisolated private var currentLines: [String?] {
        entries.filter { currentIDs.contains($0.id) }.map { currentPosition?.line(for: $0.currentLabel) }
    }
}

/// The control that folds a chapter (#4778): a down chevron when open, and the hidden count with a right chevron when
/// folded ("3 ›"), so the count needs no line of its own in the card. The chapter row itself still jumps there when tapped.
private struct ChapterFoldButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    /// Non-nil when the chapter is folded.
    let summary: TimelineChapterFolding.HiddenSummary?
    let action: () -> Void

    var body: some View {
        let isFolded = summary != nil
        Button(action: action) {
            (dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 2))
                : AnyLayout(HStackLayout(spacing: 4))) {
                if let summary {
                    Text(summary.countText)
                }
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
            }
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(AppColors.secondaryText)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Short, so the chapter's title isn't read twice in a row; the count is read once, here (#4778).
        .accessibilityLabel(TimelineRowLines.foldLabel(isFolded: isFolded))
        .accessibilityValue(TimelineRowLines.foldValue(summary: summary))
        .accessibilityInputLabels(TimelineRowLines.foldInputLabels(isFolded: isFolded, title: title).map { Text($0) })
    }
}

extension TimelineRailEntry {
    /// What chapter folding needs to know about this row. Chapters, from the source or from a podcast's own
    /// chapter list, open a section; scenes, Margins, figures and the rest sit inside the chapter they fall in.
    var foldingRow: TimelineChapterFolding.Row {
        let isChapter: Bool
        switch action {
        case .chapter, .mediaChapter: isChapter = true
        default: isChapter = false
        }
        return .init(id: id, isChapter: isChapter, isNew: isNew)
    }
}

extension PlaybackTimelineListView {
    /// The photo of the listener's own Margin card (`.margin`); a friend's (`.sharedMargin`) and every other card get none.
    fileprivate func ownMarginPhoto(_ entry: TimelineRailEntry) -> LiveSessionPhoto? {
        guard case .margin(let row) = entry.action else { return nil }
        return photoIndex.photo(for: row.interjection)?.photo
    }
}

struct TimelineRailRow: View, Equatable {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entry: TimelineRailEntry
    let isCurrent: Bool
    let isFirst: Bool
    let isLast: Bool
    /// Set when this chapter is folded: what its hidden rows hold (#3895).
    var hidden: TimelineChapterFolding.HiddenSummary? = nil
    /// Set when this table or figure has a picture saved (#3895).
    var clip: TimelineRowClip? = nil
    /// Set on the listener's own Margin card when it came from a live session with a photo (#4180). A Margin has no clip,
    /// so the two never show together.
    var photo: LiveSessionPhoto? = nil
    /// The current card's line with the listener's position (#3862); nil on other cards, and the label alone when unknown.
    var currentLine: String? = nil
    let action: () -> Void
    var openClip: () -> Void = {}
    /// The clip's picture once read. Read by the card, which is always there: a watcher on the hidden picture never ran
    /// (#6255). Not part of `==`: it is this row's own state.
    @State private var clipImage: UIImage?
    /// Which picture `clipImage` is (`TimelineRowClip.key`), so a row that comes back on screen keeps it.
    @State private var clipImageKey: String?
    /// The row has been on screen, so its picture may be read (#6988): the rail builds every row, seen or not.
    @State private var wasSeen = false

    /// Spelled out because the private environment property keeps the memberwise init private; the size test builds rows.
    init(entry: TimelineRailEntry, isCurrent: Bool, isFirst: Bool, isLast: Bool,
         hidden: TimelineChapterFolding.HiddenSummary? = nil, clip: TimelineRowClip? = nil, photo: LiveSessionPhoto? = nil,
         currentLine: String? = nil, action: @escaping () -> Void, openClip: @escaping () -> Void = {}) {
        self.entry = entry
        self.isCurrent = isCurrent
        self.isFirst = isFirst
        self.isLast = isLast
        self.hidden = hidden
        self.clip = clip
        self.photo = photo
        self.currentLine = currentLine
        self.action = action
        self.openClip = openClip
    }

    private var role: TimelineRowRole { entry.rowRole }
    private var lines: TimelineRowLines { TimelineRowLines(role: role) }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.isCurrent == rhs.isCurrent && lhs.isFirst == rhs.isFirst && lhs.isLast == rhs.isLast
            && lhs.hidden == rhs.hidden && lhs.clip == rhs.clip && lhs.photo == rhs.photo && lhs.currentLine == rhs.currentLine
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !dynamicTypeSize.isAccessibilitySize {
                // On a compact card the dot lines up with its first line (#4778).
                if entry.showsCorner {
                    TimelineRailSpine(isFirst: isFirst, isLast: isLast, markerTop: lines.isCompact ? 14 : 20) { railMarker }
                } else {
                    // A Margin whose reply is gone has no place on the item's line, so it draws no spine: the rail ends at
                    // the row above (#5624 Design, F).
                    Color.clear.frame(width: 30)
                }
            }

            if lines.isCompact {
                Button(action: action) {
                    compactCard
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .cardChrome(fill: surfaceColor, stroke: stroke, cornerRadius: 14)
                }
                .buttonStyle(.plain)
                .padding(.leading, leadingIndent)
                .padding(.bottom, entry.endsNestedGroup ? 14 : 6)
            } else {
                Button(action: action) {
                    fullCard
                        .padding(15)
                        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                        .cardChrome(fill: surfaceColor, stroke: stroke, cornerRadius: 17)
                }
                .buttonStyle(.plain)
                .padding(.leading, leadingIndent)
                .padding(.bottom, entry.endsNestedGroup ? 14 : 12)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        // A chapter is a heading too, so the headings rotor jumps between chapters (#4778).
        .accessibilityAddTraits(lines.isHeader ? AccessibilityTraits([.isButton, .isHeader]) : AccessibilityTraits.isButton)
        .accessibilityAction { action() }
    }

    /// A reply in a Margin thread steps in 20 pt per level, and a reply's own chapters and Margins one step more (#5624).
    /// The spine stays outside the indent. At accessibility sizes the rail hides but the indent stays.
    private var leadingIndent: CGFloat {
        CGFloat(min(entry.depth, 3) + (entry.nestedIn == nil ? 0 : 1)) * 20
    }

    /// Rows inside a reply, and a Margin whose reply is gone, have no marker: their places are inside a reply, not on the
    /// item's line (#5624). The clear frame keeps the spine's layout.
    @ViewBuilder
    private var railMarker: some View {
        if entry.nestedIn != nil || !entry.showsCorner {
            Color.clear.frame(width: 13, height: 13)
        } else {
            provenanceMarker
        }
    }

    /// A nested row's corner takes its reply's colour, so with the indent it says "a place inside this reply"; colour never
    /// carries that alone (#5624).
    private var cornerColor: Color {
        guard entry.nestedIn != nil else { return AppColors.secondaryText }
        let kind = (entry.nestedProvenance ?? entry.provenance).rowKind
        return AppColors.dynamicColor(TimelineRowPalette.labelColor(kind: kind))
    }

    /// Today's card, for every row that carries content: passages, footnotes, scenes, Margins, replies and turns.
    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            (dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))) {
                Label(entry.provenanceLabel, systemImage: entry.provenanceSystemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(provenanceColor)
                    .fixedSize(horizontal: false, vertical: true)
                if entry.isNew { NewMarginBadge() }
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    playingMark
                    if entry.showsCorner {
                        Text(entry.cornerLabel)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(cornerColor)
                    }
                }
            }
            // A picture-only figure has no words left once its label is on the kind line (#5624).
            if !entry.title.isEmpty {
                if entry.isQuietNote {
                    // A note is side content and must not outweigh chapters (#5624 Design, A).
                    Text(entry.title)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                } else {
                    Text(entry.title)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                }
            }
            if let clip, let clipImage {
                TimelineClipPicture(clip: clip, image: clipImage, open: openClip)
            }
            if let photo {
                LiveSessionPhotoThumbnail(source: .kept(photo), surface: .page)
            }
            // An empty detail draws nothing, rather than a blank gap (#4778).
            if !entry.detail.isEmpty {
                Text(entry.detail)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 4)
            }
        }
        // Keyed by item, folder version and float, so a row that now belongs to another item, or whose file was replaced
        // by a re-import, drops what it had and reads again; it never keeps another picture's pixels.
        //
        // Read once the row is on screen, and kept: the row comes back at the height it had and nothing jumps (#6988).
        .onScrollVisibilityChange(threshold: 0.01) { if $0 { wasSeen = true } }
        .task(id: wasSeen ? clip?.key : nil) {
            guard wasSeen, clipImageKey != clip?.key else { return }
            clipImage = nil
            clipImageKey = nil
            guard let clip else { return }
            let image = await TimelineClipPicture.load(clip)
            guard !Task.isCancelled else { return }
            clipImage = image
            clipImageKey = image == nil ? nil : clip.key
        }
    }

    /// A chapter or the Beginning as a header, or a page's link, picture, embed or table as a child (#4778). The type and
    /// the place each show once, and titles keep their size: the height saved comes from removed lines and padding.
    @ViewBuilder
    private var compactCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch role {
            case .chapter, .beginning, .turnChapter:
                headerLine
                if role == .beginning, !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                }
            case .sourceElement:
                kindLine
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                if case .sourceElement(let element) = entry.action {
                    TimelineSourceElementPreview(element: element)
                }
            case .linkRun:
                // A run is drawn by `TimelineLinkRunRow`, never by this card; the kind line keeps a stray use readable.
                kindLine
            case .full:
                EmptyView()
            }
        }
    }

    /// A header's first line: its icon, its title and its place. At accessibility sizes the place drops under the title,
    /// which is never cut short.
    @ViewBuilder
    private var headerLine: some View {
        let title = Text(TimelineRowLines.displayTitle(role: role, title: entry.title))
            .font(.headline)
            .foregroundStyle(AppColors.text)
            .multilineTextAlignment(.leading)
        let icon = Image(systemName: lines.leadingSystemImage ?? "list.bullet")
            .font(.caption.weight(.semibold))
            .foregroundStyle(provenanceColor)
            .accessibilityHidden(true)
        let corner = Text(entry.cornerLabel)
            .font(.caption.monospacedDigit())
            .foregroundStyle(cornerColor)
            .fixedSize()
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    icon
                    title.fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if hidden?.hasNew == true { NewMarginBadge() }
                    playingMark
                    corner
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                icon
                title
                    .lineLimit(3)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if hidden?.hasNew == true { NewMarginBadge() }
                playingMark
                corner
            }
        }
    }

    /// A child's first line: its kind ("Link · x.com") and its place.
    private var kindLine: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Label(lines.kindLine ?? entry.provenanceLabel, systemImage: lines.kindSystemImage ?? entry.provenanceSystemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(provenanceColor)
                .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer() }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                playingMark
                Text(entry.cornerLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppColors.secondaryText)
            }
        }
    }

    /// The playing row's mark, in a slot every row keeps beside its place (#6512). It was a "Playing · 12:30 · 48%" line
    /// under the row's first line, added to one row and taken from another as the playhead crossed a boundary, so every
    /// row below moved; the slot's room is the same on every row, so only the mark moves. A chapter whose playing row is
    /// folded away under it carries the mark too, so the listener isn't lost. VoiceOver hears the playing words in the
    /// row's label (`accessibilityText`).
    private var playingMark: some View {
        KeepsRoom {
            Image(systemName: "speaker.wave.2.fill")
                .font(.caption.weight(.semibold))
        } content: {
            if isCurrent || hidden?.containsCurrent == true {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppColors.dynamicColor(TimelineRowPalette.currentLabelColor))
                    .accessibilityIdentifier("timeline.row.playing")
            }
        }
        .accessibilityHidden(true)
    }

    /// What VoiceOver reads for the row: the compact roles' words from `TimelineRowLines`, today's words on a full card.
    private var accessibilityText: String {
        if let compact = TimelineRowLines.spokenLabel(
            role: role, title: entry.title, spokenPosition: entry.spokenPosition,
            currentSpoken: isCurrent ? currentSpoken : nil,
            containsCurrent: hidden?.containsCurrent == true, detail: entry.detail, nestedIn: entry.nestedIn) {
            return compact
        }
        // The kind and the place once, then the row's own words (#5624): "Footnote 3, 48 percent. The survey…",
        // "My Margin in AI Response 2, 55 percent. Ask Priya…", or with no place, "My Margin. The salvage date…".
        let kind = TimelineRowLines.fullCardKind(kind: entry.provenanceLabel, nestedIn: entry.nestedIn)
        let place = entry.showsCorner ? "\(kind), \(entry.spokenPosition)." : "\(kind)."
        let words = entry.title.isEmpty ? "" : " \(entry.title)."
        let detail = entry.detail.isEmpty ? "" : " \(entry.detail)"
        return "\(isCurrent ? "\(currentSpoken). " : "")\(entry.isNew ? "New to you. " : "")\(place)\(words)\(detail)\(clipSpoken)\(photoSpoken)"
    }

    /// What VoiceOver adds when the row has a picture: its label, so it is known before the "View" action is chosen.
    private var clipSpoken: String {
        clip.map { ". \($0.spokenLabel)" } ?? ""
    }

    /// What VoiceOver adds when the Margin has a live-session photo (#4180).
    private var photoSpoken: String {
        photo == nil ? "" : ". \(LiveSessionPhotoMargin.rowAccessibilityValue)"
    }

    /// The current line as VoiceOver reads it: the separators become pauses.
    private var currentSpoken: String {
        (currentLine ?? entry.currentLabel).replacingOccurrences(of: " · ", with: ", ")
    }

    @ViewBuilder
    private var provenanceMarker: some View {
        switch entry.provenance {
        case .source:
            Circle().fill(provenanceColor).frame(width: 13, height: 13)
        case .listeningMap:
            Image(systemName: "map").font(.caption.bold()).foregroundStyle(provenanceColor)
        case .myMargin:
            RoundedRectangle(cornerRadius: 2).fill(provenanceColor).frame(width: 13, height: 13).rotationEffect(.degrees(45))
        case .userResponse:
            Circle().stroke(provenanceColor, lineWidth: 3).frame(width: 14, height: 14)
        case .sharedMargin:
            Image(systemName: "person.2.fill").font(.caption.bold()).foregroundStyle(provenanceColor)
        case .assistantResponse:
            Image(systemName: "sparkle").font(.caption.bold()).foregroundStyle(provenanceColor)
        }
    }

    private var rowKind: TimelineRowKind { entry.provenance.rowKind }

    private var stroke: TimelineRowPalette.Stroke {
        TimelineRowPalette.stroke(kind: rowKind, isCurrent: isCurrent)
    }

    private var provenanceColor: Color {
        AppColors.dynamicColor(TimelineRowPalette.labelColor(kind: rowKind))
    }

    private var surfaceColor: Color {
        let fill = TimelineRowPalette.fill(kind: rowKind, isCurrent: isCurrent)
        return AppColors.dynamicColor(fill.color).opacity(fill.alpha)
    }
}

/// The rail's line and a row's marker on it, shared by every Timeline row (#5537 draws its link runs with it too).
struct TimelineRailSpine<Marker: View>: View {
    let isFirst: Bool
    let isLast: Bool
    let markerTop: CGFloat
    @ViewBuilder let marker: () -> Marker

    var body: some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(AppColors.border)
                .frame(width: 2)
                .padding(.top, isFirst ? 22 : 0)
                .padding(.bottom, isLast ? 44 : 0)
            marker()
                .padding(.top, markerTop)
        }
        .frame(width: 30)
    }
}

extension View {
    /// A Timeline card's fill, outline and corners, shared by the full and compact cards and the link run card.
    func cardChrome(fill: Color, stroke: TimelineRowPalette.Stroke, cornerRadius: CGFloat) -> some View {
        background(fill)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(AppColors.dynamicColor(stroke.color).opacity(stroke.alpha),
                            style: StrokeStyle(lineWidth: CGFloat(stroke.width), dash: stroke.dashed ? [5, 4] : []))
            }
    }
}

extension TimelineProvenance {
    /// The palette kind of this row. Exhaustive on purpose: a new provenance has no colours until it is mapped here.
    var rowKind: TimelineRowKind {
        switch self {
        case .source: .source
        case .listeningMap: .listeningMap
        case .myMargin: .myMargin
        case .userResponse: .userResponse
        case .sharedMargin: .sharedMargin
        case .assistantResponse: .assistantResponse
        }
    }
}

/// What a picture, embed or table row shows under its words: the page's own picture (a GIF plays), a video's still,
/// or the first rows of the table (owner, 2026-11-14). A picture loads when its row is drawn (owner, 2026-11-17), so
/// the import itself still fetches nothing but the page (#2032). A link row has no preview; tapping it opens the link.
private struct TimelineSourceElementPreview: View {
    let element: SourceElement

    var body: some View {
        if let url = element.previewImageURL {
            SourcePictureView(url: url, accessibilityText: element.altText ?? element.label, maxPixelSize: 900, waitsForScreen: true)
                .frame(maxHeight: 260)
                .padding(.top, 4)
        } else if element.kind == .table, let rows = element.rows {
            SourceTableView(rows: rows, bodyRowLimit: 4)
                .padding(.top, 4)
        }
    }
}
