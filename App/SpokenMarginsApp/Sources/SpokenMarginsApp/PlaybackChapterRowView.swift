import SwiftUI
import SessionKit

struct PlaybackChapterRowView: View {
    let title: String?
    let sourceTitle: String
    /// Left and right of the title (#1666). Skim sits here, not under the transport, and keeps its place when the
    /// listener crosses a chapter: the right side is Skim forward, else Next chapter, else a dimmed Skim.
    var backward: NextChapterSummaryRule.ChapterRowControl = .hidden
    var forward: NextChapterSummaryRule.ChapterRowControl = .hidden
    /// What VoiceOver reads for each arrow: the action as the label and where it goes as the value (#3986). Nil
    /// falls back to the action alone.
    var backwardSpeech: SkimDestinationSpeech.Speech?
    var forwardSpeech: SkimDestinationSpeech.Speech?
    /// A recording locks Skim, as it did when the arrows sat in the transport.
    var skimLocked = false
    /// What the silence is while playback starts. It takes the title's place in this fixed-height row, so the
    /// dock never changes height while the listener scrubs or starts a source (#357, #430).
    var waitingText: String?
    /// The waiting text is why the last start ended without sound, not a wait (#5905): its own identifier and a mark,
    /// so it never reads as still loading.
    var startGaveUp = false
    let showItem: () -> Void
    let nextChapter: () -> Void
    var skimBackward: () -> Void = {}
    var skimForward: () -> Void = {}
    /// Starts the queued item the forward slot offers (#3914), when it is `.playNextItem`.
    var playNextItem: () -> Void = {}
    /// The item's title shows right above this row (the landscape split's column, #5490): a chapterless item's row then
    /// leaves it out rather than repeat it (`PlaybackSourceLabels.chapterRowTitle`).
    var sourceTitleShownAbove = false
    /// The whole row, or one of its two controls alone. On its side Now's column draws no chapter row: its controls sit at
    /// the ends of the transport, with their identifiers, labels and dimming (#5623 Design).
    var part: Part = .row

    enum Part { case row, backward, forward }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let skimBackwardSymbol = "backward.end.alt.fill"
    static let skimForwardSymbol = "forward.end.alt.fill"
    static let nextChapterSymbol = "forward.end"
    /// An arrow to a line, unlike Skim's filled triangle and bar, so the plain jump never passes for Skim (#2185).
    static let nextChapterInSkimSlotSymbol = "arrow.right.to.line"
    /// A stack that plays: no other control uses it, and it is neither Skim's bar nor the chapter arrows, so starting
    /// another item never passes for a move inside this one (#3914). Not the menu's "Play Next" glyphs.
    static let nextInQueueSymbol = "rectangle.stack.badge.play"

    var body: some View {
        switch part {
        case .row: rowBody
        case .backward: controlSlot { backwardControl }
        case .forward: controlSlot { forwardControl }
        }
    }

    /// One control in a 44 pt slot that is kept when the control is hidden, so the transport never shifts. The symbol
    /// stops growing at xxxLarge, where it already fills its target; the Large Content Viewer shows it bigger.
    private func controlSlot<Control: View>(@ViewBuilder _ control: () -> Control) -> some View {
        Color.clear.frame(width: 44, height: 44)
            .overlay { control() }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white)
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer()
    }

    private var rowBody: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // At accessibility sizes this row is the only place the chapter title shows, so the title gets the
                // full width and the skim controls sit under it instead of squeezing it between them (#1933).
                // The control line is always laid out, with its 44 pt slot, so the row keeps one height whether
                // Skim, Next chapter or neither is showing (#357, #430).
                VStack(spacing: 4) {
                    titleView
                    HStack(spacing: 8) {
                        backwardControl
                        Spacer(minLength: 0)
                        forwardControl
                    }
                    .frame(minHeight: 44)
                    // Where the title can't show whole, the dock starts here rather than cut it (#7073).
                    .dockRowStartsHere()
                }
            } else {
                HStack(spacing: 8) {
                    backwardControl
                    titleView
                    forwardControl
                }
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
    }

    /// One line at default sizes; up to two at accessibility sizes, where a one-line title showed a few characters.
    private var titleLineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 2 : 1 }

    /// Two lines are reserved at accessibility sizes, so a short title, a long one and the waiting text all take the
    /// same height and the dock does not move when the listener starts a source or crosses a chapter (#357, #430).
    private var reservesTitleSpace: Bool { dynamicTypeSize.isAccessibilitySize }

    @ViewBuilder private var titleView: some View {
        if let waitingText {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if startGaveUp { Image(systemName: "exclamationmark.circle").accessibilityHidden(true) }
                Text(waitingText)
                    .lineLimit(titleLineLimit, reservesSpace: reservesTitleSpace)
                    .accessibilityIdentifier(startGaveUp ? "playback.startGaveUp.label" : "playback.starting.label")
            }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else if let rowTitle = PlaybackSourceLabels.chapterRowTitle(
            title, sourceTitle: sourceTitle, sourceTitleShownAbove: sourceTitleShownAbove) {
            Button(action: showItem) {
                Text(rowTitle)
                    .lineLimit(titleLineLimit, reservesSpace: reservesTitleSpace)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    // A plain button takes taps only on what it draws: a short title left most of the row dead (#430).
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("playback.dock.chapter.button")
        } else {
            // The title above already names the item. The row keeps the height a title would take, so leaving it out
            // never changes the rows' height, which decides whether the title fits above them (#5490).
            Text(" ")
                .lineLimit(titleLineLimit, reservesSpace: reservesTitleSpace)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var backwardControl: some View {
        if backward != .hidden {
            skimButton(backward: true, enabled: backward == .skim)
        }
    }

    @ViewBuilder private var forwardControl: some View {
        switch forward {
        case .skim, .skimDisabled:
            skimButton(backward: false, enabled: forward == .skim)
        case .playNextItem:
            // Leaves this item where it is and starts the next queued one. It says so in its label and in its symbol, so
            // it is never taken for a Skim (#3914).
            Button(action: playNextItem) {
                Image(systemName: Self.nextInQueueSymbol)
                    .minimumTapTarget()
            }
            .accessibilityLabel(forwardSpeech?.label ?? "Next in queue")
            .accessibilityValue(forwardSpeech?.value ?? "")
            .accessibilityIdentifier("playback.nextInQueue.button")
        case .nextChapter:
            Button(action: nextChapter) {
                Image(systemName: Self.nextChapterSymbol)
                    .minimumTapTarget()
            }
            .accessibilityLabel(nextChapterWords.label)
            .accessibilityValue(nextChapterWords.value)
            .accessibilityIdentifier("playback.nextChapter.button")
        case .nextChapterInSkimSlot:
            // Skim can't be pressed here, so this is a plain chapter jump: its own arrow, never Skim's (#2185).
            Button(action: nextChapter) {
                Image(systemName: Self.nextChapterInSkimSlotSymbol)
                    .minimumTapTarget()
            }
            .accessibilityLabel(nextChapterWords.label)
            .accessibilityValue(nextChapterWords.value)
            .accessibilityIdentifier("playback.nextChapter.button")
        case .hidden:
            EmptyView()
        }
    }

    /// A compact Skim arrow. VoiceOver reads the action, then where it goes ("Skim forward", "Chapter 4: Alignment, 65
    /// percent"); a dimmed one says there is nothing that way.
    private func skimButton(backward isBackward: Bool, enabled: Bool) -> some View {
        Button(action: isBackward ? skimBackward : skimForward) {
            Image(systemName: isBackward ? Self.skimBackwardSymbol : Self.skimForwardSymbol)
                .minimumTapTarget()
        }
        .disabled(!enabled || skimLocked)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(skimWords(backward: isBackward).label)
        .accessibilityValue(skimWords(backward: isBackward).value)
        .accessibilityIdentifier(isBackward ? "playback.skim.backward.button" : "playback.skim.forward.button")
    }

    /// What VoiceOver reads for a Skim arrow: the action, and where it goes when the model supplied that.
    func skimWords(backward isBackward: Bool) -> SkimDestinationSpeech.Speech {
        (isBackward ? backwardSpeech : forwardSpeech)
            ?? .init(label: SkimDestinationSpeech.label(isBackward ? .backward : .forward), value: "")
    }

    /// What VoiceOver reads for Next chapter, plain or standing in for Skim.
    var nextChapterWords: SkimDestinationSpeech.Speech {
        forwardSpeech ?? .init(label: "Next chapter", value: "")
    }
}
