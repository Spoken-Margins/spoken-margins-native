import SessionKit
import SwiftUI

/// "More to try" on "Where should this go?" as tiles, two to a row (#4678 Design, section 1), so Bring my shows and
/// Meetings and calls are both in view when the sheet opens. One column at the accessibility sizes. A door records no
/// answer; the sheet hands its action to the root once it has gone.
struct MarginDestinationMoreToTry: View {
    let rows: [MoreToTryRow]
    let hand: (MarginDestinationAction) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .top),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            // Find something (#4709) has no tile yet: left out, so it leaves no empty cell in the grid.
            ForEach(rows.filter { $0 != .findSomething }, id: \.self) { row in
                switch row {
                case .bringMyShows:
                    MoreToTryTile(symbol: "antenna.radiowaves.left.and.right", title: "Bring my shows",
                                  detail: "Follow what you already listen to.",
                                  identifier: "marginDestination.more.bringMyShows") { hand(.bringMyShows) }
                case .meetings:
                    MoreToTryTile(symbol: "person.wave.2", title: "Meetings and calls",
                                  detail: "Leave Margins while you're on a call.",
                                  identifier: "marginDestination.more.meetings") { hand(.meetings) }
                case .findSomething:
                    EmptyView() // #4709 adds this door; hidden until built, never disabled
                }
            }
        }
    }
}

/// One door: the icon and the chevron on top, the title and its detail under them. One VoiceOver element.
struct MoreToTryTile: View {
    let symbol: String
    let title: String
    let detail: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    Image(systemName: symbol)
                        .font(.body)
                        .foregroundStyle(AppColors.accent)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppColors.secondaryText)
                }
                .accessibilityHidden(true)
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(AppColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 12)
            .padding(.horizontal, 14)
            .padding(.bottom, 13)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            // The list cells' own colour, so the tiles read as the same kind of thing as the answers above them.
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}
