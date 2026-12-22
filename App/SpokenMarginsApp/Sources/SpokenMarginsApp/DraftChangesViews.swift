import SwiftUI
import SessionKit

/// Where a later draft changed (#6006), under the item screen's title: a thin track the length of the draft, a bar for
/// each change, and a dot above each change a Margin on the draft before asked for. A legend names the two shapes, so
/// nothing is told by colour alone. One VoiceOver element: "7 changes, 4 Margins on revised passages".
struct DraftChangeStrip: View {
    let plan: DraftChangesPlan
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false

    private static let trackHeight: CGFloat = 8
    private static let dotSize: CGFloat = 7
    private static let dotGap: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(AppColors.border)
                        .frame(width: width, height: Self.trackHeight)
                        .offset(y: Self.dotSize + Self.dotGap)
                    ForEach(Array(plan.stripMarks.enumerated()), id: \.offset) { _, mark in
                        let x = mark.start * width
                        let barWidth = max(4, mark.width * width)
                        Capsule()
                            .fill(AppColors.evergreen)
                            .frame(width: min(barWidth, max(4, width - x)), height: Self.trackHeight)
                            .offset(x: min(x, max(0, width - 4)), y: Self.dotSize + Self.dotGap)
                        if mark.asked {
                            Circle()
                                .fill(AppColors.ochre)
                                .frame(width: Self.dotSize, height: Self.dotSize)
                                .offset(x: min(max(0, x + barWidth / 2 - Self.dotSize / 2), max(0, width - Self.dotSize)))
                        }
                    }
                }
                .mask(alignment: .leading) {
                    // Drawn in from the left once, unless Reduce Motion is on.
                    Rectangle().frame(width: drawn || reduceMotion ? width : 0)
                }
            }
            .frame(height: Self.dotSize + Self.dotGap + Self.trackHeight)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(plan.stripAccessibilityLabel)
        .accessibilityIdentifier("item.draftChanges.strip")
        .onAppear {
            guard !drawn else { return }
            withMotion(.easeOut(duration: 0.5)) { drawn = true } // no draw-in with Reduce Motion on
        }
    }

    @ViewBuilder
    private var legend: some View {
        HStack(spacing: 6) {
            Capsule().fill(AppColors.evergreen).frame(width: 14, height: 6)
            Text(plan.changesLine)
        }
        if let margins = plan.revisedMarginsLine {
            HStack(spacing: 6) {
                Circle().fill(AppColors.ochre).frame(width: Self.dotSize, height: Self.dotSize)
                Text(margins)
            }
        }
    }
}

/// The pinned card on Now while "Hear what changed" plays (#6006): which change of how many, what kind, the Margin that
/// asked for it, and Play on / Next change. After the last change it says so and offers the whole draft.
struct DraftChangesCardView: View {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var playbackTick = 0 // the friend's card it gives way to comes and goes with the playhead (#2074)

    var body: some View {
        let _ = playbackTick
        VStack(spacing: 0) {
            // The slot's one rule (`NowPinnedSlot`): a friend's Margin card or a footnote card keeps it; the run waits.
            if let active = model.draftChanges, active.run.itemId == model.snapshot.itemId,
               NowPinnedSlot(friendsMarginCardShowing: model.pinnedMarginCard != nil, footnoteCardShowing: model.footnoteCard != nil,
                             recordingIsLocked: false).isFreeForDraftChanges {
                DraftChangesCardBody(
                    active: active,
                    onNext: { model.nextDraftChange() },
                    onPlayOn: { model.playOnFromDraftChanges() },
                    onWholeDraft: { model.playWholeDraftAfterChanges() })
            }
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
    }
}

/// The card's drawing, with everything handed in, so a layout test can draw it without a `Gate1AppModel`. Drawn as the
/// footnote card on the always-dark listening background: white words, white at 85% for the Margin's words and white at
/// 10% for the fill (listed in `ExperienceColorContrastGuardTests.systemColorBaseline`); the ochre bar marks the Margin
/// and carries no text.
struct DraftChangesCardBody: View {
    let active: ActiveDraftChanges
    var onNext: () -> Void = {}
    var onPlayOn: () -> Void = {}
    var onWholeDraft: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var run: DraftChangesRun { active.run }

    /// The first Margin that asked for the current change, and how many more did.
    private var asking: (margin: DraftChangesPlan.AskingMargin, more: Int)? {
        guard !run.isFinished else { return nil }
        let found = run.current.askingMarginIds.compactMap { active.plan.askingMargins[$0] }
        return found.first.map { ($0, found.count - 1) }
    }

    /// The card keeps one shape for the whole run, so no button moves under the listener's finger while the run hops
    /// between changes or finishes on its own (AGENTS.md, 2026-12-18, #6478): the title keeps room for its longest
    /// wording, the buttons sit in one row above anything that comes and goes, and the Margin's words, or the end's
    /// strip, draw in room kept below them from the first change.
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                // "What changed · 10 of 12" can wrap a line more than "· 9 of 12" or the end's "What changed": room for the
                // longest, so the card sitting at the top of Now never moves its buttons (audit on #6483).
                KeepsRoom(alignment: .leading) {
                    eyebrow("What changed · \(run.changes.count) of \(run.changes.count)")
                } content: {
                    eyebrow(run.eyebrow)
                }
                KeepsRoom(alignment: .leading) {
                    // Every title the run can show, each with its own symbol: the longest wording is not always the
                    // one that wraps to the most lines (#6678).
                    ZStack(alignment: .leading) {
                        ForEach(Array(Self.titleRows(changeCount: run.changes.count).enumerated()), id: \.offset) { _, row in
                            titleRow(symbol: row.symbol, title: row.title)
                        }
                    }
                } content: {
                    titleRow(symbol: run.isFinished ? "checkmark" : run.current.kind.symbol, title: run.title)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("now.draftChanges.title")
            KeepsRoom(alignment: .top) {
                // Room for both rows: at the largest text sizes Play the whole draft can wrap to more lines than Next
                // change and Play on take stacked (#6678).
                ZStack(alignment: .top) {
                    buttonRow(finished: false)
                    buttonRow(finished: true)
                }
            } content: {
                buttonRow(finished: run.isFinished)
            }
            KeepsRoom(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    // Words long enough to fill every line the Margin's words may take: an empty string reserves
                    // less than its lines, so the asked change's row stood 20 pt taller than this room and moved the
                    // buttons as the run hopped (main-t3, #6644).
                    marginRow(caption: askingCaption(more: 9), words: Self.roomWords)
                    DraftChangeStrip(plan: active.plan)
                }
            } content: {
                if run.isFinished {
                    DraftChangeStrip(plan: active.plan).environment(\.colorScheme, .dark)
                } else if let asking {
                    marginRow(caption: askingCaption(more: asking.more), words: asking.margin.words)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("now.draftChanges.margin")
                }
            }
        }
        // Always its full height, as Now's pinned slot draws it (whole, or in a scroll view past the card cap): squeezed
        // shorter, each wording truncates differently, so the card's height and its buttons' place would follow the
        // run's state (main-t3 on 4bf57a8, #6678).
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A shape view, not a style: a style background reaches into the safe area, and in the slot on its side
        // the card's tint and its VoiceOver outline ran 18 pt above its top (Test Desk on 7a256a8, #5490).
        .background { RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.10)) }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(AppColors.listeningBackground)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now.draftChanges.card")
    }

    /// Never drawn: fills the Margin row's line limit in the room kept below the buttons.
    static let roomWords = String(repeating: "Room for the words of the Margin that asked for this change. ", count: 12)

    /// Every title a run can show, with its symbol, for the room the title keeps.
    static func titleRows(changeCount: Int) -> [(symbol: String, title: String)] {
        let kinds: [DraftChange.Kind] = [.rewritten, .added, .moved, .cut]
        return kinds.map { (symbol: $0.symbol, title: $0.title) }
            + [(symbol: "checkmark", title: "That's all \(changeCount) changes"), (symbol: "checkmark", title: "That's the one change")]
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func titleRow(symbol: String, title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.white)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// Next change first (on top when they stack), Play on beside it; at the end Play the whole draft takes Next
    /// change's place.
    @ViewBuilder
    private func buttonRow(finished: Bool) -> some View {
        if finished {
            Button(action: onWholeDraft) {
                Label(ItemListeningChoices.wholeDraftTitle, systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(ListeningPrimaryButtonStyle())
            .accessibilityIdentifier("now.draftChanges.wholeDraft")
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { playOn; next }
                VStack(spacing: 8) { next; playOn }
            }
        }
    }

    private func marginRow(caption: String, words: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(AppColors.ochre).frame(width: 4)
            VStack(alignment: .leading, spacing: 4) {
                Text(caption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text(words)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 3, reservesSpace: true)
                    .truncationMode(.tail)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func askingCaption(more: Int) -> String {
        let base = "Your Margin on draft \(active.plan.earlierDraftNumber)"
        return more > 0 ? "\(base) · +\(more) more" : base
    }

    private var next: some View {
        Button(action: onNext) {
            Label("Next change", systemImage: "forward.end.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(ListeningPrimaryButtonStyle())
        .accessibilityIdentifier("now.draftChanges.next")
    }

    private var playOn: some View {
        Button(action: onPlayOn) {
            Text("Play on").frame(maxWidth: .infinity)
        }
        .buttonStyle(ListeningSecondaryButtonStyle())
        .accessibilityHint("Plays the whole draft from here")
        .accessibilityIdentifier("now.draftChanges.playOn")
    }
}
