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

public struct CreditItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let type: String
    public let amount: Double
    public let amountUSD: Double

    public init(id: String, name: String, type: String, amount: Double, amountUSD: Double? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.amount = amount
        self.amountUSD = amountUSD ?? amount
    }
}

public struct CreditGrantConfig: Hashable, Codable, Sendable {
    public let mode: CreditGrantMode
    public let amount: Double
    public let startDate: String?

    private init(mode: CreditGrantMode, amount: Double, startDate: String?) {
        self.mode = mode
        self.amount = amount
        self.startDate = startDate
    }

    public static func monthly(amount: Double) throws -> CreditGrantConfig {
        guard amount > 0 else {
            throw BigQueryValidationError.invalidCreditGrant
        }
        return CreditGrantConfig(mode: .monthly, amount: amount, startDate: nil)
    }

    public static func oneTime(amount: Double, startDate: String) throws -> CreditGrantConfig {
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
        return CreditGrantConfig(mode: .oneTime, amount: amount, startDate: trimmed)
    }
}

public struct CreditBalance: Hashable, Codable, Sendable {
    public let grantAmount: Double
    public let creditsUsed: Double
    public let remainingAmount: Double
    public let currency: String
    public let isMonthly: Bool
    public let startDate: String?

    public init(
        grantAmount: Double,
        creditsUsed: Double,
        remainingAmount: Double,
        currency: String = "USD",
        isMonthly: Bool = false,
        startDate: String? = nil
    ) {
        self.grantAmount = grantAmount
        self.creditsUsed = creditsUsed
        self.remainingAmount = remainingAmount
        self.currency = currency
        self.isMonthly = isMonthly
        self.startDate = startDate
    }
}

public struct BillingSnapshot: Hashable, Codable, Sendable {
    public let month: YearMonth
    public let currency: String
    public let grossCost: Double
    public let creditsTotal: Double
    public let totalNetCost: Double
    public let creditItems: [CreditItem]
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
        creditItems: [CreditItem] = [],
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
        self.creditItems = creditItems
        self.creditBalance = creditBalance
        self.projects = projects
        self.services = services
        self.fetchedAt = fetchedAt
    }
}
