import Foundation

// What a paused or ended sender sees on Share Margins (#1728 Design). The server keeps the strike ladder (the pause date
// beside its keyed sender hash, the step in Apple's DeviceCheck bits); the phone only remembers the last answer, so a
// later visit opens on the paused bar instead of a failed tap. The memory lives in `UserDefaults` and goes with a
// reinstall, which the owner accepted on 2026-10-20 ("a reinstall may clear a pause"): the strike itself comes back from
// Apple's bits at the next check.

/// The sender's standing for links, as the phone last heard it.
public enum ShareLinkLinkStanding: Equatable, Sendable {
    case open
    /// Paused until the date, or paused with no date known yet (a 403 `sharing_paused` at upload).
    case paused(Date?)
    case ended

    /// Whether a Share tap may make a link.
    public var allowsLinks: Bool { self == .open }

    /// Whether any Share tap may make a link now: links `offered` by the server and this build, no refusal on show that
    /// took "Share link" away (#4134), and a sender who is neither paused nor ended. Every other tap sends the file,
    /// which no standing ever stops (#1728: "they can still share .spokenmargins").
    public func makesLink(offered: Bool, afterwards: ShareLinkButtonAfterFallback) -> Bool {
        afterwards.makesLink(offered: offered) && allowsLinks
    }
}

/// The last standing the server gave, kept across launches (`shareLinkStanding.v1`).
public final class ShareLinkStandingMemory: @unchecked Sendable {
    public static let defaultsKey = "shareLinkStanding.v1"
    /// A remembered pause or end older than this reads as open (Design, flow 6): a phone whose link consent went out of
    /// date can't run the quiet check, and without this it would stay ended for good.
    public static let forgetAfter: TimeInterval = 30 * 24 * 3600
    /// A paused or ended phone checks quietly when the sheet opens, at most this often.
    public static let quietCheckEvery: TimeInterval = 24 * 3600

    public static let standard = ShareLinkStandingMemory()

    private struct Record: Codable, Equatable {
        var pausedUntil: Date?
        var paused: Bool
        var ended: Bool
        var checkedAt: Date
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var record: Record? {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func write(_ record: Record?) {
        guard let record, let data = try? JSONEncoder().encode(record) else {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// The standing to draw now: a pause whose date has passed, or any record older than 30 days, reads as open.
    public func current(now: Date = Date()) -> ShareLinkLinkStanding {
        guard let record, now.timeIntervalSince(record.checkedAt) < Self.forgetAfter else { return .open }
        if record.ended { return .ended }
        guard record.paused else { return .open }
        if let until = record.pausedUntil, until <= now { return .open }
        return .paused(record.pausedUntil)
    }

    /// The server's answer to a sender check. Allowed clears the memory; a refusal writes it.
    public func record(_ standing: ShareLinkSenderStanding, now: Date = Date()) {
        if standing.sharingEnded {
            write(Record(pausedUntil: nil, paused: false, ended: true, checkedAt: now))
        } else if standing.sharingAllowed {
            write(nil)
        } else {
            write(Record(pausedUntil: standing.sharingPausedUntil, paused: true, ended: false, checkedAt: now))
        }
    }

    /// An upload refused with 403 `sharing_paused` after an allowed check: paused, with no date. It never overwrites an
    /// end or a pause whose date is still ahead; the next check fills the date in.
    public func recordUploadPaused(now: Date = Date()) {
        switch current(now: now) {
        case .ended, .paused(.some): return
        case .open, .paused(.none):
            write(Record(pausedUntil: nil, paused: true, ended: false, checkedAt: now))
        }
    }

    /// Whether the sheet should run one quiet check as it opens: only for a paused or ended phone, only once the last
    /// check is a day old, and only with the current link consent. A pause with no date yet (a 403 at upload) checks at
    /// the next opening: Share link is disabled while paused, so no tap would ever fill the date in.
    public func needsQuietCheck(now: Date = Date(), hasConsent: Bool) -> Bool {
        guard hasConsent, current(now: now) != .open, let record else { return false }
        if current(now: now) == .paused(nil) { return true }
        return now.timeIntervalSince(record.checkedAt) >= Self.quietCheckEvery
    }

    /// Forget the standing (tests and the Debug seed).
    public func clear() { write(nil) }
}

/// Which pinned bar Share Margins draws (#1728 Design, "What decides the state").
public enum ShareLinkBarState: Equatable, Sendable {
    /// Links aren't offered (a build without them, the server's switch off, or an update needed): the bar as it was.
    case today
    /// Links work. `notice` is a takedown line waiting to be drawn above Share link.
    case links(notice: Bool)
    case paused(Date?)
    case ended

    public static func resolve(
        standing: ShareLinkLinkStanding, afterwards: ShareLinkButtonAfterFallback, isLinkOffered: Bool, noticePending: Bool
    ) -> ShareLinkBarState {
        guard isLinkOffered, afterwards != .hidden else { return .today }
        switch standing {
        case .ended: return .ended
        case .paused(let until): return .paused(until)
        case .open: return .links(notice: noticePending)
        }
    }

    /// Whether the bar leads with Send as a file and dims Share link.
    public var linksStopped: Bool {
        switch self {
        case .paused, .ended: true
        case .today, .links: false
        }
    }
}

/// The words for a paused or ended sender, in the phone's locale and time zone. One reason for every report category.
public enum ShareLinkStandingWords {
    public static let reason = "Links you shared were reported."
    public static let ended = "Links are off on this iPhone"
    public static let pausedNoDate = "Links are paused"
    public static let endedHint = "Off on this iPhone"

    /// Line 1 of the row: "Links paused until Tue 9 Dec" (en_GB), the time on the pause's last day, or no date at all.
    public static func title(
        _ standing: ShareLinkLinkStanding, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String? {
        switch standing {
        case .open: return nil
        case .ended: return ended
        case .paused(nil): return pausedNoDate
        case .paused(let until?): return "Links paused until \(shortDate(until, now: now, locale: locale, timeZone: timeZone))"
        }
    }

    /// The row as VoiceOver reads it, with the weekday and month in full.
    public static func accessibilityLabel(
        _ standing: ShareLinkLinkStanding, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String? {
        switch standing {
        case .open: return nil
        case .ended, .paused(nil): return "\(title(standing, now: now, locale: locale, timeZone: timeZone)!). \(reason)"
        case .paused(let until?):
            return "Links paused until \(wideDate(until, now: now, locale: locale, timeZone: timeZone)). \(reason)"
        }
    }

    /// The dimmed Share link's VoiceOver hint.
    public static func shareLinkHint(
        _ standing: ShareLinkLinkStanding, now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String? {
        switch standing {
        case .open: return nil
        case .ended: return endedHint
        case .paused(nil): return "Paused"
        case .paused(let until?): return "Paused until \(wideDate(until, now: now, locale: locale, timeZone: timeZone))"
        }
    }

    /// The calendar tile: the month in capitals over the day of the month.
    public static func tile(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> (month: String, day: String) {
        let month = date.formatted(style(locale, timeZone).month(.abbreviated))
        let day = date.formatted(style(locale, timeZone).day())
        return (month.uppercased(with: locale).trimmingCharacters(in: .punctuationCharacters), day)
    }

    static func shortDate(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        if sameDay(date, now, timeZone) { return date.formatted(timeStyle(locale, timeZone)) }
        return date.formatted(style(locale, timeZone).weekday(.abbreviated).day().month(.abbreviated))
    }

    static func wideDate(_ date: Date, now: Date, locale: Locale, timeZone: TimeZone) -> String {
        if sameDay(date, now, timeZone) { return date.formatted(timeStyle(locale, timeZone)) }
        return date.formatted(style(locale, timeZone).weekday(.wide).day().month(.wide))
    }

    private static func style(_ locale: Locale, _ timeZone: TimeZone) -> Date.FormatStyle {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone)
    }

    private static func timeStyle(_ locale: Locale, _ timeZone: TimeZone) -> Date.FormatStyle {
        style(locale, timeZone).hour().minute()
    }

    private static func sameDay(_ a: Date, _ b: Date, _ timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.isDate(a, inSameDayAs: b)
    }
}
