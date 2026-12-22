import SwiftUI

/// The Now page's status line under the title (#6512): it keeps one line of room on every item (two at the
/// accessibility sizes), empty when there is nothing to say, so "Finished", a Margin being written out or the publisher's
/// voice coming and going on its own never moves the auto-play switch and Nearby Margins.
struct NowStatusLineSlot<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// On its side as the one pane line, one line at every size (#5490 Design, Screen 1).
    var singleLine = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        let lines = !singleLine && dynamicTypeSize.isAccessibilitySize ? 2 : 1
        KeepsRoom(alignment: .topLeading) {
            Text(String(repeating: "Finished\n", count: lines - 1) + "Finished")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
        } content: {
            content()
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "In this chapter" (or scene) and the summary under the playhead (#1629, #2060), in the room of the item's longest few
/// summaries (`SceneSummarySelector.roomSummaries`), so a scene passing changes the words and never moves Nearby
/// Margins' rows (#6512). Draws nothing when the item has no summaries.
struct SceneSummaryRoom: View {
    let room: [String]
    let summary: String?
    let followsChapters: Bool

    var body: some View {
        if !room.isEmpty {
            KeepsRoom(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(room, id: \.self) { block($0) }
                }
            } content: {
                if let summary { block(summary) }
            }
        }
    }

    private func block(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(followsChapters ? "In this chapter" : "In this scene") // #2060
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppColors.watchSecondary)
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("playback.now.sceneSummary")
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
