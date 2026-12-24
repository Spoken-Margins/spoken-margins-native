import SessionKit
import SwiftUI

/// Post Margins (#1799, Design "Post Margins sheet", mockup 04): the listener's Margins not yet posted to this club,
/// grouped by item. A ticked item opens into its Margins, each with its own tick; the item tick sets all of them. The
/// pinned button posts one share packet per ticked item (`ClubCoordinator.post(items:to:)`). A failure keeps the
/// unposted Margins ticked and says why; success closes the sheet, and the club screen says "Posted to …".
struct ClubPostSheet: View {
    @ObservedObject private var model: Gate1AppModel
    @ObservedObject private var clubs: ClubCoordinator
    @ObservedObject private var itemArtwork = ItemArtworkModel.shared
    private let clubId: String
    @Environment(\.dismiss) private var dismiss
    /// The ticked Margins, by Margin id. Filled once from `ClubFeed.tickedItemIds` when the sheet first draws.
    @State private var ticked: Set<String> = []
    @State private var hasStartedTicks = false
    @State private var isPosting = false
    /// "Posting 1 of 2…": the packet being sent, and how many there are.
    @State private var posting = (index: 1, total: 1)
    @State private var failureMessage: String?
    /// The written words' size, growing with the listener's text size.
    @ScaledMetric(relativeTo: .body) private var wordsSize: CGFloat = 19
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(model: Gate1AppModel, clubId: String) {
        self.model = model
        _clubs = ObservedObject(wrappedValue: model.clubs)
        self.clubId = clubId
    }

    /// One item's offerable Margins, newest item first.
    private struct ItemGroup: Identifiable {
        let itemId: String
        let title: String
        let rows: [MarginRow]
        let inClub: Bool
        var id: String { itemId }
        var marginIds: [String] { rows.map(\.interjection.id) }
    }

    private func groups(_ record: ClubRecord) -> [ItemGroup] {
        let offerable = ClubFeed.offerable(model.clubOwnMargins, in: record)
        let offered = Set(offerable.map { "\($0.itemId)\u{1F}\($0.marginId)" })
        let rows = model.marginRows.filter { offered.contains("\($0.interjection.itemId)\u{1F}\($0.interjection.id)") }
        return Dictionary(grouping: rows, by: \.interjection.itemId)
            .map { itemId, rows in
                let sorted = rows.sorted { ($0.interjection.anchor.mediaTimeMs ?? 0, $0.interjection.createdAt) < ($1.interjection.anchor.mediaTimeMs ?? 0, $1.interjection.createdAt) }
                let title = model.libraryItems.first { $0.id == itemId }?.title ?? rows.first?.itemTitle ?? ""
                return ItemGroup(itemId: itemId, title: title, rows: sorted, inClub: record.itemIds.contains(itemId))
            }
            .sorted { ($0.rows.map(\.interjection.createdAt).max() ?? .distantPast) > ($1.rows.map(\.interjection.createdAt).max() ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            if let record = clubs.record(clubId) {
                let items = groups(record)
                content(record: record, items: items)
                    .onAppear { startTicks(record) }
                    .miniPlayerKeepOut()
            } else {
                Color.clear
                    .toolbar { cancelItem }
            }
        }
        .presentationDetents([.large])
        .alert(failureMessage ?? "", isPresented: Binding(
            get: { failureMessage != nil },
            set: { if !$0 { failureMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        }
    }

    private var cancelItem: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(ClubWords.cancel) { dismiss() }
                .disabled(isPosting)
        }
    }

    private func content(record: ClubRecord, items: [ItemGroup]) -> some View {
        let count = items.reduce(0) { $0 + $1.marginIds.filter(ticked.contains).count }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(items) { group in
                    itemSection(group)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("club.post.sheet")
        }
        .safeAreaInset(edge: .bottom) {
            footer(record: record, count: count, items: items)
        }
        .background(AppColors.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            cancelItem
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(ClubWords.postTitle)
                        .font(.headline)
                        .foregroundStyle(AppColors.text)
                    Text(record.name)
                        .font(.subheadline)
                        .foregroundStyle(AppColors.secondaryText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
        }
    }

    // MARK: Items

    private func itemSection(_ group: ItemGroup) -> some View {
        let selected = group.marginIds.filter(ticked.contains).count
        let isOpen = selected > 0
        return VStack(alignment: .leading, spacing: 8) {
            Button { toggleItem(group) } label: {
                HStack(spacing: 12) {
                    itemArt(group.itemId)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.title)
                            .font(.headline)
                            .foregroundStyle(AppColors.text)
                            .multilineTextAlignment(.leading)
                        if !isOpen || !group.inClub {
                            Text(ClubWords.itemCount(selected: selected, of: group.rows.count, inClub: group.inClub))
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Tick(isOn: selected == group.rows.count, isPartial: selected > 0 && selected < group.rows.count)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isPosting)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(group.title), \(ClubWords.itemCount(selected: selected, of: group.rows.count, inClub: group.inClub))")
            .accessibilityAddTraits(selected == group.rows.count ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("club.post.item")

            if let note = model.clubPostReadiness(itemId: group.itemId, marginIds: group.marginIds) {
                Label(note, systemImage: "clock")
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .padding(.leading, 56)
            }

            if isOpen {
                VStack(spacing: 0) {
                    ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().padding(.leading, 14) }
                        marginRow(row)
                    }
                }
                .background(AppColors.bone, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func itemArt(_ itemId: String) -> some View {
        let cover = model.libraryItems.first { $0.id == itemId }.map { SMExperienceTypeCover(row: $0, size: 44) }
            ?? SMExperienceTypeCover(id: itemId, mediaType: "text", size: 44)
        if let url = itemArtwork.url(forItem: itemId, includingSiteIcon: true) {
            ArtworkThumbnail(url: url, fallback: AnyView(cover))
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
        } else {
            cover.accessibilityHidden(true)
        }
    }

    /// A thread row: the ochre bar, "You at 26:40", the words or a waveform, and its own tick.
    private func marginRow(_ row: MarginRow) -> some View {
        let id = row.interjection.id
        let isOn = ticked.contains(id)
        let timeMs = row.interjection.hasPlace ? row.interjection.anchor.mediaTimeMs : nil
        let moment = timeMs.map { "at \(formatPlaybackTime($0))" }
        return Button { toggleMargin(id) } label: {
            HStack(alignment: .center, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(AppColors.ochre)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 4) {
                    (Text(ClubWords.you).fontWeight(.bold).foregroundStyle(AppColors.text)
                        + Text(moment.map { " " + $0 } ?? "").foregroundStyle(AppColors.secondaryText))
                        .font(.footnote)
                    if row.isWritten {
                        Text(row.fullText)
                            .font(.system(size: wordsSize, design: .serif))
                            .foregroundStyle(AppColors.text)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppColors.ochreText)
                            Text(row.preview)
                                .font(.subheadline)
                                .foregroundStyle(AppColors.secondaryText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Tick(isOn: isOn, isPartial: false)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isPosting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([ClubWords.you, moment, row.isWritten ? "written Margin" : "spoken Margin", row.preview]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("club.post.margin")
    }

    // MARK: Footer

    private func footer(record: ClubRecord, count: Int, items: [ItemGroup]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // The faces grow with the text (#5782); at accessibility sizes they sit above the warning, not beside it.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
            layout {
                let faces = model.clubPresentation(record).faces
                if !faces.isEmpty {
                    ClubFacesLine(faces: faces, overlap: 8)
                }
                Text(ClubWords.postWarning)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { post(items) } label: {
                HStack(spacing: 8) {
                    if isPosting { ProgressView().tint(.white) }
                    Text(isPosting ? ClubWords.posting(posting.index, of: posting.total) : ClubWords.postButton(count))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isPosting || count == 0)
            .opacity(count == 0 && !isPosting ? 0.5 : 1)
            .accessibilityIdentifier("club.post.button")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(AppColors.background)
    }

    // MARK: Actions

    /// The items holding the club's new Margins start ticked, with all their Margins (Design "Ticked").
    private func startTicks(_ record: ClubRecord) {
        guard !hasStartedTicks else { return }
        hasStartedTicks = true
        let own = model.clubOwnMargins
        let items = ClubFeed.tickedItemIds(own, in: record)
        ticked = Set(ClubFeed.offerable(own, in: record).filter { items.contains($0.itemId) }.map(\.marginId))
    }

    private func toggleItem(_ group: ItemGroup) {
        let ids = Set(group.marginIds)
        if ids.isSubset(of: ticked) { ticked.subtract(ids) } else { ticked.formUnion(ids) }
    }

    private func toggleMargin(_ id: String) {
        if ticked.contains(id) { ticked.remove(id) } else { ticked.insert(id) }
    }

    /// One packet per ticked item, in the order shown. A second tap while posting does nothing.
    private func post(_ items: [ItemGroup]) {
        guard !isPosting else { return }
        let request = items.compactMap { group -> (itemId: String, marginIds: [String])? in
            let ids = group.marginIds.filter(ticked.contains)
            return ids.isEmpty ? nil : (itemId: group.itemId, marginIds: ids)
        }
        guard !request.isEmpty else { return }
        isPosting = true
        posting = (index: 1, total: request.count)
        Task {
            let result = await clubs.post(items: request, to: clubId) { index in
                posting = (index: min(index, request.count), total: request.count)
            }
            isPosting = false
            if let message = result.message {
                // The items that went are now posted in the record and leave the list; the rest stay ticked.
                failureMessage = message
            } else {
                dismiss()
            }
        }
    }
}

/// A tick: a filled circle with a check, or an empty ring. The check and the fill say it, not the colour alone.
private struct Tick: View {
    let isOn: Bool
    let isPartial: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : isPartial ? "minus.circle.fill" : "circle")
            .font(.system(size: 26, weight: .regular))
            .symbolRenderingMode(.palette)
            .foregroundStyle(isOn || isPartial ? Color.white : AppColors.border, isOn || isPartial ? AppColors.evergreen : AppColors.border)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityHidden(true)
    }
}
