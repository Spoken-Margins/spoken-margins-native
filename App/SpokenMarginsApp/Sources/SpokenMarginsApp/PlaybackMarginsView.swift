import Combine
import SwiftUI
import SessionKit

/// The playback screen's Margins tab (owner's prototype v3, part of #3216): every Margin of this item, own and
/// friends', in threads by place in the episode, with the filter, the Autoplay menu and "Jump to this Margin" on each
/// row. The list and its rules are `MarginsControlCenter` and `MarginsTabList`; this only draws them.
struct PlaybackMarginsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.marginsPaneColumnNamesItem) private var columnNamesItem
    @Environment(\.playerSplitPane) private var onItsSide
    @EnvironmentObject private var model: Gate1AppModel
    @State private var filter: PlaybackMarginsList.Filter = .all
    @State private var playbackTick = 0 // the jump icons follow the playhead (#2074)
    /// A quote link's card (#6505): its notes list here as "Link note" rows before Keep.
    @State private var quoteLinkCard: QuoteLinkArrival.Card?
    /// The item the filing holds (#6061) were made for, so they are cleared for that item, not whatever is selected now.
    @State private var drawnItemID: String?
    /// The note a tap asked for (#7101): where the list goes for it, its wash and its open row.
    @StateObject private var linkNote = LinkNoteVisit()

    var body: some View {
        let _ = playbackTick
        // The week's Listen Back (#5630): the Margins list of the source now playing, as on that source. Its rows start
        // that source at a Margin (as on arrival), since the week's own clock means nothing to them.
        let weekRow = ListenBackWeek.shared.actingRow(model: model)
        let paneTitle = weekRow?.itemTitle ?? model.selectedItem.title
        let source = weekRow.map { MarginsTabSource(model: model, itemId: $0.interjection.itemId) } ?? MarginsTabSource(model: model)
        let threads = MarginsTabList.threads(source.rows)
        let shown = MarginsTabList.filter(threads, filter)
        let header = MarginsPaneHeader.decide(
            threads: threads, shown: shown, columnNamesItem: columnNamesItem,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        // At accessibility sizes the gaps tighten: with the capped count still under the filter, the first Margin's row
        // ended 10 pt past an iPhone SE's 240 pt list upright (branch-t3 on 77cb2cd).
        let large = dynamicTypeSize.isAccessibilitySize
        // A quote link's notes before Keep (#6505), for the open item only: kept ones are rows among the threads.
        let arrivingNotes = weekRow == nil
            ? QuoteLinkArrival.notes(quoteLinkCard ?? model.quoteLink.card, itemId: model.selectedItem.id).filter(\.isListed) : []
        // What a link-note request chooses among: it is answered again when these change.
        let linkRows = arrivingNotes.map(\.id) + shown.map(\.id)
        // The kept links, newest first: two can each have a second note.
        let linkLayers = model.selectedItem.importedCommentaryLayers.filter(QuoteLinkNotes.isLinkNoteLayer)
            .sorted { $0.importedAt > $1.importedAt }.map(\.id)
        let answer = { (request: QuoteLinkArrival.LinkNotesRequest?, proxy: ScrollViewProxy) in
            // A newly loaded item, before the tab has forgotten the old item's ask.
            guard let request, drawnItemID == nil || drawnItemID == source.itemId else { return }
            // Listen Back's week lists another source: no note there is the one asked for, now or later.
            if weekRow != nil { return model.quoteLink.dropLinkNotesRequest() }
            guard let target = QuoteLinkNotes.scrollTarget(
                    arriving: arrivingNotes, threads: shown, requested: request.note, linkLayers: linkLayers),
                  model.quoteLink.takeLinkNotesRequest(request.number) else { return }
            linkNote.show(target, proxy: proxy, voiceOver: UIAccessibility.isVoiceOverRunning)
        }
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: large ? 4 : 8) {
                // Not at accessibility sizes, where it took three lines and pushed the first Margin off the screen, and
                // not on its side, where the controls column already names the item (#5803, #5775, #5623).
                if header.showsTitle {
                    Text(paneTitle)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.watchSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                MarginsFilterControls(filter: $filter, count: header.count, from: header.from,
                                      showsAutoplay: header.autoplay == .countLine)
                // File all (#6061), under the count line, on the item's own Margins; not in Listen Back's week.
                if weekRow == nil {
                    MarginFilingBarView(screen: Self.filingScreen(source.itemId), marginIDs: Self.ownMarginIDs(shown), surface: .listening)
                }
                if header.showsFilterEmptyLine {
                    Text(MarginsPaneHeader.filterEmptyLine)
                        .foregroundStyle(AppColors.watchSecondary)
                }
                ItemMarksSection(center: model.markCenter, itemId: source.itemId,
                                 showsEmptyOutline: header.showsEmptyOutline && arrivingNotes.isEmpty)
                ForEach(arrivingNotes) { note in
                    QuoteLinkNoteRow(note: note, identifier: "margins.linkNote.\(note.number)")
                        .modifier(AskedArrivingLinkNote(visit: linkNote, id: note.id))
                        .id(note.id)
                }
                MarginsThreadListView(
                    source: source, threads: shown, mode: weekRow == nil ? .playback : .arrival,
                    playheadMs: weekRow.map { $0.interjection.anchor.mediaTimeMs ?? 0 } ?? model.snapshot.currentMediaTimeMs ?? 0,
                    linkNote: linkNote)
                // On its side the rows stop growing at xxxLarge, so the first Margin, its "See more" included, is whole
                // above the switch (#5490 Design ruling, 2026-12-21). The header above keeps its own caps.
                .dynamicTypeSize(DynamicTypeSize.paneRange(onItsSide: onItsSide))
                // At accessibility sizes Autoplay under the count pushed the first Margin out of a landscape pane and an
                // iPhone SE's list, so it comes after the rows.
                MarginsCountLine(count: nil, showsAutoplay: header.autoplay == .listEnd)
                Button(action: model.openMargins) {
                    Label("All Margins and export", systemImage: "quote.bubble").frame(minHeight: 44).contentShape(Rectangle())
                }
                .tint(AppColors.listeningAccent)
                .accessibilityIdentifier("playback.margins.collection.button")
            }
            .padding(.horizontal, 22)
            .padding(.top, large ? 8 : 18)
            .padding(.bottom, 18)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            // The filing chips show for the whole visit or not at all (#6061, #6478).
            .environment(\.marginFilingScreen, Self.filingScreen(source.itemId))
        }
        .closesMarkStripOnScroll()
        .modifier(LinkNoteScrollWatch(visit: linkNote))
        // A "Link note" button or the card's "More" line (#6505, #7101): answered with the request that arrived and the
        // rows of now. A tab the tap opened answers when it appears; one already showing, when the request comes; one
        // still loading its rows, when they appear.
        .onReceive(model.quoteLink.linkNotesRequestUpdates) { answer($0, proxy) }
        .onChange(of: linkRows) { answer(model.quoteLink.linkNotesRequest, proxy) }
        // A request no row answered ends with the tab, so a later change never scrolls the list without a tap.
        .onDisappear {
            model.quoteLink.dropLinkNotesRequest()
            linkNote.forget()
        }
        .onChange(of: filter) {
            model.quoteLink.dropLinkNotesRequest()
            linkNote.forget()
        }
        .onChange(of: source.itemId) {
            model.quoteLink.dropLinkNotesRequest()
            linkNote.forget()
        }
        }
        .onReceive(model.quoteLink.cardUpdates) { quoteLinkCard = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("margins.screen")
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
        // Another item on the same screen is a new visit: the old item's holds go, and they go for the item drawn.
        .task(id: source.itemId) {
            if let old = drawnItemID, old != source.itemId {
                MarginFilingCenter.shared.screenLeft(Self.filingScreen(old))
                MarginTagCenter.shared.screenLeft(Self.filingScreen(old))
            }
            drawnItemID = source.itemId
        }
        .onDisappear {
            MarginFilingCenter.shared.screenLeft(Self.filingScreen(drawnItemID ?? source.itemId))
            MarginTagCenter.shared.screenLeft(Self.filingScreen(drawnItemID ?? source.itemId))
        }
    }

    /// The File all bar's hold (#6061) is per item: a newly loaded item decides again.
    static func filingScreen(_ itemId: String) -> String { "player|\(itemId)" }

    /// The session-scoped ids of your own Margins among the shown threads: what File all may file (#6061).
    static func ownMarginIDs(_ threads: [MarginsTabList.Thread]) -> [String] {
        threads.flatMap(\.entries).compactMap { entry in
            guard entry.row.isYours, !entry.row.isStop, case .local(let id) = entry.row.reference else { return nil }
            return id
        }
    }
}

/// The empty Margins pane (#5623 Design): the outline of a Margin holding the Record and pencil glyphs, a picture of the
/// two buttons in the controls rather than buttons, and one line that points nowhere, so it is true upright and on its
/// side. The sentence it replaces said "using the controls below" while, on its side, they were to the left.
struct MarginsEmptyOutline: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "mic.fill")
                Image(systemName: "pencil")
            }
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(AppColors.listeningAccent)
            Text(MarginsPaneHeader.emptyOutlineLine)
                .font(.callout)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 17)
        .padding([.trailing, .vertical], 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(AppColors.listeningAccent.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(AppColors.listeningAccent)
                .frame(width: 3)
                .padding(.vertical, 10)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MarginsPaneHeader.emptyOutlineSpoken)
        .accessibilityIdentifier("playback.margins.empty")
    }
}

/// The Margins filter across the whole line, as the Now / Timeline / Margins switch is drawn, and under it a line with the
/// Margins pane's count and, when the list has a friend's Margin, the Autoplay menu at its end. That line is drawn only
/// when it holds something (the arrival screen has no count, and the pane none for an item with no Margins), and it stacks
/// at accessibility sizes.
///
/// The filter used to share one line with the menu, fixed to its ideal width so the menu fitted beside it. Its chips are
/// drawn to fill their share of the line, so at their ideal width they shrank to their words: the selected pill hugged
/// "✓ All" with no room around it and "Mine" ran into "Shared" (#5773). The menu shows when the list
/// has a friend's Margin: the same rows the screen draws, so a friend's row is never shown without it (lane T4 on
/// 5bdcb06, step 4, found it missing while Sam's and Rae's rows showed).
struct MarginsFilterControls: View {
    @Binding var filter: PlaybackMarginsList.Filter
    /// "2 Margins" (`MarginsPaneHeader`); nil draws no count.
    var count: String? = nil
    /// "4 from Ada" beside the count (#5706); nil draws none.
    var from: MarginsPaneHeader.From? = nil
    let showsAutoplay: Bool

    var body: some View {
        PlaybackMarginsFilterView(selection: $filter)
        MarginsCountLine(count: count, from: from, showsAutoplay: showsAutoplay)
    }
}

/// "2 Margins" and Autoplay, side by side, stacked at accessibility sizes; nothing when neither shows. The count's words
/// stop growing at the filter's cap: uncapped, its 51 pt line at accessibility5 left the first Margin's row 20 pt past a
/// landscape pane and an iPhone SE's list (branch-t3 on e2e7ea8), and the Design keeps it under the filter.
struct MarginsCountLine: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let count: String?
    var from: MarginsPaneHeader.From? = nil
    let showsAutoplay: Bool

    var body: some View {
        let large = dynamicTypeSize.isAccessibilitySize
        let layout = large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        if count != nil || showsAutoplay {
            layout {
                if let count {
                    // The count and the friends part keep one line at every size, so the first Margin doesn't move;
                    // only the friend's name gives way.
                    HStack(spacing: 4) {
                        Text(count)
                            .font(.caption)
                            .dynamicTypeSize(...PlaybackMarginsFilterView.textCap)
                            .foregroundStyle(AppColors.watchSecondary)
                            .fixedSize()
                            .accessibilityIdentifier("playback.margins.count")
                        if let from {
                            MarginsFromWords(from: from)
                                .layoutPriority(-1)
                                .motionTransition(.opacity.combined(with: .offset(y: 8)))
                        }
                    }
                    // Keyed on whether it shows, so a packet landing raises it in, not every change of its words.
                    .motionAnimation(.easeOut(duration: 0.45), value: from != nil)
                }
                if showsAutoplay {
                    if !large { Spacer(minLength: 0) }
                    MarginsAutoplayMenu().fixedSize(horizontal: !large, vertical: false)
                }
            }
        }
    }
}

/// "· 👥 4 from Ada" after the pane's count (#5706 Design): whose of the shown Margins a friend sent, with the glyph the
/// Margins tab draws beside the same number. Plum, the app's friends colour, at its dark value on the always-dark plate.
/// Two names give way to "2 friends", then to the number alone, before anything is cut. One element for VoiceOver, which
/// reads the whole names.
struct MarginsFromWords: View {
    let from: MarginsPaneHeader.From

    var body: some View {
        HStack(spacing: 4) {
            Text("·")
                .foregroundStyle(AppColors.watchSecondary)
            Image(systemName: PlaybackPaneSwitchView.friendsGlyph)
                .font(.caption2.weight(.semibold))
            ViewThatFits(in: .horizontal) {
                Text(from.words)
                Text(from.shortWords)
                Text(from.tightWords).truncationMode(.tail)
            }
            .font(.caption.weight(.medium))
        }
        .dynamicTypeSize(...PlaybackMarginsFilterView.textCap)
        .foregroundStyle(Color.playbackSegment(PlaybackSegmentPalette.friendGlyph))
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(from.spoken)
        .accessibilityIdentifier("playback.margins.from")
    }
}

/// "Autoplay Unheard ▾": Unheard Margins, All Margins or Off, on the existing auto-play path
/// (`Gate1AppModel.setMarginsAutoplay`). Only shown when a friend's Margins are on the item, as the Now tab's switch is.
struct MarginsAutoplayMenu: View {
    @EnvironmentObject private var model: Gate1AppModel
    // Read here so the menu redraws when the preference changes; the model reads the same key.
    @AppStorage(Gate1AppModel.marginsAutoplayIncludesHeardKey) private var includesHeard = false

    var body: some View {
        let current = MarginsAutoplaySetting.current(autoPlayOn: model.importedCommentaryAutoPlayEnabled, includesHeard: includesHeard)
        Menu {
            Picker(MarginsControlCenter.Autoplay.menuTitle, selection: Binding(
                get: { current },
                set: { model.setMarginsAutoplay($0) })) {
                ForEach(MarginsControlCenter.Autoplay.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text("Autoplay").foregroundStyle(AppColors.watchSecondary)
                Text(current.shortTitle).fontWeight(.semibold).foregroundStyle(.white)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(AppColors.watchSecondary)
            }
            .font(.footnote)
            .lineLimit(1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Autoplay, \(current.title)")
        .accessibilityIdentifier("playback.margins.autoplay")
    }
}
