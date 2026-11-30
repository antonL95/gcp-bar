import Foundation

public struct GCloudTokenProvider: Sendable {
    private let processRunner: ProcessRunning
    private let executablePathProvider: @Sendable () -> String?

    public init(
        processRunner: ProcessRunning = FoundationProcessRunner(),
        executablePathProvider: @escaping @Sendable () -> String? = { GCloudTokenProvider.resolveGCloudPath(customPath: nil) }
    ) {
        self.processRunner = processRunner
        self.executablePathProvider = executablePathProvider
    }

    public static func resolveGCloudPath(customPath: String?) -> String? {
        let fileManager = FileManager.default
        var candidates: [String] = []
        if let customPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append(customPath.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/gcloud",
            "/usr/local/bin/gcloud",
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("google-cloud-sdk/bin/gcloud").path
        ])

        for path in candidates where fileManager.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func accessToken(forConfiguration configurationName: String) async throws -> String {
        guard let executablePath = executablePathProvider() else {
            throw AuthError.gcloudNotFound
        }

        let output: ProcessOutput
        do {
            output = try await processRunner.run(
                executableURL: URL(fileURLWithPath: executablePath),
                arguments: ["auth", "print-access-token", "--configuration=\(configurationName)"]
            )
        } catch ProcessRunnerError.timedOut(let seconds) {
            throw AuthError.tokenExchangeFailed("gcloud did not respond within \(Int(seconds)) seconds")
        }

        let token = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.exitCode == 0, !token.isEmpty {
            return token
        }

        let lowerErr = output.stderr.lowercased()
        if lowerErr.contains("reauth") ||
            lowerErr.contains("gcloud auth login") ||
            lowerErr.contains("not have any credentials") ||
            lowerErr.contains("invalid_grant") ||
            lowerErr.contains("token has been expired") {
            throw AuthError.reauthRequired(configurationName: configurationName)
        }

        let message = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw AuthError.tokenExchangeFailed(message.isEmpty ? "gcloud exited with status \(output.exitCode)" : message)
    }
}
