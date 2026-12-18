import XCTest
@testable import GCPBarCore

private actor StubAgyProcessRunner: ProcessRunning {
    private let handler: @Sendable (URL, [String]) throws -> ProcessOutput
    private(set) var calls: [(URL, [String])] = []

    init(handler: @escaping @Sendable (URL, [String]) throws -> ProcessOutput) {
        self.handler = handler
    }

    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        calls.append((executableURL, arguments))
        return try handler(executableURL, arguments)
    }
}

final class AntigravityUsageClientTests: XCTestCase {
    func testParsesValidAgyUsageJSONWithDisabledBucketAndFractionalSeconds() async throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "description": "Within each group, models share a weekly limit and a 5-hour limit.",
              "groups": [
                {
                  "name": "Gemini Models",
                  "description": "Gemini 4 Neon",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "description": "68% left",
                      "window": "weekly",
                      "remaining_fraction": 0.6847578,
                      "reset_time": "2026-12-12T21:51:18.500Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "description": "79% left",
                      "window": "5h",
                      "remaining_fraction": 0.7942684,
                      "reset_time": "2026-12-06T12:51:18Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "description": "Claude Opus 5.5",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "description": "0% left",
                      "window": "weekly",
                      "remaining_fraction": 0,
                      "reset_time": "2026-12-12T20:31:56Z"
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "description": "Disabled",
                      "window": "5h",
                      "disabled": true,
                      "remaining_fraction": 0
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let runner = StubAgyProcessRunner { _, _ in
            ProcessOutput(exitCode: 0, stdout: json, stderr: "")
        }
        let now = Date(timeIntervalSince1970: 1_796_555_000)
        let client = AntigravityUsageClient(
            processRunner: runner,
            executablePathProvider: { "/Users/test/.local/bin/agy" }
        )

        let snapshot = try await client.fetchUsage(now: now)

        let recorded = await runner.calls
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.0.path, "/Users/test/.local/bin/agy")
        XCTAssertEqual(recorded.first?.1, ["usage", "--json"])
        XCTAssertEqual(snapshot.fetchedAt, now)
        XCTAssertEqual(snapshot.groups.count, 2)
        XCTAssertEqual(snapshot.geminiGroup?.fiveHourBucket?.remainingPercent, 79)
        XCTAssertEqual(snapshot.geminiGroup?.weeklyBucket?.remainingPercent, 68)

        let geminiWeekly = try XCTUnwrap(snapshot.geminiGroup?.weeklyBucket)
        XCTAssertEqual(geminiWeekly.remainingPercent, 68)
        XCTAssertNotNil(geminiWeekly.resetTime)
        XCTAssertFalse(geminiWeekly.isDisabled)

        let claudeFiveHour = try XCTUnwrap(snapshot.groups.last?.fiveHourBucket)
        XCTAssertTrue(claudeFiveHour.isDisabled)
        XCTAssertNil(claudeFiveHour.resetTime)
    }

    func testThrowsCLINotFoundWhenExecutablePathIsNil() async {
        let runner = StubAgyProcessRunner { _, _ in
            ProcessOutput(exitCode: 0, stdout: "{}", stderr: "")
        }
        let client = AntigravityUsageClient(
            processRunner: runner,
            executablePathProvider: { nil }
        )

        do {
            _ = try await client.fetchUsage(now: Date())
            XCTFail("Expected cliNotFound error")
        } catch let error as AntigravityUsageError {
            XCTAssertEqual(error, .cliNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testThrowsCommandFailedOnNonZeroExit() async {
        let runner = StubAgyProcessRunner { _, _ in
            ProcessOutput(exitCode: 1, stdout: "", stderr: "not logged in")
        }
        let client = AntigravityUsageClient(
            processRunner: runner,
            executablePathProvider: { "/usr/local/bin/agy" }
        )

        do {
            _ = try await client.fetchUsage(now: Date())
            XCTFail("Expected commandFailed error")
        } catch let error as AntigravityUsageError {
            XCTAssertEqual(error, .commandFailed("not logged in"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testThrowsInvalidOutputOnMalformedJSON() async {
        let runner = StubAgyProcessRunner { _, _ in
            ProcessOutput(exitCode: 0, stdout: "not json", stderr: "")
        }
        let client = AntigravityUsageClient(
            processRunner: runner,
            executablePathProvider: { "/usr/local/bin/agy" }
        )

        do {
            _ = try await client.fetchUsage(now: Date())
            XCTFail("Expected invalidOutput error")
        } catch let error as AntigravityUsageError {
            if case .invalidOutput = error {
            } else {
                XCTFail("Expected invalidOutput, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMapsProcessTimeoutToTimedOutError() async {
        let runner = StubAgyProcessRunner { _, _ in
            throw ProcessRunnerError.timedOut(seconds: 30)
        }
        let client = AntigravityUsageClient(
            processRunner: runner,
            executablePathProvider: { "/usr/local/bin/agy" }
        )

        do {
            _ = try await client.fetchUsage(now: Date())
            XCTFail("Expected timedOut error")
        } catch let error as AntigravityUsageError {
            XCTAssertEqual(error, .timedOut(seconds: 30))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
