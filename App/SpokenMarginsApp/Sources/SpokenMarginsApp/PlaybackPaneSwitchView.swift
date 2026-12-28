import SessionKit
import SwiftUI

/// Presentation only: selecting a pane never navigates or changes the player's state.
enum PlaybackPane: String, CaseIterable {
    case now = "Now"
    case timeline = "Timeline"
    case margins = "Margins"

    var symbol: String {
        switch self {
        case .now: "play.circle"
        case .timeline: "list.bullet.rectangle"
        case .margins: "quote.bubble"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .now: "playback.now.button"
        case .timeline: "playback.timeline.button"
        case .margins: "playback.margins.button"
        }
    }
}

struct PlaybackPaneSwitchView: View {
    @Binding var selection: PlaybackPane
    /// A friend's Margins on this item (`MarginsTabList.friendMargins`). The Margins tab counts them with a friends glyph
    /// (#3059, #5706), the same number as the pane's "4 from Ada", and VoiceOver says whose.
    var friends: FriendMargins = .none
    /// A link note is due and the pane has no clear place to say so (#6962): the Margins tab carries a diamond.
    var linkNoteDue = false

    var body: some View {
        PaneSwitchControl(
            panes: PlaybackPane.allCases,
            selection: $selection,
            symbol: { $0.symbol },
            title: { title(for: $0) },
            accessibilityTitle: { accessibilityTitle(for: $0) },
            identifier: { $0.accessibilityIdentifier },
            badge: { pane in
                // Icon only at accessibility sizes, so the count rides beside the Margins icon (#3059).
                pane == .margins ? PlaybackMarginsTabLabel.countText(receivedCount: friends.count) : nil
            },
            name: { $0.rawValue },
            glyph: { pane in pane == .margins && friends.count > 0 ? Self.friendsGlyph : nil },
            largeContentTitle: { pane in
                pane == .margins ? PlaybackMarginsTabLabel.largeContentTitle(friends: friends) : pane.rawValue
            },
            groupLabel: "Playback view",
            groupIdentifier: "playback.viewSwitch",
            marked: { linkNoteDue && $0 == .margins })
    }

    /// The glyph the pane's "4 from Ada" draws too (#5706), so the tab's number reads as the friends' count.
    static let friendsGlyph = "person.2.fill"

    private func title(for pane: PlaybackPane) -> String {
        pane == .margins ? PlaybackMarginsTabLabel.title(receivedCount: friends.count) : pane.rawValue
    }

    private func accessibilityTitle(for pane: PlaybackPane) -> String {
        guard pane == .margins else { return pane.rawValue }
        let label = PlaybackMarginsTabLabel.accessibilityLabel(friends: friends)
        return linkNoteDue ? label + ", link note due" : label
    }
}

/// The segmented pane switch the playback screen draws, for any set of panes (the live session reuses it).
/// Presentation only. Every slot is a 44 pt target.
struct PaneSwitchControl<Pane: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let panes: [Pane]
    @Binding var selection: Pane
    let symbol: (Pane) -> String
    let title: (Pane) -> String
    let accessibilityTitle: (Pane) -> String
    let identifier: (Pane) -> String
    var badge: (Pane) -> String? = { _ in nil }
    /// The words before a glyph and the badge ("Margins" 👥 "4"); nil reads `title`.
    var name: ((Pane) -> String)? = nil
    /// A symbol drawn between the name and the badge, in plum, when it fits (#5706); nil for none.
    var glyph: (Pane) -> String? = { _ in nil }
    /// What a long press shows at accessibility sizes; nil reads `title`.
    var largeContentTitle: ((Pane) -> String)? = nil
    let groupLabel: String
    let groupIdentifier: String
    /// A slot with a small diamond in its top corner: something in that pane is due. An overlay, so nothing moves.
    var marked: (Pane) -> Bool = { _ in false }

    /// The icon-only slots draw the selected pane's symbol filled, a shape cue that costs no width (#3735).
    private func symbolName(for pane: Pane) -> String {
        let name = symbol(pane)
        return selection == pane && !name.hasSuffix(".fill") ? name + ".fill" : name
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(panes, id: \.self) { pane in
                Button { selection = pane } label: {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            if let glyph = glyph(pane), let count = badge(pane) {
                                // The pane's icon gives way before the friends glyph does: without the glyph the
                                // tab's 4 against the pane's 6 would be unexplained at the sizes that need it most.
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 4) {
                                        Image(systemName: symbolName(for: pane))
                                        glyphImage(glyph, on: pane).dynamicTypeSize(...PlaybackMarginsFilterView.textCap)
                                        Text(count)
                                    }
                                    HStack(spacing: 4) {
                                        glyphImage(glyph, on: pane).dynamicTypeSize(...PlaybackMarginsFilterView.textCap)
                                        Text(count)
                                    }
                                    HStack(spacing: 4) {
                                        Image(systemName: symbolName(for: pane))
                                        Text(count)
                                    }
                                }
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: symbolName(for: pane))
                                    if let count = badge(pane) {
                                        Text(count)
                                    }
                                }
                            }
                        } else if let glyph = glyph(pane), let count = badge(pane) {
                            // A narrow slot drops the glyph rather than truncate the count.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) {
                                    Text((name ?? title)(pane))
                                    glyphImage(glyph, on: pane)
                                    Text(count)
                                }
                                Text(title(pane)).minimumScaleFactor(0.8)
                            }
                        } else {
                            // A count must not truncate at large (non-accessibility) sizes on a small phone.
                            Text(title(pane)).minimumScaleFactor(0.8)
                        }
                    }
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selection == pane ? Color.playbackSegment(PlaybackSegmentPalette.fill, alpha: PlaybackSegmentPalette.paneSelectedFillAlpha) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .topTrailing) {
                            if marked(pane) {
                                Image(systemName: "diamond.fill") // a quote link's note: the bar's and the rows' shape
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color.playbackSegment(PlaybackSegmentPalette.dueMark(selected: selection == pane)))
                                    // Into the tray's edge above the slot, clear of a count at the largest text.
                                    .padding(.trailing, 5)
                                    .offset(y: -3)
                                    .accessibilityHidden(true)
                            }
                        }
                        // A second cue that needs no hue and no width: a short bar under the selected words (#3735).
                        // An overlay, so the centred title and symbol don't move and the slot stays 44 pt tall.
                        .overlay(alignment: .bottom) {
                            if selection == pane {
                                Capsule()
                                    .fill(Color.playbackSegment(PlaybackSegmentPalette.selectedLabel))
                                    .frame(width: 20, height: 3)
                                    .padding(.bottom, 5)
                                    .accessibilityHidden(true)
                            }
                        }
                        // A plain button takes taps only on what it draws, so an unselected pane was a target the
                        // size of its word (#430). The whole slot is the target.
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.playbackSegment(selection == pane ? PlaybackSegmentPalette.selectedLabel : PlaybackSegmentPalette.unselectedLabel))
                .accessibilityLabel(accessibilityTitle(pane))
                // Icons only at accessibility sizes: a long press shows the pane's name full size (#5803).
                .accessibilityShowsLargeContentViewer { Label((largeContentTitle ?? title)(pane), systemImage: symbol(pane)) }
                .accessibilityIdentifier(identifier(pane))
                .accessibilityAddTraits(selection == pane ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.playbackSegment(PlaybackSegmentPalette.fill, alpha: PlaybackSegmentPalette.trayAlpha), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(groupLabel)
        .accessibilityIdentifier(groupIdentifier)
    }
}

extension PaneSwitchControl {
    /// The friends glyph: plum on the tray, plum's light value on the selected white pill. Hidden from VoiceOver, whose
    /// label already says whose.
    private func glyphImage(_ name: String, on pane: Pane) -> some View {
        Image(systemName: name)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.playbackSegment(
                selection == pane ? PlaybackSegmentPalette.friendGlyphOnPill : PlaybackSegmentPalette.friendGlyph))
            .accessibilityHidden(true)
    }
}

extension Color {
    /// A colour of `PlaybackSegmentPalette`, drawn at `alpha`: the same colour on both planes, since the playback plate
    /// is the same in light and dark (#3735).
    static func playbackSegment(_ rgb: AppDynamicRGB, alpha: Double = 1) -> Color {
        AppColors.dynamicColor(rgb).opacity(alpha)
    }
}
