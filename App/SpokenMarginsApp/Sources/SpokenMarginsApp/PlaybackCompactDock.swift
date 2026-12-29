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
    ///
    /// The start's status ("Preparing voice…", or why a start gave up) is drawn in the time's own place and never changes
    /// which layout the row takes: as a line of its own over the transport it moved Back, Play and Forward as the start
    /// stalled and recovered (#6479). The layout is chosen from the time alone, the status is drawn over the time's slot
    /// (with the gap beside it when side by side), and its full words stay with VoiceOver.
    @ViewBuilder
    private var transportRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 6) {
                timeSlot(alignment: .center)
                transport
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: CGFloat(PlayerDockLayout.timeToTransport)) {
                    HStack(spacing: 0) {
                        timeButtonUnlessStatus
                        Spacer(minLength: 0)
                    }
                    .overlay(alignment: .leading) { statusText(alignment: .leading) }
                    transport
                }
                VStack(spacing: 6) {
                    timeSlot(alignment: .center)
                    transport
                }
            }
        }
    }

    /// The time across the row, or the status in its place.
    private func timeSlot(alignment: Alignment) -> some View {
        timeButtonUnlessStatus
            .frame(maxWidth: .infinity)
            .overlay(alignment: alignment) { statusText(alignment: alignment) }
    }

    /// The time, kept in the layout but not drawn, heard or tapped while the status shows in its place.
    private var timeButtonUnlessStatus: some View {
        timeButton
            .opacity(time.status == nil ? 1 : 0)
            .allowsHitTesting(time.status == nil)
            .accessibilityHidden(time.status != nil)
    }

    /// The status, fitted into the room the time keeps: two lines at most, shrunk rather than growing the row, and capped
    /// at the time's own text size. A touch and hold shows it full size; VoiceOver reads it whole.
    @ViewBuilder
    private func statusText(alignment: Alignment) -> some View {
        if let status = time.status {
            Text(status)
                .font(.subheadline)
                .foregroundStyle(AppColors.watchSecondary)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .dynamicTypeSize(...Self.timeTextCap)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                .accessibilityShowsLargeContentViewer { Text(status) }
                .accessibilityIdentifier("playback.compact.status")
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
    @EnvironmentObject private var model: Gate1AppModel
    /// Return to Source on a row of its own above the pill's while a friend's Margin plays (#6349): side by side they
    /// cut the pill's countdown. The pill keeps its place and its full width.
    var returnsToSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if returnsToSource {
                ReturnToSourceButton(largestTextSize: .accessibility1, lineLimit: 2)
                    .padding(.leading, 22)
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                // Keeps its last shape while the lane fades out, so the pill fades with it. Not under Return to Source,
                // which holds the lane open by itself: a pill with nothing to say would stay there.
                NextMarginPill(holdsLastShapeWhileHidden: !returnsToSource)
                    .hiddenUnderMarkStrip(model.markCenter)
            }
            // Its room stays while Return to Source is above it, so a pill coming or going doesn't move that button.
            .frame(minHeight: returnsToSource ? 50 : nil, alignment: .bottom)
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
    @EnvironmentObject private var model: Gate1AppModel

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            // Keeps its last shape while the lane fades out, so the pill fades with it.
            NextMarginPill(holdsLastShapeWhileHidden: true, trailingMargin: 0)
                .hiddenUnderMarkStrip(model.markCenter)
        }
        .padding(.bottom, 6)
        .motionTransition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.columnPillLane")
    }
}

/// "Return to Source" while a friend's Margin plays, smaller than Add a Margin beside it. `PlayerDockMarginRows` says
/// where it goes so that it moves nothing (#6349).
struct ReturnToSourceButton: View {
    @EnvironmentObject private var model: Gate1AppModel
    let largestTextSize: DynamicTypeSize
    let lineLimit: Int
    var arrowOnly = false
    var wordsOnTwoLines = false
    var showsArrow = true

    var body: some View {
        Button(action: model.returnToSourceFromImportedCommentary) {
            if arrowOnly {
                Image(systemName: "arrow.uturn.backward")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            } else if !showsArrow {
                Text("Return to\nSource").minimumTapTarget()
            } else {
                Label(wordsOnTwoLines ? "Return to\nSource" : "Return to Source", systemImage: "arrow.uturn.backward")
                    .minimumTapTarget()
            }
        }
        .accessibilityLabel("Return to Source")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .lineLimit(lineLimit)
        .minimumScaleFactor(0.7)
        .multilineTextAlignment(.leading)
        .dynamicTypeSize(...largestTextSize)
        .accessibilityHint("Stops this Margin and plays on from where you were")
        .accessibilityIdentifier("importedCommentary.returnToSource")
        .accessibilityShowsLargeContentViewer { Label("Return to Source", systemImage: "arrow.uturn.backward") }
    }
}
