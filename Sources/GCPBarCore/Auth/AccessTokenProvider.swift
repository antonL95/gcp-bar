import Foundation

public struct ProcessOutput: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol ProcessRunning: Sendable {
    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput
}

public struct FoundationProcessRunner: ProcessRunning {
    public init() {}

    public func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { finished in
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(
                    returning: ProcessOutput(
                        exitCode: finished.terminationStatus,
                        stdout: stdout,
                        stderr: stderr
                    )
                )
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}

public enum AuthError: Error, Equatable, Sendable {
    case gcloudNotFound
    case reauthRequired(configurationName: String)
    case serviceAccountKeyNotFound
    case invalidServiceAccountKey(String)
    case tokenExchangeFailed(String)
}

public struct AccessToken: Sendable {
    public let value: String
    public let expiresAt: Date

    public init(value: String, expiresAt: Date) {
        self.value = value
        self.expiresAt = expiresAt
    }
}

public protocol AccessTokenProviding: Sendable {
    func accessToken(for authMode: AuthMode) async throws -> String
    func invalidate(for authMode: AuthMode) async
}

public actor CompositeTokenProvider: AccessTokenProviding {
    private let gcloudProvider: GCloudTokenProvider
    private let serviceAccountProvider: ServiceAccountTokenProvider
    private let nowProvider: @Sendable () -> Date
    private var cache: [AuthMode: AccessToken] = [:]

    public init(
        gcloudProvider: GCloudTokenProvider,
        serviceAccountProvider: ServiceAccountTokenProvider,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.gcloudProvider = gcloudProvider
        self.serviceAccountProvider = serviceAccountProvider
        self.nowProvider = nowProvider
    }

    public func accessToken(for authMode: AuthMode) async throws -> String {
        let now = nowProvider()
        if let cached = cache[authMode], cached.expiresAt.timeIntervalSince(now) > 60 {
            return cached.value
        }

        let minted: AccessToken
        switch authMode {
        case .gcloud(let configurationName):
            let tokenValue = try await gcloudProvider.accessToken(forConfiguration: configurationName)
            minted = AccessToken(value: tokenValue, expiresAt: now.addingTimeInterval(300))
        case .serviceAccount(let keychainAccount, _):
            minted = try await serviceAccountProvider.mintToken(keychainAccount: keychainAccount, now: now)
        }

        cache[authMode] = minted
        return minted.value
    }

    public func invalidate(for authMode: AuthMode) async {
        cache.removeValue(forKey: authMode)
    }
}
