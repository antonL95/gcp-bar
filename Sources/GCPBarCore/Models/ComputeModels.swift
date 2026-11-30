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
    public let completedMinutes: Double
    public let activeMinutes: Double
    public let hourlyRateUSD: Double
    public let fetchedAt: Date

    public init(
        month: YearMonth,
        runningVMs: [RunningVM],
        completedVMCount: Int,
        completedMinutes: Double,
        activeMinutes: Double,
        hourlyRateUSD: Double,
        fetchedAt: Date
    ) {
        self.month = month
        self.runningVMs = runningVMs
        self.completedVMCount = completedVMCount
        self.completedMinutes = completedMinutes
        self.activeMinutes = activeMinutes
        self.hourlyRateUSD = hourlyRateUSD
        self.fetchedAt = fetchedAt
    }

    public var totalMinutes: Double {
        completedMinutes + activeMinutes
    }

    public var estimatedCostUSD: Double {
        totalMinutes / 60.0 * hourlyRateUSD
    }
}
