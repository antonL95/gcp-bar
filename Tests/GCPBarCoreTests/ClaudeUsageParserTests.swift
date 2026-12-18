import Foundation
import XCTest
@testable import GCPBarCore

final class ClaudeUsageParserTests: XCTestCase {
    private func parse(_ body: String, turns: Int = 0, command: String = "usage") throws -> SubscriptionUsage {
        let data = try JSONSerialization.data(withJSONObject: ["local_command": command, "num_turns": turns, "result": body])
        return try ClaudeUsageParser.parse(data, now: .distantPast)
    }

    func testReportedLines() throws {
        let result = try parse("""
        Current session: 31% used · resets Aug 25, 2:29pm (America/Los_Angeles)
        Current week (all models): 4% used · day 1 of 7 · resets Dec 25 at 3am (Europe/Prague)
        Current week (Fable): 3% used · resets Dec 25 at 3am (Europe/Prague)
        Insights: 12% used
        """)
        XCTAssertEqual(result.windows.map(\.remaining), [69, 96, 97])
        XCTAssertEqual(result.windows[0].reset, .text("resets Aug 25, 2:29pm (America/Los_Angeles)"))
        XCTAssertEqual(result.windows[1].reset, .text("resets Dec 25 at 3am (Europe/Prague)"))
        XCTAssertEqual(result.weeklyRemaining, 96)
    }

    func testNoSession() throws {
        let result = try parse("Current week (Future Model 4.7 only): 110% used\nCurrent week (all models): 4% used")
        XCTAssertEqual(result.windows.map(\.label), ["Current week (Future Model 4.7 only)", "Current week (all models)"])
        XCTAssertNil(result.windows[0].reset)
        XCTAssertEqual(result.windows[0].remaining, 0)
        XCTAssertEqual(result.weeklyRemaining, 96)
        XCTAssertNil(try parse("Current week (Fable): 3% used").weeklyRemaining)
    }

    func testRejectsUntrustedOrEmptyOutput() {
        let row = "Current session: 31% used"
        XCTAssertThrowsError(try parse("Insights: 31% used\nCurrent session: unknown"))
        XCTAssertThrowsError(try parse(row, turns: 1))
        XCTAssertThrowsError(try parse(row, command: "other"))
        XCTAssertThrowsError(try ClaudeUsageParser.parse(Data("{".utf8), now: .now))
    }
}
