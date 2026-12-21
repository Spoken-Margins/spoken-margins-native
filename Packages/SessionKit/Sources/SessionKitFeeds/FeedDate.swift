import Foundation

/// Reads the publish dates feeds write (#6441). Feeds use two families, each with many variants seen live:
/// - ISO 8601 / RFC 3339 (Atom, JSON Feed, `atom:updated`, `dc:date`): fractional seconds of any length (Blogger writes
///   milliseconds), `Z` or an offset with or without a colon, no zone, no seconds, a space for `T`, or a bare date.
/// - RFC 822 (RSS `pubDate`): with or without the weekday, with or without seconds, a two-digit year, full month or
///   day names, and a zone written as an offset, `GMT`, `UT`, `Z`, a US zone name, or not at all.
/// A missing zone is read as UTC, and an unknown zone name as UTC too: a date a few hours off sorts the item right,
/// where no date sinks it below every dated item. The weekday is ignored, since feeds often get it wrong.
enum FeedDate {
    static func parse(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 64 else { return nil }
        return iso8601(value) ?? rfc822(value)
    }

    private static let isoPattern = try! NSRegularExpression(
        pattern: #"^(\d{4})-(\d{2})-(\d{2})(?:[Tt ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,9}))?)?)?\s*([Zz]|[+-]\d{2}:?\d{2})?$"#
    )

    private static let rfcPattern = try! NSRegularExpression(
        pattern: #"^(?:[A-Za-z]+,?\s*)?(\d{1,2})\s+([A-Za-z]+)\s+(\d{2}|\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([A-Za-z]+|[+-]\d{4})?$"#
    )

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// RFC 822 zone names, in hours from UTC.
    private static let zoneNames: [String: Int] = [
        "ut": 0, "utc": 0, "gmt": 0, "z": 0,
        "est": -5, "edt": -4, "cst": -6, "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7,
    ]

    private static func iso8601(_ value: String) -> Date? {
        guard let groups = match(isoPattern, value) else { return nil }
        let fraction = groups[7].map { Double("0.\($0)") ?? 0 } ?? 0
        return date(year: groups[1], month: groups[2], day: groups[3], hour: groups[4] ?? "0", minute: groups[5] ?? "0",
                    second: groups[6] ?? "0", offsetSeconds: groups[8].flatMap(offsetSeconds) ?? 0)
            .map { $0 + fraction }
    }

    private static func rfc822(_ value: String) -> Date? {
        guard let groups = match(rfcPattern, value), let monthName = groups[2]?.lowercased(),
              let month = months.firstIndex(where: { monthName == $0 || (monthName.count > 3 && monthName.hasPrefix($0)) })
        else { return nil }
        guard var year = groups[3].flatMap({ Int($0) }) else { return nil }
        if groups[3]?.count == 2 { year += year < 50 ? 2000 : 1900 } // RFC 2822 section 4.3
        var offset = 0
        if let zone = groups[7] {
            if zone.hasPrefix("+") || zone.hasPrefix("-") {
                guard let seconds = offsetSeconds(zone) else { return nil }
                offset = seconds
            } else {
                offset = (zoneNames[zone.lowercased()] ?? 0) * 3_600
            }
        }
        return date(year: String(year), month: String(month + 1), day: groups[1], hour: groups[4], minute: groups[5],
                    second: groups[6] ?? "0", offsetSeconds: offset)
    }

    /// `+05:30`, `-0700` or `Z`, in seconds east of UTC.
    private static func offsetSeconds(_ zone: String) -> Int? {
        if zone.lowercased() == "z" { return 0 }
        let digits = zone.dropFirst().filter(\.isNumber)
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)),
              hours < 24, minutes < 60 else { return nil }
        let seconds = hours * 3_600 + minutes * 60
        return zone.hasPrefix("-") ? -seconds : seconds
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func date(year: String?, month: String?, day: String?, hour: String?, minute: String?, second: String?,
                             offsetSeconds: Int) -> Date? {
        guard let year = year.flatMap({ Int($0) }), let month = month.flatMap({ Int($0) }), let day = day.flatMap({ Int($0) }),
              let hour = hour.flatMap({ Int($0) }), let minute = minute.flatMap({ Int($0) }),
              let second = second.flatMap({ Int($0) }),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: min(second, 59))
        // Calendar rolls 31 February into March; a day the month doesn't have is no date.
        guard components.isValidDate(in: utc), let date = utc.date(from: components) else { return nil }
        return date - TimeInterval(offsetSeconds)
    }

    private static func match(_ pattern: NSRegularExpression, _ value: String) -> [String?]? {
        let range = NSRange(value.startIndex..., in: value)
        guard let result = pattern.firstMatch(in: value, range: range) else { return nil }
        return (0..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: value).map { String(value[$0]) }
        }
    }
}
