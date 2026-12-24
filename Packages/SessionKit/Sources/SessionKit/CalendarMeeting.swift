import Foundation

/// One calendar event as the app's calendar adapter read it (#6059). A plain value, so the suggestion and prefill rules
/// are host-tested without EventKit; the adapter in the app is the only code that touches the calendar store.
public struct CalendarEventSnapshot: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case none, confirmed, tentative, cancelled }
    /// The listener's own answer to the invite.
    public enum MyResponse: Equatable, Sendable { case unknown, accepted, tentative, pending, declined }

    public struct Attendee: Equatable, Sendable {
        public var name: String?
        public var email: String?
        public var isCurrentUser: Bool
        public init(name: String?, email: String? = nil, isCurrentUser: Bool = false) {
            self.name = name
            self.email = email
            self.isCurrentUser = isCurrentUser
        }
    }

    /// The event's identifier, the same for every occurrence of a recurring event.
    public var eventId: String
    public var calendarId: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var status: Status
    public var myResponse: MyResponse
    public var attendees: [Attendee]
    public var notes: String?
    public var url: URL?
    public var location: String?

    public init(
        eventId: String, calendarId: String = "", title: String, start: Date, end: Date, isAllDay: Bool = false,
        status: Status = .confirmed, myResponse: MyResponse = .unknown, attendees: [Attendee] = [],
        notes: String? = nil, url: URL? = nil, location: String? = nil
    ) {
        self.eventId = eventId
        self.calendarId = calendarId
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.status = status
        self.myResponse = myResponse
        self.attendees = attendees
        self.notes = notes
        self.url = url
        self.location = location
    }

    /// One occurrence: a hash of the event and this occurrence's start, so a recurring meeting's occurrences are told
    /// apart, a rescheduled one is new, and what the app keeps (hidden and started meetings) holds no event text.
    public var occurrenceKey: String {
        CalendarMeetingKey.hash("\(eventId)|\(Int(start.timeIntervalSince1970))")
    }
}

/// Where the app reads the calendar from: the EventKit adapter in the app, a fake in tests.
public protocol CalendarEventSource: Sendable {
    /// Events overlapping `from ..< to` in the calendars that count (all but `excludedCalendarIds`).
    func events(from: Date, to: Date, excludedCalendarIds: Set<String>) async -> [CalendarEventSnapshot]
}

/// A meeting the app may suggest starting a live session for (#6059), with everything the session gets from it.
public struct CalendarMeeting: Identifiable, Equatable, Sendable {
    /// The occurrence key (`CalendarEventSnapshot.occurrenceKey`).
    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    /// Attendee names the listener sees, the listener left out.
    public var otherAttendees: [String]
    /// How many people the invite lists, the listener included; zero when it lists none.
    public var peopleCount: Int
    /// Call links (Meet, Zoom, Teams, Webex, Whereby) with any passcode taken out.
    public var callLinks: [URL]
    /// The invite's notes with call boilerplate cut, trimmed and capped; nil when nothing is left.
    public var notesExcerpt: String?

    public init(
        id: String, title: String, start: Date, end: Date, otherAttendees: [String] = [], peopleCount: Int = 0,
        callLinks: [URL] = [], notesExcerpt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.otherAttendees = otherAttendees
        self.peopleCount = peopleCount
        self.callLinks = callLinks
        self.notesExcerpt = notesExcerpt
    }
}

/// Which calendar events become meeting suggestions (#6059 Design, "What qualifies").
public enum CalendarMeetingSuggester {
    /// The Library card: from 10 minutes before the start until 15 minutes after it, and never after the end.
    public static let cardLead: TimeInterval = 10 * 60
    public static let cardLag: TimeInterval = 15 * 60
    /// The Live session start screen: meetings that began up to 15 minutes ago, or begin in the next 2 hours.
    public static let listLag: TimeInterval = 15 * 60
    public static let listLead: TimeInterval = 2 * 60 * 60
    /// Longer events are not meetings (a conference day, a trip).
    public static let longest: TimeInterval = 8 * 60 * 60
    /// The start screen shows at most this many.
    public static let listLimit = 3

    /// The read window that covers both the card and the list.
    public static func readWindow(now: Date) -> (from: Date, to: Date) {
        (now.addingTimeInterval(-(longest + listLag)), now.addingTimeInterval(listLead))
    }

    /// Whether an event can be suggested at all, whatever the time.
    public static func qualifies(_ event: CalendarEventSnapshot) -> Bool {
        guard !event.isAllDay, event.status != .cancelled, event.myResponse != .declined else { return false }
        let length = event.end.timeIntervalSince(event.start)
        guard length > 0, length <= longest else { return false }
        let others = event.attendees.filter { !$0.isCurrentUser }
        return !others.isEmpty || !CalendarMeetingPrefill.callLinks(in: event).isEmpty
    }

    /// The one meeting for the Library card: the qualifying event whose start is nearest now, inside the card window,
    /// not hidden and not already started. Ties go to the earlier start, then to one with a call link, then by title.
    public static func card(
        from events: [CalendarEventSnapshot], now: Date, hidden: Set<String> = [], started: Set<String> = []
    ) -> CalendarMeeting? {
        let inWindow = events.filter { event in
            qualifies(event)
                && now >= event.start.addingTimeInterval(-cardLead)
                && now <= event.start.addingTimeInterval(cardLag)
                && now < event.end
                && !hidden.contains(event.occurrenceKey) && !started.contains(event.occurrenceKey)
        }
        let best = inWindow.min { a, b in
            let da = abs(a.start.timeIntervalSince(now)), db = abs(b.start.timeIntervalSince(now))
            if da != db { return da < db }
            if a.start != b.start { return a.start < b.start }
            let la = CalendarMeetingPrefill.callLinks(in: a).isEmpty, lb = CalendarMeetingPrefill.callLinks(in: b).isEmpty
            if la != lb { return !la }
            return a.title < b.title
        }
        return best.map(CalendarMeetingPrefill.meeting(from:))
    }

    /// The start screen's "From your calendar": begun up to 15 minutes ago (and not over) or beginning within 2 hours,
    /// earliest first, at most three, one row per occurrence. Hidden meetings stay here: ✕ hides only the card.
    public static func list(from events: [CalendarEventSnapshot], now: Date, started: Set<String> = []) -> [CalendarMeeting] {
        var seen = Set<String>()
        return events
            .filter { event in
                qualifies(event)
                    && event.start >= now.addingTimeInterval(-listLag)
                    && event.start <= now.addingTimeInterval(listLead)
                    && now < event.end
                    && !started.contains(event.occurrenceKey)
            }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.title < $1.title }
            .filter { seen.insert($0.occurrenceKey).inserted }
            .prefix(listLimit)
            .map(CalendarMeetingPrefill.meeting(from:))
    }
}

/// What a session started from a meeting is given (#6059 Design, "What the session gets"). No new session field: the
/// title, the description the listener already sees and edits (#3491), and for a meeting joined late its start.
public enum CalendarMeetingPrefill {
    public static let titleLimit = 120
    public static let notesLimit = 1_500
    public static let namesShown = 8
    public static let fallbackTitle = "Meeting"

    static let callHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com"]
    static let passcodeKeys: Set<String> = ["pwd", "passcode", "password", "pass"]

    public static func meeting(from event: CalendarEventSnapshot) -> CalendarMeeting {
        let others = event.attendees.filter { !$0.isCurrentUser }.compactMap(displayName)
        return CalendarMeeting(
            id: event.occurrenceKey, title: title(event.title), start: event.start, end: event.end,
            otherAttendees: others, peopleCount: event.attendees.count,
            callLinks: callLinks(in: event), notesExcerpt: notesExcerpt(event.notes)
        )
    }

    /// The title with its whitespace collapsed and capped; "Meeting" when the event has none.
    public static func title(_ raw: String) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard !collapsed.isEmpty else { return fallbackTitle }
        return collapsed.count <= titleLimit ? collapsed : String(collapsed.prefix(titleLimit - 1)) + "…"
    }

    /// A person as the description names them: their name, else the part of their address before @.
    static func displayName(_ attendee: CalendarEventSnapshot.Attendee) -> String? {
        if let name = attendee.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, !name.contains("@") {
            return name
        }
        let address = (attendee.email ?? attendee.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let local = address.split(separator: "@").first.map(String.init) ?? ""
        return local.isEmpty ? nil : local
    }

    /// Call links in the event's URL, location and notes, in that order, without duplicates and without passcodes.
    public static func callLinks(in event: CalendarEventSnapshot) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        var candidates: [URL] = []
        if let url = event.url { candidates.append(url) }
        for text in [event.location, event.notes].compactMap({ $0 }) { candidates += urls(in: text) }
        for url in candidates {
            guard isCallLink(url), let clean = withoutPasscode(url), seen.insert(clean.absoluteString).inserted else { continue }
            found.append(clean)
        }
        return found
    }

    static func isCallLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return false }
        return callHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func withoutPasscode(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let items = parts.queryItems {
            let kept = items.filter { !passcodeKeys.contains($0.name.lowercased()) }
            parts.queryItems = kept.isEmpty ? nil : kept
        }
        parts.fragment = nil
        return parts.url
    }

    /// http(s) links in free text, found by a plain scan so it runs the same on every platform.
    static func urls(in text: String) -> [URL] {
        var result: [URL] = []
        let stops: Set<Character> = [" ", "\n", "\r", "\t", "<", ">", "\"", "'", ")", "]", "|"]
        var rest = Substring(text)
        while let range = rest.range(of: "http", options: .caseInsensitive) {
            var end = range.lowerBound
            while end < rest.endIndex, !stops.contains(rest[end]) { end = rest.index(after: end) }
            var candidate = String(rest[range.lowerBound ..< end])
            while let last = candidate.last, ".,;:!?".contains(last) { candidate.removeLast() }
            if candidate.lowercased().hasPrefix("http://") || candidate.lowercased().hasPrefix("https://"),
               let url = URL(string: candidate) {
                result.append(url)
            }
            rest = rest[end...]
            if end == range.lowerBound { rest = rest.dropFirst() }
        }
        return result
    }

    /// The invite's own words: call-provider blocks ("Join Zoom Meeting", "Microsoft Teams meeting", lines of
    /// underscores and everything after them) and every link cut, blank runs collapsed, capped at 1,500 characters.
    public static func notesExcerpt(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var kept: [String] = []
        for line in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if isBoilerplateStart(trimmed) { break }
            var text = trimmed
            for url in urls(in: text) { text = text.replacingOccurrences(of: url.absoluteString, with: "") }
            text = text.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text.allSatisfy({ ":-–—.,".contains($0) }) {
                if kept.last?.isEmpty == false { kept.append("") }
            } else {
                kept.append(text)
            }
        }
        while kept.last?.isEmpty == true { kept.removeLast() }
        while kept.first?.isEmpty == true { kept.removeFirst() }
        let joined = kept.joined(separator: "\n")
        guard !joined.isEmpty else { return nil }
        return joined.count <= notesLimit ? joined : String(joined.prefix(notesLimit - 1)) + "…"
    }

    static func isBoilerplateStart(_ line: String) -> Bool {
        if line.count >= 8, line.allSatisfy({ $0 == "_" || $0 == "-" || $0 == "─" || $0 == "=" }) { return true }
        let lower = line.lowercased()
        return ["join zoom meeting", "microsoft teams meeting", "join with google meet", "join on your computer",
                "join the meeting now", "-::~:~::", "join webex meeting"].contains { lower.hasPrefix($0) }
    }

    /// The session's description: who is there, the call links, then the invite's notes, each part only when present.
    public static func sessionDescription(for meeting: CalendarMeeting) -> String? {
        var parts: [String] = []
        if !meeting.otherAttendees.isEmpty { parts.append("With " + CalendarMeetingWords.names(meeting.otherAttendees, shown: namesShown)) }
        if !meeting.callLinks.isEmpty { parts.append(meeting.callLinks.map(\.absoluteString).joined(separator: "\n")) }
        if let notes = meeting.notesExcerpt { parts.append(notes) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// A meeting joined late (a minute or more after its start): its start as the stated start, and the meeting clock
    /// at the time since then, in whole seconds. On time or early: neither, as today (#3241: never a guessed 0:00).
    public static func joinedLate(_ meeting: CalendarMeeting, now: Date) -> (statedStart: Date, clockMs: Int)? {
        let late = now.timeIntervalSince(meeting.start)
        guard late >= 60 else { return nil }
        return (meeting.start, Int(late.rounded(.down)) * 1_000)
    }
}

/// The words the card, the start screen rows and the reminder use (#6059 Design, "Screens").
public enum CalendarMeetingWords {
    /// "Ana Ruiz, Ben Ito and 2 others" (`shown` names, then a count); "Ana Ruiz and Ben Ito" when all fit.
    public static func names(_ names: [String], shown: Int) -> String {
        guard !names.isEmpty else { return "" }
        if names.count <= shown {
            if names.count == 1 { return names[0] }
            return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        let rest = names.count - shown
        return names.prefix(shown).joined(separator: ", ") + " and \(rest) \(rest == 1 ? "other" : "others")"
    }

    /// "In 2 min", "Starting now", "Started 4 min ago", "In 1 hr 27 min".
    public static func when(start: Date, now: Date) -> String {
        let seconds = start.timeIntervalSince(now)
        if abs(seconds) < 60 { return "Starting now" }
        let minutes = Int((abs(seconds) / 60).rounded(.down))
        let span = minutes >= 60 ? "\(minutes / 60) hr" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min") : "\(minutes) min"
        return seconds > 0 ? "In \(span)" : "Started \(span) ago"
    }

    /// The card's eyebrow; `long` adds " · from your calendar" (left off at accessibility sizes).
    public static func eyebrow(_ meeting: CalendarMeeting, now: Date, long: Bool) -> String {
        when(start: meeting.start, now: now) + (long ? " · from your calendar" : "")
    }

    /// "2:00–2:30 PM", in the current time zone.
    public static func timeRange(_ meeting: CalendarMeeting, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.timeZone = timeZone
        formatter.locale = locale
        return formatter.string(from: meeting.start, to: meeting.end)
    }

    /// The card's second line: "2:00–2:30 PM · with Ana Ruiz, Ben Ito and 2 others".
    public static func cardDetail(_ meeting: CalendarMeeting, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let range = timeRange(meeting, timeZone: timeZone, locale: locale)
        guard !meeting.otherAttendees.isEmpty else { return range }
        return range + " · with " + names(meeting.otherAttendees, shown: 2)
    }

    /// A start screen row's footnote: "Started 3 min ago · 4 people".
    public static func rowDetail(_ meeting: CalendarMeeting, now: Date) -> String {
        let when = when(start: meeting.start, now: now)
        return meeting.peopleCount > 0 ? "\(when) · \(meeting.peopleCount) \(meeting.peopleCount == 1 ? "person" : "people")" : when
    }

    /// The card's VoiceOver label.
    public static func cardAccessibility(_ meeting: CalendarMeeting, now: Date, timeZone: TimeZone = .current) -> String {
        "Meeting from your calendar, \(when(start: meeting.start, now: now).lowercased()): \(meeting.title), "
            + cardDetail(meeting, timeZone: timeZone).replacingOccurrences(of: "–", with: " to ")
    }
}

/// The opt-in reminders (#6059 Design, Default 4): one a minute before each qualifying meeting in the next 7 days, at
/// most 40, planned whenever the app opens or the calendar changes. Nothing runs in the background.
public enum CalendarMeetingReminderPlan {
    public static let horizon: TimeInterval = 7 * 24 * 60 * 60
    public static let lead: TimeInterval = 60
    public static let limit = 40
    public static let identifierPrefix = "calendarMeeting."

    public struct Reminder: Equatable, Sendable {
        public var identifier: String
        public var fireAt: Date
        public var title: String
        public var body: String
        public var meetingId: String
    }

    public static func plan(
        events: [CalendarEventSnapshot], now: Date, hidden: Set<String> = [], started: Set<String> = [],
        timeZone: TimeZone = .current, locale: Locale = .current
    ) -> [Reminder] {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.timeZone = timeZone
        formatter.locale = locale
        var seen = Set<String>()
        return events
            .filter { event in
                CalendarMeetingSuggester.qualifies(event)
                    && event.start.addingTimeInterval(-lead) > now
                    && event.start <= now.addingTimeInterval(horizon)
                    && !hidden.contains(event.occurrenceKey) && !started.contains(event.occurrenceKey)
            }
            .sorted { $0.start < $1.start }
            .filter { seen.insert($0.occurrenceKey).inserted }
            .prefix(limit)
            .map { event in
                let meeting = CalendarMeetingPrefill.meeting(from: event)
                return Reminder(
                    identifier: identifierPrefix + meeting.id, fireAt: event.start.addingTimeInterval(-lead),
                    title: "\(meeting.title) at \(formatter.string(from: event.start))",
                    body: "Tap to start a live session for it.", meetingId: meeting.id
                )
            }
    }
}

/// A short stable hash (FNV-1a, 64 bit) for occurrence keys, so the app's settings hold no event text and the same
/// key comes out on every platform and launch.
enum CalendarMeetingKey {
    static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        return String(value, radix: 16)
    }
}
