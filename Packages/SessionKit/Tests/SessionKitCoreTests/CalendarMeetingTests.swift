import XCTest
@testable import SessionKit

/// #6059: which calendar events become meeting suggestions, what a session started from one is given, and what the
/// app keeps about the link.
final class CalendarMeetingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let ana = CalendarEventSnapshot.Attendee(name: "Ana Ruiz", email: "ana@example.com")
    private let ben = CalendarEventSnapshot.Attendee(name: "Ben Ito")
    private let me = CalendarEventSnapshot.Attendee(name: "Me Myself", isCurrentUser: true)

    private func event(
        _ id: String = "e1", title: String = "Budget review", startsIn minutes: Double = 5, length: Double = 30,
        attendees: [CalendarEventSnapshot.Attendee]? = nil, notes: String? = nil, url: URL? = nil, location: String? = nil,
        allDay: Bool = false, status: CalendarEventSnapshot.Status = .confirmed,
        response: CalendarEventSnapshot.MyResponse = .accepted
    ) -> CalendarEventSnapshot {
        let start = now.addingTimeInterval(minutes * 60)
        return CalendarEventSnapshot(
            eventId: id, calendarId: "work", title: title, start: start, end: start.addingTimeInterval(length * 60),
            isAllDay: allDay, status: status, myResponse: response, attendees: attendees ?? [me, ana, ben],
            notes: notes, url: url, location: location
        )
    }

    // MARK: Which events qualify (the Design's neighbour table)

    func testNeighbouringEventsTable() {
        let zoom = URL(string: "https://us02web.zoom.us/j/123?pwd=secret")!
        let rows: [(String, CalendarEventSnapshot, Bool)] = [
            ("meeting with others", event(), true),
            ("all-day", event(allDay: true), false),
            ("declined", event(response: .declined), false),
            ("cancelled", event(status: .cancelled), false),
            ("tentative answer still counts", event(response: .tentative), true),
            ("solo block", event(title: "Focus time", attendees: []), false),
            ("only me listed", event(attendees: [me]), false),
            ("solo but a call link", event(attendees: [], url: zoom), true),
            ("call link only in notes", event(attendees: [], notes: "Join: https://meet.google.com/abc-defg-hij"), true),
            ("call link only in location", event(attendees: [], location: "https://teams.microsoft.com/l/meetup-join/x"), true),
            ("a non-call link is not enough", event(attendees: [], notes: "Agenda https://docs.example.com/a"), false),
            ("lookalike host", event(attendees: [], url: URL(string: "https://zoom.us.evil.example/j/1")!), false),
            ("longer than 8 hours", event(length: 9 * 60), false),
            ("exactly 8 hours", event(length: 8 * 60), true),
            ("zero length", event(length: 0), false),
            ("empty title", event(title: ""), true),
        ]
        for (name, row, expected) in rows {
            XCTAssertEqual(CalendarMeetingSuggester.qualifies(row), expected, name)
        }
    }

    func testCardWindowRunsFromTenMinutesBeforeToFifteenAfterAndNeverPastTheEnd() {
        XCTAssertNotNil(CalendarMeetingSuggester.card(from: [event(startsIn: 10)], now: now))
        XCTAssertNil(CalendarMeetingSuggester.card(from: [event(startsIn: 10.5)], now: now))
        XCTAssertNotNil(CalendarMeetingSuggester.card(from: [event(startsIn: -15)], now: now))
        XCTAssertNil(CalendarMeetingSuggester.card(from: [event(startsIn: -15.5)], now: now))
        // A 10-minute meeting that began 12 minutes ago is over.
        XCTAssertNil(CalendarMeetingSuggester.card(from: [event(startsIn: -12, length: 10)], now: now))
    }

    func testBackToBackPicksTheOneStartingNearestNow() {
        let ending = event("a", title: "Standup", startsIn: -28, length: 30)
        let next = event("b", title: "Design crit", startsIn: 2)
        XCTAssertEqual(CalendarMeetingSuggester.card(from: [ending, next], now: now)?.title, "Design crit")
    }

    func testOverlappingTiesGoToTheEarlierStartThenACallLink() {
        let before = event("a", title: "Before", startsIn: -3)
        let after = event("b", title: "After", startsIn: 3)
        XCTAssertEqual(CalendarMeetingSuggester.card(from: [after, before], now: now)?.title, "Before")
        let plain = event("c", title: "A plain", startsIn: 0)
        let call = event("d", title: "B call", startsIn: 0, url: URL(string: "https://meet.google.com/abc")!)
        XCTAssertEqual(CalendarMeetingSuggester.card(from: [plain, call], now: now)?.title, "B call")
    }

    func testRecurringOccurrencesAreToldApartAndHidingOneHidesOnlyIt() {
        let today = event("weekly", startsIn: 5)
        let nextWeek = event("weekly", startsIn: 5 + 7 * 24 * 60)
        XCTAssertNotEqual(today.occurrenceKey, nextWeek.occurrenceKey)
        let hidden: Set = [today.occurrenceKey]
        XCTAssertNil(CalendarMeetingSuggester.card(from: [today], now: now, hidden: hidden))
        let later = now.addingTimeInterval(7 * 24 * 60 * 60)
        XCTAssertNotNil(CalendarMeetingSuggester.card(from: [nextWeek], now: later, hidden: hidden))
    }

    func testARescheduledMeetingIsANewOccurrence() {
        XCTAssertNotEqual(event(startsIn: 5).occurrenceKey, event(startsIn: 35).occurrenceKey)
    }

    func testStartedMeetingsAreNotSuggestedAgain() {
        let e = event()
        XCTAssertNil(CalendarMeetingSuggester.card(from: [e], now: now, started: [e.occurrenceKey]))
        XCTAssertTrue(CalendarMeetingSuggester.list(from: [e], now: now, started: [e.occurrenceKey]).isEmpty)
    }

    func testTimeZoneChangeMovesNothingButTheWords() {
        let e = CalendarMeetingPrefill.meeting(from: event(startsIn: 0))
        let utc = TimeZone(identifier: "UTC")!, tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let locale = Locale(identifier: "en_US")
        XCTAssertNotNil(CalendarMeetingSuggester.card(from: [event(startsIn: 0)], now: now))
        XCTAssertNotEqual(
            CalendarMeetingWords.timeRange(e, timeZone: utc, locale: locale),
            CalendarMeetingWords.timeRange(e, timeZone: tokyo, locale: locale)
        )
    }

    func testListShowsUpToThreeFromFifteenMinutesAgoToTwoHoursAheadEarliestFirst() {
        let events = [
            event("late", startsIn: -16), event("a", title: "A", startsIn: -10), event("c", title: "C", startsIn: 100),
            event("b", title: "B", startsIn: 30), event("d", title: "D", startsIn: 110), event("far", startsIn: 121),
        ]
        XCTAssertEqual(CalendarMeetingSuggester.list(from: events, now: now).map(\.title), ["A", "B", "C"])
    }

    // MARK: What the session gets

    func testTitleIsCollapsedCappedAndFallsBack() {
        XCTAssertEqual(CalendarMeetingPrefill.title("  Budget \n review\t Q1 "), "Budget review Q1")
        XCTAssertEqual(CalendarMeetingPrefill.title("   "), "Meeting")
        let long = CalendarMeetingPrefill.title(String(repeating: "word ", count: 60))
        XCTAssertEqual(long.count, CalendarMeetingPrefill.titleLimit)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testDescriptionNamesOthersLinksWithoutPasscodeAndTrimmedNotes() {
        let notes = """
        Agenda: Q1 numbers and hiring.

        Bring the draft.
        ________________________________________________________________________________
        Microsoft Teams meeting
        Join on your computer: https://teams.microsoft.com/l/meetup-join/abc
        Meeting ID: 123 Passcode: xyz
        """
        let e = event(
            attendees: [me, ana, ben, .init(name: nil, email: "chen.wu@example.com")],
            notes: notes, url: URL(string: "https://us02web.zoom.us/j/123?pwd=secret&uname=x")!
        )
        let meeting = CalendarMeetingPrefill.meeting(from: e)
        XCTAssertEqual(meeting.peopleCount, 4)
        XCTAssertEqual(meeting.otherAttendees, ["Ana Ruiz", "Ben Ito", "chen.wu"])
        let description = CalendarMeetingPrefill.sessionDescription(for: meeting)!
        XCTAssertEqual(description, """
        With Ana Ruiz, Ben Ito and chen.wu

        https://us02web.zoom.us/j/123?uname=x
        https://teams.microsoft.com/l/meetup-join/abc

        Agenda: Q1 numbers and hiring.

        Bring the draft.
        """)
        XCTAssertFalse(description.contains("secret"))
        XCTAssertFalse(description.contains("Passcode"))
    }

    func testNoNotesAndVeryLongNotes() {
        XCTAssertNil(CalendarMeetingPrefill.notesExcerpt(nil))
        XCTAssertNil(CalendarMeetingPrefill.notesExcerpt("  \n\n "))
        let long = CalendarMeetingPrefill.notesExcerpt(String(repeating: "a long line of notes\n", count: 200))!
        XCTAssertEqual(long.count, CalendarMeetingPrefill.notesLimit)
        XCTAssertTrue(long.hasSuffix("…"))
        let bare = CalendarMeetingPrefill.meeting(from: event(attendees: [], url: URL(string: "https://meet.google.com/x")!))
        XCTAssertEqual(CalendarMeetingPrefill.sessionDescription(for: bare), "https://meet.google.com/x")
    }

    func testManyAttendeesAreCapped() {
        let people = (1 ... 12).map { CalendarEventSnapshot.Attendee(name: "Person \($0)") }
        let meeting = CalendarMeetingPrefill.meeting(from: event(attendees: people))
        let description = CalendarMeetingPrefill.sessionDescription(for: meeting)!
        XCTAssertTrue(description.hasPrefix("With Person 1, Person 2, Person 3, Person 4, Person 5, Person 6, Person 7, Person 8 and 4 others"))
        XCTAssertEqual(CalendarMeetingWords.names(["Ana", "Ben", "Chen"], shown: 2), "Ana, Ben and 1 other")
        XCTAssertEqual(CalendarMeetingWords.names(["Ana", "Ben"], shown: 2), "Ana and Ben")
    }

    func testJoinedLateGivesTheStartAndTheClockAndOnTimeGivesNeither() {
        let late = CalendarMeetingPrefill.meeting(from: event(startsIn: -4.5))
        let read = CalendarMeetingPrefill.joinedLate(late, now: now)
        XCTAssertEqual(read?.statedStart, late.start)
        XCTAssertEqual(read?.clockMs, 270_000)
        XCTAssertNil(CalendarMeetingPrefill.joinedLate(CalendarMeetingPrefill.meeting(from: event(startsIn: -0.5)), now: now))
        XCTAssertNil(CalendarMeetingPrefill.joinedLate(CalendarMeetingPrefill.meeting(from: event(startsIn: 3)), now: now))
    }

    func testWords() {
        let start = now
        XCTAssertEqual(CalendarMeetingWords.when(start: start, now: now), "Starting now")
        XCTAssertEqual(CalendarMeetingWords.when(start: start.addingTimeInterval(120), now: now), "In 2 min")
        XCTAssertEqual(CalendarMeetingWords.when(start: start.addingTimeInterval(-240), now: now), "Started 4 min ago")
        XCTAssertEqual(CalendarMeetingWords.when(start: start.addingTimeInterval(87 * 60), now: now), "In 1 hr 27 min")
        XCTAssertEqual(CalendarMeetingWords.when(start: start.addingTimeInterval(60 * 60), now: now), "In 1 hr")
        let meeting = CalendarMeetingPrefill.meeting(from: event(startsIn: -3))
        XCTAssertEqual(CalendarMeetingWords.rowDetail(meeting, now: now), "Started 3 min ago · 3 people")
        let solo = CalendarMeetingPrefill.meeting(from: event(attendees: [], url: URL(string: "https://meet.google.com/x")!))
        XCTAssertEqual(CalendarMeetingWords.rowDetail(solo, now: now), "In 5 min")
        XCTAssertTrue(CalendarMeetingWords.eyebrow(meeting, now: now, long: true).hasSuffix(" · from your calendar"))
        XCTAssertFalse(CalendarMeetingWords.eyebrow(meeting, now: now, long: false).contains("calendar"))
        XCTAssertTrue(CalendarMeetingWords.cardDetail(meeting, timeZone: .init(identifier: "UTC")!, locale: .init(identifier: "en_US"))
            .hasSuffix(" · with Ana Ruiz and Ben Ito"))
    }

    // MARK: Reminders

    func testRemindersOneMinuteBeforeQualifyingMeetingsInTheNextWeekAtMostForty() {
        var events = (0 ..< 50).map { event("r\($0)", title: "M\($0)", startsIn: Double(10 + $0 * 60)) }
        events.append(event("solo", startsIn: 20, attendees: []))
        events.append(event("past", startsIn: 0.5))
        events.append(event("far", startsIn: 8 * 24 * 60))
        let plan = CalendarMeetingReminderPlan.plan(events: events, now: now, timeZone: .init(identifier: "UTC")!, locale: .init(identifier: "en_US"))
        XCTAssertEqual(plan.count, 40)
        XCTAssertEqual(plan.first?.fireAt, now.addingTimeInterval(9 * 60))
        XCTAssertTrue(plan.first?.title.hasPrefix("M0 at ") == true)
        XCTAssertEqual(plan.first?.body, "Tap to start a live session for it.")
        XCTAssertTrue(plan.allSatisfy { $0.identifier.hasPrefix(CalendarMeetingReminderPlan.identifierPrefix) })
        let hidden = CalendarMeetingReminderPlan.plan(events: [events[0]], now: now, hidden: [events[0].occurrenceKey])
        XCTAssertTrue(hidden.isEmpty)
    }

    // MARK: What the app keeps

    func testStoreKeepsNoEventTextAndUnlinkForgetsEverything() throws {
        let suite = "calendar-link-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalendarLinkStore(defaults: defaults)
        let e = event("event-id-42", title: "Secret merger talk", notes: "Confidential notes", url: URL(string: "https://zoom.us/j/1")!)
        store.isLinked = true
        store.remindersOn = true
        store.excludedCalendarIds = ["home"]
        store.hide(e.occurrenceKey, now: now)
        store.markStarted(e.occurrenceKey, now: now)
        XCTAssertEqual(store.hiddenMeetings(now: now), [e.occurrenceKey])
        XCTAssertEqual(store.startedMeetings(now: now), [e.occurrenceKey])

        let kept = CalendarLinkStore.keys.map { "\(defaults.object(forKey: $0) ?? "")" }.joined(separator: "|")
        for text in ["Secret", "merger", "Confidential", "zoom", "Ana", e.eventId] {
            XCTAssertFalse(kept.contains(text), "the store holds \(text)")
        }

        store.unlink()
        for key in CalendarLinkStore.keys { XCTAssertNil(defaults.object(forKey: key), key) }
        XCTAssertFalse(store.isLinked)
        XCTAssertTrue(store.hiddenMeetings(now: now).isEmpty)
    }

    func testHiddenAndStartedKeysExpire() throws {
        let suite = "calendar-link-expiry-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CalendarLinkStore(defaults: defaults)
        store.hide("k", now: now)
        XCTAssertTrue(store.hiddenMeetings(now: now.addingTimeInterval(4 * 24 * 60 * 60)).isEmpty)
    }
}
