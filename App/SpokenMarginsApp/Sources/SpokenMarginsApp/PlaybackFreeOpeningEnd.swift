import SessionKit
import SwiftUI

/// Now, where the opening ends (screen 4). It sits where the end line sat, inside the scroll, so no control moves.
struct NowFreeOpeningEnd: View {
    static let scrollID = "playback.now.passage.freeOpeningEnd"

    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let heading: String

    private var whole: FreeOpening.Copy? {
        guard let row = model.libraryItems.first(where: { $0.id == model.selectedItem.id }) else { return nil }
        return FreeOpening.wholeArticle(for: .init(row), in: model.libraryItems.map(FreeOpening.Copy.init))
    }

    var body: some View {
        let found = whole
        VStack(alignment: .leading, spacing: 12) {
            CutEdge().stroke(AppColors.watchSecondary, lineWidth: 1.5).frame(height: 12).accessibilityHidden(true)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text(found == nil ? heading : FreeOpening.wholeIsHere)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if let found { _ = model.startItem(id: found.id) } else { GetTheRestWatch.shared.ask(about: model.selectedItem.id) }
                } label: {
                    Text(found == nil ? FreeOpening.getTheRest : FreeOpening.listen)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(minHeight: TapTarget.minimum)
                        .background(AppColors.watchControl, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.now.passage.getTheRest")
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
        .id(Self.scrollID)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.now.passage.end")
    }
}
