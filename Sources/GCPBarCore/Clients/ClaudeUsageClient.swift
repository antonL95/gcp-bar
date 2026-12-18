import Foundation

struct ClaudeUsageClient: SubscriptionFetching {
    let processRunner: any ProcessRunning
    let executablePathProvider: @Sendable () -> String?

    init(
        processRunner: any ProcessRunning = FoundationProcessRunner(timeout: 20, currentDirectoryURL: URL(fileURLWithPath: "/")),
        executablePathProvider: @escaping @Sendable () -> String? = { UsagePath.resolve("claude", custom: nil) }
    ) {
        self.processRunner = processRunner
        self.executablePathProvider = executablePathProvider
    }

    func fetchUsage(now: Date) async throws -> SubscriptionUsage {
        guard let path = executablePathProvider() else { throw UsageFailure.cliNotFound }
        let output: ProcessOutput
        do {
            output = try await processRunner.run(executableURL: URL(fileURLWithPath: path), arguments: [
                "-p", "/usage", "--output-format", "json", "--no-session-persistence",
                "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#
            ])
        } catch ProcessRunnerError.timedOut {
            throw UsageFailure.timedOut
        } catch {
            throw UsageFailure.commandFailed
        }
        guard output.exitCode == 0 else { throw UsageFailure.commandFailed }
        return try ClaudeUsageParser.parse(Data(output.stdout.utf8), now: now)
    }
}
