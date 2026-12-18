import Foundation

public enum UsageReset: Equatable, Sendable {
    case text(String)
    case date(Date)
}

public struct UsageWindow: Equatable, Sendable {
    public let label: String
    public let remaining: Int
    public let weekly: Bool
    public let reset: UsageReset?

    public init(_ label: String, used: Double, weekly: Bool = false, reset: UsageReset? = nil) {
        self.label = label
        remaining = Int(min(100, max(0, 100 - used)).rounded())
        self.weekly = weekly
        self.reset = reset
    }
}

public struct UsageCredits: Equatable, Sendable {
    public let balance: String?
    public let unlimited: Bool

    public init(balance: String?, unlimited: Bool) {
        self.balance = balance
        self.unlimited = unlimited
    }
}

public struct SubscriptionUsage: Equatable, Sendable {
    public let windows: [UsageWindow]
    public let fetchedAt: Date
    public let credits: UsageCredits?

    public init(_ windows: [UsageWindow], at fetchedAt: Date, credits: UsageCredits? = nil) {
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.credits = credits
    }

    public var weeklyRemaining: Int? { windows.first(where: \.weekly)?.remaining }
}

public protocol SubscriptionFetching: Sendable {
    func fetchUsage(now: Date) async throws -> SubscriptionUsage
}

public enum UsageFailure: Error, Equatable, LocalizedError, Sendable {
    case cliNotFound, invalidOutput, commandFailed, unavailable, timedOut, unexpectedTurns

    public var errorDescription: String? {
        switch self {
        case .cliNotFound: "Executable not found."
        case .invalidOutput: "Could not read subscription limits."
        case .commandFailed: "Usage command failed."
        case .unavailable: "Limits unavailable. Check your CLI login and subscription."
        case .timedOut: "Usage check timed out."
        case .unexpectedTurns: "Unexpected model activity. Automatic checks paused until manual refresh."
        }
    }
}

enum UsagePath {
    static func resolve(
        _ name: String, custom: String?,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
        executable: (String) -> Bool = {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0, isDirectory: &directory)
                && !directory.boolValue && FileManager.default.isExecutableFile(atPath: $0)
        }
    ) -> String? {
        let path = (custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [(path as NSString).expandingTildeInPath, "\(home)/.local/bin/\(name)",
                          "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        return candidates.first { !$0.isEmpty && executable($0) }
    }
}
