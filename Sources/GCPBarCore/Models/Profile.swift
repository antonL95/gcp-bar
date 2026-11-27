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

public struct ProfileSettings: Hashable, Codable, Sendable {
    public var bigQueryTable: String?
    public var bigQueryQueryProjectID: String?
    public var vmNamePrefix: String
    public var estimatedHourlyRateUSD: Double
    public var authModeOverride: AuthMode?

    public init(
        bigQueryTable: String? = nil,
        bigQueryQueryProjectID: String? = nil,
        vmNamePrefix: String = "",
        estimatedHourlyRateUSD: Double = 0.059,
        authModeOverride: AuthMode? = nil
    ) {
        self.bigQueryTable = bigQueryTable
        self.bigQueryQueryProjectID = bigQueryQueryProjectID
        self.vmNamePrefix = vmNamePrefix
        self.estimatedHourlyRateUSD = estimatedHourlyRateUSD
        self.authModeOverride = authModeOverride
    }
}

public struct GlobalSettings: Hashable, Codable, Sendable {
    public var bigQueryRefreshMinutes: Int
    public var computeRefreshMinutes: Int
    public var customGCloudPath: String?

    public init(
        bigQueryRefreshMinutes: Int = 15,
        computeRefreshMinutes: Int = 5,
        customGCloudPath: String? = nil
    ) {
        self.bigQueryRefreshMinutes = bigQueryRefreshMinutes
        self.computeRefreshMinutes = computeRefreshMinutes
        self.customGCloudPath = customGCloudPath
    }
}
