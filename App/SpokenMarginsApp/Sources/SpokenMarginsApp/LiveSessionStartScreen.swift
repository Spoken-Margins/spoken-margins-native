import SwiftUI
import SessionKit

/// The live session's start screen (#1989 Design, screens 1 and 2), on bone: "Pick up" lists up to three outside books,
/// newest session end first, and "Something new" is four kind tiles in the Add sheet's style. A first run has no Pick
/// up group and asks "What's it on?". Before the books index has loaded there is no Pick up group either, so the screen
/// never flashes the first-run look at a returning listener.
struct LiveSessionStartScreen: View {
    let pickUp: [OutsideBookIndex.Entry]
    let onPickUp: (OutsideBookIndex.Entry) -> Void
    let onNew: (ElsewhereKind) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct Tile: Identifiable {
        let kind: ElsewhereKind
        var systemImage: String { kind.systemImage }
        var detail: String {
            switch kind {
            case .audiobook: "Playing in another app"
            case .paper: "On your shelf"
            case .meeting: "A call, or in person"
            case .other: "A class, a talk, a show"
            }
        }
        var id: String { kind.rawValue }
    }

    /// The kinds in the order every device offers them (#5628).
    private let tiles: [Tile] = ElsewhereKind.shownOrder.map(Tile.init(kind:))

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Live session")
                    .font(.system(.largeTitle, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                if !pickUp.isEmpty {
                    groupLabel("Pick up")
                    VStack(spacing: 0) {
                        ForEach(Array(pickUp.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider().padding(.leading, 74) }
                            pickUpRow(entry)
                        }
                    }
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                groupLabel(pickUp.isEmpty ? "What's it on?" : "Something new")
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) {
                        ForEach(tiles) { tile in tileButton(tile) }
                    }
                } else {
                    // Two rows of two, so tiles in a row share a height whichever name wraps (#5628 Design, screen 5).
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { start in
                            GridRow {
                                ForEach(tiles[start ..< min(start + 2, tiles.count)]) { tile in tileButton(tile) }
                            }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(AppColors.bone)
    }

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func pickUpRow(_ entry: OutsideBookIndex.Entry) -> some View {
        Button { onPickUp(entry) } label: {
            HStack(spacing: 14) {
                BookCoverTile(title: entry.title, kind: entry.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                    Text(OutsideBookWords.pickUpFootnote(kind: entry.kind, stop: entry.stop))
                        .font(.footnote).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(OutsideBookWords.pickUpAccessibility(title: entry.title, kind: entry.kind, stop: entry.stop))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("liveSession.pickUp.\(entry.itemId)")
    }

    private func tileButton(_ tile: Tile) -> some View {
        Button { onNew(tile.kind) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: tile.systemImage)
                    .font(.title3)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 40, height: 40)
                    .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(tile.kind.label).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                Text(tile.detail).font(.footnote).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppColors.border) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("liveSession.kind.\(tile.kind.rawValue)")
    }
}
