import Foundation

public enum AntigravityUsageError: Error, LocalizedError, Equatable, Sendable {
    case cliNotFound
    case commandFailed(String)
    case invalidOutput(String)
    case timedOut(seconds: TimeInterval)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "agy CLI not found."
        case .commandFailed(let detail):
            return detail
        case .invalidOutput(let detail):
            return "Invalid agy usage output: \(detail)"
        case .timedOut(let seconds):
            return "agy usage did not respond within \(Int(seconds)) seconds."
        }
    }
}

public protocol AntigravityUsageFetching: Sendable {
    func fetchUsage(now: Date) async throws -> AntigravityUsageSnapshot
}

public struct AntigravityUsageClient: AntigravityUsageFetching {
    private let processRunner: ProcessRunning
    private let executablePathProvider: @Sendable () -> String?

    public init(
        processRunner: ProcessRunning = FoundationProcessRunner(),
        executablePathProvider: @escaping @Sendable () -> String? = {
            AntigravityUsageClient.resolveAgyPath(customPath: nil)
        }
    ) {
        self.processRunner = processRunner
        self.executablePathProvider = executablePathProvider
    }

    public static func resolveAgyPath(
        customPath: String?,
        fileManager: FileManager = .default
    ) -> String? {
        var candidates: [String] = []
        if let customPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString)
                .expandingTildeInPath
            candidates.append(expanded)
        }
        candidates.append(contentsOf: [
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ])

        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func fetchUsage(now: Date = Date()) async throws -> AntigravityUsageSnapshot {
        guard let executablePath = executablePathProvider() else {
            throw AntigravityUsageError.cliNotFound
        }

        let output: ProcessOutput
        do {
            output = try await processRunner.run(
                executableURL: URL(fileURLWithPath: executablePath),
                arguments: ["usage", "--json"]
            )
        } catch ProcessRunnerError.timedOut(let seconds) {
            throw AntigravityUsageError.timedOut(seconds: seconds)
        }

        guard output.exitCode == 0 else {
            let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let stdout = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = !stderr.isEmpty ? stderr : (!stdout.isEmpty ? stdout : "agy exited with status \(output.exitCode)")
            throw AntigravityUsageError.commandFailed(detail)
        }

        guard let data = output.stdout.data(using: .utf8) else {
            throw AntigravityUsageError.invalidOutput("Output is not valid UTF-8")
        }

        let envelope: AgyUsageEnvelope
        do {
            envelope = try JSONDecoder().decode(AgyUsageEnvelope.self, from: data)
        } catch {
            throw AntigravityUsageError.invalidOutput(error.localizedDescription)
        }

        if let status = envelope.status, status.uppercased() != "SUCCESS" {
            throw AntigravityUsageError.commandFailed("agy usage returned status \(status)")
        }

        guard let payload = envelope.command?.data else {
            throw AntigravityUsageError.invalidOutput("Missing command.data payload")
        }

        let groups = payload.groups.map { rawGroup in
            AntigravityQuotaGroup(
                name: rawGroup.name,
                description: rawGroup.description ?? "",
                buckets: rawGroup.buckets.map { rawBucket in
                    AntigravityQuotaBucket(
                        id: rawBucket.id,
                        name: rawBucket.name,
                        description: rawBucket.description ?? "",
                        window: AntigravityQuotaWindow(rawValue: rawBucket.window),
                        remainingFraction: rawBucket.remainingFraction ?? 0,
                        resetTime: rawBucket.resetTime.flatMap(Self.parseISO8601Date),
                        isDisabled: rawBucket.disabled ?? false
                    )
                }
            )
        }

        return AntigravityUsageSnapshot(
            description: payload.description ?? "",
            groups: groups,
            fetchedAt: now
        )
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}

private struct AgyUsageEnvelope: Decodable {
    let status: String?
    let command: AgyUsageCommand?
}

private struct AgyUsageCommand: Decodable {
    let name: String?
    let data: AgyUsageData?
}

private struct AgyUsageData: Decodable {
    let description: String?
    let groups: [AgyUsageGroup]
}

private struct AgyUsageGroup: Decodable {
    let name: String
    let description: String?
    let buckets: [AgyUsageBucket]
}

private struct AgyUsageBucket: Decodable {
    let id: String
    let name: String
    let description: String?
    let window: String
    let remainingFraction: Double?
    let resetTime: String?
    let disabled: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case window
        case remainingFraction = "remaining_fraction"
        case resetTime = "reset_time"
        case disabled
    }
}
