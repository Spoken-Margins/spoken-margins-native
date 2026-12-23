import SessionKit
import SwiftUI

/// Keep and Next while the week plays, and "Make a note of 3 kept" at its end (#6353), pinned in the Now pane's bottom
/// band just above the player's dock. In the page they scrolled behind the dock at accessibility sizes (Test Desk looks on
/// b8d4275 and d7b6577); pinned, they are in reach at every size and never move while the Margins change.
/// Draws nothing for any other item.
struct ListenBackSortBand: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var week = ListenBackWeek.shared
    @State private var playbackTick = 0 // which Margin is heard follows the playhead
    @State private var noteURL: URL?
    @State private var makingNote = false

    var body: some View {
        // Any other item draws nothing and follows no clock.
        if let episode = week.episode, week.isWeek(itemId: model.selectedItem.id) {
            content(episode)
                .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
                .fileShareSheet($noteURL)
        }
    }

    @ViewBuilder private func content(_ episode: ListenBackHistory.Episode) -> some View {
        let _ = playbackTick
        let at = model.snapshot.currentMediaTimeMs ?? 0
        let ended = model.snapshot.phase == .finished || at >= episode.durationMs - 1_000
        let kept = week.keptRows(model: model).count
        // A stack that is always there, so the clock and the share sheet stay attached while the band's contents change.
        VStack(spacing: 0) {
            if ended {
                if kept > 0 { band { noteButton(kept: kept) } }
            } else if let row = week.actingRow(model: model) {
                band { sortButtons(row) }
            }
        }
    }

    private func band<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            // Capped so both labels fit side by side; at AX5 the pane above is short, and the band must leave it room.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(AppColors.listeningBackground)
    }

    /// Keep is the one action; letting a Margin play on, or Next, lets it go.
    private func sortButtons(_ row: MarginRow) -> some View {
        let kept = week.isKept(row)
        return HStack(spacing: 10) {
            Button { week.toggleKeep(row) } label: {
                Label(kept ? "Kept" : "Keep", systemImage: kept ? "bookmark.fill" : "bookmark")
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    // Kept shows by the filled bookmark and the word, on the same tint (colour never carries it alone).
                    .background(AppColors.listeningAccent.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(kept ? "Kept" : "Keep")
            .accessibilityHint(kept ? "Takes it back" : "Keeps this Margin for the note at the end of your week")
            .accessibilityAddTraits(kept ? .isSelected : [])
            .accessibilityIdentifier("listenBack.keep")
            Button { week.next(model: model) } label: {
                Label("Next", systemImage: "forward.end")
                    .font(.headline)
                    .lineLimit(1)
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(AppColors.listeningAccent.opacity(0.55), lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Goes on to your next Margin")
            .accessibilityIdentifier("listenBack.next")
        }
        .sensoryFeedback(.selection, trigger: kept)
    }

    private func noteButton(kept: Int) -> some View {
        Button {
            guard !makingNote else { return }
            makingNote = true
            Task {
                noteURL = await week.keptNoteURL(model: model)
                makingNote = false
            }
        } label: {
            Label("Make a note of \(kept) kept", systemImage: "doc.text")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(makingNote)
        .accessibilityHint("Shares one note of the Margins you kept, to your notes app")
        .accessibilityIdentifier("listenBack.makeNote")
    }
}
