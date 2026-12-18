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

public enum ProcessRunnerError: Error, Equatable, Sendable {
    case timedOut(seconds: TimeInterval)
}

public struct FoundationProcessRunner: ProcessRunning {
    private let timeout: TimeInterval

    private let currentDirectoryURL: URL?

    public init(timeout: TimeInterval = 30, currentDirectoryURL: URL? = nil) {
        self.currentDirectoryURL = currentDirectoryURL
        self.timeout = timeout
    }

    public static func augmentedEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> [String: String] {
        var env = base
        let extraPaths = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let existingParts = Set(existingPath.split(separator: ":").map(String.init))
        let missing = extraPaths.filter { !existingParts.contains($0) }
        if !missing.isEmpty {
            env["PATH"] = (missing + [existingPath]).joined(separator: ":")
        }

        if env["CLOUDSDK_PYTHON"]?.isEmpty != false {
            let pythonCandidates = [
                "/opt/homebrew/bin/python3",
                "/usr/local/bin/python3"
            ]
            if let found = pythonCandidates.first(where: isExecutable) {
                env["CLOUDSDK_PYTHON"] = found
            }
        }
        return env
    }

    public func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        let timeout = self.timeout
        return try await withCheckedThrowingContinuation { continuation in
            let resumer = ResumeOnce(continuation)
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = currentDirectoryURL
            process.environment = Self.augmentedEnvironment()
            process.standardInput = FileHandle.nullDevice

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let group = DispatchGroup()
            group.enter()
            process.terminationHandler = { _ in group.leave() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                for pipe in [stdoutPipe, stderrPipe] {
                    try? pipe.fileHandleForWriting.close()
                    try? pipe.fileHandleForReading.close()
                }
                resumer.resume(with: .failure(error))
                return
            }

            let stdout = PipeCapture(stdoutPipe, group: group)
            let stderr = PipeCapture(stderrPipe, group: group)
            group.notify(queue: .global(qos: .utility)) {
                resumer.resume(with: .success(ProcessOutput(
                    exitCode: process.terminationStatus, stdout: stdout.string, stderr: stderr.string
                )))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if resumer.resume(with: .failure(ProcessRunnerError.timedOut(seconds: timeout))), process.isRunning {
                    process.terminate()
                }
            }
        }
    }
}

private final class PipeCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    init(_ pipe: Pipe, group: DispatchGroup) {
        DispatchQueue.global(qos: .utility).async(group: group) { [self] in
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            lock.withLock { data = bytes }
        }
    }

    var string: String { lock.withLock { String(data: data, encoding: .utf8) ?? "" } }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProcessOutput, Error>?

    init(_ continuation: CheckedContinuation<ProcessOutput, Error>) {
        self.continuation = continuation
    }

    @discardableResult
    func resume(with result: Result<ProcessOutput, Error>) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        guard let pending else { return false }
        pending.resume(with: result)
        return true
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
    private enum CacheEntry {
        case ready(AccessToken)
        case refreshing(id: UUID, task: Task<AccessToken, Error>)
    }

    private var cache: [AuthMode: CacheEntry] = [:]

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
        switch cache[authMode] {
        case .ready(let token) where token.expiresAt.timeIntervalSince(now) > 60:
            return token.value
        case .refreshing(_, let task):
            return try await task.value.value
        case .ready, .none:
            break
        }

        let id = UUID()
        let gcloudProvider = self.gcloudProvider
        let serviceAccountProvider = self.serviceAccountProvider
        let task = Task<AccessToken, Error> {
            switch authMode {
            case .gcloud(let configurationName):
                let tokenValue = try await gcloudProvider.accessToken(forConfiguration: configurationName)
                return AccessToken(value: tokenValue, expiresAt: now.addingTimeInterval(300))
            case .serviceAccount(let keychainAccount, _):
                return try await serviceAccountProvider.mintToken(keychainAccount: keychainAccount, now: now)
            }
        }
        cache[authMode] = .refreshing(id: id, task: task)

        do {
            let minted = try await task.value
            if case .refreshing(let currentID, _) = cache[authMode], currentID == id {
                cache[authMode] = .ready(minted)
            }
            return minted.value
        } catch {
            if case .refreshing(let currentID, _) = cache[authMode], currentID == id {
                cache.removeValue(forKey: authMode)
            }
            throw error
        }
    }

    public func invalidate(for authMode: AuthMode) async {
        cache.removeValue(forKey: authMode)
    }
}
