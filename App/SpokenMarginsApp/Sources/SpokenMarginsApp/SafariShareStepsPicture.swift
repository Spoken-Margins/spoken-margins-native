import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Help's Safari Articles picture (#5527): Share, the Spoken Margins icon, In your Library. Only the app icon is
/// filled, because it is what the listener looks for in the share row; the other two steps are plain glyphs so
/// nothing looks like a button. At accessibility sizes the steps stack, picture beside label. One VoiceOver element.
struct SafariShareStepsPicture: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var glyphSize: CGFloat = 30

    private var showsPhoneHint: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    var body: some View {
        Group {
            if dynamicTypeSize >= .accessibility1 {
                stacked
            } else {
                row
            }
        }
        .padding(.top, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SafariArticleHelp.pictureAccessibilityLabel)
        .accessibilityIdentifier("help.safari.steps")
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 4) {
            step(0) { glyph("square.and.arrow.up", size: glyphSize) }
                .riseIn(delay: 0)
            chevron
            step(1) { appIcon(side: 56, radius: 12.5) }
                .riseIn(delay: 0.3)
            chevron
            step(2) { glyph("books.vertical", size: glyphSize) }
                .riseIn(delay: 0.6)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote)
            .foregroundStyle(AppColors.secondaryText)
            .frame(width: 14, height: 56)
    }

    private func step<Picture: View>(_ index: Int, @ViewBuilder picture: () -> Picture) -> some View {
        VStack(spacing: 8) {
            picture()
                .frame(width: 56, height: 56)
            VStack(spacing: 2) {
                Text(SafariArticleHelp.steps[index])
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AppColors.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                if index == 0, showsPhoneHint {
                    Text(SafariArticleHelp.phoneShareHint)
                        .font(.caption)
                        .foregroundStyle(AppColors.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 4) {
            stackedStep(0) { glyph("square.and.arrow.up", size: 42) }
                .riseIn(delay: 0)
            downChevron
            stackedStep(1) { appIcon(side: 72, radius: 16) }
                .riseIn(delay: 0.3)
            downChevron
            stackedStep(2) { glyph("books.vertical", size: 42) }
                .riseIn(delay: 0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var downChevron: some View {
        Image(systemName: "chevron.down")
            .font(.title2)
            .foregroundStyle(AppColors.secondaryText)
            .frame(width: 72)
    }

    private func stackedStep<Picture: View>(_ index: Int, @ViewBuilder picture: () -> Picture) -> some View {
        HStack(spacing: 18) {
            picture()
                .frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text(SafariArticleHelp.steps[index])
                    .font(.body)
                    .foregroundStyle(AppColors.text)
                    .fixedSize(horizontal: false, vertical: true)
                if index == 0, showsPhoneHint {
                    Text(SafariArticleHelp.phoneShareHint)
                        .font(.callout)
                        .foregroundStyle(AppColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func glyph(_ systemName: String, size: CGFloat) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size))
            .foregroundStyle(AppColors.evergreen)
    }

    /// A copy of the app icon in its own image set (`HelpAppIcon`): an `.appiconset` can't be drawn as an `Image`.
    private func appIcon(side: CGFloat, radius: CGFloat) -> some View {
        Image("HelpAppIcon")
            .resizable()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
    }
}
