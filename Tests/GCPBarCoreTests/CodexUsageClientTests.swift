import Foundation
import XCTest
@testable import GCPBarCore

private struct Script: LineProcessRunning {
    let errors: [Int]
    func run(_ url: URL, _ arguments: [String], first: String,
             receive: @escaping @Sendable (String) async throws -> LineAction) async throws -> Data {
        XCTAssertEqual(url.path, "/fake")
        XCTAssertEqual(arguments, ["app-server", "--stdio"])
        func check(_ actual: String, _ expected: String) throws {
            let a = try JSONSerialization.jsonObject(with: Data(actual.utf8)) as? NSDictionary
            let b = try JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary
            XCTAssertEqual(a, b)
        }
        try check(first, #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"gcp_bar","title":"GCP Bar","version":"1.2"}}}"#)
        let note = #"{"method":"account/rateLimits/updated","params":{}}"#
        for line in [note, #"{"id":9,"result":{}}"#] {
            let action = try await receive(line)
            XCTAssertEqual(action, .wait)
        }
        guard case .send(let lines) = try await receive(#"{"id":1,"result":{}}"#), lines.count == 2 else { throw UsageFailure.invalidOutput }
        try check(lines[0], #"{"method":"initialized"}"#)
        try check(lines[1], #"{"id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#)
        for (i, code) in errors.enumerated() {
            let action = try await receive(#"{"id":2,"error":{"code":\#(code),"message":"private"}}"#)
            XCTAssertEqual(i, 0)
            guard case .send(let retry) = action, retry.count == 1 else { throw UsageFailure.invalidOutput }
            try check(retry[0], #"{"id":2,"method":"account/rateLimits/read"}"#)
        }
        let ignored = try await receive(note)
        XCTAssertEqual(ignored, .wait)
        guard case .finish(let data) = try await receive(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":21,"windowDurationMins":10080}}}}"#) else { throw UsageFailure.invalidOutput }
        return data
    }
}

final class CodexUsageClientTests: XCTestCase {
    @MainActor func testConversation() async throws {
        for codes: [Int] in [[], [-32602], [-32600], [-32602, -32602]] {
            let client = CodexUsageClient(runner: Script(errors: codes), executablePathProvider: { "/fake" }, version: { "1.2" })
            do {
                let usage = try await client.fetchUsage(now: .now)
                XCTAssertEqual(usage.weeklyRemaining, 79)
                XCTAssertTrue(codes.isEmpty || codes == [-32602])
            } catch {
                XCTAssertEqual(error as? UsageFailure, .unavailable)
                XCTAssertTrue(codes == [-32600] || codes.count == 2)
            }
        }
    }
}
