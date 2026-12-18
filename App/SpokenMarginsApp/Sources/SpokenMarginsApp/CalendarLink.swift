import EventKit
import Foundation
import SessionKit
import UIKit
import UserNotifications

/// The listener's calendar link (#6059): whether it is linked, the meeting the Library card offers, the start screen's
/// "From your calendar" rows, and the opt-in reminders. The rules are SessionKit's (`CalendarMeetingSuggester`,
/// `CalendarMeetingReminderPlan`); this type reads the calendar through `CalendarEventKitSource` when the app is in front,
/// and never in the background. Nothing it reads leaves the phone.
@MainActor
final class CalendarLink: ObservableObject {
    static let shared = CalendarLink()

    @Published private(set) var access: CalendarEventKitSource.Access
    @Published private(set) var isLinked: Bool
    @Published private(set) var card: CalendarMeeting?
    @Published private(set) var list: [CalendarMeeting] = []
    @Published private(set) var remindersOn: Bool
    /// Set when the listener turned reminders on and iOS refused notifications.
    @Published private(set) var notificationsRefused = false
    @Published private(set) var calendars: [CalendarEventKitSource.CalendarRow] = []
    @Published private(set) var excludedCalendarIds: Set<String>

    private let source: CalendarEventKitSource
    private let store: CalendarLinkStore
    private var observers: [NSObjectProtocol] = []
    private var refreshing: Task<Void, Never>?

    init(source: CalendarEventKitSource = .shared, store: CalendarLinkStore = .shared) {
        self.source = source
        self.store = store
        access = source.access
        isLinked = store.isLinked && source.access == .granted
        remindersOn = store.remindersOn
        excludedCalendarIds = store.excludedCalendarIds
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .EKEventStoreChanged, object: source.store, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
    }

    // MARK: Linking

    /// The tap on Link my calendar, and only that, asks iOS (Done when 1). True when access was given.
    @discardableResult
    func link() async -> Bool {
        let granted = source.access == .granted ? true : await source.requestAccess()
        access = source.access
        guard granted, access == .granted else { return false }
        store.isLinked = true
        isLinked = true
        refresh()
        return true
    }

    /// Forgets the link and everything kept with it, and cancels reminders (Done when 5). The iOS permission itself
    /// is the listener's to turn off in iOS Settings.
    func unlink() {
        store.unlink()
        isLinked = false
        remindersOn = false
        excludedCalendarIds = []
        card = nil
        list = []
        notificationsRefused = false
        Task { await Self.cancelReminders() }
    }

    func setCalendar(_ id: String, included: Bool) {
        var excluded = store.excludedCalendarIds
        if included { excluded.remove(id) } else { excluded.insert(id) }
        store.excludedCalendarIds = excluded
        excludedCalendarIds = excluded
        refresh()
    }

    /// Turning reminders on asks iOS for notifications the first time; refused, they stay off and Settings says so.
    func setReminders(_ on: Bool) async {
        guard on else {
            store.remindersOn = false
            remindersOn = false
            await Self.cancelReminders()
            return
        }
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional else {
            notificationsRefused = true
            store.remindersOn = false
            remindersOn = false
            return
        }
        notificationsRefused = false
        store.remindersOn = true
        remindersOn = true
        refresh()
    }

    // MARK: Suggestions

    /// ✕ on the card: hides this occurrence only.
    func hide(_ meeting: CalendarMeeting) {
        store.hide(meeting.id)
        if card?.id == meeting.id { card = nil }
        refresh()
    }

    /// A session was started from this meeting, so it is not offered again.
    func meetingStarted(_ meeting: CalendarMeeting) {
        store.markStarted(meeting.id)
        if card?.id == meeting.id { card = nil }
        list.removeAll { $0.id == meeting.id }
        Task { await Self.cancelReminders(ids: [CalendarMeetingReminderPlan.identifierPrefix + meeting.id]) }
    }

    /// Re-reads the calendar: on appear, on return to the app, when the calendar changes, and each minute while the
    /// Library shows. A permission taken away in iOS Settings reads as not linked.
    func refresh(now: Date = Date()) {
        access = source.access
        isLinked = store.isLinked && access == .granted
        calendars = isLinked ? source.calendars() : []
        guard isLinked else {
            card = nil
            list = []
            return
        }
        refreshing?.cancel()
        let excluded = store.excludedCalendarIds
        let hidden = store.hiddenMeetings(now: now), started = store.startedMeetings(now: now)
        let reminders = store.remindersOn
        refreshing = Task { [source] in
            let window = CalendarMeetingSuggester.readWindow(now: now)
            let events = await source.events(from: window.from, to: window.to, excludedCalendarIds: excluded)
            guard !Task.isCancelled else { return }
            card = CalendarMeetingSuggester.card(from: events, now: now, hidden: hidden, started: started)
            list = CalendarMeetingSuggester.list(from: events, now: now, started: started)
            guard reminders else { return }
            let ahead = await source.events(
                from: now, to: now.addingTimeInterval(CalendarMeetingReminderPlan.horizon), excludedCalendarIds: excluded
            )
            guard !Task.isCancelled else { return }
            await Self.schedule(CalendarMeetingReminderPlan.plan(events: ahead, now: now, hidden: hidden, started: started))
        }
    }

    /// A reminder was tapped: start that meeting's session, if it is still on and nothing else runs.
    func openFromReminder(meetingId: String, now: Date = Date()) {
        guard store.isLinked, source.access == .granted else { return }
        let excluded = store.excludedCalendarIds
        Task { [source] in
            let window = CalendarMeetingSuggester.readWindow(now: now)
            let events = await source.events(from: window.from, to: window.to, excludedCalendarIds: excluded)
            guard let event = events.first(where: { $0.occurrenceKey == meetingId }), now < event.end else { return }
            LiveSessionLinkRouter.shared.openMeeting(CalendarMeetingPrefill.meeting(from: event))
        }
    }

    // MARK: Reminders

    static let meetingIdKey = "calendarMeetingId"

    private static func schedule(_ plan: [CalendarMeetingReminderPlan.Reminder]) async {
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        await cancelReminders()
        guard status == .authorized || status == .provisional else { return }
        for reminder in plan {
            let content = UNMutableNotificationContent()
            content.title = reminder.title
            content.body = reminder.body
            content.userInfo = [meetingIdKey: reminder.meetingId]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.fireAt)
            let request = UNNotificationRequest(
                identifier: reminder.identifier, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            )
            try? await center.add(request)
        }
    }

    /// Drops pending reminders: all of them, or the ones named.
    private static func cancelReminders(ids: [String]? = nil) async {
        let center = UNUserNotificationCenter.current()
        if let ids {
            center.removePendingNotificationRequests(withIdentifiers: ids)
            return
        }
        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter { $0.hasPrefix(CalendarMeetingReminderPlan.identifierPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ours)
    }
}
