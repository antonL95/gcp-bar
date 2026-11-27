import Foundation

public enum BigQueryValidationError: Error, Equatable, Sendable {
    case invalidTableReference(String)
}

public struct BigQueryTableReference: Equatable, Sendable {
    public let projectID: String
    public let datasetID: String
    public let tableID: String

    public init(rawValue: String) throws {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[A-Za-z0-9_-]+\.[A-Za-z0-9_]+\.[A-Za-z0-9_$-]+$"#
        guard trimmed.range(of: pattern, options: .regularExpression) != nil else {
            throw BigQueryValidationError.invalidTableReference(trimmed)
        }
        let parts = trimmed.split(separator: ".").map(String.init)
        guard parts.count == 3 else {
            throw BigQueryValidationError.invalidTableReference(trimmed)
        }
        self.projectID = parts[0]
        self.datasetID = parts[1]
        self.tableID = parts[2]
    }

    public var qualifiedSQLIdentifier: String {
        "`\(projectID).\(datasetID).\(tableID)`"
    }
}

public protocol BigQueryBillingFetching: Sendable {
    func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        accessToken: String
    ) async throws -> BillingSnapshot
}

public struct BigQueryBillingClient: BigQueryBillingFetching {
    private let httpClient: HTTPClient

    public init(httpClient: HTTPClient = URLSessionHTTPClient()) {
        self.httpClient = httpClient
    }

    public func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        accessToken: String
    ) async throws -> BillingSnapshot {
        let encodedProject = queryProjectID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? queryProjectID
        guard let url = URL(string: "https://bigquery.googleapis.com/bigquery/v2/projects/\(encodedProject)/queries") else {
            throw GCPAPIError.httpStatus(0, "Invalid BigQuery project ID")
        }

        let windowStart = month.startDateUTC.addingTimeInterval(-3 * 86_400)
        let windowEnd = month.endDateUTC.addingTimeInterval(3 * 86_400)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let sql = """
        SELECT
          project.id AS project_id,
          project.name AS project_name,
          service.description AS service_description,
          currency,
          SUM(cost) + IFNULL(SUM((SELECT SUM(c.amount) FROM UNNEST(credits) c)), 0) AS net_cost,
          SUM(usage.amount) AS usage_amount,
          ANY_VALUE(usage.unit) AS usage_unit
        FROM \(tableReference.qualifiedSQLIdentifier)
        WHERE invoice.month = @invoice_month
          AND usage_start_time >= TIMESTAMP(@window_start)
          AND usage_start_time < TIMESTAMP(@window_end)
        GROUP BY project_id, project_name, service_description, currency
        """

        let payload: [String: Any] = [
            "query": sql,
            "useLegacySql": false,
            "parameterMode": "NAMED",
            "queryParameters": [
                [
                    "name": "invoice_month",
                    "parameterType": ["type": "STRING"],
                    "parameterValue": ["value": month.invoiceMonth]
                ],
                [
                    "name": "window_start",
                    "parameterType": ["type": "STRING"],
                    "parameterValue": ["value": isoFormatter.string(from: windowStart)]
                ],
                [
                    "name": "window_end",
                    "parameterType": ["type": "STRING"],
                    "parameterValue": ["value": isoFormatter.string(from: windowEnd)]
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let response = try await httpClient.send(request)
        if let apiError = GCPAPIError.from(response: response) {
            throw apiError
        }

        let decoded = try JSONDecoder().decode(BigQueryQueryResponse.self, from: response.data)
        return buildSnapshot(from: decoded, month: month, fetchedAt: Date())
    }

    private func buildSnapshot(
        from response: BigQueryQueryResponse,
        month: YearMonth,
        fetchedAt: Date
    ) -> BillingSnapshot {
        var currency = "USD"
        var totalNetCost = 0.0

        struct ProjectAccumulator {
            let projectID: String?
            var projectName: String
            var netCost: Double
            var services: [String: ServiceAccumulator]
        }

        struct ServiceAccumulator {
            var serviceName: String
            var netCost: Double
            var usageAmount: Double
            var usageUnit: String?
        }

        var projectMap: [String: ProjectAccumulator] = [:]
        var serviceMap: [String: ServiceAccumulator] = [:]

        for row in response.rows ?? [] {
            guard row.f.count >= 7 else { continue }
            let projectID = row.f[0].v
            let rawProjectName = row.f[1].v
            let serviceName = row.f[2].v ?? "Other"
            if let rowCurrency = row.f[3].v, !rowCurrency.isEmpty {
                currency = rowCurrency
            }
            let netCost = row.f[4].v.flatMap(Double.init) ?? 0.0
            let usageAmount = row.f[5].v.flatMap(Double.init) ?? 0.0
            let usageUnit = row.f[6].v

            totalNetCost += netCost

            let projectKey = projectID ?? "__account_credits__"
            let displayProjectName: String
            if let projectID {
                displayProjectName = (rawProjectName?.isEmpty == false ? rawProjectName! : projectID)
            } else {
                displayProjectName = "Account Credits & Adjustments"
            }

            var projectEntry = projectMap[projectKey] ?? ProjectAccumulator(
                projectID: projectID,
                projectName: displayProjectName,
                netCost: 0.0,
                services: [:]
            )
            projectEntry.netCost += netCost

            var projectService = projectEntry.services[serviceName] ?? ServiceAccumulator(
                serviceName: serviceName,
                netCost: 0.0,
                usageAmount: 0.0,
                usageUnit: usageUnit
            )
            projectService.netCost += netCost
            projectService.usageAmount += usageAmount
            if projectService.usageUnit == nil {
                projectService.usageUnit = usageUnit
            }
            projectEntry.services[serviceName] = projectService
            projectMap[projectKey] = projectEntry

            var globalService = serviceMap[serviceName] ?? ServiceAccumulator(
                serviceName: serviceName,
                netCost: 0.0,
                usageAmount: 0.0,
                usageUnit: usageUnit
            )
            globalService.netCost += netCost
            if globalService.usageUnit == usageUnit {
                globalService.usageAmount += usageAmount
            } else if globalService.usageUnit == nil {
                globalService.usageUnit = usageUnit
                globalService.usageAmount = usageAmount
            }
            serviceMap[serviceName] = globalService
        }

        let projects: [ProjectSpend] = projectMap
            .map { key, entry in
                let childServices = entry.services.values
                    .map { svc in
                        let usage: UsageQuantity? = svc.usageUnit.flatMap { unit in
                            svc.usageAmount > 0 ? UsageQuantity(amount: svc.usageAmount, unit: unit) : nil
                        }
                        return ServiceSpend(
                            id: "\(key):\(svc.serviceName)",
                            serviceName: svc.serviceName,
                            netCost: svc.netCost,
                            usage: usage
                        )
                    }
                    .sorted { $0.netCost > $1.netCost }

                return ProjectSpend(
                    id: key,
                    projectID: entry.projectID,
                    projectName: entry.projectName,
                    netCost: entry.netCost,
                    services: childServices
                )
            }
            .sorted { lhs, rhs in
                if (lhs.projectID == nil) != (rhs.projectID == nil) {
                    return lhs.projectID != nil
                }
                return lhs.netCost > rhs.netCost
            }

        let services: [ServiceSpend] = serviceMap.values
            .map { svc in
                let usage: UsageQuantity? = svc.usageUnit.flatMap { unit in
                    svc.usageAmount > 0 ? UsageQuantity(amount: svc.usageAmount, unit: unit) : nil
                }
                return ServiceSpend(
                    id: svc.serviceName,
                    serviceName: svc.serviceName,
                    netCost: svc.netCost,
                    usage: usage
                )
            }
            .sorted { $0.netCost > $1.netCost }

        return BillingSnapshot(
            month: month,
            currency: currency,
            totalNetCost: totalNetCost,
            projects: projects,
            services: services,
            fetchedAt: fetchedAt
        )
    }

    private struct BigQueryQueryResponse: Decodable {
        struct Row: Decodable {
            struct Field: Decodable {
                let v: String?

                init(from decoder: Decoder) throws {
                    let container = try decoder.container(keyedBy: CodingKeys.self)
                    v = try container.decodeIfPresent(String.self, forKey: .v)
                }

                enum CodingKeys: String, CodingKey {
                    case v
                }
            }
            let f: [Field]
        }
        let rows: [Row]?
    }
}
