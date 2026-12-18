import SwiftUI
import SessionKit
import SessionKitPersistence

// Moved out of ExperienceTimelineRailScreen.swift so the row views can compile without the screen (render spike, 12-18).
struct TimelineRailEntry: Identifiable, Equatable {
    enum Action: Equatable {
        case sourceText(TimelineSourceContent.Entry)
        case sourceElement(SourceElement)
        /// Links side by side in one sentence, drawn as one card with a row per link (#5537).
        case linkRun(TimelineLinkRun)
        case beginning
        case chapter(Chapter)
        case mediaChapter(MediaTimelineChapter)
        case listeningMapScene(MediaTimelineChapter)
        /// A note read where it is cited (#3777).
        case footnote(FootnoteTimelineEntry)
        case margin(MarginRow)
        case sharedMargin(SharedMarginRow)
        case turn(ConversationTurn)
        case turnChapter(ConversationTurn, Chapter)
    }

    let id: String
    var position: Int
    let rank: Int
    let provenance: TimelineProvenance
    let title: String
    var detail: String
    let action: Action
    /// A shared Margin the listener hasn't heard yet (#469).
    var isNew = false
    var precisePosition: Double? = nil
    /// The Margin this entry shows, when it is one that can be part of a conversation (#473).
    var reference: MarginReference? = nil
    /// 0 for a Margin that starts a conversation, 1 for a reply to it, and so on.
    var depth = 0
    /// Where the entry falls among the Margins at one place: a conversation in order, parent first.
    var threadOrder = 0
    /// What the card's corner says about its place, in the item's own unit: a time on media where the entry has an exact one,
    /// otherwise a percent (#3862). Nil means the percent in `position`. `position` itself stays the sort coordinate.
    var positionLabel: TimelinePositionLabel.Label? = nil
    /// The kind line's words and icon when the action alone doesn't say them: a PDF passage's label ("Table 2") and its
    /// role's icon, a figure row's "Figure" and picture (#5624).
    var kindLabel: String? = nil
    var kindSystemImage: String? = nil
    /// The reply this row sits under, one step in ("AI Response 2"): a reply's chapters and Margins (#5624). The row shows
    /// it by its indent and the reply above it; VoiceOver says it.
    var nestedIn: String? = nil
    /// The reply's provenance, for a nested row's corner colour, which backs the indent so the reply's percents never read
    /// as places in the item.
    var nestedProvenance: TimelineProvenance? = nil
    /// The last nested row of a reply's group, which gets room below it.
    var endsNestedGroup = false
    /// False for a Margin whose reply is gone: its place pointed inside that reply, so a number would read as a place in
    /// the item. Such a row has no corner, no marker and no spoken place.
    var showsCorner = true

    init(id: String, position: Int, rank: Int, provenance: TimelineProvenance, title: String, detail: String, action: Action,
         isNew: Bool = false, precisePosition: Double? = nil, reference: MarginReference? = nil,
         positionLabel: TimelinePositionLabel.Label? = nil, kindLabel: String? = nil, kindSystemImage: String? = nil) {
        self.id = id
        self.position = position
        self.rank = rank
        self.provenance = provenance
        self.title = title
        self.detail = detail
        self.action = action
        self.isNew = isNew
        self.precisePosition = precisePosition
        self.reference = reference
        self.positionLabel = positionLabel
        self.kindLabel = kindLabel
        self.kindSystemImage = kindSystemImage
    }

    /// The card's corner: "1:07:30" or "65%".
    var cornerLabel: String { positionLabel?.corner ?? PlaybackPositionText.visible(percent: position) }
    /// The corner as VoiceOver reads it: "1 hour, 7 minutes, 30 seconds" or "65 percent".
    var spokenPosition: String { positionLabel?.spoken ?? PlaybackPositionText.spoken(percent: position) }

    var sortKey: TimelineRailSortKey {
        TimelineRailSortKey(position: position, rank: rank, threadOrder: threadOrder, id: id, precisePosition: precisePosition)
    }

    /// The row's kind, said once (#5624): "Footnote 3", "Table 2", "AI Response 2", "My Margin".
    var provenanceLabel: String {
        if let kindLabel { return kindLabel }
        switch action {
        case .sourceText(let entry): return entry.label ?? entry.role.timelineTitle
        case .sourceElement(let element): return element.kind.timelineName
        case .linkRun: return "Links"
        case .footnote(let note): return note.title
        case .turn(let turn), .turnChapter(let turn, _): return ConversationTurnTitle.numbered(turn)
        default: return provenance.label
        }
    }

    /// The symbol beside the provenance label: a footnote and a PDF passage have their own (Design, Screens), the rest
    /// follow their provenance.
    var provenanceSystemImage: String {
        if let kindSystemImage { return kindSystemImage }
        switch action {
        case .footnote: return "text.append"
        case .sourceText(let entry): return TimelineRowLines.sourceRoleSystemImage(entry.role)
        default: return provenance.systemImage
        }
    }

    /// A note's words are side content, drawn quieter than a chapter: an article's footnote and a PDF's footnote passage.
    var isQuietNote: Bool {
        switch action {
        case .footnote: return true
        case .sourceText(let entry): return entry.role == .footnote
        default: return false
        }
    }

    var currentLabel: String {
        if case .sourceText = action { return "Current passage" }
        return "Current chapter"
    }

    /// How the row is drawn (#4778): chapters and the Beginning as compact headers, a page's links, pictures, embeds and
    /// tables as compact children, and every row that carries content in today's full card. Names every case on purpose,
    /// so a new kind of row has to choose.
    var rowRole: TimelineRowRole {
        switch action {
        case .chapter, .mediaChapter: .chapter
        case .beginning: .beginning
        case .sourceElement(let element): .sourceElement(kind: element.kind, linkHost: element.timelineLinkHost)
        case .linkRun(let run): .linkRun(count: run.elements.count, sharedHost: run.sharedHost)
        case .turnChapter: .turnChapter
        case .sourceText, .footnote, .listeningMapScene, .margin, .sharedMargin, .turn: .full
        }
    }

    var accessibilityIdentifier: String {
        switch action {
        case .sharedMargin(let row): "timeline.sharedMargin.\(row.id)"
        case .margin(let row): "timeline.interjection.\(row.interjection.id)"
        case .turn(let turn): "timeline.turn.play.\(turn.id)"
        case .turnChapter(let turn, let chapter): "timeline.turnChapter.jump.\(turn.id).\(chapter.id)"
        case .chapter(let chapter): "timeline.chapter.jump.\(chapter.id)"
        case .mediaChapter(let chapter): "timeline.mediaChapter.jump.\(chapter.id)"
        case .listeningMapScene(let scene): "timeline.listeningMapScene.jump.\(scene.id)"
        case .footnote(let note): "timeline.footnote.play.\(note.label)"
        case .beginning: "timeline.source.beginning"
        case .sourceText(let entry): "timeline.sourceText.\(entry.id)"
        case .sourceElement(let element): "timeline.sourceElement.\(element.id)"
        // Each row inside keeps its link's own identifier, `timeline.sourceElement.<id>`.
        case .linkRun(let run): "timeline.linkRun.\(run.id)"
        }
    }
}
