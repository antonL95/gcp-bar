import Foundation

public enum AntigravityQuotaWindow: Hashable, Codable, Sendable {
    case fiveHour
    case weekly
    case other(String)

    public init(rawValue: String) {
        switch rawValue.lowercased() {
        case "5h":
            self = .fiveHour
        case "weekly":
            self = .weekly
        default:
            self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .fiveHour:
            return "5h"
        case .weekly:
            return "weekly"
        case .other(let value):
            return value
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct AntigravityQuotaBucket: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let description: String
    public let window: AntigravityQuotaWindow
    public let remainingFraction: Double
    public let resetTime: Date?
    public let isDisabled: Bool

    public init(
        id: String,
        name: String,
        description: String,
        window: AntigravityQuotaWindow,
        remainingFraction: Double,
        resetTime: Date?,
        isDisabled: Bool
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
        self.isDisabled = isDisabled
    }

    public var clampedRemainingFraction: Double {
        min(max(remainingFraction, 0), 1)
    }

    public var remainingPercent: Int {
        Int((clampedRemainingFraction * 100).rounded())
    }
}

public struct AntigravityQuotaGroup: Identifiable, Equatable, Codable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let buckets: [AntigravityQuotaBucket]

    public init(
        name: String,
        description: String,
        buckets: [AntigravityQuotaBucket]
    ) {
        self.name = name
        self.description = description
        self.buckets = buckets
    }

    public var fiveHourBucket: AntigravityQuotaBucket? {
        buckets.first { $0.window == .fiveHour }
    }

    public var weeklyBucket: AntigravityQuotaBucket? {
        buckets.first { $0.window == .weekly }
    }
}

public struct AntigravityUsageSnapshot: Equatable, Codable, Sendable {
    public let description: String
    public let groups: [AntigravityQuotaGroup]
    public let fetchedAt: Date

    public init(
        description: String,
        groups: [AntigravityQuotaGroup],
        fetchedAt: Date
    ) {
        self.description = description
        self.groups = groups
        self.fetchedAt = fetchedAt
    }

    public var geminiGroup: AntigravityQuotaGroup? {
        groups.first { group in
            group.name.localizedCaseInsensitiveContains("gemini") ||
                group.buckets.contains { $0.id.lowercased().hasPrefix("gemini-") }
        }
    }

    public var menuBarLabel: String? {
        guard let gemini = geminiGroup else { return nil }
        var parts: [String] = []
        if let fiveHour = gemini.fiveHourBucket, !fiveHour.isDisabled {
            parts.append("5h \(fiveHour.remainingPercent)%")
        }
        if let weekly = gemini.weeklyBucket {
            parts.append("W \(weekly.remainingPercent)%")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

public enum AntigravityResetFormatter {
    public static func format(
        resetTime: Date,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        let interval = resetTime.timeIntervalSince(now)
        if interval <= 0 {
            return "resets soon"
        }

        let totalSeconds = Int(interval)
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.locale = locale

        if totalSeconds < 3600 {
            let minutes = max(1, totalSeconds / 60)
            formatter.dateFormat = "HH:mm"
            return "resets in \(minutes)m (\(formatter.string(from: resetTime)))"
        }

        if totalSeconds < 86_400 {
            let hours = totalSeconds / 3600
            let minutes = (totalSeconds % 3600) / 60
            formatter.dateFormat = "HH:mm"
            let duration = minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
            return "resets in \(duration) (\(formatter.string(from: resetTime)))"
        }

        let days = totalSeconds / 86_400
        let hours = (totalSeconds % 86_400) / 3600
        formatter.dateFormat = "MMM d, HH:mm"
        let duration = hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        return "resets in \(duration) (\(formatter.string(from: resetTime)))"
    }
}
