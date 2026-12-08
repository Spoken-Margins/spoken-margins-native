import SessionKit
import SwiftUI

/// The ⋯ at the top right of Timeline and Margins (#5803). Those panes draw the compact dock, so the row under play
/// (Library, speed, Export, Share, More) isn't there; its controls are here instead, the owner's "hidden in a (...) button
/// in the top right with share button being permanently available". Share is beside this menu, never in it. Library has
/// no item: the back chevron at the top left does the same.
///
/// The menu draws no Export of its own: the player's one Export door (#5601) is passed in from `PlaybackScreen`
/// (`playbackExportMenuItem`), and `scripts/tests/test_playback_one_share.py` reads this file.
struct PlaybackPaneMenu<ExportItem: View>: View {
    @EnvironmentObject private var model: Gate1AppModel
    /// The Next in queue item: the queued title, whether it is dimmed, and what a tap starts.
    let queuedNext: (title: String, isDisabled: Bool, play: () -> Void)?
    let markCompleteOffered: Bool
    let openListeningOptions: () -> Void
    let exportItem: ExportItem

    init(queuedNext: (title: String, isDisabled: Bool, play: () -> Void)?, markCompleteOffered: Bool,
         openListeningOptions: @escaping () -> Void, @ViewBuilder exportItem: () -> ExportItem) {
        self.queuedNext = queuedNext
        self.markCompleteOffered = markCompleteOffered
        self.openListeningOptions = openListeningOptions
        self.exportItem = exportItem()
    }

    var body: some View {
        Menu {
            // A picker, not Now's tap-to-cycle: a menu closes on each tap, so cycling would take a tap per step.
            Picker(selection: rate) {
                ForEach(SpeechRateRule.supportedMultipliers, id: \.self) { multiplier in
                    Text(String(format: "%.2f×", multiplier)).tag(multiplier)
                }
            } label: {
                Label("Speed", systemImage: "gauge.with.dots.needle.67percent")
                Text(model.compactPlaybackRateDescription)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("playback.paneMenu.speed")
            if let queuedNext {
                Button(action: queuedNext.play) {
                    Label {
                        Text("Next in queue")
                        Text(queuedNext.title)
                    } icon: {
                        Image(systemName: PlaybackChapterRowView.nextInQueueSymbol)
                    }
                }
                .disabled(queuedNext.isDisabled)
                .accessibilityHint("Starts it now. What is playing now keeps its place.")
                .accessibilityIdentifier("playback.paneMenu.next")
            }
            exportItem
            if markCompleteOffered {
                Button { model.markItemCompleted(id: model.selectedItem.id) } label: {
                    Label("Mark complete", systemImage: "checkmark.circle")
                }
                .accessibilityIdentifier("playback.paneMenu.markComplete")
            }
            Divider()
            Button(action: openListeningOptions) {
                Label("Listening options", systemImage: "slider.horizontal.3")
            }
            .accessibilityIdentifier("playback.paneMenu.options")
        } label: {
            Image(systemName: "ellipsis")
                .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
        .accessibilityShowsLargeContentViewer { Label("More", systemImage: "ellipsis") }
        .accessibilityIdentifier("playback.paneMenu.button")
    }

    /// The speed playing now, rounded to the menu's quarter steps so one is always ticked.
    private var rate: Binding<Double> {
        Binding(
            get: { SpeechRateRule.supportedMultipliers.min { abs($0 - model.currentPlaybackRateMultiplier) < abs($1 - model.currentPlaybackRateMultiplier) } ?? 1 },
            set: { model.setPlaybackRate($0) })
    }
}
