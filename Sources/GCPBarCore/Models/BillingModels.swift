import Foundation

public enum BillingBreakdownMode: String, CaseIterable, Sendable {
    case byProject = "By Project"
    case byService = "By Service"
}

public struct UsageQuantity: Hashable, Codable, Sendable {
    public let amount: Double
    public let unit: String

    public init(amount: Double, unit: String) {
        self.amount = amount
        self.unit = unit
    }
}

public struct ServiceSpend: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let serviceName: String
    public let netCost: Double
    public let usage: UsageQuantity?

    public init(id: String, serviceName: String, netCost: Double, usage: UsageQuantity? = nil) {
        self.id = id
        self.serviceName = serviceName
        self.netCost = netCost
        self.usage = usage
    }
}

public struct ProjectSpend: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let projectID: String?
    public let projectName: String
    public let netCost: Double
    public let services: [ServiceSpend]

    public init(
        id: String,
        projectID: String?,
        projectName: String,
        netCost: Double,
        services: [ServiceSpend]
    ) {
        self.id = id
        self.projectID = projectID
        self.projectName = projectName
        self.netCost = netCost
        self.services = services
    }
}

public struct BillingSnapshot: Hashable, Codable, Sendable {
    public let month: YearMonth
    public let currency: String
    public let totalNetCost: Double
    public let projects: [ProjectSpend]
    public let services: [ServiceSpend]
    public let fetchedAt: Date

    public init(
        month: YearMonth,
        currency: String,
        totalNetCost: Double,
        projects: [ProjectSpend],
        services: [ServiceSpend],
        fetchedAt: Date
    ) {
        self.month = month
        self.currency = currency
        self.totalNetCost = totalNetCost
        self.projects = projects
        self.services = services
        self.fetchedAt = fetchedAt
    }
}
