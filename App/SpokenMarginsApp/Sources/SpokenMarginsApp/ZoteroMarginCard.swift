import SwiftUI
import SessionKit

/// A Margin as a note on its paper (#4342), drawn the way the app draws a Margin: the capture colour, a 3 pt ochre bar,
/// and "P. 14" over the words. It is the Zotero page's sample, its preview of the newest note, and the faint empty state.
///
/// The card's background is the same in both modes, so the bar and the page label use ochre's light-mode values in
/// both (the Design: `ochre` #C28529 and `ochreText` #8C5400), read from the audited tokens rather than typed again.
struct ZoteroMarginCard: View {
    /// "P. 14"; nil draws no page line.
    let pageLabel: String?
    let words: String
    /// 3 at default sizes; nil for no limit (accessibility sizes).
    var lineLimit: Int?

    static let bar = Color(
        red: AppSemanticColorRGB.ochre.light.red, green: AppSemanticColorRGB.ochre.light.green,
        blue: AppSemanticColorRGB.ochre.light.blue)
    static let pageText = Color(
        red: AppSemanticColorRGB.ochreText.light.red, green: AppSemanticColorRGB.ochreText.light.green,
        blue: AppSemanticColorRGB.ochreText.light.blue)

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(Self.bar)
                .frame(width: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let pageLabel {
                    Text(pageLabel.uppercased())
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(0.4)
                        .foregroundStyle(Self.pageText)
                }
                Text(words)
                    .font(.callout)
                    .foregroundStyle(AppColors.interjectText)
                    .lineLimit(lineLimit)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
        }
        .background(AppColors.captureBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
