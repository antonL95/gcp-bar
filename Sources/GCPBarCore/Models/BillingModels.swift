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
    public let grossCost: Double
    public let netCost: Double
    public let usage: UsageQuantity?

    public init(
        id: String,
        serviceName: String,
        grossCost: Double? = nil,
        netCost: Double,
        usage: UsageQuantity? = nil
    ) {
        self.id = id
        self.serviceName = serviceName
        self.grossCost = grossCost ?? netCost
        self.netCost = netCost
        self.usage = usage
    }
}

public struct ProjectSpend: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let projectID: String?
    public let projectName: String
    public let grossCost: Double
    public let netCost: Double
    public let services: [ServiceSpend]

    public init(
        id: String,
        projectID: String?,
        projectName: String,
        grossCost: Double? = nil,
        netCost: Double,
        services: [ServiceSpend]
    ) {
        self.id = id
        self.projectID = projectID
        self.projectName = projectName
        self.grossCost = grossCost ?? netCost
        self.netCost = netCost
        self.services = services
    }
}

public struct CreditGrantConfig: Hashable, Codable, Sendable {
    public let amount: Double
    public let startDate: String

    public init(amount: Double, startDate: String) throws {
        let trimmed = startDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^\d{4}-\d{2}-\d{2}$"#
        guard amount > 0,
              trimmed.range(of: pattern, options: .regularExpression) != nil else {
            throw BigQueryValidationError.invalidCreditGrant
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard formatter.date(from: trimmed) != nil else {
            throw BigQueryValidationError.invalidCreditGrant
        }
        self.amount = amount
        self.startDate = trimmed
    }
}

public struct CreditBalance: Hashable, Codable, Sendable {
    public let grantAmount: Double
    public let creditsUsed: Double
    public let remainingAmount: Double
    public let startDate: String

    public init(
        grantAmount: Double,
        creditsUsed: Double,
        remainingAmount: Double,
        startDate: String
    ) {
        self.grantAmount = grantAmount
        self.creditsUsed = creditsUsed
        self.remainingAmount = remainingAmount
        self.startDate = startDate
    }
}

public struct BillingSnapshot: Hashable, Codable, Sendable {
    public let month: YearMonth
    public let currency: String
    public let grossCost: Double
    public let creditsTotal: Double
    public let totalNetCost: Double
    public let creditBalance: CreditBalance?
    public let projects: [ProjectSpend]
    public let services: [ServiceSpend]
    public let fetchedAt: Date

    public init(
        month: YearMonth,
        currency: String,
        grossCost: Double? = nil,
        creditsTotal: Double = 0.0,
        totalNetCost: Double,
        creditBalance: CreditBalance? = nil,
        projects: [ProjectSpend],
        services: [ServiceSpend],
        fetchedAt: Date
    ) {
        self.month = month
        self.currency = currency
        self.grossCost = grossCost ?? (totalNetCost - creditsTotal)
        self.creditsTotal = creditsTotal
        self.totalNetCost = totalNetCost
        self.creditBalance = creditBalance
        self.projects = projects
        self.services = services
        self.fetchedAt = fetchedAt
    }
}
