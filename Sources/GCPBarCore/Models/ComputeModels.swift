import Foundation

public struct RunningVM: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let zone: String
    public let machineType: String
    public let startedAt: Date?

    public init(
        id: String,
        name: String,
        zone: String,
        machineType: String,
        startedAt: Date?
    ) {
        self.id = id
        self.name = name
        self.zone = zone
        self.machineType = machineType
        self.startedAt = startedAt
    }
}

public struct ComputeSnapshot: Hashable, Codable, Sendable {
    public let month: YearMonth
    public let runningVMs: [RunningVM]
    public let completedVMCount: Int
    public let activeVMCount: Int
    public let completedMinutes: Double
    public let activeMinutes: Double
    public let totalMinutes: Double
    public let estimatedCostUSD: Double
    public let hourlyRateUSD: Double
    public let fetchedAt: Date

    public init(
        month: YearMonth,
        runningVMs: [RunningVM],
        completedVMCount: Int,
        activeVMCount: Int,
        completedMinutes: Double,
        activeMinutes: Double,
        totalMinutes: Double,
        estimatedCostUSD: Double,
        hourlyRateUSD: Double,
        fetchedAt: Date
    ) {
        self.month = month
        self.runningVMs = runningVMs
        self.completedVMCount = completedVMCount
        self.activeVMCount = activeVMCount
        self.completedMinutes = completedMinutes
        self.activeMinutes = activeMinutes
        self.totalMinutes = totalMinutes
        self.estimatedCostUSD = estimatedCostUSD
        self.hourlyRateUSD = hourlyRateUSD
        self.fetchedAt = fetchedAt
    }
}
