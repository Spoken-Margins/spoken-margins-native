import SessionKit
import SwiftUI

struct PlaybackTitleStatus {
    let words: String
    let voiceOverWords: String
    let color: Color

    static let finished = PlaybackTitleStatus(words: "Finished", voiceOverWords: "Finished", color: AppColors.listeningAccent)
}

struct PlaybackSourceTitleView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    /// `.compact` while a friend's Margin card holds its slot: one small line, so the title never crowds the card (#3598).
    var mode: PlaybackTitleMode = .full
    /// The show or source name, for the compact line; the title itself when nil.
    var sourceName: String?
    let sleepTimerState: SleepTimerState
    let sleepTimerRemainingSeconds: Int?
    /// What the listener calls the item, for the End of Item tag: "Sleep at episode end" (#5736).
    var sleepTimerNoun: SourceNoun = .text
    let showItem: () -> Void
    /// At the top of the landscape split's column (#5490): `.title3` serif bold in up to two lines, with the sleep tag
    /// under it so the title has the column's whole width. The screen puts it there only when it fits whole
    /// (`PlayerSplitColumnTitle`), so it is never cut off. While a friend's card is pinned it is today's compact line.
    var inSplitColumn = false
    /// What is new about the item, said at the start of the one-line forms so it takes no row of its own (#7112):
    /// "Finished", or how the listener's own Margins are being written down.
    var status: PlaybackTitleStatus?

    /// The one-line forms' words, the status first.
    private func oneLine(_ line: String) -> Text {
        guard let status else { return Text(line) }
        return Text("\(Text(status.words).foregroundStyle(status.color)) · \(line)")
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize || inSplitColumn
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: inSplitColumn ? 4 : 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            Button(action: showItem) {
                switch mode {
                case .full where inSplitColumn:
                    Text(title)
                        .font(PlayerSplitColumnTitle.titleFont)
                        .lineLimit(PlayerSplitColumnTitle.maxLines)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.white)
                case .full:
                    PlaybackHeaderTitle(title: title)
                        .foregroundStyle(.white)
                case .paneLine:
                    // On its side with the title left out of the column (#5490 Design, 2026-12-20): the item's own title
                    // in one quiet line, so the passage under it keeps three lines. The full title is one tap away.
                    oneLine(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(AppColors.watchSecondary)
                        .accessibilityLabel(title)
                case .compact:
                    oneLine(PlaybackTitleMode.compactLine(title: title, sourceName: sourceName))
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(AppColors.watchSecondary)
                        .accessibilityLabel(title) // VoiceOver still reads the full title
                }
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .frame(maxWidth: .infinity, alignment: .leading)
            // The label stays the title, so the status is the button's value.
            .accessibilityValue(mode == .full ? "" : status?.voiceOverWords ?? "")
            .accessibilityHint("Opens details and listening-session history")
            .accessibilityInputLabels(mode.voiceControlNames(title: title, sourceName: sourceName).map { Text($0) })
            .accessibilityIdentifier("playback.itemTitle.button")

            PlaybackSleepTagView(state: sleepTimerState, remainingSeconds: sleepTimerRemainingSeconds, noun: sleepTimerNoun)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
                // One line under the pane line, so a running sleep timer adds at most one line (#5490 Design).
                .lineLimit(mode == .paneLine ? 1 : nil)
        }
    }
}

#Preview("Source with active sleep") {
    PlaybackSourceTitleView(title: "An article with a longer title", sleepTimerState: .armed(mode: .minutes15, deadline: nil, chapterId: nil), sleepTimerRemainingSeconds: 720, showItem: {})
        .padding()
        .background(AppColors.listeningBackground)
}

#Preview("Large text") {
    PlaybackSourceTitleView(title: "An article with a longer title", sleepTimerState: .expiryDeferred(mode: .minutes15), sleepTimerRemainingSeconds: 0, showItem: {})
        .environment(\.dynamicTypeSize, .accessibility3)
        .padding()
        .background(AppColors.listeningBackground)
}

#Preview("Margin card up") {
    PlaybackSourceTitleView(title: "An article with a longer title", mode: .compact, sourceName: "The Show", sleepTimerState: .inactive, sleepTimerRemainingSeconds: nil, showItem: {})
        .padding()
        .background(AppColors.listeningBackground)
}
