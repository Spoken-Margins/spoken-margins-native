import SwiftUI
import SessionKit

/// A generated cover for an outside book (#1989 Design, screen 3): a book shape (radius 4 on the spine side, 7 on the
/// others) with a 3 pt darker spine and the title's first letter. An audiobook is the listening gradient with a small
/// headphones glyph; a paper book is soft green with the letter in evergreen, never cream, so it never reads as a
/// Margin. Decorative: VoiceOver hides it, since the title is always beside it.
struct BookCoverTile: View {
    let title: String
    let kind: ElsewhereKind
    var width: CGFloat = 46

    private var height: CGFloat { width * 132 / 92 }
    private var isLarge: Bool { width >= 80 }

    var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 7, topTrailingRadius: 7, style: .continuous
        )
        ZStack(alignment: .leading) {
            shape.fill(background)
            Rectangle()
                .fill(AppColors.secondaryText.opacity(0.28)) // the spine; no text on it
                .frame(width: 3)
                .clipShape(shape)
            Text(OutsideBook.monogram(title))
                .font(.system(size: isLarge ? 46 : width * 0.46, weight: .bold, design: .serif))
                .foregroundStyle(kind == .audiobook ? AppColors.listeningAccent : AppColors.evergreen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if kind == .audiobook {
                Image(systemName: "headphones")
                    .font(.system(size: isLarge ? 15 : 9, weight: .semibold))
                    .foregroundStyle(AppColors.listeningAccent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(isLarge ? 8 : 4)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    private var background: AnyShapeStyle {
        kind == .audiobook
            ? AnyShapeStyle(LinearGradient(colors: [AppColors.listeningBackground, AppColors.primaryAction], startPoint: .top, endPoint: .bottom))
            : AnyShapeStyle(AppColors.softGreen)
    }
}

/// The small outlined "about" tag beside a value the app worked out (#1989 Design, screen 6): a hairline capsule in
/// secondary text, never Margin cream, which stays reserved for Margins.
struct OutsideBookAboutTag: View {
    var body: some View {
        Text("about")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(AppColors.secondaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay { Capsule().stroke(AppColors.border) }
            .accessibilityLabel("estimated")
    }
}

/// A book row's round Start Session button face (#1989): the Add sheet's Live Session icon in the same circle as other
/// rows' play button, growing with the text up to twice its size and never below the 44 pt hit area.
struct BookStartCircle: View {
    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 40

    var body: some View {
        let size = min(max(diameter, 40), 80)
        Image(systemName: "clock.badge")
            .foregroundStyle(AppColors.evergreen)
            .frame(width: size, height: size)
            .background(AppColors.softGreen, in: Circle())
            .minimumTapTarget()
    }
}
