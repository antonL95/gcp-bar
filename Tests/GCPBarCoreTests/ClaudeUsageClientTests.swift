import Foundation
import XCTest
@testable import GCPBarCore

private struct FailedProbe: ProcessRunning {
    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        ProcessOutput(exitCode: 1, stdout: #"{"num_turns":1,"result":{}}"#, stderr: "")
    }
}

private struct Probe: ProcessRunning {
    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        XCTAssertEqual(executableURL.path, "/fake")
        XCTAssertEqual(arguments, ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#])
        return ProcessOutput(exitCode: 0, stdout: #"{"local_command":"usage","num_turns":0,"result":"Current session: 40% used"}"#, stderr: "")
    }
}

final class ClaudeUsageClientTests: XCTestCase {
    @MainActor func testTurnCountTakesPriorityOverExitFailure() async {
        let client = ClaudeUsageClient(processRunner: FailedProbe(), executablePathProvider: { "/fake" })
        do {
            _ = try await client.fetchUsage(now: .now)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? UsageFailure, .unexpectedTurns)
        }
    }

    @MainActor func testProbe() async throws {
        let client = ClaudeUsageClient(processRunner: Probe(), executablePathProvider: { "/fake" })
        let result = try await client.fetchUsage(now: .distantPast)
        XCTAssertEqual(result.windows.first?.remaining, 60)
        XCTAssertEqual(result.fetchedAt, .distantPast)
        do {
            _ = try await ClaudeUsageClient(processRunner: Probe(), executablePathProvider: { nil }).fetchUsage(now: .now)
            XCTFail()
        } catch { XCTAssertEqual(error as? UsageFailure, .cliNotFound) }
    }
}
