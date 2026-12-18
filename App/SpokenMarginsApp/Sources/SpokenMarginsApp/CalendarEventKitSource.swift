import EventKit
import Foundation
import SessionKit

/// The one place the app touches the calendar store (#6059). It reads events on the phone and hands SessionKit plain
/// `CalendarEventSnapshot`s; nothing here sends anything anywhere. The Birthdays calendar is never read or listed.
final class CalendarEventKitSource: CalendarEventSource, @unchecked Sendable {
    static let shared = CalendarEventKitSource()

    let store = EKEventStore()

    enum Access: Equatable { case notAsked, granted, denied }

    struct CalendarRow: Identifiable, Equatable {
        let id: String
        let title: String
        let cgColor: CGColor?

        static func == (lhs: CalendarRow, rhs: CalendarRow) -> Bool { lhs.id == rhs.id && lhs.title == rhs.title }
    }

    var access: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied // denied, restricted, or write-only, which can't read events
        }
    }

    /// Asks iOS for full calendar access: reading events needs it. Called only from the listener's tap on Link my calendar.
    func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// The calendars that can hold meetings, for Settings › Calendar.
    func calendars() -> [CalendarRow] {
        guard access == .granted else { return [] }
        return store.calendars(for: .event)
            .filter { $0.type != .birthday }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map { CalendarRow(id: $0.calendarIdentifier, title: $0.title, cgColor: $0.cgColor) }
    }

    func events(from: Date, to: Date, excludedCalendarIds: Set<String>) async -> [CalendarEventSnapshot] {
        guard access == .granted else { return [] }
        let calendars = store.calendars(for: .event).filter { $0.type != .birthday && !excludedCalendarIds.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
        return store.events(matching: predicate).map(Self.snapshot)
    }

    static func snapshot(_ event: EKEvent) -> CalendarEventSnapshot {
        let status: CalendarEventSnapshot.Status = switch event.status {
        case .confirmed: .confirmed
        case .tentative: .tentative
        case .canceled: .cancelled
        default: .none
        }
        let attendees = (event.attendees ?? []).map { participant in
            CalendarEventSnapshot.Attendee(
                name: participant.name, email: Self.email(participant.url), isCurrentUser: participant.isCurrentUser
            )
        }
        let mine = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
        let response: CalendarEventSnapshot.MyResponse = switch mine {
        case .accepted?: .accepted
        case .tentative?: .tentative
        case .pending?: .pending
        case .declined?: .declined
        default: .unknown
        }
        return CalendarEventSnapshot(
            eventId: event.calendarItemIdentifier, calendarId: event.calendar?.calendarIdentifier ?? "",
            title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            status: status, myResponse: response, attendees: attendees,
            notes: event.notes, url: event.url, location: event.location
        )
    }

    /// A participant's address from their `mailto:` URL.
    static func email(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        let address = url.absoluteString.dropFirst("mailto:".count)
        return address.isEmpty ? nil : String(address)
    }
}
