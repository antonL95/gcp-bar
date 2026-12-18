import Foundation
import XCTest
@testable import GCPBarCore

final class LineProcessRunnerTests: XCTestCase {
    @MainActor func testDuplexAndClose() async throws {
        let script = #"read a; printf 'par'; printf 't\n%s\n' "$a"; read b; echo "$b"; if read c; then exit 1; fi"#
        let data = try await LineProcessRunner(timeout: 3).run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], first: "one") { line in
            switch line {
            case "part": return .wait
            case "one": return .send(["two"])
            case "two": return .finish(Data(line.utf8))
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "two")
    }

    @MainActor func testDeadlineAndEOF() async {
        for script in ["exec /bin/sleep 5", "read a; exit 0"] {
            let start = Date()
            do {
                _ = try await LineProcessRunner(timeout: 0.3).run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], first: "one") { _ in .wait }
                XCTFail()
            } catch {
                if script.hasPrefix("exec") {
                    XCTAssertEqual(error as? ProcessRunnerError, .timedOut(seconds: 0.3))
                }
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        }
    }

    @MainActor func testCancellationAndForcedExit() async throws {
        let task = Task {
            try await LineProcessRunner().run(URL(fileURLWithPath: "/bin/sh"), ["-c", "trap '' TERM; read a; while :; do read b || break; done; exec /bin/sleep 5"], first: "one") { _ in .wait }
        }
        try await Task.sleep(for: .milliseconds(150))
        let start = Date()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail()
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    @MainActor func testMalformedFrames() async {
        for command in ["printf partial", "printf '\\377\\n'", "head -c 1048577 /dev/zero", "echo ok; exit 1"] {
            do {
                _ = try await LineProcessRunner(timeout: 3).run(URL(fileURLWithPath: "/bin/sh"), ["-c", "read a; " + command], first: "one") { _ in .finish(Data()) }
                XCTFail()
            } catch { XCTAssertTrue(error is UsageFailure) }
        }
    }
}
