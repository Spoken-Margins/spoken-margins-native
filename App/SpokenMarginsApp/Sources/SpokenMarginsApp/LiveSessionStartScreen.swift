import SwiftUI
import SessionKit

/// The live session's start screen (#1989 Design, screens 1 and 2), on bone: "Pick up" lists up to three outside books,
/// newest session end first, and "Something new" is four kind tiles in the Add sheet's style. A first run has no Pick
/// up group and asks "What's it on?". Before the books index has loaded there is no Pick up group either, so the screen
/// never flashes the first-run look at a returning listener.
///
/// With the calendar linked (#6059), "From your calendar" lists up to three meetings that began in the last 15 minutes
/// or begin in the next 2 hours, above the kind tiles; a row starts its meeting at once. Not linked, one quiet row under
/// the tiles opens the Link sheet.
struct LiveSessionStartScreen: View {
    let pickUp: [OutsideBookIndex.Entry]
    var meetings: [CalendarMeeting] = []
    var offersCalendarLink = false
    var onMeeting: (CalendarMeeting) -> Void = { _ in }
    var onLinkCalendar: () -> Void = {}
    let onPickUp: (OutsideBookIndex.Entry) -> Void
    let onNew: (ElsewhereKind) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct Tile: Identifiable {
        let kind: ElsewhereKind
        var systemImage: String { kind.systemImage }
        var detail: String {
            switch kind {
            case .audiobook: "Playing in another app"
            case .paper: "On your shelf"
            case .meeting: "A call, or in person"
            case .other: "A class, a talk, a show"
            }
        }
        var id: String { kind.rawValue }
    }

    /// The kinds in the order every device offers them (#5628).
    private let tiles: [Tile] = ElsewhereKind.shownOrder.map(Tile.init(kind:))

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Live session")
                    .font(.system(.largeTitle, design: .serif).weight(.bold))
                    .foregroundStyle(AppColors.text)
                    .accessibilityAddTraits(.isHeader)
                if !meetings.isEmpty {
                    groupLabel("From your calendar")
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(spacing: 0) {
                            ForEach(Array(meetings.enumerated()), id: \.element.id) { index, meeting in
                                if index > 0 { Divider().padding(.leading, 70) }
                                meetingRow(meeting, now: context.date)
                            }
                        }
                    }
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                if !pickUp.isEmpty {
                    groupLabel("Pick up")
                    VStack(spacing: 0) {
                        ForEach(Array(pickUp.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider().padding(.leading, 74) }
                            pickUpRow(entry)
                        }
                    }
                    .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                groupLabel(pickUp.isEmpty && meetings.isEmpty ? "What's it on?" : "Something new")
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) {
                        ForEach(tiles) { tile in tileButton(tile) }
                    }
                } else {
                    // Two rows of two, so tiles in a row share a height whichever name wraps (#5628 Design, screen 5).
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { start in
                            GridRow {
                                ForEach(tiles[start ..< min(start + 2, tiles.count)]) { tile in tileButton(tile) }
                            }
                        }
                    }
                }
                if offersCalendarLink { calendarLinkRow }
            }
            .padding(20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(AppColors.bone)
    }

    private func meetingRow(_ meeting: CalendarMeeting, now: Date) -> some View {
        Button { onMeeting(meeting) } label: {
            AdaptiveStack(spacing: 12) {
                HStack(spacing: 14) {
                    CalendarDayTile(strip: meeting.start <= now ? "NOW" : "NEXT", line: Self.startTime(meeting.start), isNow: meeting.start <= now)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(meeting.title).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                        Text(CalendarMeetingWords.rowDetail(meeting, now: now))
                            .font(.footnote).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
                Label("Start", systemImage: "record.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(AppColors.primaryAction, in: Capsule())
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Start a live session for \(meeting.title), \(CalendarMeetingWords.rowDetail(meeting, now: now))")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("liveSession.calendarMeeting")
    }

    private var calendarLinkRow: some View {
        Button(action: onLinkCalendar) {
            HStack(spacing: 14) {
                CalendarDayTile(strip: Self.monthStrip(Date()), line: Self.dayNumber(Date()), isNow: true)
                Text("Fill in meetings from my calendar")
                    .font(.headline).foregroundStyle(AppColors.evergreen).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("liveSession.linkCalendar")
    }

    private static func startTime(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
    }

    private static func monthStrip(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated)).uppercased() }
    private static func dayNumber(_ date: Date) -> String { date.formatted(.dateTime.day()) }

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppColors.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func pickUpRow(_ entry: OutsideBookIndex.Entry) -> some View {
        Button { onPickUp(entry) } label: {
            HStack(spacing: 14) {
                BookCoverTile(title: entry.title, kind: entry.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                    Text(OutsideBookWords.pickUpFootnote(kind: entry.kind, stop: entry.stop))
                        .font(.footnote).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(AppColors.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(OutsideBookWords.pickUpAccessibility(title: entry.title, kind: entry.kind, stop: entry.stop))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("liveSession.pickUp.\(entry.itemId)")
    }

    private func tileButton(_ tile: Tile) -> some View {
        Button { onNew(tile.kind) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: tile.systemImage)
                    .font(.title3)
                    .foregroundStyle(AppColors.evergreen)
                    .frame(width: 40, height: 40)
                    .background(AppColors.softGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(tile.kind.label).font(.headline).foregroundStyle(AppColors.text).multilineTextAlignment(.leading)
                Text(tile.detail).font(.footnote).foregroundStyle(AppColors.secondaryText).multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity, alignment: .topLeading)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppColors.border) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("liveSession.kind.\(tile.kind.rawValue)")
    }
}

/// The start screen with the calendar's meetings (#6059). Only this view observes the calendar link, so a calendar
/// refresh redraws the start screen and never the running session's screen (#5918, #2831).
struct LiveSessionCalendarStartScreen: View {
    let pickUp: [OutsideBookIndex.Entry]
    let onMeeting: (CalendarMeeting) -> Void
    let onPickUp: (OutsideBookIndex.Entry) -> Void
    let onNew: (ElsewhereKind) -> Void
    @ObservedObject private var calendar = CalendarLink.shared
    @State private var showsCalendarLink = false

    var body: some View {
        LiveSessionStartScreen(
            pickUp: pickUp,
            meetings: calendar.isLinked ? calendar.list : [],
            offersCalendarLink: !calendar.isLinked,
            onMeeting: onMeeting,
            onLinkCalendar: { showsCalendarLink = true },
            onPickUp: onPickUp,
            onNew: onNew
        )
        .task { calendar.refresh() }
        .trackedSheet(isPresented: $showsCalendarLink) { CalendarLinkSheet() }
    }
}
