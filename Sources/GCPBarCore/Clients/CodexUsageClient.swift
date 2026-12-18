import Foundation

struct CodexUsageClient: SubscriptionFetching {
    let runner: any LineProcessRunning
    let executablePathProvider: @Sendable () -> String?
    let version: @Sendable () -> String

    init(
        runner: any LineProcessRunning = LineProcessRunner(),
        executablePathProvider: @escaping @Sendable () -> String? = { UsagePath.resolve("codex", custom: nil) },
        version: @escaping @Sendable () -> String = { AppUpdater.currentAppVersion() }
    ) {
        self.runner = runner
        self.executablePathProvider = executablePathProvider
        self.version = version
    }

    func fetchUsage(now: Date) async throws -> SubscriptionUsage {
        guard let path = executablePathProvider() else { throw UsageFailure.cliNotFound }
        let info = ["name": "gcp_bar", "title": "GCP Bar", "version": version()]
        let request: [String: Any] = ["id": 1, "method": "initialize", "params": ["clientInfo": info]]
        let first = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let session = Conversation()
        do {
            let data = try await runner.run(URL(fileURLWithPath: path), ["app-server", "--stdio"], first: first) {
                try await session.receive($0)
            }
            return try CodexLimits.parse(data, now: now)
        } catch let error as UsageFailure {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch ProcessRunnerError.timedOut {
            throw UsageFailure.timedOut
        } catch {
            throw UsageFailure.commandFailed
        }
    }
}

private actor Conversation {
    private var expected = 1
    private var didRetry = false

    func receive(_ line: String) throws -> LineAction {
        let data = Data(line.utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw UsageFailure.invalidOutput
        }
        guard let id = object["id"] else {
            guard object["method"] is String else { throw UsageFailure.invalidOutput }
            return .wait
        }
        guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number == NSNumber(value: expected) else { return .wait }
        guard object["method"] == nil else { throw UsageFailure.invalidOutput }
        if let error = object["error"] {
            guard object["result"] == nil, let details = error as? [String: Any],
                  let code = details["code"] as? Int else { throw UsageFailure.invalidOutput }
            guard expected == 2, code == -32602, !didRetry else { throw UsageFailure.unavailable }
            didRetry = true
            return .send([#"{"id":2,"method":"account/rateLimits/read"}"#])
        }
        guard object["result"] is [String: Any] else { throw UsageFailure.invalidOutput }
        if expected == 2 { return .finish(data) }
        expected = 2
        return .send([
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#
        ])
    }
}
