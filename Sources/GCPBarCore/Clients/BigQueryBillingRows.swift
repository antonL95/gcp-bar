import Foundation

struct BillingCostRow: Equatable {
    static let columnCount = 10

    let projectID: String?
    let projectName: String?
    let serviceName: String
    let currency: String?
    let grossCost: Double
    let credits: Double
    let netCost: Double
    let usageAmount: Double
    let usageUnit: String?
    let creditsUSD: Double

    init(fields: [String?]) throws {
        guard fields.count == Self.columnCount else {
            throw BigQueryValidationError.unexpectedColumnCount(expected: Self.columnCount, actual: fields.count)
        }
        projectID = fields[0]
        projectName = fields[1]
        serviceName = fields[2] ?? "Other"
        currency = fields[3]
        grossCost = fields[4].flatMap(Double.init) ?? 0.0
        credits = fields[5].flatMap(Double.init) ?? 0.0
        netCost = fields[6].flatMap(Double.init) ?? (grossCost + credits)
        usageAmount = fields[7].flatMap(Double.init) ?? 0.0
        usageUnit = fields[8]
        creditsUSD = fields[9].flatMap(Double.init) ?? 0.0
    }
}

extension CreditItem {
    static let queryColumnCount = 4

    static func creditItem(fields: [String?]) throws -> CreditItem? {
        guard fields.count == queryColumnCount else {
            throw BigQueryValidationError.unexpectedColumnCount(expected: queryColumnCount, actual: fields.count)
        }
        let name = fields[0].flatMap { $0.isEmpty ? nil : $0 } ?? "Credit"
        let type = fields[1].flatMap { $0.isEmpty ? nil : $0 } ?? "OTHER"
        let amount = fields[2].flatMap(Double.init) ?? 0.0
        let amountUSD = fields[3].flatMap(Double.init) ?? 0.0
        guard abs(amount) > 0.0001 else { return nil }
        return CreditItem(id: "\(type):\(name)", name: name, type: type, amount: amount, amountUSD: amountUSD)
    }
}

struct BillingAggregate {
    let currency: String
    let grossCost: Double
    let creditsTotal: Double
    let creditsTotalUSD: Double
    let totalNetCost: Double
    let projects: [ProjectSpend]
    let services: [ServiceSpend]

    private static let accountCreditsKey = "__account_credits__"

    private struct ServiceAccumulator {
        let serviceName: String
        var grossCost = 0.0
        var netCost = 0.0
        var usageByUnit: [String: (amount: Double, cost: Double)] = [:]

        mutating func accumulate(_ row: BillingCostRow) {
            grossCost += row.grossCost
            netCost += row.netCost
            if let unit = row.usageUnit, !unit.isEmpty, row.usageAmount > 0 {
                let existing = usageByUnit[unit] ?? (0.0, 0.0)
                usageByUnit[unit] = (
                    existing.amount + row.usageAmount,
                    existing.cost + max(abs(row.netCost), abs(row.grossCost))
                )
            }
        }

        func spend(id: String) -> ServiceSpend {
            ServiceSpend(id: id, serviceName: serviceName, grossCost: grossCost, netCost: netCost, usage: primaryUsage)
        }

        private var primaryUsage: UsageQuantity? {
            guard let top = usageByUnit.max(by: { $0.value.cost < $1.value.cost }),
                  top.value.amount > 0 else {
                return nil
            }
            return UsageQuantity(amount: top.value.amount, unit: top.key)
        }
    }

    private struct ProjectAccumulator {
        let projectID: String?
        let projectName: String
        var grossCost = 0.0
        var netCost = 0.0
        var services: [String: ServiceAccumulator] = [:]
    }

    init(rows: [BillingCostRow]) {
        var currency = "USD"
        var grossCost = 0.0
        var creditsTotal = 0.0
        var creditsTotalUSD = 0.0
        var totalNetCost = 0.0
        var projectMap: [String: ProjectAccumulator] = [:]
        var serviceMap: [String: ServiceAccumulator] = [:]

        for row in rows {
            if let rowCurrency = row.currency, !rowCurrency.isEmpty {
                currency = rowCurrency
            }
            grossCost += row.grossCost
            creditsTotal += row.credits
            creditsTotalUSD += row.creditsUSD
            totalNetCost += row.netCost

            let projectKey = row.projectID ?? Self.accountCreditsKey
            var project = projectMap[projectKey] ?? ProjectAccumulator(
                projectID: row.projectID,
                projectName: Self.displayName(projectID: row.projectID, projectName: row.projectName)
            )
            project.grossCost += row.grossCost
            project.netCost += row.netCost
            project.services[row.serviceName, default: ServiceAccumulator(serviceName: row.serviceName)].accumulate(row)
            projectMap[projectKey] = project

            serviceMap[row.serviceName, default: ServiceAccumulator(serviceName: row.serviceName)].accumulate(row)
        }

        self.currency = currency
        self.grossCost = grossCost
        self.creditsTotal = creditsTotal
        self.creditsTotalUSD = creditsTotalUSD
        self.totalNetCost = totalNetCost
        self.projects = projectMap
            .compactMap { key, entry -> ProjectSpend? in
                if entry.projectID == nil && abs(entry.netCost) < 0.0001 && abs(entry.grossCost) < 0.0001 {
                    return nil
                }
                return ProjectSpend(
                    id: key,
                    projectID: entry.projectID,
                    projectName: entry.projectName,
                    grossCost: entry.grossCost,
                    netCost: entry.netCost,
                    services: entry.services.values
                        .map { $0.spend(id: "\(key):\($0.serviceName)") }
                        .sorted(by: Self.costDescending)
                )
            }
            .sorted { lhs, rhs in
                if (lhs.projectID == nil) != (rhs.projectID == nil) {
                    return lhs.projectID != nil
                }
                if abs(lhs.netCost - rhs.netCost) > 0.0001 {
                    return lhs.netCost > rhs.netCost
                }
                return lhs.grossCost > rhs.grossCost
            }
        self.services = serviceMap.values
            .map { $0.spend(id: $0.serviceName) }
            .sorted(by: Self.costDescending)
    }

    private static func displayName(projectID: String?, projectName: String?) -> String {
        guard let projectID else {
            return "Account Credits & Adjustments"
        }
        if let projectName, !projectName.isEmpty {
            return projectName
        }
        return projectID
    }

    private static func costDescending(_ lhs: ServiceSpend, _ rhs: ServiceSpend) -> Bool {
        if abs(lhs.netCost - rhs.netCost) > 0.0001 {
            return lhs.netCost > rhs.netCost
        }
        return lhs.grossCost > rhs.grossCost
    }
}
