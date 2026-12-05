import Foundation
@testable import MoneyUpCore
import XCTest

/// `occurs(on:calendar:)` answers "does this series fall on the civil day the
/// caller is showing?". Recurrence arithmetic runs in the series' stored zone;
/// day membership runs in the supplied calendar. Every calendar, zone and
/// instant here is fixed, so the answers never depend on the runner's clock,
/// zone or locale. Fictional data only.
final class ScheduleOccursOnTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    private func date(
        _ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0
    ) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )))
    }

    private func series(
        from anchor: Date, _ frequency: RecurrenceFrequency, zone: String
    ) throws -> ScheduledTransaction {
        try ScheduledTransaction(
            kind: .expense, name: "Rent",
            amount: try Money(25, currency: CurrencyCode("SGD")),
            accountID: UUID(), categoryAccountID: UUID(),
            nextOccurrence: anchor, frequency: frequency,
            recurrenceTimeZoneIdentifier: zone
        )
    }

    /// Asserts which of `days` (y, m, d in `viewer`'s zone, checked at noon)
    /// the series falls on.
    private func assertDays(
        _ schedule: ScheduledTransaction, in viewer: Calendar,
        _ days: [(Int, Int, Int, Bool)], _ label: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for (year, month, day, expected) in days {
            let noon = try date(viewer, year, month, day, 12)
            XCTAssertEqual(
                schedule.occurs(on: noon, calendar: viewer), expected,
                "\(label): \(viewer.timeZone.identifier) \(year)-\(month)-\(day)",
                file: file, line: line
            )
        }
    }

    // MARK: - Anchored in one zone, shown in another

    /// Mondays 00:30 in Singapore are still Sunday in New York and London,
    /// and already Monday in Auckland.
    func testWeeklySingaporeSeriesFallsOnEachViewersOwnCivilDay() throws {
        let singapore = try calendar("Asia/Singapore")
        let schedule = try series(from: try date(singapore, 2026, 1, 5, 0, 30), .weekly, zone: "Asia/Singapore")
        try assertDays(schedule, in: singapore, [
            (2026, 1, 4, false), (2026, 1, 5, true), (2026, 1, 6, false), (2026, 1, 12, true)
        ], "home zone")
        for zone in ["America/New_York", "Europe/London"] {
            try assertDays(schedule, in: try calendar(zone), [
                (2026, 1, 3, false), (2026, 1, 4, true), (2026, 1, 5, false),
                (2026, 1, 11, true), (2026, 1, 12, false)
            ], "behind Singapore")
        }
        try assertDays(schedule, in: try calendar("Pacific/Auckland"), [
            (2026, 1, 4, false), (2026, 1, 5, true), (2026, 1, 11, false), (2026, 1, 12, true)
        ], "ahead of Singapore")
    }

    /// A New York month-end series at 20:00 lands on the 1st in Auckland,
    /// including the clamped 28 February.
    func testNewYorkMonthEndSeriesLandsOnTheFirstInAuckland() throws {
        let newYork = try calendar("America/New_York")
        let schedule = try series(from: try date(newYork, 2026, 1, 31, 20), .monthly, zone: "America/New_York")
        try assertDays(schedule, in: newYork, [
            (2026, 1, 31, true), (2026, 2, 27, false), (2026, 2, 28, true),
            (2026, 3, 1, false), (2026, 3, 28, false), (2026, 3, 31, true), (2026, 4, 30, true)
        ], "home zone")
        try assertDays(schedule, in: try calendar("Pacific/Auckland"), [
            (2026, 1, 31, false), (2026, 2, 1, true), (2026, 2, 28, false),
            (2026, 3, 1, true), (2026, 3, 31, false), (2026, 4, 1, true)
        ], "a day ahead")
    }

    // MARK: - Midnight boundaries

    func testMidnightAnchorBelongsToItsOwnDayAndNotTheDayBefore() throws {
        let singapore = try calendar("Asia/Singapore")
        let schedule = try series(from: try date(singapore, 2026, 6, 1), .weekly, zone: "Asia/Singapore")
        XCTAssertTrue(schedule.occurs(on: try date(singapore, 2026, 6, 1), calendar: singapore))
        XCTAssertFalse(schedule.occurs(on: try date(singapore, 2026, 6, 7, 23, 59, 59), calendar: singapore))
        XCTAssertTrue(schedule.occurs(on: try date(singapore, 2026, 6, 8), calendar: singapore))
        XCTAssertTrue(schedule.occurs(on: try date(singapore, 2026, 6, 8, 23, 59, 59), calendar: singapore))
        XCTAssertFalse(schedule.occurs(on: try date(singapore, 2026, 6, 9), calendar: singapore))
        // 00:00 SGT is 17:00 the day before in London (BST) and 12:00 in New York (EDT).
        for zone in ["Europe/London", "America/New_York"] {
            try assertDays(schedule, in: try calendar(zone), [
                (2026, 6, 7, true), (2026, 6, 8, false)
            ], "midnight SGT")
        }
    }

    func testLastSecondOfTheDayAnchorStaysOnThatDay() throws {
        let singapore = try calendar("Asia/Singapore")
        let schedule = try series(from: try date(singapore, 2026, 6, 1, 23, 59, 59), .weekly, zone: "Asia/Singapore")
        XCTAssertTrue(schedule.occurs(on: try date(singapore, 2026, 6, 8), calendar: singapore))
        XCTAssertFalse(schedule.occurs(on: try date(singapore, 2026, 6, 9), calendar: singapore))
        try assertDays(schedule, in: try calendar("America/New_York"), [
            (2026, 6, 8, true), (2026, 6, 9, false)
        ], "23:59:59 SGT")
        try assertDays(schedule, in: try calendar("Pacific/Auckland"), [
            (2026, 6, 8, false), (2026, 6, 9, true)
        ], "23:59:59 SGT")
    }

    // MARK: - Daylight saving in the series zone

    /// 02:30 does not exist on 8 March 2026 in New York; the occurrence still
    /// falls on that 23-hour day and the series keeps its weekly rhythm.
    func testSpringForwardGapStillOccursOnTheShortDay() throws {
        let newYork = try calendar("America/New_York")
        let schedule = try series(from: try date(newYork, 2026, 3, 1, 2, 30), .weekly, zone: "America/New_York")
        try assertDays(schedule, in: newYork, [
            (2026, 3, 7, false), (2026, 3, 8, true), (2026, 3, 9, false), (2026, 3, 15, true)
        ], "spring forward")
        XCTAssertTrue(schedule.occurs(on: try date(newYork, 2026, 3, 8), calendar: newYork))
        XCTAssertTrue(schedule.occurs(on: try date(newYork, 2026, 3, 8, 23, 59, 59), calendar: newYork))
        let london = try calendar("Europe/London")
        let british = try series(from: try date(london, 2026, 3, 22, 1, 30), .weekly, zone: "Europe/London")
        try assertDays(british, in: london, [(2026, 3, 28, false), (2026, 3, 29, true), (2026, 3, 30, false)], "BST starts")
        try assertDays(british, in: try calendar("Pacific/Auckland"), [(2026, 3, 29, true), (2026, 3, 30, false)], "BST starts")
        let auckland = try calendar("Pacific/Auckland")
        let kiwi = try series(from: try date(auckland, 2026, 9, 20, 2, 30), .weekly, zone: "Pacific/Auckland")
        try assertDays(kiwi, in: auckland, [(2026, 9, 26, false), (2026, 9, 27, true), (2026, 9, 28, false)], "NZDT starts")
    }

    /// 01:30 happens twice on 1 November 2026 in New York; the 25-hour day
    /// holds exactly one occurrence, from its first second to its last.
    func testFallBackRepeatedHourOccursOnceOnTheLongDay() throws {
        let newYork = try calendar("America/New_York")
        let schedule = try series(from: try date(newYork, 2026, 10, 25, 1, 30), .weekly, zone: "America/New_York")
        try assertDays(schedule, in: newYork, [
            (2026, 10, 31, false), (2026, 11, 1, true), (2026, 11, 2, false), (2026, 11, 8, true)
        ], "fall back")
        XCTAssertTrue(schedule.occurs(on: try date(newYork, 2026, 11, 1), calendar: newYork))
        XCTAssertTrue(schedule.occurs(on: try date(newYork, 2026, 11, 1, 23, 59, 59), calendar: newYork))
        try assertDays(schedule, in: try calendar("Europe/London"), [(2026, 11, 1, true), (2026, 11, 2, false)], "fall back")
        let auckland = try calendar("Pacific/Auckland")
        let kiwi = try series(from: try date(auckland, 2026, 3, 29, 2, 30), .weekly, zone: "Pacific/Auckland")
        try assertDays(kiwi, in: auckland, [(2026, 4, 4, false), (2026, 4, 5, true), (2026, 4, 6, false)], "NZDT ends")
    }

    // MARK: - Daylight saving in the viewer's zone

    /// Sundays 12:30 in Singapore are 23:30 Saturday in New York under EST
    /// and 00:30 Sunday under EDT, so the New York day moves with its clock.
    func testViewerDaylightSavingMovesTheCivilDayOfAFixedZoneSeries() throws {
        let singapore = try calendar("Asia/Singapore")
        let newYork = try calendar("America/New_York")
        let spring = try series(from: try date(singapore, 2026, 3, 1, 12, 30), .weekly, zone: "Asia/Singapore")
        try assertDays(spring, in: newYork, [
            (2026, 2, 28, true), (2026, 3, 1, false), (2026, 3, 7, true), (2026, 3, 8, false),
            (2026, 3, 14, false), (2026, 3, 15, true)
        ], "EST to EDT")
        let autumn = try series(from: try date(singapore, 2026, 10, 25, 12, 30), .weekly, zone: "Asia/Singapore")
        try assertDays(autumn, in: newYork, [
            (2026, 10, 24, false), (2026, 10, 25, true), (2026, 10, 31, false), (2026, 11, 1, true),
            (2026, 11, 7, true), (2026, 11, 8, false)
        ], "EDT to EST")
        try assertDays(autumn, in: singapore, [(2026, 11, 7, false), (2026, 11, 8, true)], "home zone")
    }

    // MARK: - Month end and leap day

    /// The 31st clamps to the last day of shorter months and never drifts.
    func testMonthlyOnThe31stClampsWithoutDrift() throws {
        let singapore = try calendar("Asia/Singapore")
        let schedule = try series(from: try date(singapore, 2026, 1, 31, 9), .monthly, zone: "Asia/Singapore")
        try assertDays(schedule, in: singapore, [
            (2026, 2, 27, false), (2026, 2, 28, true), (2026, 3, 1, false), (2026, 3, 28, false),
            (2026, 3, 31, true), (2026, 4, 29, false), (2026, 4, 30, true), (2026, 5, 31, true)
        ], "month end")
        // 09:00 SGT is 01:00 UTC: the previous evening in New York.
        try assertDays(schedule, in: try calendar("America/New_York"), [
            (2026, 2, 27, true), (2026, 2, 28, false), (2026, 3, 30, true), (2026, 3, 31, false)
        ], "month end")
        try assertDays(schedule, in: try calendar("Europe/London"), [(2026, 2, 28, true), (2026, 3, 31, true)], "month end")
        let leap = try series(from: try date(singapore, 2028, 1, 31, 9), .monthly, zone: "Asia/Singapore")
        try assertDays(leap, in: singapore, [(2028, 2, 28, false), (2028, 2, 29, true), (2028, 3, 1, false)], "leap year")
    }

    /// A yearly 29 February falls on 28 February in common years and returns
    /// to the 29th in the next leap year.
    func testYearlyLeapDayClampsInCommonYears() throws {
        let singapore = try calendar("Asia/Singapore")
        let schedule = try series(from: try date(singapore, 2024, 2, 29, 8), .yearly, zone: "Asia/Singapore")
        try assertDays(schedule, in: singapore, [
            (2024, 2, 29, true), (2025, 2, 28, true), (2025, 3, 1, false), (2026, 2, 28, true),
            (2027, 2, 28, true), (2028, 2, 28, false), (2028, 2, 29, true), (2028, 3, 1, false)
        ], "leap day")
        // 08:00 SGT is 00:00 UTC: 19:00 the day before in New York.
        try assertDays(schedule, in: try calendar("America/New_York"), [
            (2025, 2, 27, true), (2025, 2, 28, false), (2028, 2, 28, true), (2028, 2, 29, false)
        ], "leap day")
    }

    // MARK: - Outside the series

    func testDaysBeforeTheAnchorAndPausedSeriesNeverOccur() throws {
        let singapore = try calendar("Asia/Singapore")
        let anchor = try date(singapore, 2026, 1, 5, 9)
        let schedule = try series(from: anchor, .weekly, zone: "Asia/Singapore")
        try assertDays(schedule, in: singapore, [(2025, 12, 29, false), (2026, 1, 4, false)], "before anchor")
        let paused = try ScheduledTransaction(
            kind: .expense, name: "Rent", amount: try Money(25, currency: CurrencyCode("SGD")),
            accountID: UUID(), categoryAccountID: UUID(), nextOccurrence: anchor,
            frequency: .weekly, isActive: false, recurrenceTimeZoneIdentifier: "Asia/Singapore"
        )
        XCTAssertFalse(paused.occurs(on: anchor, calendar: singapore))
    }
}
