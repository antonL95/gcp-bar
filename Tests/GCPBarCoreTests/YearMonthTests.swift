import XCTest
@testable import GCPBarCore

final class YearMonthTests: XCTestCase {
    func testParsingAndFormatting() throws {
        let ym = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        XCTAssertEqual(ym.year, 2026)
        XCTAssertEqual(ym.month, 11)
        XCTAssertEqual(ym.isoString, "2026-11")
        XCTAssertEqual(ym.invoiceMonth, "202611")
        XCTAssertNil(YearMonth(isoString: "2026-13"))
        XCTAssertNil(YearMonth(isoString: "invalid"))
    }

    func testPreviousAndNextAcrossYearBoundaries() throws {
        let jan = try XCTUnwrap(YearMonth(isoString: "2026-01"))
        XCTAssertEqual(jan.previous().isoString, "2025-12")
        let dec = try XCTUnwrap(YearMonth(isoString: "2026-12"))
        XCTAssertEqual(dec.next().isoString, "2027-01")
    }

    func testUTCBounds() throws {
        let nov = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day, .hour], from: nov.startDateUTC),
            DateComponents(year: 2026, month: 11, day: 1, hour: 0)
        )
        XCTAssertEqual(
            calendar.dateComponents([.year, .month, .day, .hour], from: nov.endDateUTC),
            DateComponents(year: 2026, month: 12, day: 1, hour: 0)
        )
    }
}
