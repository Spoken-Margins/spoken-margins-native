import SessionKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One person's face on a club's avatar or faces line (#1799, Design "Following row"): an initial on a fixed tone.
/// Identity is the letter; the tone only helps. Evergreen is only ever the listener.
struct ClubFaceView: View {
    let face: ClubFeed.Face
    var size: CGFloat = 26
    var ringColor: Color = AppColors.bone

    var body: some View {
        Text(face.initial)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(Self.onTone)
            .frame(width: size, height: size)
            .background(Circle().fill(Self.color(face.tone)))
            .overlay(Circle().stroke(ringColor, lineWidth: max(1.5, size / 13)))
            .accessibilityHidden(true)
    }

    static func color(_ tone: ClubFeed.Face.Tone) -> Color {
        switch tone {
        case .plum: AppColors.plum
        // The deeper ochre the app uses for words: white on the fill ochre measured 3.16:1 in light mode; on this
        // it is 6.19:1, and the dark initial in dark mode is 9.78:1 (#1799).
        case .ochre: AppColors.ochreText
        case .slate: slate
        case .you: AppColors.evergreen
        }
    }

    /// The text on a face: white in light mode, the dark background in dark mode, as the mockup draws it.
    static let onTone = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x14 / 255, green: 0x1A / 255, blue: 0x17 / 255, alpha: 1) : .white })
    static let slate = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0xA8 / 255, green: 0xB8 / 255, blue: 0xAD / 255, alpha: 1)
        : UIColor(red: 0x4E / 255, green: 0x5F / 255, blue: 0x57 / 255, alpha: 1) })
}

/// A club's avatar: a soft green circle holding up to three of the latest posters' faces. An empty club shows the
/// listener's own face.
struct ClubAvatarView: View {
    let faces: [ClubFeed.Face]
    var size: CGFloat = 56

    var body: some View {
        ZStack {
            Circle().fill(AppColors.softGreen)
            let shown = faces.isEmpty ? [ClubFeed.Face.you] : Array(faces.prefix(3))
            let face = size * 0.46
            ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
                ClubFaceView(face: item, size: face, ringColor: AppColors.softGreen)
                    .offset(Self.offset(index, of: shown.count, size: size))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func offset(_ index: Int, of count: Int, size: CGFloat) -> CGSize {
        let step = size * 0.2
        switch (count, index) {
        case (1, _): return .zero
        case (2, 0): return CGSize(width: -step, height: 0)
        case (2, _): return CGSize(width: step, height: 0)
        case (_, 0): return CGSize(width: -step, height: -step * 0.8)
        case (_, 1): return CGSize(width: step, height: -step * 0.8)
        default: return CGSize(width: 0, height: step * 0.9)
        }
    }
}

/// What a club row and screen show, worked out from the model once per draw.
struct ClubPresentation {
    let record: ClubRecord
    /// The club's friends' Margins in the Library, oldest first.
    let rows: [SharedMarginRow]
    let hidden: HiddenSenders

    init(record: ClubRecord, sharedRows: [SharedMarginRow], hidden: HiddenSenders) {
        self.record = record
        let owned = record.ownedLayerIds
        rows = sharedRows
            .filter { owned.contains($0.layer.id) && !record.hidesReported($0.layer) }
            .sorted { $0.interjection.createdAt < $1.interjection.createdAt }
        self.hidden = hidden
    }

    var newRows: [SharedMarginRow] { rows.filter { $0.interjection.showsAsNew } }
    var newCount: Int { newRows.count }
    var faces: [ClubFeed.Face] { ClubFeed.faces(of: record, hidden: hidden) }

    func subtitle(now: Date = Date()) -> String {
        let newest = newRows.max { $0.interjection.createdAt < $1.interjection.createdAt }
        let senders = newRows.reversed().map { FriendName.usable($0.layer.displayLabel) ?? FollowingFriends.unnamedFriendName }
        let lastTitle = record.posts.last.flatMap { post in rows.last { $0.layer.itemId == post.itemId }?.itemTitle }
        return ClubFeed.rowSubtitle(
            record: record, newCount: newCount, newSenders: senders, newestTitle: newest?.itemTitle,
            lastTitle: lastTitle ?? rows.last?.itemTitle, now: now
        )
    }
}

/// A book club on Following (#1799, Design "Following row"): its avatar with the "N new" tag, the club name, a second
/// line, and ›, in the friend row's style. At accessibility text sizes it stacks like the friend row.
struct FollowingClubRowView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let presentation: ClubPresentation
    let open: () -> Void

    var body: some View {
        let subtitle = presentation.subtitle()
        Button(action: open) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            avatar
                            Spacer(minLength: 0)
                            chevron
                        }
                        text(subtitle)
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        avatar
                        text(subtitle)
                        chevron
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AppColors.panel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ClubWords.rowAccessibility(
            clubName: presentation.record.name, subtitle: subtitle, newCount: presentation.newCount))
        .accessibilityHint("Opens the club.")
        .accessibilityIdentifier("sources.club")
    }

    private var avatar: some View {
        ClubAvatarView(faces: presentation.faces)
            .followingNewBadge(FollowingNewBadge.text(count: presentation.newCount))
    }

    private func text(_ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(presentation.record.name)
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .multilineTextAlignment(.leading)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(AppColors.secondaryText)
                .multilineTextAlignment(.leading)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .frame(width: dynamicTypeSize.isAccessibilitySize ? nil : 44, height: 44)
            .accessibilityHidden(true)
    }
}
