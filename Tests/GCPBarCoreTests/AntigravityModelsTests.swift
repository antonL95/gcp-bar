import XCTest
@testable import GCPBarCore

final class AntigravityModelsTests: XCTestCase {
    private func makeDate(_ iso: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return try XCTUnwrap(formatter.date(from: iso))
    }

    func testGeminiSelectionUsesGeminiFiveHourAndWeeklyRemaining() throws {
        let snapshot = AntigravityUsageSnapshot(
            description: "Quota summary",
            groups: [
                AntigravityQuotaGroup(
                    name: "Gemini Models",
                    description: "Gemini 4 Neon",
                    buckets: [
                        AntigravityQuotaBucket(
                            id: "gemini-weekly",
                            name: "Weekly Limit Remaining",
                            description: "",
                            window: .weekly,
                            remainingFraction: 0.68475,
                            resetTime: try makeDate("2026-12-12T21:51:18Z"),
                            isDisabled: false
                        ),
                        AntigravityQuotaBucket(
                            id: "gemini-5h",
                            name: "Five Hour Limit Remaining",
                            description: "",
                            window: .fiveHour,
                            remainingFraction: 0.79426,
                            resetTime: try makeDate("2026-12-06T12:51:18Z"),
                            isDisabled: false
                        )
                    ]
                ),
                AntigravityQuotaGroup(
                    name: "Claude and GPT models",
                    description: "Claude Opus",
                    buckets: [
                        AntigravityQuotaBucket(
                            id: "3p-weekly",
                            name: "Weekly Limit Remaining",
                            description: "",
                            window: .weekly,
                            remainingFraction: 0.0,
                            resetTime: try makeDate("2026-12-12T20:31:56Z"),
                            isDisabled: false
                        ),
                        AntigravityQuotaBucket(
                            id: "3p-5h",
                            name: "Five Hour Limit Remaining",
                            description: "",
                            window: .fiveHour,
                            remainingFraction: 0.0,
                            resetTime: nil,
                            isDisabled: true
                        )
                    ]
                )
            ],
            fetchedAt: try makeDate("2026-12-06T11:20:00Z")
        )

        XCTAssertEqual(snapshot.geminiGroup?.fiveHourBucket?.remainingPercent, 79)
        XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 68)
    }

    func testGeminiSelectionOmitsDisabledFiveHourBucket() throws {
        let snapshot = AntigravityUsageSnapshot(
            description: "",
            groups: [
                AntigravityQuotaGroup(
                    name: "Gemini Models",
                    description: "",
                    buckets: [
                        AntigravityQuotaBucket(
                            id: "gemini-weekly",
                            name: "Weekly Limit Remaining",
                            description: "",
                            window: .weekly,
                            remainingFraction: 0.0,
                            resetTime: try makeDate("2026-12-12T21:51:18Z"),
                            isDisabled: false
                        ),
                        AntigravityQuotaBucket(
                            id: "gemini-5h",
                            name: "Five Hour Limit Remaining",
                            description: "",
                            window: .fiveHour,
                            remainingFraction: 0.0,
                            resetTime: nil,
                            isDisabled: true
                        )
                    ]
                )
            ],
            fetchedAt: try makeDate("2026-12-06T11:20:00Z")
        )

        XCTAssertEqual(snapshot.geminiGroup?.fiveHourBucket?.isDisabled, true)
        XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 0)
    }

    func testRemainingPercentClampsOutOfRangeValues() {
        let negative = AntigravityQuotaBucket(
            id: "a",
            name: "A",
            description: "",
            window: .fiveHour,
            remainingFraction: -0.2,
            resetTime: nil,
            isDisabled: false
        )
        let overflow = AntigravityQuotaBucket(
            id: "b",
            name: "B",
            description: "",
            window: .weekly,
            remainingFraction: 1.4,
            resetTime: nil,
            isDisabled: false
        )

        XCTAssertEqual(negative.remainingPercent, 0)
        XCTAssertEqual(overflow.remainingPercent, 100)
    }

    func testResetFormatterFormatsMinutesHoursDaysAndPast() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try makeDate("2026-12-06T12:20:00Z")

        let in45m = try makeDate("2026-12-06T13:05:00Z")
        XCTAssertEqual(
            AntigravityResetFormatter.format(resetTime: in45m, now: now, timeZone: utc),
            "resets in 45m (13:05)"
        )

        let in1h31m = try makeDate("2026-12-06T13:51:00Z")
        XCTAssertEqual(
            AntigravityResetFormatter.format(resetTime: in1h31m, now: now, timeZone: utc),
            "resets in 1h 31m (13:51)"
        )

        let in6d10h = try makeDate("2026-12-12T22:20:00Z")
        XCTAssertEqual(
            AntigravityResetFormatter.format(resetTime: in6d10h, now: now, timeZone: utc),
            "resets in 6d 10h (Dec 12, 22:20)"
        )

        let past = try makeDate("2026-12-06T12:19:00Z")
        XCTAssertEqual(
            AntigravityResetFormatter.format(resetTime: past, now: now, timeZone: utc),
            "resets soon"
        )
    }
}
