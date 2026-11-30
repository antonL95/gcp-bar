import Foundation

public enum BigQueryValidationError: Error, Equatable, Sendable {
    case invalidTableReference(String)
    case invalidCreditGrant
    case unexpectedColumnCount(expected: Int, actual: Int)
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
    func discoverBillingExportTable(
        preferredProjectID: String,
        accessToken: String
    ) async throws -> BigQueryTableReference?

    func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        creditGrant: CreditGrantConfig?,
        accessToken: String
    ) async throws -> BillingSnapshot
}

public extension BigQueryBillingFetching {
    func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        accessToken: String
    ) async throws -> BillingSnapshot {
        try await fetchMonthlyBilling(
            tableReference: tableReference,
            queryProjectID: queryProjectID,
            month: month,
            creditGrant: nil,
            accessToken: accessToken
        )
    }
}

public struct BigQueryBillingClient: BigQueryBillingFetching {
    private let httpClient: HTTPClient

    public init(httpClient: HTTPClient = URLSessionHTTPClient()) {
        self.httpClient = httpClient
    }

    public func discoverBillingExportTable(
        preferredProjectID: String,
        accessToken: String
    ) async throws -> BigQueryTableReference? {
        if let found = try await scanProjectForBillingExportTable(
            projectID: preferredProjectID,
            accessToken: accessToken
        ) {
            return found
        }

        let accessibleProjects = try await listAccessibleProjects(accessToken: accessToken)
        for projectID in accessibleProjects.prefix(10) where projectID != preferredProjectID {
            if let found = try? await scanProjectForBillingExportTable(
                projectID: projectID,
                accessToken: accessToken
            ) {
                return found
            }
        }
        return nil
    }

    private func listAccessibleProjects(accessToken: String) async throws -> [String] {
        guard let url = URL(string: "https://bigquery.googleapis.com/bigquery/v2/projects") else {
            return []
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let response = try await httpClient.send(request)
        if let apiError = GCPAPIError.from(response: response) {
            if case .unauthorized = apiError {
                throw apiError
            }
            return []
        }

        let decoded = try JSONDecoder().decode(BigQueryProjectsResponse.self, from: response.data)
        return (decoded.projects ?? []).compactMap { $0.id }
    }

    private func scanProjectForBillingExportTable(
        projectID: String,
        accessToken: String
    ) async throws -> BigQueryTableReference? {
        let encodedProject = try Self.validatedProjectPathSegment(projectID)
        guard let datasetsURL = URL(
            string: "https://bigquery.googleapis.com/bigquery/v2/projects/\(encodedProject)/datasets"
        ) else {
            return nil
        }

        var datasetsRequest = URLRequest(url: datasetsURL)
        datasetsRequest.httpMethod = "GET"
        datasetsRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let datasetsResponse = try await httpClient.send(datasetsRequest)
        if let apiError = GCPAPIError.from(response: datasetsResponse) {
            if case .unauthorized = apiError {
                throw apiError
            }
            return nil
        }

        let datasetsDecoded = try JSONDecoder().decode(BigQueryDatasetsResponse.self, from: datasetsResponse.data)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        var standardFallback: BigQueryTableReference?

        for dataset in datasetsDecoded.datasets ?? [] {
            let dsProject = dataset.datasetReference.projectId ?? projectID
            let dsID = dataset.datasetReference.datasetId
            guard let encodedDSProject = try? Self.validatedProjectPathSegment(dsProject),
                  let encodedDSID = dsID.addingPercentEncoding(withAllowedCharacters: allowed),
                  let tablesURL = URL(
                    string: "https://bigquery.googleapis.com/bigquery/v2/projects/\(encodedDSProject)/datasets/\(encodedDSID)/tables"
                  ) else {
                continue
            }

            var tablesRequest = URLRequest(url: tablesURL)
            tablesRequest.httpMethod = "GET"
            tablesRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

            let tablesResponse = try await httpClient.send(tablesRequest)
            guard (200...299).contains(tablesResponse.statusCode),
                  let tablesDecoded = try? JSONDecoder().decode(BigQueryTablesResponse.self, from: tablesResponse.data) else {
                continue
            }

            for table in tablesDecoded.tables ?? [] {
                let tableID = table.tableReference.tableId
                let tProject = table.tableReference.projectId ?? dsProject
                let tDataset = table.tableReference.datasetId ?? dsID
                let raw = "\(tProject).\(tDataset).\(tableID)"
                guard let ref = try? BigQueryTableReference(rawValue: raw) else {
                    continue
                }
                if tableID.hasPrefix("gcp_billing_export_resource_v1_") {
                    return ref
                }
                if tableID.hasPrefix("gcp_billing_export_v1_") && standardFallback == nil {
                    standardFallback = ref
                }
            }
        }

        return standardFallback
    }

    public func fetchMonthlyBilling(
        tableReference: BigQueryTableReference,
        queryProjectID: String,
        month: YearMonth,
        creditGrant: CreditGrantConfig? = nil,
        accessToken: String
    ) async throws -> BillingSnapshot {
        let encodedProject = try Self.validatedProjectPathSegment(queryProjectID)

        async let monthlyRowsTask: [BigQueryQueryResponse.Row] = fetchMonthlyRowsWithFallback(
            encodedProject: encodedProject,
            tableReference: tableReference,
            month: month,
            accessToken: accessToken
        )

        async let oneTimeBalanceTask: CreditBalance? = {
            guard let creditGrant,
                  creditGrant.mode == .oneTime,
                  let startDate = creditGrant.startDate else {
                return nil
            }
            return try await fetchOneTimeCreditBalanceWithFallback(
                encodedProject: encodedProject,
                tableReference: tableReference,
                amount: creditGrant.amount,
                startDate: startDate,
                accessToken: accessToken
            )
        }()

        let rows = try await monthlyRowsTask.map { try BillingCostRow(fields: $0.f.map(\.v)) }
        let oneTimeBalance = try await oneTimeBalanceTask
        let aggregate = BillingAggregate(rows: rows)

        let creditItems: [CreditItem]
        if abs(aggregate.creditsTotal) > 0.0001 {
            creditItems = (try? await fetchMonthlyCreditItemsWithFallback(
                encodedProject: encodedProject,
                tableReference: tableReference,
                month: month,
                accessToken: accessToken
            )) ?? []
        } else {
            creditItems = []
        }

        let resolvedBalance: CreditBalance?
        if let creditGrant, creditGrant.mode == .monthly {
            let promoSumUSD = creditItems
                .filter { $0.type.uppercased() == "PROMOTION" }
                .reduce(0.0) { $0 + $1.amountUSD }
            let rawUsedUSD = promoSumUSD < 0 ? -promoSumUSD : max(0.0, -aggregate.creditsTotalUSD)
            let remainingUSD = max(0.0, creditGrant.amount - rawUsedUSD)
            resolvedBalance = CreditBalance(
                grantAmount: creditGrant.amount,
                creditsUsed: rawUsedUSD,
                remainingAmount: remainingUSD,
                currency: "USD",
                isMonthly: true,
                startDate: nil
            )
        } else {
            resolvedBalance = oneTimeBalance
        }

        return BillingSnapshot(
            month: month,
            currency: aggregate.currency,
            grossCost: aggregate.grossCost,
            creditsTotal: aggregate.creditsTotal,
            totalNetCost: aggregate.totalNetCost,
            creditItems: creditItems,
            creditBalance: resolvedBalance,
            projects: aggregate.projects,
            services: aggregate.services,
            fetchedAt: Date()
        )
    }

    static func isPartitionFilterRejected(_ error: Error) -> Bool {
        guard case .httpStatus(400, let message) = error as? GCPAPIError else {
            return false
        }
        return message.contains("_PARTITIONTIME")
    }

    private func withPartitionFallback<T>(_ run: (Bool) async throws -> T) async throws -> T {
        do {
            return try await run(true)
        } catch where Self.isPartitionFilterRejected(error) {
            return try await run(false)
        }
    }

    private func fetchMonthlyCreditItemsWithFallback(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        month: YearMonth,
        accessToken: String
    ) async throws -> [CreditItem] {
        let rows = try await withPartitionFallback { usePartitionFilter in
            try await executeMonthlyCreditsQuery(
                encodedProject: encodedProject,
                tableReference: tableReference,
                month: month,
                usePartitionFilter: usePartitionFilter,
                accessToken: accessToken
            )
        }
        return try rows
            .compactMap { try CreditItem.creditItem(fields: $0.f.map(\.v)) }
            .sorted { $0.amount < $1.amount }
    }

    private func executeMonthlyCreditsQuery(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        month: YearMonth,
        usePartitionFilter: Bool,
        accessToken: String
    ) async throws -> [BigQueryQueryResponse.Row] {
        let partitionStart = month.startDateUTC.addingTimeInterval(-3 * 86_400)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let partitionClause = usePartitionFilter
            ? "\n  AND _PARTITIONTIME >= TIMESTAMP(@partition_start)"
            : ""

        let sql = """
        SELECT
          IFNULL(NULLIF(c.full_name, ''), IFNULL(NULLIF(c.name, ''), 'Credit')) AS credit_name,
          IFNULL(c.type, 'OTHER') AS credit_type,
          IFNULL(SUM(c.amount), 0) AS credit_amount,
          IFNULL(SUM(SAFE_DIVIDE(c.amount, IF(currency_conversion_rate > 0, currency_conversion_rate, 1))), 0) AS credit_amount_usd
        FROM \(tableReference.qualifiedSQLIdentifier), UNNEST(credits) AS c
        WHERE invoice.month = @invoice_month\(partitionClause)
        GROUP BY credit_name, credit_type
        """

        var queryParameters: [[String: Any]] = [
            [
                "name": "invoice_month",
                "parameterType": ["type": "STRING"],
                "parameterValue": ["value": month.invoiceMonth]
            ]
        ]
        if usePartitionFilter {
            queryParameters.append([
                "name": "partition_start",
                "parameterType": ["type": "STRING"],
                "parameterValue": ["value": isoFormatter.string(from: partitionStart)]
            ])
        }

        return try await runSQL(
            encodedProject: encodedProject,
            sql: sql,
            queryParameters: queryParameters,
            accessToken: accessToken
        )
    }

    private func fetchMonthlyRowsWithFallback(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        month: YearMonth,
        accessToken: String
    ) async throws -> [BigQueryQueryResponse.Row] {
        try await withPartitionFallback { usePartitionFilter in
            try await executeMonthlyQuery(
                encodedProject: encodedProject,
                tableReference: tableReference,
                month: month,
                usePartitionFilter: usePartitionFilter,
                accessToken: accessToken
            )
        }
    }

    private func fetchOneTimeCreditBalanceWithFallback(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        amount: Double,
        startDate: String,
        accessToken: String
    ) async throws -> CreditBalance {
        let rows = try await withPartitionFallback { usePartitionFilter in
            try await executeCreditGrantQuery(
                encodedProject: encodedProject,
                tableReference: tableReference,
                startDate: startDate,
                usePartitionFilter: usePartitionFilter,
                accessToken: accessToken
            )
        }

        let rawCredits = rows.first?.f.first?.v.flatMap(Double.init) ?? 0.0
        let creditsUsed = max(0.0, -rawCredits)
        let remaining = max(0.0, amount - creditsUsed)
        return CreditBalance(
            grantAmount: amount,
            creditsUsed: creditsUsed,
            remainingAmount: remaining,
            currency: "USD",
            isMonthly: false,
            startDate: startDate
        )
    }

    private func executeMonthlyQuery(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        month: YearMonth,
        usePartitionFilter: Bool,
        accessToken: String
    ) async throws -> [BigQueryQueryResponse.Row] {
        let partitionStart = month.startDateUTC.addingTimeInterval(-3 * 86_400)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let partitionClause = usePartitionFilter
            ? "\n  AND _PARTITIONTIME >= TIMESTAMP(@partition_start)"
            : ""

        let sql = """
        SELECT
          project.id AS project_id,
          project.name AS project_name,
          service.description AS service_description,
          currency,
          IFNULL(SUM(cost), 0) AS gross_cost,
          IFNULL(SUM((SELECT SUM(c.amount) FROM UNNEST(credits) c)), 0) AS credits_total,
          IFNULL(SUM(cost), 0) + IFNULL(SUM((SELECT SUM(c.amount) FROM UNNEST(credits) c)), 0) AS net_cost,
          SUM(usage.amount) AS usage_amount,
          usage.unit AS usage_unit,
          IFNULL(SUM(SAFE_DIVIDE((SELECT SUM(c.amount) FROM UNNEST(credits) c), IF(currency_conversion_rate > 0, currency_conversion_rate, 1))), 0) AS credits_total_usd
        FROM \(tableReference.qualifiedSQLIdentifier)
        WHERE invoice.month = @invoice_month\(partitionClause)
        GROUP BY project_id, project_name, service_description, currency, usage_unit
        """

        var queryParameters: [[String: Any]] = [
            [
                "name": "invoice_month",
                "parameterType": ["type": "STRING"],
                "parameterValue": ["value": month.invoiceMonth]
            ]
        ]
        if usePartitionFilter {
            queryParameters.append([
                "name": "partition_start",
                "parameterType": ["type": "STRING"],
                "parameterValue": ["value": isoFormatter.string(from: partitionStart)]
            ])
        }

        return try await runSQL(
            encodedProject: encodedProject,
            sql: sql,
            queryParameters: queryParameters,
            accessToken: accessToken
        )
    }

    private func executeCreditGrantQuery(
        encodedProject: String,
        tableReference: BigQueryTableReference,
        startDate: String,
        usePartitionFilter: Bool,
        accessToken: String
    ) async throws -> [BigQueryQueryResponse.Row] {
        let startTimestamp = "\(startDate)T00:00:00Z"
        let partitionClause = usePartitionFilter
            ? "\n  AND _PARTITIONTIME >= TIMESTAMP(@grant_start)"
            : ""

        let sql = """
        SELECT
          IFNULL(SUM(SAFE_DIVIDE((SELECT SUM(c.amount) FROM UNNEST(credits) c), IF(currency_conversion_rate > 0, currency_conversion_rate, 1))), 0) AS total_credits_usd
        FROM \(tableReference.qualifiedSQLIdentifier)
        WHERE usage_start_time >= TIMESTAMP(@grant_start)\(partitionClause)
        """

        let queryParameters: [[String: Any]] = [
            [
                "name": "grant_start",
                "parameterType": ["type": "STRING"],
                "parameterValue": ["value": startTimestamp]
            ]
        ]

        return try await runSQL(
            encodedProject: encodedProject,
            sql: sql,
            queryParameters: queryParameters,
            accessToken: accessToken
        )
    }

    private func runSQL(
        encodedProject: String,
        sql: String,
        queryParameters: [[String: Any]],
        accessToken: String
    ) async throws -> [BigQueryQueryResponse.Row] {
        guard let url = URL(string: "https://bigquery.googleapis.com/bigquery/v2/projects/\(encodedProject)/queries") else {
            throw GCPAPIError.invalidRequest("Invalid BigQuery project ID")
        }

        let payload: [String: Any] = [
            "query": sql,
            "useLegacySql": false,
            "timeoutMs": 30_000,
            "parameterMode": "NAMED",
            "queryParameters": queryParameters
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

        var page = try JSONDecoder().decode(BigQueryQueryResponse.self, from: response.data)
        try checkErrors(in: page)

        var pollAttempts = 0
        while page.jobComplete == false {
            guard let jobRef = page.jobReference, pollAttempts < 20 else {
                throw GCPAPIError.httpStatus(504, "BigQuery query timed out before completion")
            }
            pollAttempts += 1
            page = try await fetchQueryResultsPage(
                jobRef: jobRef,
                pageToken: nil,
                accessToken: accessToken
            )
            try checkErrors(in: page)
        }

        var allRows = page.rows ?? []
        var nextPageToken = page.pageToken
        while let token = nextPageToken, !token.isEmpty {
            guard let jobRef = page.jobReference else {
                break
            }
            page = try await fetchQueryResultsPage(
                jobRef: jobRef,
                pageToken: token,
                accessToken: accessToken
            )
            try checkErrors(in: page)
            if let rows = page.rows {
                allRows.append(contentsOf: rows)
            }
            nextPageToken = page.pageToken
        }

        return allRows
    }

    private func fetchQueryResultsPage(
        jobRef: BigQueryQueryResponse.JobReference,
        pageToken: String?,
        accessToken: String
    ) async throws -> BigQueryQueryResponse {
        let encodedProject = try Self.validatedProjectPathSegment(jobRef.projectId)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let encodedJobID = jobRef.jobId.addingPercentEncoding(withAllowedCharacters: allowed) ?? jobRef.jobId

        guard var components = URLComponents(
            string: "https://bigquery.googleapis.com/bigquery/v2/projects/\(encodedProject)/queries/\(encodedJobID)"
        ) else {
            throw GCPAPIError.invalidRequest("Invalid BigQuery job URL")
        }

        var queryItems: [URLQueryItem] = [URLQueryItem(name: "timeoutMs", value: "30000")]
        if let location = jobRef.location, !location.isEmpty {
            queryItems.append(URLQueryItem(name: "location", value: location))
        }
        if let pageToken {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        components.queryItems = queryItems

        guard let url = components.url else {
            throw GCPAPIError.invalidRequest("Invalid BigQuery job URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let response = try await httpClient.send(request)
        if let apiError = GCPAPIError.from(response: response) {
            throw apiError
        }
        return try JSONDecoder().decode(BigQueryQueryResponse.self, from: response.data)
    }

    private func checkErrors(in page: BigQueryQueryResponse) throws {
        if let firstError = page.errors?.first {
            throw GCPAPIError.httpStatus(400, firstError.message ?? "BigQuery query error")
        }
    }

    private static func validatedProjectPathSegment(_ projectID: String) throws -> String {
        let trimmed = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[A-Za-z0-9:._-]+$"#
        guard !trimmed.isEmpty,
              !trimmed.contains(".."),
              trimmed.range(of: pattern, options: .regularExpression) != nil else {
            throw GCPAPIError.invalidRequest("Invalid GCP project ID")
        }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw GCPAPIError.invalidRequest("Invalid GCP project ID")
        }
        return encoded
    }

    private struct BigQueryQueryResponse: Decodable {
        struct JobReference: Decodable {
            let projectId: String
            let jobId: String
            let location: String?
        }
        struct JobError: Decodable {
            let message: String?
        }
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
        let jobComplete: Bool?
        let jobReference: JobReference?
        let pageToken: String?
        let errors: [JobError]?
        let rows: [Row]?
    }

    private struct BigQueryProjectsResponse: Decodable {
        struct ProjectItem: Decodable {
            let id: String?
        }
        let projects: [ProjectItem]?
    }

    private struct BigQueryDatasetsResponse: Decodable {
        struct DatasetItem: Decodable {
            struct Reference: Decodable {
                let projectId: String?
                let datasetId: String
            }
            let datasetReference: Reference
        }
        let datasets: [DatasetItem]?
    }

    private struct BigQueryTablesResponse: Decodable {
        struct TableItem: Decodable {
            struct Reference: Decodable {
                let projectId: String?
                let datasetId: String?
                let tableId: String
            }
            let tableReference: Reference
        }
        let tables: [TableItem]?
    }
}
