import Foundation

/// Short titles for the files Google Meet names (#2998).
///
/// Google names Meet's files like `Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini`. As a Library row that is mostly
/// noise, so it becomes "Budget sync notes · 3 Dec". The date stays because weekly meetings share a name; "Transcript"
/// stays out because the row already says so.
///
/// | Google's file name | Short title |
/// |---|---|
/// | `<meeting> - <date> <time> <zone> - Notes by Gemini` | "<meeting> notes · <d MMM>" |
/// | `<meeting> - <date> <time> <zone> - Transcript` | "<meeting> · <d MMM>" |
/// | `Meeting started <date> <time> <zone> - Notes by Gemini` | "Meeting notes · <d MMM>" |
///
/// The formats come from general knowledge, not a checked Google export, so the rule fails safe: any other name is left
/// exactly as it is (`shortTitle` answers nil). The date's parts may be split by `/`, `_`, `-` or `.`, since a file name
/// can't hold a slash and Google likely swaps it. Foundation-only: the share extension compiles this file by path.
public enum MeetingDocTitle {
    private static let date = #"(\d{4})[/_.\-](\d{1,2})[/_.\-](\d{1,2})"#
    private static let time = #"\d{1,2}[:_.]\d{2}(?:[:_.]\d{2})?(?:\s?[AaPp][Mm])?"#
    private static let zone = #"[A-Za-z]{1,5}(?:[+\-\x{2212}]\d{1,2}(?:[:_.]?\d{2})?)?"#
    private static let started = try! NSRegularExpression(
        pattern: #"^Meeting started \#(date) \#(time) \#(zone) - Notes by Gemini$"#, options: [.caseInsensitive])
    private static let named = try! NSRegularExpression(
        pattern: #"^(.+?\S) - \#(date) \#(time) \#(zone) - (Notes by Gemini|Transcript)$"#, options: [.caseInsensitive])

    /// The short title for a Meet file name (with or without its extension), or nil when the name isn't one of Google's.
    public static func shortTitle(
        forFileName fileName: String,
        locale: Locale = .current
    ) -> String? {
        let base = nameWithoutExtension(fileName.trimmingCharacters(in: .whitespacesAndNewlines))
        let range = NSRange(base.startIndex..., in: base)
        if let match = started.firstMatch(in: base, range: range) {
            guard let day = dayText(match, in: base, first: 1, locale: locale) else { return nil }
            return "Meeting notes \u{00B7} \(day)"
        }
        if let match = named.firstMatch(in: base, range: range),
           let meetingRange = Range(match.range(at: 1), in: base),
           let kindRange = Range(match.range(at: 5), in: base) {
            let meeting = base[meetingRange].trimmingCharacters(in: .whitespaces)
            guard !meeting.isEmpty, let day = dayText(match, in: base, first: 2, locale: locale) else { return nil }
            let isNotes = base[kindRange].lowercased().hasPrefix("notes")
            return isNotes ? "\(meeting) notes \u{00B7} \(day)" : "\(meeting) \u{00B7} \(day)"
        }
        return nil
    }

    /// The short title when the name is one of Google's, else the name unchanged.
    public static func title(forFileName fileName: String, locale: Locale = .current) -> String {
        shortTitle(forFileName: fileName, locale: locale) ?? fileName
    }

    private static func nameWithoutExtension(_ name: String) -> String {
        let known: Set<String> = ["docx", "pdf", "txt", "vtt", "srt", "doc", "rtf", "md"]
        let ext = (name as NSString).pathExtension.lowercased()
        guard known.contains(ext) else { return name }
        return (name as NSString).deletingPathExtension
    }

    private static func dayText(_ match: NSTextCheckingResult, in text: String, first: Int, locale: Locale) -> String? {
        func number(_ index: Int) -> Int? {
            Range(match.range(at: index), in: text).flatMap { Int(text[$0]) }
        }
        guard let year = number(first), let month = number(first + 1), let day = number(first + 2),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(identifier: "UTC")!
        calendar.timeZone = utc
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              calendar.component(.day, from: date) == day else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = utc
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter.string(from: date)
    }
}
