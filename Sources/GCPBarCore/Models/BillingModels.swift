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

    public init(id: String, name: String, type: String, amount: Double, amountUSD: Double) {
        self.id = id
        self.name = name
        self.type = type
        self.amount = amount
        self.amountUSD = amountUSD
    }
}

public enum CreditGrantConfig: Hashable, Codable, Sendable {
    case monthly(amount: Double)
    case oneTime(amount: Double, startDate: String)

    public init(mode: CreditGrantMode, amount: Double, startDate: String?) throws {
        guard amount > 0 else {
            throw BigQueryValidationError.invalidCreditGrant
        }
        switch mode {
        case .monthly:
            self = .monthly(amount: amount)
        case .oneTime:
            let trimmed = startDate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard Self.isValidDate(trimmed) else {
                throw BigQueryValidationError.invalidCreditGrant
            }
            self = .oneTime(amount: amount, startDate: trimmed)
        }
    }

    public var mode: CreditGrantMode {
        switch self {
        case .monthly: return .monthly
        case .oneTime: return .oneTime
        }
    }

    public var amount: Double {
        switch self {
        case .monthly(let amount), .oneTime(let amount, _): return amount
        }
    }

    public var startDate: String? {
        switch self {
        case .monthly: return nil
        case .oneTime(_, let startDate): return startDate
        }
    }

    private static func isValidDate(_ value: String) -> Bool {
        guard value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else {
            return false
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value) != nil
    }
}

public struct CreditBalance: Hashable, Codable, Sendable {
    public let grant: CreditGrantConfig
    public let creditsUsed: Double

    public init(grant: CreditGrantConfig, creditsUsed: Double) {
        self.grant = grant
        self.creditsUsed = creditsUsed
    }

    public var remainingAmount: Double {
        max(0.0, grant.amount - creditsUsed)
    }

    public var currency: String {
        "USD"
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
