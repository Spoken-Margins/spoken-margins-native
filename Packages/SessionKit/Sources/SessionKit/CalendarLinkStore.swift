import Foundation

/// What the app keeps about the listener's calendar link (#6059): whether it is linked, the calendars they turned off,
/// whether reminders are on, and the occurrence keys of meetings hidden or already started. No event text: the keys
/// are hashes (`CalendarEventSnapshot.occurrenceKey`). Unlink removes every one of these.
public final class CalendarLinkStore: @unchecked Sendable {
    public static let shared = CalendarLinkStore(defaults: .standard)

    /// Every key this store writes, so Unlink and its test can see they are all gone.
    public static let keys = [linkedKey, excludedKey, remindersKey, hiddenKey, startedKey]
    static let linkedKey = "calendarLink.linked"
    static let excludedKey = "calendarLink.excludedCalendarIds"
    static let remindersKey = "calendarLink.reminders"
    static let hiddenKey = "calendarLink.hiddenMeetings"
    static let startedKey = "calendarLink.startedMeetings"
    /// Hidden and started keys are kept this long, then dropped (a meeting long over is never suggested again anyway).
    static let keyLife: TimeInterval = 3 * 24 * 60 * 60

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var isLinked: Bool {
        get { defaults.bool(forKey: Self.linkedKey) }
        set { defaults.set(newValue, forKey: Self.linkedKey) }
    }

    /// The calendars turned off in Settings. Stored as the ones off, so a calendar added later counts.
    public var excludedCalendarIds: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.excludedKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.excludedKey) }
    }

    public var remindersOn: Bool {
        get { defaults.bool(forKey: Self.remindersKey) }
        set { defaults.set(newValue, forKey: Self.remindersKey) }
    }

    public func hiddenMeetings(now: Date = Date()) -> Set<String> { keys(Self.hiddenKey, now: now) }
    public func startedMeetings(now: Date = Date()) -> Set<String> { keys(Self.startedKey, now: now) }

    public func hide(_ meetingId: String, now: Date = Date()) { add(meetingId, to: Self.hiddenKey, now: now) }
    public func markStarted(_ meetingId: String, now: Date = Date()) { add(meetingId, to: Self.startedKey, now: now) }

    /// Forgets the link and everything kept with it. Sessions already started keep their own words.
    public func unlink() {
        lock.lock()
        defer { lock.unlock() }
        for key in Self.keys { defaults.removeObject(forKey: key) }
    }

    private func keys(_ key: String, now: Date) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(fresh(key, now: now).keys)
    }

    private func add(_ meetingId: String, to key: String, now: Date) {
        lock.lock()
        defer { lock.unlock() }
        var stored = fresh(key, now: now)
        stored[meetingId] = now.timeIntervalSince1970
        defaults.set(stored, forKey: key)
    }

    private func fresh(_ key: String, now: Date) -> [String: Double] {
        let stored = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        let cutoff = now.timeIntervalSince1970 - Self.keyLife
        return stored.filter { $0.value >= cutoff }
    }
}
