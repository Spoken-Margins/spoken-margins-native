import SessionKit
import SwiftUI

/// What the compact dock's time shows (#5803): the time and how VoiceOver reads it, how far through the item the progress
/// line is, and a status ("Preparing voice…") that takes the time's place while it lasts.
struct PlaybackCompactTime: Equatable {
    var text: String
    var spoken: String
    var fraction: Double
    var status: String?
}

/// The player's dock on Timeline and Margins (#5803): a thin progress line along its top edge, the time beside back, play
/// and forward, then Add a Margin. The pane switch under it is drawn by the screen, the same row on every pane. Now keeps
/// the full dock; the owner: Timeline and Margins are "a much more comfortable place to actually glance and review
/// information visually", and Now "the more comfortable, detailed way of viewing and controlling the nuances of playback".
///
/// It never scrolls and has no cap: at every size it is short enough (`PlayerDockLayout.compactHeight`). The line and the
/// time are one control that opens Now, where the scrubber is; the line alone is 3 pt, too thin a target, so its tap band
/// reaches down to the transport's row and the time is part of it.
struct PlaybackCompactDock<Transport: View, MarginRow: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let time: PlaybackCompactTime
    let openNow: () -> Void
    /// The rows' sides: the full dock's 22 pt under the pane, none in the landscape split's column, which has its own.
    let sidePadding: CGFloat
    let transport: Transport
    let marginRow: MarginRow

    init(time: PlaybackCompactTime, openNow: @escaping () -> Void, sidePadding: CGFloat = 22,
         @ViewBuilder transport: () -> Transport, @ViewBuilder marginRow: () -> MarginRow) {
        self.time = time
        self.openNow = openNow
        self.sidePadding = sidePadding
        self.transport = transport()
        self.marginRow = marginRow()
    }

    var body: some View {
        VStack(spacing: 0) {
            // The line spans the dock's whole width; the rows keep the full dock's 22 pt sides.
            progressBand
            Group {
                transportRow
                marginRow
                    .padding(.top, CGFloat(PlayerDockLayout.transportToMarginRow))
            }
            // Each row at its full height: at accessibility5 Record's microphone was cut at its top and bottom here
            // while the same button on Now, in a scroll, grew to fit it (Test Desk on 8de22e4).
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, sidePadding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.compactDock")
    }

    /// The line and the gap under it: a tap here opens Now. It is the dock's top edge, never laid over the list.
    private var progressBand: some View {
        Button(action: openNow) {
            VStack(spacing: 0) {
                PlaybackCompactProgressLine(fraction: time.fraction)
                Color.clear.frame(height: CGFloat(PlayerDockLayout.underProgressLine))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // VoiceOver reaches Now through the time and the switch; the band is the same action for a finger.
        .accessibilityHidden(true)
    }

    /// The time beside the transport where it fits; above the centred transport where it doesn't, and always at
    /// accessibility sizes (`PlayerDockLayout.timeSitsBesideTransport`). Never cut off.
    @ViewBuilder
    private var transportRow: some View {
        if let status = time.status {
            VStack(spacing: 6) {
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(AppColors.watchSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("playback.compact.status")
                transport
            }
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 6) {
                timeButton.frame(maxWidth: .infinity)
                transport
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CGFloat(PlayerDockLayout.timeToTransport)) {
                    timeButton
                    Spacer(minLength: 0)
                    transport
                }
                VStack(spacing: 6) {
                    timeButton.frame(maxWidth: .infinity)
                    transport
                }
            }
        }
    }

    private var timeButton: some View {
        Button(action: openNow) {
            Text(time.text)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(AppColors.watchSecondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: TapTarget.minimum)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...Self.timeTextCap)
        .accessibilityShowsLargeContentViewer { Text(time.text) }
        .accessibilityLabel(time.spoken)
        .accessibilityHint("Opens Now")
        .accessibilityIdentifier("playback.compact.time.button")
    }

    /// `PlayerDockLayout.timeTextCap`: past it the Large Content Viewer shows the time full size.
    static var timeTextCap: DynamicTypeSize { .accessibility2 }
}

/// The compact dock's top edge: a 3 pt line in place of the full dock's hairline, filled as far as the item has played, in
/// the scrubber's colour, with no handle.
struct PlaybackCompactProgressLine: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(AppColors.watchControl) // the transport buttons' plate, so the track reads as theirs
                Rectangle()
                    .fill(AppColors.accent)
                    .frame(width: proxy.size.width * CGFloat(min(max(fraction.isFinite ? fraction : 0, 0), 1)))
            }
        }
        .frame(height: CGFloat(PlayerDockLayout.progressLineHeight))
        .accessibilityHidden(true)
    }
}

/// The Next Margin pill's lane above the compact dock (#5803): the pill at its own size on the right, so the list ends
/// above it and it never covers a row's Play or star (#5775).
struct NextMarginPillLane: View {
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            // Keeps its last shape while the lane fades out, so the pill fades with it.
            NextMarginPill(holdsLastShapeWhileHidden: true)
        }
        .padding(.top, 6)
        // Opaque, so a row scrolling under the lane never shows behind the pill (#5775).
        .background(AppColors.listeningBackground)
        .motionTransition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.pillLane")
    }
}

/// The Next Margin pill's lane in the landscape split's controls column (#5623): on Timeline and Margins the column's
/// middle stood empty while the pill floated over the pane's last rows. Here it sits right above the progress line, 12 pt
/// clear of it (its own 6 pt and 6 more), its right edge flush with the column's. No background: nothing scrolls under it.
struct NextMarginPillColumnLane: View {
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            // Keeps its last shape while the lane fades out, so the pill fades with it.
            NextMarginPill(holdsLastShapeWhileHidden: true, trailingMargin: 0)
        }
        .padding(.bottom, 6)
        .motionTransition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.columnPillLane")
    }
}

/// What the player's held pill placement decides from (`PlayerPillPlacement.Hold`, #5623): the key, and the split
/// column's measured heights with the room they leave for the lane.
struct PillPlacementInputs: Equatable {
    var key: PlayerPillPlacement.Key
    var columnHeight: CGFloat
    var dockHeight: CGFloat
    var room: CGFloat
}
