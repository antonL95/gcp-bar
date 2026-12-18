import Foundation
import XCTest
@testable import GCPBarCore

final class SubscriptionUsageTests: XCTestCase {
    func testWindowAndLookup() {
        let model = UsageWindow("Current week (A)", used: 101)
        let weekly = UsageWindow("Weekly limit", used: -1, weekly: true)
        XCTAssertEqual(model.remaining, 0)
        XCTAssertEqual(SubscriptionUsage([model], at: .distantPast).weeklyRemaining, nil)
        XCTAssertEqual(SubscriptionUsage([model, weekly], at: .distantPast).weeklyRemaining, 100)
        XCTAssertEqual(UsagePath.resolve("claude", custom: " /test/bin ", home: "/h") { _ in true }, "/test/bin")
        XCTAssertEqual(UsagePath.resolve("codex", custom: "/missing", home: "/h") { $0 != "/missing" }, "/h/.local/bin/codex")
        XCTAssertEqual(UsagePath.resolve("codex", custom: nil, home: "/h") { $0.hasPrefix("/opt") }, "/opt/homebrew/bin/codex")
        XCTAssertNil(UsagePath.resolve("claude", custom: nil, home: "/h") { _ in false })
    }
}
