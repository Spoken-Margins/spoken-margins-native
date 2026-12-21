import SessionKit
import SwiftUI

/// The Library's meeting card (#6059 Design, screen 1): from 10 minutes before a meeting on the listener's linked
/// calendar until 15 minutes after it starts, the first thing on the Library, on the Live session's dark green. One tap
/// starts the live session, named and described from the event; ✕ hides this occurrence only. Hidden while the Live
/// row shows any session, which already offers it.
struct MeetingSuggestionCard: View {
    @ObservedObject private var calendar = CalendarLink.shared
    @ObservedObject private var board = LiveSessionBoard.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.liveSessionWindow) private var window

    var body: some View {
        if calendar.isLinked, board.rows.isEmpty, let meeting = calendar.card {
            // The eyebrow counts down from the clock; the suggestion itself is re-read every minute while it shows.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                card(meeting, now: context.date)
            }
            .task(id: meeting.id) {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { return }
                    calendar.refresh(replan: false)
                }
            }
            .transition(.opacity)
        }
    }

    private func card(_ meeting: CalendarMeeting, now: Date) -> some View {
        let large = dynamicTypeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Circle().fill(AppColors.listeningAccent).frame(width: 8, height: 8)
                    Text(CalendarMeetingWords.eyebrow(meeting, now: now, long: !large).uppercased())
                        .font(.caption.weight(.bold))
                        .tracking(1.15)
                        .foregroundStyle(AppColors.listeningAccent)
                }
                Text(meeting.title)
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .foregroundStyle(Color.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text(CalendarMeetingWords.cardDetail(meeting))
                    .font(.footnote)
                    .foregroundStyle(AppColors.watchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CalendarMeetingWords.cardAccessibility(meeting, now: now))
            AdaptiveStack(spacing: 8) {
                Button { start(meeting) } label: {
                    Label("Start live session", systemImage: "record.circle")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(AppColors.interjectText)
                        .background(AppColors.listeningAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("library.meetingCard.start")
                Button { withMotion { calendar.hide(meeting) } } label: {
                    Group {
                        if large {
                            Text("Not this one").font(.body.weight(.medium)).frame(maxWidth: .infinity)
                        } else {
                            Image(systemName: "xmark").font(.body.weight(.semibold))
                        }
                    }
                    .foregroundStyle(AppColors.watchSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Not this one")
                .accessibilityIdentifier("library.meetingCard.hide")
            }
            .padding(.top, 8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(AppColors.border, lineWidth: 0.75)
        }
    }

    private func start(_ meeting: CalendarMeeting) {
        LiveSessionLinkRouter.shared.openMeeting(meeting, window: window)
    }
}

/// A small page-a-day calendar: a strip ("NOW", "NEXT", or the month) over a line (a start time or the day). NOW is
/// evergreen and NEXT secondary text; the word carries the meaning, never the colour.
struct CalendarDayTile: View {
    let strip: String
    let line: String
    var isNow: Bool

    var body: some View {
        VStack(spacing: 0) {
            // NOW in onEvergreen on evergreen, NEXT in bone on secondaryText: both pairs the audit measures.
            if isNow {
                Text(strip)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppColors.onEvergreen)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(AppColors.evergreen)
            } else {
                Text(strip)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AppColors.bone)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(AppColors.secondaryText)
            }
            Text(line)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(AppColors.text)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .frame(maxHeight: .infinity)
        }
        .frame(width: 44, height: 46)
        .background(AppColors.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppColors.border, lineWidth: 0.75) }
        .accessibilityHidden(true)
    }
}
