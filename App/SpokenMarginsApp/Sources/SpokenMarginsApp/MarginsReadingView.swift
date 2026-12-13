import SessionKit
import SessionKitPersistence
import SwiftUI

/// Which item's reading view a "Read all" opened (#5685).
struct MarginsReadingTarget: Identifiable, Equatable {
    let itemId: String
    let itemTitle: String
    var id: String { itemId }
}

/// The reading view (#5685): one scroll of every Margin on an item, in full, in source order. The owner: "no way that I
/// can quickly scroll through everything" (2026-12-02). Opened from the item screen's Margins section and from an item
/// group on the Margins tab.
///
/// Read-only: opening or scrolling plays nothing, marks nothing heard and sends nothing. Each card's context menu has
/// "Play this moment" (the row's own start) and "Details". The pinned "Hear them in order" does what the Next Margin
/// pill's second listen does for this item. The layout is `MarginsReadingSections`; the rows are the Margins tab's
/// (`MarginsTabSource`), so the count here is the count on the item screen and the tab.
struct MarginsReadingView: View {
    static let wordsComing = "Words still coming"

    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var photoIndex = SavedMarginPhotoIndex.shared
    @State private var selectedMargin: MarginRow?
    @State private var selectedSharedMargin: SharedMarginRow?
    /// Another item's drafts, read when the view opens on it (#5523). The open item's come with its details.
    @State private var loadedDrafts: DraftDetail?
    /// An outside book's sessions (#1989), read off the main thread when the view opens on a book: its headings are
    /// the sessions, not paragraphs of the notes.
    @State private var bookRecord: LiveSessionRecord?
    /// Another item's chapters, paragraphs and end, read lightly off the main thread when the view opens on it (#5630), so
    /// its notebook reads under its own chapters wherever it opens. Until they arrive it shows spans, with no spinner.
    @State private var headings: ItemNotebookHeadings?

    let itemId: String
    let itemTitle: String

    var body: some View {
        let drafts = drafts
        let source = MarginsTabSource(model: model, itemId: itemId, drafts: drafts)
        let sections = bookRecord.map { MarginsReadingSections.outsideBook(record: $0, threads: MarginsTabList.threads(source.rows)) }
            ?? Self.sections(source: source, model: model, drafts: drafts, headings: headings)
        let listen = source.secondListen
        let canHear = listen.map { source.canStart($0) } ?? false
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MarginsReadingSections.eyebrow(source.rows))
                        .font(.footnote.weight(.bold))
                        .tracking(1.2)
                        .foregroundStyle(AppColors.evergreen)
                        .accessibilityLabel(MarginsReadingSections.eyebrow(source.rows).capitalized)
                    Text(itemTitle)
                        .font(.system(.largeTitle, design: .serif).weight(.bold))
                        .foregroundStyle(AppColors.text)
                        // At AX5 a full-size title filled half the sheet before the first Margin (Test Desk, #5717).
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(sections) { section in
                    sectionView(section, source: source)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(AppColors.bone.ignoresSafeArea())
        // The close button sits in its own strip, so scrolled words never pass under it (Test Desk, #5717).
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack { Spacer(); closeButton }.background(AppColors.bone)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let listen, canHear { hearBar(listen, source: source) }
        }
        .presentationDetents([.large])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("margins.reading.screen")
        .trackedSheet(item: $selectedMargin) { row in
            ExperienceMarginDetailView(row: row).environmentObject(model)
        }
        .trackedSheet(item: $selectedSharedMargin) { row in
            SharedMarginDetailView(row: row).environmentObject(model)
        }
        .task(id: itemId) {
            if itemId != model.selectedItem.id { loadedDrafts = await model.loadDraftDetail(itemId: itemId) }
        }
        .task(id: "headings-\(itemId)") {
            guard itemId != model.selectedItem.id, let store = model.store else { return }
            let itemId = itemId
            let hidden = model.hiddenSenders.current // a hidden sender's shared map isn't the one on screen
            headings = try? await StoreReader(store).read(priority: .userInitiated) {
                try $0.notebookHeadings(itemId: itemId, hiddenSenders: hidden)
            }
        }
        .task(id: "book-\(itemId)") {
            guard OutsideBookShelf.shared.index?.entry(itemId: itemId) != nil,
                  let directory = Gate1AppModel.liveSessionDirectory else { return }
            let itemId = itemId
            bookRecord = await Task.detached(priority: .userInitiated) {
                LiveSessionRecord.load(itemId: itemId, from: directory)
            }.value
        }
    }

    /// Where this item's Margins are in its text now, and which a later draft revised (#5523).
    private var drafts: DraftDetail {
        itemId == model.selectedItem.id ? model.selectedItem.drafts : (loadedDrafts ?? DraftDetail())
    }

    /// The sections: the open item's own chapters, scenes or spans; for another item (opened from the Margins tab) the
    /// notebook is built from the rows the Margins list holds, under the item's own chapters or paragraphs once `headings`
    /// are read (#5630), and spans until then.
    /// On a written-over item (#5523) a moved Margin sits at its new place and a missing one goes last (`drafts`).
    static func sections(
        source: MarginsTabSource, model: Gate1AppModel, drafts: DraftDetail, headings: ItemNotebookHeadings? = nil
    ) -> [MarginsReadingSections.Section] {
        if source.itemId == model.selectedItem.id {
            // The item screen's preview reads its rows from the same page (#5989).
            return MarginsReadingSections.openItemPage(
                model.selectedItem, rows: source.rows,
                // Every listen's, as the rows hold them; before the Margins list has read a just-opened item it
                // holds none, and the rows come from the item itself, so the item's own Margins stand.
                ownMargins: source.own.isEmpty ? nil : source.rows.compactMap { source.ownRow($0)?.interjection },
                hiddenSenders: model.hiddenSenders.current, drafts: drafts)
        }
        let threads = MarginsTabList.threads(source.rows)
        let ownMargins = source.rows.compactMap { source.ownRow($0)?.interjection }.map(drafts.placed)
        let shared = source.rows.compactMap { source.sharedRow($0) }
        var layers: [ImportedCommentaryLayer] = []
        for row in shared where !layers.contains(where: { $0.id == row.layer.id }) { layers.append(row.layer) }
        let unit: ItemNotebook.Unit = source.rows.contains { $0.timeMs != nil } ? .media : .text
        // Headings in another unit than the rows' would place Margins by the wrong measure: spans instead.
        let heads = headings?.unit == unit ? headings : nil
        let notebook = ItemNotebook.build(
            unit: unit, chapters: heads?.chapters ?? [], scenes: heads?.scenes ?? [], paragraphStarts: heads?.paragraphStarts ?? [], end: heads?.end,
            ownMargins: ownMargins, sharedMargins: shared.map(\.interjection),
            senderNames: ItemNotebook.senderNames(from: layers))
        return MarginsReadingSections.build(
            notebook: notebook, threads: threads, unit: unit, end: heads?.end, paragraphStarts: heads?.paragraphStarts ?? [],
            drafts: drafts)
    }

    /// A moved Margin's row at its new place (#5523), for its place line only: the copy's percent, with no chapter or
    /// paragraph, which were worked out at the old place. Any other row as it is. Never saved.
    private static func placedRow(_ row: MarginRow, drafts: DraftDetail) -> MarginRow {
        guard case .moved = drafts.placement(of: row.interjection.id) else { return row }
        return MarginRow(
            interjection: drafts.placed(row.interjection), itemTitle: row.itemTitle, sessionDate: row.sessionDate,
            place: nil, transcriptWaitsForAnswer: row.transcriptWaitsForAnswer)
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
                .frame(width: 36, height: 36)
                .background(.regularMaterial, in: Circle())
                .minimumTapTarget() // a 44 pt target around the 36 pt button
        }
        .buttonStyle(.plain)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("margins.reading.close")
    }

    private func sectionView(_ section: MarginsReadingSections.Section, source: MarginsTabSource) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // The heading and its range wrap together at large sizes rather than truncate.
            (Text(section.title.uppercased()).font(.footnote.weight(.bold)).tracking(1.1)
                + Text(section.range.map { " · \($0)" } ?? "").font(.footnote))
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(section.range.map { "\(section.title), \($0)" } ?? section.title)
                .accessibilityAddTraits(.isHeader)
            ForEach(section.threads) { thread in
                ForEach(thread.entries) { entry in
                    card(entry.row, source: source)
                        .padding(.leading, entry.isReply ? 18 : 0)
                }
            }
        }
    }

    /// The card's 3 pt bar: a fill with nothing drawn on it, so plain ochre is allowed here (#1920 limits ochre text and icons).
    private static func barFill(isYours: Bool) -> Color {
        if isYours { return AppColors.ochre }
        return AppColors.plum
    }

    /// One Margin, in full: a coloured bar (ochre yours, plum a friend's), where and when or who and where, then every word.
    private func card(_ row: MarginsControlCenter.Row, source: MarginsTabSource) -> some View {
        let own = source.ownRow(row)
        let drafts = drafts
        let placement = own.map { drafts.placement(of: $0.interjection.id) } ?? .placed
        // A passage no longer in a written-over text says so, and one a later draft changed says which (#5523).
        let meta = own.map { Self.placedRow($0, drafts: drafts) }.map {
            MarginPlacePresentation.readingLine(
                place: $0.interjection.hasPlace ? $0.placeDescription() : MarginRowWording.noPlace,
                revisedIn: drafts.revisedInByMarginId[$0.interjection.id], placement: placement)
        }
            ?? MarginsReadingSections.friendPlaceLine(name: row.shownName, timeMs: row.timeMs, placeText: source.placeText(row))
        let attention = source.attention(row)
        let photo = own.flatMap { photoIndex.photo(forMarginId: $0.interjection.id) }
        return HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Self.barFill(isYours: row.isYours))
                .frame(width: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                if row.isYours {
                    Text(meta)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.ochreText)
                } else {
                    (Text(row.shownName).foregroundStyle(AppColors.text)
                        + Text(meta.dropFirst(row.shownName.count)).foregroundStyle(AppColors.secondaryText))
                        .font(.footnote.weight(.semibold))
                }
                words(row, attention: attention)
                if let photo {
                    LiveSessionPhotoThumbnail(source: .kept(photo.photo), height: 120, isSquare: false, surface: .page)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            .padding(.trailing, 16)
            .padding(.vertical, 14)
        }
        // Panel, not the cream capture colour: cream stays cream in dark mode while the words turn light, and the Test
        // Desk could not read them (#5717). Every colour on it has a measured pair on panel.
        .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            // A passage no longer in a written-over text has no moment to play (#5523).
            if source.canJump(row) && placement != .missing {
                Button("Play this moment", systemImage: "play.fill") {
                    source.jump(to: row, model: model)
                    dismiss()
                }
            }
            Button("Details", systemImage: "info.circle") {
                if let own { selectedMargin = own } else if let shared = source.sharedRow(row) { selectedSharedMargin = shared }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("margins.reading.card.\(row.id)")
    }

    /// The words, with no line limit. A voice Margin whose words haven't come shows a still waveform and "Words still
    /// coming"; your own with something to fix says what, as its row does.
    @ViewBuilder
    private func words(_ row: MarginsControlCenter.Row, attention: String?) -> some View {
        switch row.words {
        case .text(let text):
            Text(text)
                .font(.system(.body, design: .serif))
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .coming:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "waveform")
                    .foregroundStyle(AppColors.ochreText)
                    .accessibilityHidden(true)
                Text(attention ?? Self.wordsComing)
                    .font(.system(.body, design: .serif).italic())
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "Hear them in order": the same start as the pill's second listen for this item.
    private func hearBar(_ listen: ItemListeningChoices.SecondListen, source: MarginsTabSource) -> some View {
        Button {
            source.start(listen, model: model)
            dismiss()
        } label: {
            // The whole label at every size, wrapping at the largest, never cut to "Hear them" (Test Desk, #5717).
            Label("Hear them in order", systemImage: "play.fill")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(AppColors.evergreen, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hear them in order. \(listen.accessibilityLabel)")
        .accessibilityIdentifier("margins.reading.hear")
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(AppColors.bone)
    }
}
