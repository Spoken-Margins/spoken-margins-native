import SwiftUI
import SessionKit

/// A collection as one Library row (#3769), shaped like a Following show row (#5584, Design 2026-12-04): the entry its
/// ▶ starts, as a picture on a small stack of card edges, then the collection's name, that entry's title and the count,
/// then ▶ and ›. The words come from `LibraryCollectionRowWords`, and the picture, the title and ▶ all read
/// `row.nextEntry`, the play plan's start item, so the preview never names something ▶ won't play. The row carries no
/// colour-only state: the count says how many are unfinished, and an import in progress says "Adding 3 of 24…" next to
/// a spinner.
struct LibraryCollectionRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    /// The stack's size, 56 pt wide at the default text size; every measure of the tile scales with it.
    @ScaledMetric(relativeTo: .body) private var tileWidth: CGFloat = 56
    let row: LibraryCollectionRow
    let isCurrent: Bool
    /// The next entry's picture, from the Library's artwork lookup; nil draws its media symbol.
    var artworkURL: URL? = nil
    /// The next entry is the item sounding now, so ▶ is a pause button, as on item rows (#4698).
    var isPlayingNow: Bool = false
    let open: () -> Void
    /// ▶: plays the plan, or pauses while `isPlayingNow`. The screen decides which.
    let play: () -> Void
    let addToQueue: () -> Void
    let rename: () -> Void
    let exportMargins: () -> Void
    /// Nil for a Following-only collection (#5583): deleting it from the Library would delete the Following collection,
    /// so it is deleted there.
    let delete: (() -> Void)?
    /// "Show in Following", for a Following-only collection (#5583).
    var showInFollowing: (() -> Void)? = nil

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // Side by side would leave about 200 pt for 40 pt text: the tile, ▶ and › go on top, the words below.
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 0) {
                        Button(action: open) { tile }
                            .buttonStyle(.plain)
                            .accessibilityHidden(true)
                        Spacer(minLength: 12)
                        playButton
                        chevron
                    }
                    Button(action: open) {
                        textColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(OpenButtonAccessibility(row: row, isCurrent: isCurrent, isPlayingNow: isPlayingNow))
                }
            } else {
                HStack(spacing: 0) {
                    Button(action: open) {
                        HStack(alignment: .center, spacing: 12) {
                            tile
                            textColumn
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(OpenButtonAccessibility(row: row, isCurrent: isCurrent, isPlayingNow: isPlayingNow))
                    playButton
                    chevron
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(AppColors.bone)
        .overlay(alignment: .leading) {
            if isCurrent {
                Rectangle().fill(AppColors.evergreen).frame(width: 3)
            }
        }
        // The next entry changing while the row is on screen deals the new picture onto the stack; progress ticks don't.
        .motionAnimation(.easeInOut(duration: 0.45), value: row.nextEntry?.itemID)
        .contextMenu {
            Button(LibraryBulkAction.addToQueue.title, systemImage: LibraryBulkAction.addToQueue.symbol, action: addToQueue)
            Button("Export Margins…", systemImage: "doc.text", action: exportMargins)
            Button("Rename…", systemImage: "pencil", action: rename)
            if let showInFollowing {
                Button("Show in Following", systemImage: AppRoot.sources.systemImage, action: showInFollowing)
            }
            if let delete {
                Button("Delete Collection…", systemImage: "trash", role: .destructive, action: delete)
            }
        }
        // The same actions for VoiceOver and Switch Control, which can't long-press (#1917).
        .accessibilityActions {
            Button(LibraryBulkAction.addToQueue.title, action: addToQueue)
            Button("Export Margins", action: exportMargins)
            Button("Rename", action: rename)
            if let showInFollowing { Button("Show in Following", action: showInFollowing) }
            if let delete { Button("Delete Collection", action: delete) }
        }
    }

    // MARK: Words

    private var textColumn: some View {
        let unlimited = dynamicTypeSize.isAccessibilitySize
        let next = LibraryCollectionRowWords.nextLine(row)
        let count = LibraryCollectionRowWords.countLine(row)
        return VStack(alignment: .leading, spacing: 2) {
            Text(row.name)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.leading)
                .lineLimit(unlimited ? nil : 1)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let symbol = next.symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(symbol == LibraryCollectionRowWords.newMarginsSymbol ? AppColors.plum : AppColors.secondaryText)
                }
                Text(next.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(unlimited ? nil : 2)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
            }
            .font(.subheadline)
            .foregroundStyle(AppColors.secondaryText)
            if let count {
                HStack(spacing: 6) {
                    if row.progress.isImporting { ProgressView().controlSize(.mini) }
                    countText(count)
                        .multilineTextAlignment(.leading)
                        .lineLimit(unlimited ? nil : 1)
                        .contentTransition(.opacity)
                }
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .padding(.top, 1)
            }
        }
    }

    /// The count, with "new Margins" in plum and semibold when a friend's Margins are waiting.
    private func countText(_ line: LibraryCollectionRowWords.RowLine) -> Text {
        guard let highlight = line.highlight else { return Text(line.text) }
        return Text(line.text) + Text(highlight).foregroundStyle(AppColors.plum).fontWeight(.semibold)
    }

    // MARK: ▶ and ›

    /// ▶ as an icon, like Following's (#5584): play, play again, or pause while the next entry sounds. Its VoiceOver label
    /// names the entry it starts. An empty collection has no ▶, only an empty slot that keeps › in line.
    @ViewBuilder private var playButton: some View {
        if let symbol = LibraryCollectionRowWords.playSymbol(row, isPlayingNow: isPlayingNow) {
            Button(action: play) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LibraryCollectionRowWords.playAccessibilityLabel(row, isPlayingNow: isPlayingNow) ?? row.name)
            .accessibilityIdentifier("library.collection.\(row.collectionID).play")
        } else {
            Color.clear
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
    }

    private var chevron: some View {
        Button(action: open) {
            Image(systemName: "chevron.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }

    // MARK: The up-next stack

    /// 1 at the default text size, up to 76 / 56 at the largest.
    private var scale: CGFloat { min(max(tileWidth, 56), 76) / 56 }

    /// The next entry's picture on top of two card edges, so the row always reads as several things (#5584).
    private var tile: some View {
        let s = scale
        return ZStack(alignment: .top) {
            edgeCard(inset: 10 * s, far: true)
            edgeCard(inset: 5 * s, far: false)
                .offset(y: 4 * s)
            frontCard
                .offset(y: 8 * s)
        }
        .frame(width: 56 * s, height: 64 * s, alignment: .top)
        .accessibilityHidden(true)
    }

    /// One card behind the front one: 20 pt tall, 4 pt of it showing, `secondaryText` mixed into bone. The nearer card
    /// has a bone ring, so the two edges read as separate cards.
    private func edgeCard(inset: CGFloat, far: Bool) -> some View {
        let s = scale
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 9 * s, style: .continuous)
        let tint = far ? AppColors.secondaryText.opacity(isDark ? 0.4 : 0.28) : AppColors.secondaryText.opacity(isDark ? 0.62 : 0.5)
        let ringed = !far
        return shape.fill(AppColors.bone)
            .overlay(shape.fill(tint))
            .frame(width: 56 * s - 2 * inset, height: 20 * s)
            .background {
                if ringed {
                    RoundedRectangle(cornerRadius: 9 * s + 1.5, style: .continuous).fill(AppColors.bone).padding(-1.5)
                }
            }
    }

    private var frontCard: some View {
        let s = scale
        let shape = RoundedRectangle(cornerRadius: 12 * s, style: .continuous)
        return Group {
            if let next = row.nextEntry {
                ArtworkThumbnail(url: artworkURL, fallback: AnyView(symbolCard(next.row.mediaSymbol)))
                    .saturation(row.playPlan?.label == .playAgain && !row.progress.isImporting ? 0.25 : 1)
            } else {
                // Nothing here yet: a dashed outline, not a stack symbol drawn over the stack's own edges.
                shape.fill(AppColors.bone)
                    .overlay(shape.strokeBorder(AppColors.secondaryText.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
            }
        }
        .frame(width: 56 * s, height: 56 * s)
        .clipShape(shape)
        .background(RoundedRectangle(cornerRadius: 12 * s + 1.5, style: .continuous).fill(AppColors.bone).padding(-1.5))
        .id(row.nextEntry?.itemID)
        .motionTransition(.asymmetric(
            insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.9)),
            removal: .move(edge: .bottom).combined(with: .opacity)))
    }

    /// The item row's symbol, larger, for an entry with no picture.
    private func symbolCard(_ symbol: String) -> some View {
        AppColors.softGreen.overlay {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(AppColors.evergreen)
        }
    }
}

/// The open button is what VoiceOver reads for the row: its label, the hint, the id and the current mark.
private struct OpenButtonAccessibility: ViewModifier {
    let row: LibraryCollectionRow
    let isCurrent: Bool
    let isPlayingNow: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(LibraryCollectionRowWords.accessibilityLabel(row, isPlayingNow: isPlayingNow))
            .accessibilityHint("Opens the collection.")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityIdentifier("library.collection.\(row.collectionID)")
    }
}
