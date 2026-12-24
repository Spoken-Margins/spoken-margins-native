import SessionKit
import SwiftUI
import UIKit

/// "Mark complete" on the playback screen, once the listener is past the end of the body (#2393): the first
/// reference list or back matter of a text or PDF, or three quarters of the way through anything without one.
/// Before then it takes no room. Mark complete is the Library swipe's action, so it has the same undo. On Now upright it
/// leads the end line, with Export and Share beside it (#6166, `PlaybackScreen.nowEndLineView`); those two stay after
/// Mark complete turns the row complete (owner, 2026-10-31) and once the item finishes.
///
/// The playback screen computes `presence` on each playback tick (it follows the clock) and passes it in, so this
/// view's body runs when the answer changes. A view that shows nothing does not get `onAppear`, `onChange` or a
/// clock subscription, which is why the playhead follow and the diagnostics live on views that always exist (#2968).
struct PlaybackMarkCompleteButton: View {
    @EnvironmentObject private var model: Gate1AppModel
    let presence: PlaybackCompletionOffer.Presence

    var body: some View {
        if presence == .offered {
            Button { model.markItemCompleted(id: model.selectedItem.id) } label: {
                Label("Mark complete", systemImage: "checkmark.circle").minimumTapTarget()
            }
            .accessibilityIdentifier("playback.markComplete.button")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .riseIn() // once each time it appears; nothing under Reduce Motion
        }
    }
}

/// Says in Diagnostics why Mark complete is hidden past the offer point (#2968). Zero size, always on screen, so its
/// `onAppear` and `onChange` run whether or not the button shows.
struct PlaybackMarkCompleteDiagnostics: View {
    @EnvironmentObject private var model: Gate1AppModel
    let presence: PlaybackCompletionOffer.Presence
    @State private var previous: PlaybackCompletionOffer.Presence?

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { record(presence) }
            .onCompatibleChange(of: presence) { record($0) }
    }

    private func record(_ next: PlaybackCompletionOffer.Presence) {
        let before = previous
        previous = next
        guard PlaybackCompletionOffer.shouldRecordHidden(from: before, to: next) else { return }
        model.recordDeveloperDiagnostic("playback.markComplete.hidden", ["reason": next.rawValue, "item": model.selectedItem.id])
    }
}

extension Gate1AppModel {
    /// What the playback screen shows for completion at the playing position. The position test comes first because
    /// it is one comparison; the Library row lookup runs only once the offer is on. The playhead is read from the
    /// clock, the source the scrubber reads.
    var playbackCompletionPresence: PlaybackCompletionOffer.Presence {
        let item = selectedItem
        guard snapshot.itemId == item.id, !snapshot.isRecording,
              snapshot.targetType != TargetType.assistantTurnTTS.rawValue,
              snapshot.targetType != TargetType.summaryTurnTTS.rawValue else { return .notYet }
        let position = playbackClock.position
        let positionOffered: Bool
        if isMediaPlaybackSnapshot {
            positionOffered = PlaybackCompletionOffer.isOffered(
                mediaTimeMs: position.mediaTimeMs ?? 0, durationMs: snapshot.currentPlaybackDurationMs ?? 0)
        } else {
            let length = item.timelineSource.characterCount > 0 ? item.timelineSource.characterCount : item.text.count
            positionOffered = PlaybackCompletionOffer.isOffered(
                textOffset: position.textStart ?? 0, textLength: length, source: item.timelineSource)
        }
        return PlaybackCompletionOffer.presence(
            positionOffered: positionOffered,
            row: positionOffered ? libraryItems.first(where: { $0.id == item.id }) : nil)
    }
}

/// The text size of Now's end line above the Large size (#5970): the largest of accessibility1, 2 and 3 at which
/// "Mark complete" stays on one line beside the Export and Share icons (`PlayerNowControls.endLineTextSizeIndex`).
/// On an iPhone SE upright at accessibility5 the old accessibility3 cap wrapped the words to two lines, the rows from
/// play/pause down outgrew the dock, and Mark complete sat under the pane switch.
enum PlaybackEndLineTextSize {
    /// The sizes the decision chooses from, smallest first, and the matching UIKit categories to measure them in.
    static let sizes: [DynamicTypeSize] = [.accessibility1, .accessibility2, .accessibility3]
    private static let categories: [UIContentSizeCategory] = [.accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge]

    /// The Mark complete label's one-line width at each of `sizes`: the words in the font `PlaybackMarkCompleteButton`
    /// draws ("Mark complete", subheadline at medium weight), the `checkmark.circle` glyph measured in that font, and the
    /// Label's gap, taken as a quarter of the point size. A marginal miss is cheap one way and dear the other: a label a
    /// few points too wide shrinks within the line's 0.8 scale floor, while one judged too wide drops to accessibility1
    /// and wraps to two lines, the very height this fixes. Fonts don't change while the app runs, so this is measured once.
    static let markCompleteLabelWidths: [Double] = categories.map { category in
        let base = UIFont.preferredFont(forTextStyle: .subheadline,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: .medium)
        let words = ("Mark complete" as NSString).size(withAttributes: [.font: font]).width
        let glyph = UIImage(systemName: "checkmark.circle", withConfiguration: UIImage.SymbolConfiguration(font: font))?
            .size.width ?? base.pointSize * 1.3
        return Double(ceil(words) + ceil(glyph) + ceil(base.pointSize * 0.25))
    }

    /// The line height of the end line's font at `size`, for a test that the words took one line.
    static func lineHeight(at size: DynamicTypeSize) -> Double {
        guard let index = sizes.firstIndex(of: size) else { return 0 }
        let base = UIFont.preferredFont(forTextStyle: .subheadline,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: categories[index]))
        return Double(UIFont.systemFont(ofSize: base.pointSize, weight: .medium).lineHeight)
    }

    /// The cap for a line `rowWidth` wide, and whether Mark complete fits on one line at it. With no size that fits
    /// (or a width not yet known) the line draws at accessibility1 and the words may wrap to two lines, as before.
    static func cap(rowWidth: Double) -> (size: DynamicTypeSize, oneLine: Bool) {
        guard let index = PlayerNowControls.endLineTextSizeIndex(rowWidth: rowWidth, labelWidths: markCompleteLabelWidths)
        else { return (.accessibility1, false) }
        return (sizes[min(index, sizes.count - 1)], true)
    }
}
