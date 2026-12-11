import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The coach's picture (#5837 Design, Screens 2): a phone outline showing the four share-sheet steps, one scene at a
/// time, with an ochre (`ochreText`) ring on each tap. The system's parts are drawn in iOS's own greys, so the listener knows the
/// real sheet when it comes up. The coach picks the scene (one clock lights the picture and its step row together);
/// with Reduce Motion it changes only on a row tap. VoiceOver reads one label instead of the drawing.
///
///  0. A Safari page, its ••• button ringed, and a small menu with Share lit (iPad: Safari's toolbar Share glyph).
///  1. The share sheet, its row of apps sliding left to a ringed More.
///  2. The Apps list (✕ and ✓, Favorites, Suggestions), with Spoken Margins and its + ringed.
///  3. The share sheet again, Spoken Margins first in the row, ringed.
struct SaveFromSafariPicture: View {
    let scene: Int
    let isPad: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(AppColors.bone)
            ForEach(0..<4, id: \.self) { index in
                sceneView(index)
                    .opacity(scene == index ? 1 : 0)
            }
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppColors.text, lineWidth: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .motionAnimation(.easeInOut(duration: 0.3), value: scene)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SaveFromSafariCoach.pictureLabel)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("saveFromSafari.picture")
    }

    @ViewBuilder
    private func sceneView(_ index: Int) -> some View {
        switch index {
        case 0: safariPage
        case 1: shareSheet(ourAppFirst: false)
        case 2: appsList
        default: shareSheet(ourAppFirst: true)
        }
    }

    // MARK: Scenes

    private var safariPage: some View {
        VStack(alignment: .leading, spacing: 7) {
            Capsule().fill(AppColors.text).frame(width: 70, height: 7)
            ForEach([96.0, 88, 92, 60], id: \.self) { width in
                Capsule().fill(AppColors.secondaryText.opacity(0.45)).frame(width: width, height: 5)
            }
            Spacer(minLength: 0)
            ZStack(alignment: .bottomTrailing) {
                if !isPad {
                    // Safari's small menu, Share lit.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Share").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppColors.evergreen)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 5))
                        Text("Copy").font(.system(size: 9)).foregroundStyle(AppColors.secondaryText).padding(.horizontal, 6)
                    }
                    .padding(4)
                    .frame(width: 62)
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).stroke(AppColors.border, lineWidth: 1) }
                    .offset(y: -34)
                }
                HStack {
                    Capsule().fill(AppColors.panel).overlay { Capsule().stroke(AppColors.border, lineWidth: 1) }
                        .frame(height: 18)
                    Image(systemName: isPad ? "square.and.arrow.up" : "ellipsis")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(AppColors.text)
                        .frame(width: 20, height: 20)
                        .background(AppColors.panel, in: Circle())
                        .overlay { TapRing(diameter: 28) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 30)
        .padding(.bottom, 12)
    }

    private func shareSheet(ourAppFirst: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(SystemGrey.raised).frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 3) {
                        Capsule().fill(SystemGrey.ink).frame(width: 44, height: 4)
                        Capsule().fill(SystemGrey.ink.opacity(0.5)).frame(width: 28, height: 3)
                    }
                }
                HStack(spacing: 6) {
                    if ourAppFirst {
                        AppSquare(color: AppColors.evergreen, mark: true).overlay { TapRing(diameter: 30) }
                    }
                    AppSquare(color: AppColors.listeningAccent)
                    AppSquare(color: AppColors.softGreen)
                    if !ourAppFirst {
                        AppSquare(color: AppColors.listeningBackground)
                        Image(systemName: "ellipsis")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(SystemGrey.ink)
                            .frame(width: 20, height: 20)
                            .background(SystemGrey.control, in: RoundedRectangle(cornerRadius: 5))
                            .overlay { TapRing(diameter: 30) }
                    } else {
                        AppSquare(color: AppColors.listeningBackground)
                    }
                }
                RoundedRectangle(cornerRadius: 6).fill(SystemGrey.raised).frame(height: 30)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 122, alignment: .top)
            .background(SystemGrey.sheet, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
        }
    }

    private var appsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(SystemGrey.ink)
                    .frame(width: 14, height: 14).background(SystemGrey.control, in: Circle())
                Spacer()
                Text("Apps").font(.system(size: 9, weight: .semibold)).foregroundStyle(SystemGrey.ink)
                Spacer()
                Image(systemName: "checkmark").accessibilityHidden(true).font(.system(size: 7, weight: .bold)).foregroundStyle(AppColors.onEvergreen)
                    .frame(width: 14, height: 14).background(AppColors.evergreen, in: Circle())
            }
            Text("Favorites").font(.system(size: 7)).foregroundStyle(SystemGrey.ink.opacity(0.6))
            VStack(spacing: 4) {
                listRow(color: AppColors.listeningAccent, width: 30)
                listRow(color: AppColors.listeningBackground, width: 24)
            }
            .padding(5)
            .background(SystemGrey.raised, in: RoundedRectangle(cornerRadius: 7))
            Text("Suggestions").font(.system(size: 7)).foregroundStyle(SystemGrey.ink.opacity(0.6))
            HStack(spacing: 5) {
                AppSquare(color: AppColors.evergreen, mark: true, size: 12)
                Text("Spoken Margins").font(.system(size: 7, weight: .semibold)).foregroundStyle(SystemGrey.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.system(size: 6, weight: .bold)).foregroundStyle(AppColors.onEvergreen)
                    .frame(width: 11, height: 11).background(AppColors.evergreen, in: Circle())
                    .overlay { TapRing(diameter: 20) }
            }
            .padding(5)
            .background(SystemGrey.raised, in: RoundedRectangle(cornerRadius: 7))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(SystemGrey.sheet)
    }

    private func listRow(color: Color, width: CGFloat) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            Capsule().fill(SystemGrey.ink.opacity(0.6)).frame(width: width, height: 4)
            Spacer(minLength: 0)
        }
    }
}

/// The ochre (`ochreText`) ring that marks where to tap.
private struct TapRing: View {
    let diameter: CGFloat
    var body: some View {
        Circle().stroke(AppColors.ochreText, lineWidth: 2.5).frame(width: diameter, height: diameter)
    }
}

/// An app's square in the share sheet. `mark` draws Spoken Margins' own: an open book on evergreen.
private struct AppSquare: View {
    let color: Color
    var mark = false
    var size: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .overlay {
                if mark {
                    Image(systemName: "book.pages")
                        .font(.system(size: size * 0.5, weight: .semibold))
                        .foregroundStyle(AppColors.onEvergreen)
                }
            }
    }
}

/// iOS's own sheet greys, which follow light and dark the way the real share sheet does: the Design asks for them so
/// the listener knows the real sheet when it comes up (#5837, Screens 2). Allowed by name in
/// `AppColorUsageGuardTests.systemColorBaseline`; nothing is drawn in them that needs the audit's contrast.
private enum SystemGrey {
    #if canImport(UIKit)
    static let sheet = Color(uiColor: .systemGroupedBackground)
    static let raised = Color(uiColor: .secondarySystemGroupedBackground)
    static let control = Color(uiColor: .systemGray4)
    static let ink = Color(uiColor: .label)
    #else
    static let sheet = AppColors.panel
    static let raised = AppColors.bone
    static let control = AppColors.border
    static let ink = AppColors.text
    #endif
}
