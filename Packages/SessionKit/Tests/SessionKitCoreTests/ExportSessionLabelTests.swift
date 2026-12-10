import Foundation
import XCTest
import SessionKit

/// #5605: the Export screen's Session menu shows a short label ("Today 15:05 · 3 Margins"); its rows keep the full text.
final class ExportSessionLabelTests: XCTestCase {
    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    /// Newer ICU puts a narrow no-break space before AM/PM; the label only needs to read the same.
    private func label(_ date: Date?, _ count: Int, _ locale: String) -> String {
        ExportSessionLabel.short(
            date: date, marginCount: count, now: self.date(2026, 12, 10, 18, 0),
            calendar: calendar(), locale: Locale(identifier: locale)
        )
        .replacingOccurrences(of: "\u{202F}", with: " ")
        .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testDays() {
        XCTAssertEqual(label(date(2026, 12, 10, 15, 5), 3, "en_GB"), "Today 15:05 · 3 Margins")
        XCTAssertEqual(label(date(2026, 12, 9, 18, 22), 1, "en_GB"), "Yesterday 18:22 · 1 Margin")
        XCTAssertEqual(label(date(2026, 11, 28, 7, 40), 0, "en_US"), "Nov 28 7:40 AM · No Margins")
        XCTAssertEqual(label(date(2025, 11, 28, 7, 40), 7, "en_US"), "Nov 28, 2025 7:40 AM · 7 Margins")
    }

    func testTheTimeFollowsThePhonesClock() {
        XCTAssertEqual(label(date(2026, 12, 10, 15, 5), 3, "en_US"), "Today 3:05 PM · 3 Margins")
        XCTAssertEqual(label(date(2026, 12, 10, 15, 5), 3, "en_GB"), "Today 15:05 · 3 Margins")
    }

    func testCountsAndAMissingDate() {
        XCTAssertTrue(label(date(2026, 12, 10, 9, 0), 0, "en_GB").hasSuffix(" · No Margins"))
        XCTAssertTrue(label(date(2026, 12, 10, 9, 0), 1, "en_GB").hasSuffix(" · 1 Margin"))
        XCTAssertTrue(label(date(2026, 12, 10, 9, 0), 7, "en_GB").hasSuffix(" · 7 Margins"))
        XCTAssertEqual(label(nil, 2, "en_GB"), "Older session · 2 Margins")
    }
}
