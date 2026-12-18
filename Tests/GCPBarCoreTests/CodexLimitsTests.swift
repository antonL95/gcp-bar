import Foundation
import XCTest
@testable import GCPBarCore

final class CodexLimitsTests: XCTestCase {
    private func read(_ result: String) throws -> SubscriptionUsage {
        try CodexLimits.parse(Data("{\"id\":2,\"result\":\(result)}".utf8), now: .distantPast)
    }

    func testWeeklyPrimary() throws {
        let s = try read(#"{"rateLimits":{"primary":{"usedPercent":90,"windowDurationMins":300}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":0,"windowDurationMins":10080,"resetsAt":1798186965},"secondary":null}}}"#)
        XCTAssertEqual(s.windows.count, 1)
        XCTAssertEqual(s.weeklyRemaining, 100)
        XCTAssertEqual(s.windows.first?.reset, .date(Date(timeIntervalSince1970: 1798186965)))
    }

    func testBothAndCredits() throws {
        let s = try read(#"{"rateLimits":{"primary":{"usedPercent":20,"windowDurationMins":300},"secondary":{"usedPercent":35,"windowDurationMins":10080},"credits":{"hasCredits":true,"unlimited":false,"balance":"12.50"}}}"#)
        XCTAssertEqual(s.windows.map(\.label), ["5-hour limit", "Weekly limit"])
        XCTAssertEqual(s.windows.map(\.remaining), [80, 65])
        XCTAssertEqual(s.weeklyRemaining, 65)
        XCTAssertNil(s.windows[0].reset)
        XCTAssertEqual(s.credits?.balance, "12.50")
        XCTAssertEqual(s.credits?.unlimited, false)
    }

    func testUnknownAndInvalid() throws {
        let s = try read(#"{"rateLimits":{"primary":{"usedPercent":120,"windowDurationMins":90},"secondary":{"usedPercent":5},"credits":{"hasCredits":true,"unlimited":true,"balance":null}}}"#)
        XCTAssertEqual(s.windows.map(\.label), ["90 min limit", "Limit"])
        XCTAssertEqual(s.windows.first?.remaining, 0)
        XCTAssertNil(s.weeklyRemaining)
        XCTAssertEqual(s.credits?.unlimited, true)
        XCTAssertThrowsError(try read(#"{"rateLimits":{}}"#))
        XCTAssertThrowsError(try read(#"{"rateLimits":{"primary":{"windowDurationMins":300}}}"#))
        XCTAssertThrowsError(try CodexLimits.parse(Data(#"{"id":2,"error":{"code":-32600,"message":"login"}}"#.utf8), now: .now))
    }
}
