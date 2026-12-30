import SessionKit
import SwiftUI

/// The threads of Margins the Margins tab and the arrival preview share (owner's prototype v3): each thread's first
/// Margin, then its replies indented once under a thin rule. Opening a row shows the Margin detail screens the old list
/// used; the star toggles "starred to send" on your own Margins.
struct MarginsThreadListView: View {
    @EnvironmentObject private var model: Gate1AppModel
    let source: MarginsTabSource
    let threads: [MarginsTabList.Thread]
    let mode: MarginsTabRowView.Mode
    let playheadMs: Int
    /// Wraps a row's start (the arrival preview sends the friend's "Opened" around it, #5275).
    var starting: (_ start: () -> Void) -> Void = { $0() }
    /// Called after a row's start control is used (the arrival preview closes itself).
    var didStart: () -> Void = {}
    /// The player's asked link note (#7101); the arrival preview has none.
    var linkNote: LinkNoteVisit? = nil

    @State private var selectedMargin: MarginRow?
    @State private var selectedSharedMargin: SharedMarginRow?
    /// Saved live-session photos on own rows (#4180), observed so they appear once the launch load finishes.
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    /// The jump arrows read the playhead themselves during playback (#6775), so the rows follow the clock here too: on
    /// text read aloud the parent's `playheadMs` doesn't change as the voice reads.
    @State private var playbackTick = 0

    var body: some View {
        let _ = playbackTick
        ForEach(threads) { thread in
            VStack(alignment: .leading, spacing: 0) {
                row(thread.root)
                let replies = Array(thread.entries.dropFirst())
                if !replies.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(replies) { row($0) }
                    }
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(AppColors.watchSecondary.opacity(0.24)).frame(width: 1) }
                    .padding(.leading, 14)
                }
            }
            .padding(.vertical, 4)
            .overlay(alignment: .bottom) { Rectangle().fill(AppColors.watchSecondary.opacity(0.24)).frame(height: 1) }
            .accessibilityElement(children: .contain)
            .modifier(AskedLinkNoteThread(visit: linkNote, id: thread.id))
        }
        .trackedSheet(item: $selectedMargin) { row in
            ExperienceMarginDetailView(row: row).environmentObject(model)
        }
        .trackedSheet(item: $selectedSharedMargin) { row in
            SharedMarginDetailView(row: row).environmentObject(model)
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
    }

    private func row(_ entry: MarginsTabList.Entry) -> some View {
        AskedLinkNoteRow(visit: linkNote, id: entry.row.id) { asked, washed, focusRequest in
        MarginsTabRowView(
            entry: entry, mode: mode,
            isPlaying: mode == .playback && source.isPlaying(entry.row, model: model),
            canJump: source.canJump(entry.row),
            // During playback the arrow reads the source's Margin clock, narration time on text read aloud (#6775).
            direction: mode == .playback ? source.jumpDirection(entry.row, model: model)
                : MarginsTabList.jumpDirection(entry.row, playheadMs: playheadMs),
            identifier: source.identifier(entry.row),
            showDetails: {
                if let own = source.ownRow(entry.row) { selectedMargin = own }
                else if let shared = source.sharedRow(entry.row) { selectedSharedMargin = shared }
            },
            star: source.ownRow(entry.row).flatMap { .ownMargin($0.interjection, place: .playerMargins, model: model) },
            goesTo: source.goesTo(entry.row), sourceNoun: model.sourceNoun,
            hasNoPlace: source.ownRow(entry.row).map { !$0.interjection.hasPlace } ?? false,
            placeText: source.placeText(entry.row),
            attention: source.attention(entry.row),
            thumbnail: source.ownRow(entry.row).flatMap { photoThumbnail(photoIndex, for: $0) },
            jump: {
                starting { source.jump(to: entry.row, model: model) }
                didStart()
            },
            isAsked: asked, isWashed: washed, focusRequest: focusRequest)
        }
    }
}

/// The thread a tap scrolled to reports its place; with no visit (the arrival preview) it is left as it is.
private struct AskedLinkNoteThread: ViewModifier {
    let visit: LinkNoteVisit?
    let id: String

    func body(content: Content) -> some View {
        if let visit {
            content.modifier(LinkNotePlace(visit: visit, id: id))
        } else {
            content
        }
    }
}

/// Redraws a row when it becomes, or stops being, the asked one.
private struct AskedLinkNoteRow<Content: View>: View {
    let visit: LinkNoteVisit?
    let id: String
    @ViewBuilder let content: (_ asked: Bool, _ washed: Bool, _ focusRequest: Int) -> Content

    var body: some View {
        if let visit {
            Observing(visit: visit, id: id, content: content)
        } else {
            content(false, false, 0)
        }
    }

    private struct Observing: View {
        @ObservedObject var visit: LinkNoteVisit
        let id: String
        let content: (Bool, Bool, Int) -> Content

        var body: some View {
            content(visit.rowID == id, visit.rowID == id && visit.isWashed, visit.focusRequest)
        }
    }
}
