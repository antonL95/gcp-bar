import Foundation

public enum AuthMode: Hashable, Codable, Sendable {
    case gcloud(configurationName: String)
    case serviceAccount(keychainAccount: String, clientEmail: String)
}

public struct Profile: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var displayName: String
    public var projectID: String
    public var account: String?
    public var authMode: AuthMode
    public var isDiscovered: Bool

    public init(
        id: String,
        displayName: String,
        projectID: String,
        account: String? = nil,
        authMode: AuthMode,
        isDiscovered: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.projectID = projectID
        self.account = account
        self.authMode = authMode
        self.isDiscovered = isDiscovered
    }
}

public enum CreditGrantMode: String, CaseIterable, Codable, Hashable, Sendable {
    case monthly = "Monthly"
    case oneTime = "One-time"
}

public struct ProfileSettings: Hashable, Codable, Sendable {
    public var bigQueryTable: String?
    public var bigQueryQueryProjectID: String?
    public var vmNamePrefix: String
    public var estimatedHourlyRateUSD: Double
    public var authModeOverride: AuthMode?
    public var creditGrantMode: CreditGrantMode
    public var creditGrantAmount: Double?
    public var creditGrantStartDate: String?

    public init(
        bigQueryTable: String? = nil,
        bigQueryQueryProjectID: String? = nil,
        vmNamePrefix: String = "",
        estimatedHourlyRateUSD: Double = 0.059,
        authModeOverride: AuthMode? = nil,
        creditGrantMode: CreditGrantMode = .monthly,
        creditGrantAmount: Double? = nil,
        creditGrantStartDate: String? = nil
    ) {
        self.bigQueryTable = bigQueryTable
        self.bigQueryQueryProjectID = bigQueryQueryProjectID
        self.vmNamePrefix = vmNamePrefix
        self.estimatedHourlyRateUSD = estimatedHourlyRateUSD
        self.authModeOverride = authModeOverride
        self.creditGrantMode = creditGrantMode
        self.creditGrantAmount = creditGrantAmount
        self.creditGrantStartDate = creditGrantStartDate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bigQueryTable = try container.decodeIfPresent(String.self, forKey: .bigQueryTable)
        bigQueryQueryProjectID = try container.decodeIfPresent(String.self, forKey: .bigQueryQueryProjectID)
        vmNamePrefix = try container.decodeIfPresent(String.self, forKey: .vmNamePrefix) ?? ""
        estimatedHourlyRateUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedHourlyRateUSD) ?? 0.059
        authModeOverride = try container.decodeIfPresent(AuthMode.self, forKey: .authModeOverride)
        creditGrantAmount = try container.decodeIfPresent(Double.self, forKey: .creditGrantAmount)
        creditGrantStartDate = try container.decodeIfPresent(String.self, forKey: .creditGrantStartDate)
        if let decodedMode = try container.decodeIfPresent(CreditGrantMode.self, forKey: .creditGrantMode) {
            creditGrantMode = decodedMode
        } else if let startDate = creditGrantStartDate, !startDate.isEmpty {
            creditGrantMode = .oneTime
        } else {
            creditGrantMode = .monthly
        }
    }
    public var creditGrant: CreditGrantConfig? {
        guard let creditGrantAmount else { return nil }
        return try? CreditGrantConfig(mode: creditGrantMode, amount: creditGrantAmount, startDate: creditGrantStartDate)
    }
}

public struct GlobalSettings: Hashable, Codable, Sendable {
    public var bigQueryRefreshMinutes: Int
    public var computeRefreshMinutes: Int
    public var antigravityRefreshMinutes: Int
    public var customGCloudPath: String?
    public var customAgyPath: String?
    public var customClaudePath: String?
    public var customCodexPath: String?
    public var automaticallyCheckForUpdates: Bool
    public var automaticallyInstallUpdates: Bool

    public init(
        bigQueryRefreshMinutes: Int = 15,
        computeRefreshMinutes: Int = 5,
        antigravityRefreshMinutes: Int = 5,
        customGCloudPath: String? = nil,
        customAgyPath: String? = nil,
        customClaudePath: String? = nil,
        customCodexPath: String? = nil,
        automaticallyCheckForUpdates: Bool = true,
        automaticallyInstallUpdates: Bool = false
    ) {
        self.bigQueryRefreshMinutes = bigQueryRefreshMinutes
        self.computeRefreshMinutes = computeRefreshMinutes
        self.antigravityRefreshMinutes = antigravityRefreshMinutes
        self.customGCloudPath = customGCloudPath
        self.customAgyPath = customAgyPath
        self.customClaudePath = customClaudePath
        self.customCodexPath = customCodexPath
        self.automaticallyCheckForUpdates = automaticallyCheckForUpdates
        self.automaticallyInstallUpdates = automaticallyInstallUpdates
    }

    public func normalized() -> GlobalSettings {
        var settings = self
        settings.customGCloudPath = Self.normalizedPath(customGCloudPath)
        settings.customAgyPath = Self.normalizedPath(customAgyPath)
        settings.customClaudePath = Self.normalizedPath(customClaudePath)
        settings.customCodexPath = Self.normalizedPath(customCodexPath)
        settings.automaticallyInstallUpdates = automaticallyCheckForUpdates && automaticallyInstallUpdates
        return settings
    }

    private static func normalizedPath(_ path: String?) -> String? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bigQueryRefreshMinutes = try container.decodeIfPresent(Int.self, forKey: .bigQueryRefreshMinutes) ?? 15
        computeRefreshMinutes = try container.decodeIfPresent(Int.self, forKey: .computeRefreshMinutes) ?? 5
        antigravityRefreshMinutes = try container.decodeIfPresent(Int.self, forKey: .antigravityRefreshMinutes) ?? 5
        customGCloudPath = try container.decodeIfPresent(String.self, forKey: .customGCloudPath)
        customAgyPath = try container.decodeIfPresent(String.self, forKey: .customAgyPath)
        customClaudePath = try container.decodeIfPresent(String.self, forKey: .customClaudePath)
        customCodexPath = try container.decodeIfPresent(String.self, forKey: .customCodexPath)
        automaticallyCheckForUpdates = try container.decodeIfPresent(Bool.self, forKey: .automaticallyCheckForUpdates) ?? true
        automaticallyInstallUpdates = try container.decodeIfPresent(Bool.self, forKey: .automaticallyInstallUpdates) ?? false
    }
}
