import XCTest
@testable import GCPBarCore

private actor StubHTTPClient: HTTPClient {
    var handler: @Sendable (URLRequest) throws -> HTTPResponse
    private(set) var requests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try handler(request)
    }
}

final class BigQueryBillingClientTests: XCTestCase {
    func testInvalidTableReferenceRejectedBeforeNetworkCall() async throws {
        let invalidInputs = [
            "bad-table",
            "only.two",
            "a.b; DROP TABLE x",
            "proj.ds.`tbl`",
            ""
        ]

        for raw in invalidInputs {
            XCTAssertThrowsError(try BigQueryTableReference(rawValue: raw)) { error in
                guard case BigQueryValidationError.invalidTableReference = error else {
                    XCTFail("Expected invalidTableReference for \(raw), got \(error)")
                    return
                }
            }
        }
    }

    func testWholeAccountBreakdownWithProjectsServicesAndNullProjectCredits() async throws {
        let responseJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Project Alpha" },
                { "v": "Compute Engine" },
                { "v": "USD" },
                { "v": "10.00" },
                { "v": "-1.90" },
                { "v": "8.10" },
                { "v": "120.5" },
                { "v": "seconds" },
                { "v": "-1.90" }
              ]
            },
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Project Alpha" },
                { "v": "Cloud Run" },
                { "v": "USD" },
                { "v": "4.05" },
                { "v": "0" },
                { "v": "4.05" },
                { "v": "50000" },
                { "v": "requests" },
                { "v": "0" }
              ]
            },
            {
              "f": [
                { "v": "proj-b" },
                { "v": "Project Beta" },
                { "v": "Cloud Storage" },
                { "v": "USD" },
                { "v": "2.17" },
                { "v": "0" },
                { "v": "2.17" },
                { "v": "12.0" },
                { "v": "byte-seconds" },
                { "v": "0" }
              ]
            },
            {
              "f": [
                { "v": null },
                { "v": null },
                { "v": "Account Credits" },
                { "v": "USD" },
                { "v": "0" },
                { "v": "-1.50" },
                { "v": "-1.50" },
                { "v": "0" },
                { "v": null },
                { "v": "-1.50" }
              ]
            }
          ]
        }
        """

        let http = StubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(responseJSON.utf8))
        }
        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: nil,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.currency, "USD")
        XCTAssertEqual(snapshot.grossCost, 16.22, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditsTotal, -3.40, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalNetCost, 12.82, accuracy: 0.001)
        XCTAssertNil(snapshot.creditBalance)
        XCTAssertEqual(snapshot.projects.count, 3)

        XCTAssertEqual(snapshot.projects[0].projectID, "proj-a")
        XCTAssertEqual(snapshot.projects[0].projectName, "Project Alpha")
        XCTAssertEqual(snapshot.projects[0].netCost, 12.15, accuracy: 0.001)
        XCTAssertEqual(snapshot.projects[0].services.count, 2)

        XCTAssertEqual(snapshot.projects[1].projectID, "proj-b")
        XCTAssertEqual(snapshot.projects[1].netCost, 2.17, accuracy: 0.001)

        XCTAssertNil(snapshot.projects[2].projectID)
        XCTAssertEqual(snapshot.projects[2].projectName, "Account Credits & Adjustments")
        XCTAssertEqual(snapshot.projects[2].netCost, -1.50, accuracy: 0.001)

        XCTAssertEqual(snapshot.services.first?.serviceName, "Compute Engine")
        XCTAssertEqual(snapshot.services.first?.netCost ?? 0, 8.10, accuracy: 0.001)
        XCTAssertEqual(snapshot.services.first?.usage, UsageQuantity(amount: 120.5, unit: "seconds"))

        let requests = await http.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(
            requests[0].url?.absoluteString,
            "https://bigquery.googleapis.com/bigquery/v2/projects/query-proj/queries"
        )
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer ya29.token")

        let bodyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(requests[0].httpBody)) as? [String: Any]
        )
        XCTAssertEqual(bodyObject["useLegacySql"] as? Bool, false)
        let query = try XCTUnwrap(bodyObject["query"] as? String)
        XCTAssertTrue(query.contains("`billing-proj.billing_export.gcp_billing_export_v1_123456`"))
        XCTAssertTrue(query.contains("invoice.month = @invoice_month"))
        XCTAssertTrue(query.contains("_PARTITIONTIME >="))
        XCTAssertTrue(query.contains("IFNULL(SUM(cost), 0)"))
        XCTAssertTrue(query.contains("GROUP BY project_id, project_name, service_description, currency, usage_unit"))
    }

    func testComputesRemainingCreditBalanceWhenGrantConfigured() async throws {
        let monthlyJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Alpha" },
                { "v": "Compute Engine" },
                { "v": "USD" },
                { "v": "12.00" },
                { "v": "-12.00" },
                { "v": "0.00" },
                { "v": "60" },
                { "v": "seconds" },
                { "v": "-12.00" }
              ]
            }
          ]
        }
        """
        let grantCreditsJSON = """
        {
          "jobComplete": true,
          "rows": [
            { "f": [{ "v": "-42.50" }] }
          ]
        }
        """

        let http = StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("@grant_start") {
                return HTTPResponse(statusCode: 200, data: Data(grantCreditsJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let grant = CreditGrantConfig.oneTime(amount: 300.0, startDate: "2026-10-01")

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: grant,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.grossCost, 12.00, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditsTotal, -12.00, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalNetCost, 0.00, accuracy: 0.001)
        let balance = try XCTUnwrap(snapshot.creditBalance)
        XCTAssertEqual(balance.grant.amount, 300.0, accuracy: 0.001)
        XCTAssertEqual(balance.creditsUsed, 42.50, accuracy: 0.001)
        XCTAssertEqual(balance.remainingAmount, 257.50, accuracy: 0.001)
        XCTAssertEqual(balance.grant, .oneTime(amount: 300.0, startDate: "2026-10-01"))
        XCTAssertEqual(snapshot.projects[0].grossCost, 12.00, accuracy: 0.001)
        XCTAssertEqual(snapshot.services[0].grossCost, 12.00, accuracy: 0.001)
    }

    func testFetchesCreditBreakdownAndComputesMonthlyRecurringCreditBalance() async throws {
        let monthlyJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Alpha" },
                { "v": "Compute Engine" },
                { "v": "USD" },
                { "v": "8.50" },
                { "v": "-8.50" },
                { "v": "0.00" },
                { "v": "60" },
                { "v": "seconds" },
                { "v": "-8.50" }
              ]
            }
          ]
        }
        """
        let creditsBreakdownJSON = """
        {
          "jobComplete": true,
          "rows": [
            { "f": [{ "v": "Google AI Pro Monthly Credit" }, { "v": "PROMOTION" }, { "v": "-6.50" }, { "v": "-6.50" }] },
            { "f": [{ "v": "Free Tier" }, { "v": "FREE_TIER" }, { "v": "-2.00" }, { "v": "-2.00" }] }
          ]
        }
        """

        let http = StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("credit_type") {
                return HTTPResponse(statusCode: 200, data: Data(creditsBreakdownJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let grant = CreditGrantConfig.monthly(amount: 10.0)

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: grant,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.creditItems.count, 2)
        XCTAssertEqual(snapshot.creditItems[0].name, "Google AI Pro Monthly Credit")
        XCTAssertEqual(snapshot.creditItems[0].type, "PROMOTION")
        XCTAssertEqual(snapshot.creditItems[0].amount, -6.50, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditItems[1].name, "Free Tier")

        let balance = try XCTUnwrap(snapshot.creditBalance)
        XCTAssertEqual(balance.grant, .monthly(amount: 10.0))
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.grant.amount, 10.0, accuracy: 0.001)
        XCTAssertEqual(balance.creditsUsed, 6.50, accuracy: 0.001)
        XCTAssertEqual(balance.remainingAmount, 3.50, accuracy: 0.001)
    }

    func testTracksMonthlyUSDCreditGrantSeparatelyFromNonUSDBillingCurrency() async throws {
        let monthlyJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Alpha" },
                { "v": "Compute Engine" },
                { "v": "CZK" },
                { "v": "240.00" },
                { "v": "-240.00" },
                { "v": "0.00" },
                { "v": "60" },
                { "v": "seconds" },
                { "v": "-10.00" }
              ]
            }
          ]
        }
        """
        let creditsBreakdownJSON = """
        {
          "jobComplete": true,
          "rows": [
            { "f": [{ "v": "Google AI Pro Monthly Credit" }, { "v": "PROMOTION" }, { "v": "-192.00" }, { "v": "-8.00" }] },
            { "f": [{ "v": "Free Tier" }, { "v": "FREE_TIER" }, { "v": "-48.00" }, { "v": "-2.00" }] }
          ]
        }
        """

        let http = StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("credit_type") {
                return HTTPResponse(statusCode: 200, data: Data(creditsBreakdownJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let grant = CreditGrantConfig.monthly(amount: 30.0)

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: grant,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.currency, "CZK")
        XCTAssertEqual(snapshot.grossCost, 240.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditsTotal, -240.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalNetCost, 0.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditItems[0].amount, -192.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditItems[0].amountUSD, -8.0, accuracy: 0.001)

        let balance = try XCTUnwrap(snapshot.creditBalance)
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.grant.amount, 30.0, accuracy: 0.001)
        XCTAssertEqual(balance.creditsUsed, 8.0, accuracy: 0.001)
        XCTAssertEqual(balance.remainingAmount, 22.0, accuracy: 0.001)

        let requests = await http.requests
        let queries = requests.compactMap { request -> String? in
            guard let body = request.httpBody,
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                return nil
            }
            return obj["query"] as? String
        }
        XCTAssertEqual(queries.count, 2)
        XCTAssertTrue(queries.allSatisfy { $0.contains("currency_conversion_rate") })
    }

    func testMonthlyUSDCreditFallbackUsesCreditsTotalUSDWhenNoPromotionItems() async throws {
        let monthlyJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Alpha" },
                { "v": "Compute Engine" },
                { "v": "CZK" },
                { "v": "240.00" },
                { "v": "-240.00" },
                { "v": "0.00" },
                { "v": "60" },
                { "v": "seconds" },
                { "v": "-10.00" }
              ]
            }
          ]
        }
        """
        let emptyCreditsJSON = """
        {
          "jobComplete": true,
          "rows": []
        }
        """

        let http = StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("credit_type") {
                return HTTPResponse(statusCode: 200, data: Data(emptyCreditsJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let grant = CreditGrantConfig.monthly(amount: 30.0)

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: grant,
            accessToken: "ya29.token"
        )

        let balance = try XCTUnwrap(snapshot.creditBalance)
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.creditsUsed, 10.0, accuracy: 0.001)
        XCTAssertEqual(balance.remainingAmount, 20.0, accuracy: 0.001)
    }

    private func billingStub(
        credits: Double = -240,
        creditItems: Result<HTTPResponse, any Error>
    ) -> StubHTTPClient {
        let monthlyJSON = """
        {"jobComplete":true,"rows":[{"f":[{"v":"proj-a"},{"v":"Alpha"},{"v":"Compute Engine"},{"v":"CZK"},\
        {"v":"300"},{"v":"\(credits)"},{"v":"\(300 + credits)"},{"v":"60"},{"v":"seconds"},{"v":"\(credits / 24)"}]}]}
        """
        return StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("credit_type") {
                return try creditItems.get()
            }
            if body.contains("@grant_start") {
                return HTTPResponse(statusCode: 200, data: Data(#"{"jobComplete":true,"rows":[{"f":[{"v":"-12.5"}]}]}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }
    }

    private func fetchBilling(
        _ http: StubHTTPClient,
        creditGrant: CreditGrantConfig?
    ) async throws -> BillingSnapshot {
        try await BigQueryBillingClient(httpClient: http).fetchMonthlyBilling(
            tableReference: try BigQueryTableReference(rawValue: "p.d.t"),
            queryProjectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            creditGrant: creditGrant,
            accessToken: "t"
        )
    }

    func testMonthlyBalanceIsHiddenWhenCreditItemsFail() async throws {
        let snapshot = try await fetchBilling(
            billingStub(creditItems: status(500, "down")),
            creditGrant: .monthly(amount: 30)
        )

        XCTAssertNil(snapshot.creditBalance)
        XCTAssertEqual(snapshot.creditItems, [])
        XCTAssertEqual(snapshot.grossCost, 300, accuracy: 0.001)
        XCTAssertEqual(snapshot.creditsTotal, -240, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalNetCost, 60, accuracy: 0.001)
    }

    func testMonthlyBalanceFallsBackToAllCreditsWithoutPromotions() async throws {
        let discount = #"{"jobComplete":true,"rows":[{"f":[{"v":"Sustained use"},{"v":"SUSTAINED_USAGE_DISCOUNT"},{"v":"-240"},{"v":"-10"}]}]}"#
        let snapshot = try await fetchBilling(
            billingStub(creditItems: status(200, discount)),
            creditGrant: .monthly(amount: 30)
        )

        XCTAssertEqual(snapshot.creditItems.count, 1)
        XCTAssertEqual(snapshot.creditBalance, CreditBalance(grant: .monthly(amount: 30), creditsUsed: 10))
    }

    func testMonthWithoutCreditsShowsFullMonthlyBalanceWithoutCreditItemsQuery() async throws {
        let http = billingStub(credits: 0, creditItems: status(500, "down"))
        let snapshot = try await fetchBilling(http, creditGrant: .monthly(amount: 30))

        XCTAssertEqual(snapshot.creditBalance?.remainingAmount, 30)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testCreditItemsFailureLeavesOtherGrantsUnchanged() async throws {
        let http = billingStub(creditItems: status(500, "down"))
        let oneTime = CreditGrantConfig.oneTime(amount: 300, startDate: "2026-10-01")

        let withOneTime = try await fetchBilling(http, creditGrant: oneTime)
        XCTAssertEqual(withOneTime.creditBalance, CreditBalance(grant: oneTime, creditsUsed: 12.5))

        let withoutGrant = try await fetchBilling(http, creditGrant: nil)
        XCTAssertNil(withoutGrant.creditBalance)
        XCTAssertEqual(withoutGrant.totalNetCost, 60, accuracy: 0.001)
    }

    func testOneTimeUSDCreditGrantQueryConvertsUsingCurrencyConversionRate() async throws {
        let monthlyJSON = """
        {
          "jobComplete": true,
          "rows": [
            {
              "f": [
                { "v": "proj-a" },
                { "v": "Alpha" },
                { "v": "Compute Engine" },
                { "v": "CZK" },
                { "v": "240.00" },
                { "v": "-240.00" },
                { "v": "0.00" },
                { "v": "60" },
                { "v": "seconds" },
                { "v": "-10.00" }
              ]
            }
          ]
        }
        """
        let grantCreditsUSDJSON = """
        {
          "jobComplete": true,
          "rows": [
            { "f": [{ "v": "-12.50" }] }
          ]
        }
        """

        let http = StubHTTPClient { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("@grant_start") {
                return HTTPResponse(statusCode: 200, data: Data(grantCreditsUSDJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(monthlyJSON.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let grant = CreditGrantConfig.oneTime(amount: 300.0, startDate: "2026-10-01")

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            creditGrant: grant,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.currency, "CZK")
        let balance = try XCTUnwrap(snapshot.creditBalance)
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.grant.amount, 300.0, accuracy: 0.001)
        XCTAssertEqual(balance.creditsUsed, 12.50, accuracy: 0.001)
        XCTAssertEqual(balance.remainingAmount, 287.50, accuracy: 0.001)

        let requests = await http.requests
        let grantQuery = requests.compactMap { request -> String? in
            guard let body = request.httpBody,
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let sql = obj["query"] as? String,
                  sql.contains("@grant_start") else {
                return nil
            }
            return sql
        }.first
        XCTAssertTrue(try XCTUnwrap(grantQuery).contains("currency_conversion_rate"))
    }

    func testAutoDiscoversBillingExportTableAcrossAccessibleProjects() async throws {
        let http = StubHTTPClient { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/projects/proj-a/datasets") {
                return HTTPResponse(statusCode: 200, data: Data(#"{"datasets":[]}"#.utf8))
            }
            if path.hasSuffix("/bigquery/v2/projects") {
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(#"{"projects":[{"id":"proj-a"},{"id":"billing-proj"}]}"#.utf8)
                )
            }
            if path.hasSuffix("/projects/billing-proj/datasets") {
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(#"{"datasets":[{"datasetReference":{"projectId":"billing-proj","datasetId":"billing_export"}}]}"#.utf8)
                )
            }
            if path.hasSuffix("/projects/billing-proj/datasets/billing_export/tables") {
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(#"{"tables":[{"tableReference":{"projectId":"billing-proj","datasetId":"billing_export","tableId":"gcp_billing_export_v1_123456"}}]}"#.utf8)
                )
            }
            return HTTPResponse(statusCode: 404, data: Data())
        }

        let client = BigQueryBillingClient(httpClient: http)
        let discovered = try await client.discoverBillingExportTable(
            preferredProjectID: "proj-a",
            accessToken: "ya29.token"
        )

        XCTAssertEqual(
            discovered,
            try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        )
    }

    private func discover(
        preferredProjectID: String = "proj-a",
        _ http: StubHTTPClient
    ) async throws -> BigQueryTableReference? {
        try await BigQueryBillingClient(httpClient: http).discoverBillingExportTable(
            preferredProjectID: preferredProjectID,
            accessToken: "ya29.token"
        )
    }

    private func discoveryStub(
        _ responses: [String: Result<HTTPResponse, any Error>]
    ) -> StubHTTPClient {
        StubHTTPClient { request in
            let path = request.url?.path ?? ""
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            let pageToken = query?.first { $0.name == "pageToken" }?.value
            let key = path.replacingOccurrences(of: "/bigquery/v2/projects", with: "")
                + (pageToken.map { "#\($0)" } ?? "")
            return try responses[key]?.get() ?? HTTPResponse(statusCode: 404, data: Data())
        }
    }

    private func status(_ code: Int, _ message: String = "") -> Result<HTTPResponse, any Error> {
        .success(HTTPResponse(statusCode: code, data: Data(message.utf8)))
    }

    private func projects(_ ids: String...) -> Result<HTTPResponse, any Error> {
        let items = ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ",")
        return status(200, #"{"projects":[\#(items)]}"#)
    }

    private func nextPageField(_ token: String?) -> String {
        token.map { #","nextPageToken":"\#($0)""# } ?? ""
    }

    private func datasets(_ ids: String..., next: String? = nil) -> Result<HTTPResponse, any Error> {
        let items = ids.map { #"{"datasetReference":{"datasetId":"\#($0)"}}"# }.joined(separator: ",")
        return status(200, #"{"datasets":[\#(items)]\#(nextPageField(next))}"#)
    }

    private func tables(_ ids: String..., next: String? = nil) -> Result<HTTPResponse, any Error> {
        let items = ids.map { #"{"tableReference":{"tableId":"\#($0)"}}"# }.joined(separator: ",")
        return status(200, #"{"tables":[\#(items)]\#(nextPageField(next))}"#)
    }

    private func assertDiscoveryThrows(
        _ expected: GCPAPIError,
        _ http: StubHTTPClient,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            let found = try await discover(http)
            XCTFail("Expected \(expected), got \(String(describing: found))", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? GCPAPIError, expected, file: file, line: line)
        }
    }

    func testDiscoveryThrowsWhenDatasetsReturn503() async {
        await assertDiscoveryThrows(.httpStatus(503, "down"), discoveryStub([
            "": projects("proj-a"),
            "/proj-a/datasets": status(503, "down"),
        ]))
    }

    func testDiscoveryThrowsWhenTablesReturn503() async {
        await assertDiscoveryThrows(.httpStatus(503, "down"), discoveryStub([
            "": projects("proj-a"),
            "/proj-a/datasets": datasets("one"),
            "/proj-a/datasets/one/tables": status(503, "down"),
        ]))
    }

    func testDiscoveryThrowsWhenProjectListReturns429() async {
        await assertDiscoveryThrows(.httpStatus(429, "slow down"), discoveryStub([
            "": status(429, "slow down"),
            "/proj-a/datasets": datasets(),
        ]))
    }

    func testDiscoveryThrowsTheFirstFailure() async {
        await assertDiscoveryThrows(.httpStatus(503, "first"), discoveryStub([
            "": projects("proj-a", "proj-b"),
            "/proj-a/datasets": datasets("one", "two"),
            "/proj-a/datasets/one/tables": status(503, "first"),
            "/proj-a/datasets/two/tables": status(500, "second"),
            "/proj-b/datasets": status(502, "third"),
        ]))
    }

    func testDiscoveryRethrowsUnauthorizedAfterEarlierFailure() async throws {
        let http = discoveryStub([
            "": projects("proj-a", "proj-b", "proj-c"),
            "/proj-a/datasets": status(503, "down"),
            "/proj-b/datasets": status(401),
        ])
        await assertDiscoveryThrows(.unauthorized, http)
        let requests = await http.requests
        XCTAssertEqual(requests.count, 3)
    }

    func testDiscoveryStopsOnUnauthorizedOrCancellationAtEveryLevel() async {
        let stops: [Result<HTTPResponse, any Error>] = [
            status(401),
            .failure(CancellationError()),
            .failure(URLError(.cancelled)),
        ]
        for stop in stops {
            let levels: [(requests: Int, responses: [String: Result<HTTPResponse, any Error>])] = [
                (1, ["/proj-a/datasets": stop]),
                (2, ["/proj-a/datasets": datasets("one", "two"), "/proj-a/datasets/one/tables": stop]),
                (2, ["/proj-a/datasets": datasets("one", next: "d2"), "/proj-a/datasets#d2": stop]),
                (3, [
                    "/proj-a/datasets": datasets("one", "two"),
                    "/proj-a/datasets/one/tables": tables("other", next: "t2"),
                    "/proj-a/datasets/one/tables#t2": stop,
                ]),
                (2, ["/proj-a/datasets": datasets(), "": stop]),
                (3, ["/proj-a/datasets": datasets(), "": projects("proj-b", "proj-c"), "/proj-b/datasets": stop]),
                (4, [
                    "/proj-a/datasets": datasets(),
                    "": projects("proj-b", "proj-c"),
                    "/proj-b/datasets": datasets("one", "two"),
                    "/proj-b/datasets/one/tables": stop,
                ]),
            ]
            for level in levels {
                let http = discoveryStub(level.responses)
                do {
                    let found = try await discover(http)
                    XCTFail("Expected \(stop) to be rethrown, got \(String(describing: found))")
                } catch {
                    XCTAssertTrue(
                        error is CancellationError
                            || (error as? URLError)?.code == .cancelled
                            || error as? GCPAPIError == .unauthorized,
                        "Unexpected error \(error)"
                    )
                }
                let requests = await http.requests
                XCTAssertEqual(requests.count, level.requests, "Search continued after \(stop)")
            }
        }
    }

    func testDiscoveryReturnsNilWhenForbidden() async throws {
        for code in [400, 403, 404] {
            let found = try await discover(discoveryStub([
                "": projects("proj-a", "proj-b"),
                "/proj-a/datasets": status(code),
                "/proj-b/datasets": datasets("one"),
                "/proj-b/datasets/one/tables": status(code),
            ]))
            XCTAssertNil(found)
        }
    }

    func testDiscoveryFindsTableDespiteEarlierFailure() async throws {
        let failures: [Result<HTTPResponse, any Error>] = [
            status(503),
            status(200, "not json"),
            .failure(URLError(.timedOut)),
        ]
        for failure in failures {
            let found = try await discover(discoveryStub([
                "": projects("proj-a", "proj-b"),
                "/proj-a/datasets": failure,
                "/proj-b/datasets": datasets("one", "two"),
                "/proj-b/datasets/one/tables": failure,
                "/proj-b/datasets/two/tables": tables("gcp_billing_export_resource_v1_1"),
            ]))
            XCTAssertEqual(found?.qualifiedSQLIdentifier, "`proj-b.two.gcp_billing_export_resource_v1_1`")
        }
    }

    func testDiscoveryReturnsStandardExportWhenAnotherDatasetFails() async throws {
        let found = try await discover(discoveryStub([
            "/proj-a/datasets": datasets("one", "two"),
            "/proj-a/datasets/one/tables": tables("gcp_billing_export_v1_1"),
            "/proj-a/datasets/two/tables": status(503),
        ]))
        XCTAssertEqual(found?.qualifiedSQLIdentifier, "`proj-a.one.gcp_billing_export_v1_1`")
    }

    func testDiscoverySkipsInvalidSecondaryProjectID() async throws {
        let found = try await discover(discoveryStub([
            "": projects("../bad", "proj-b"),
            "/proj-a/datasets": datasets(),
            "/proj-b/datasets": datasets("one"),
            "/proj-b/datasets/one/tables": tables("gcp_billing_export_v1_1"),
        ]))
        XCTAssertEqual(found?.qualifiedSQLIdentifier, "`proj-b.one.gcp_billing_export_v1_1`")
    }

    func testDiscoveryRejectsInvalidPreferredProjectBeforeAnyRequest() async throws {
        let http = discoveryStub([:])
        do {
            _ = try await discover(preferredProjectID: "../bad", http)
            XCTFail("Expected invalidRequest")
        } catch {
            XCTAssertEqual(error as? GCPAPIError, .invalidRequest("Invalid GCP project ID"))
        }
        let requests = await http.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testDiscoveryFollowsPageTokens() async throws {
        let found = try await discover(discoveryStub([
            "/proj-a/datasets": datasets("one", next: "d2"),
            "/proj-a/datasets#d2": datasets("two"),
            "/proj-a/datasets/one/tables": tables("other"),
            "/proj-a/datasets/two/tables": tables("other", next: "t2"),
            "/proj-a/datasets/two/tables#t2": tables("gcp_billing_export_v1_1"),
        ]))
        XCTAssertEqual(found?.qualifiedSQLIdentifier, "`proj-a.two.gcp_billing_export_v1_1`")
    }

    func testDiscoverySendsPageSizeAndEncodedTokenOnlyForDatasetsAndTables() async throws {
        let http = discoveryStub([
            "": projects("proj-a"),
            "/proj-a/datasets": datasets("one", next: "a+b/c=="),
            "/proj-a/datasets#a+b/c==": datasets(),
            "/proj-a/datasets/one/tables": tables(next: "x&y+/="),
            "/proj-a/datasets/one/tables#x&y+/=": tables(),
        ])
        _ = try await discover(http)
        let requests = await http.requests
        let sent = requests.map { request in
            (request.url?.absoluteString ?? "")
                .replacingOccurrences(of: "https://bigquery.googleapis.com/bigquery/v2/projects", with: "")
        }
        XCTAssertEqual(sent.sorted(), [
            "",
            "/proj-a/datasets/one/tables?maxResults=1000",
            "/proj-a/datasets/one/tables?maxResults=1000&pageToken=x%26y%2B%2F%3D",
            "/proj-a/datasets?maxResults=1000",
            "/proj-a/datasets?maxResults=1000&pageToken=a%2Bb%2Fc%3D%3D",
        ])
    }

    func testDiscoverySearchesEarlierPagesWhenLaterPageFails() async throws {
        let found = try await discover(discoveryStub([
            "/proj-a/datasets": datasets("one", next: "d2"),
            "/proj-a/datasets#d2": status(503),
            "/proj-a/datasets/one/tables": tables("gcp_billing_export_v1_1", next: "t2"),
            "/proj-a/datasets/one/tables#t2": status(503),
        ]))
        XCTAssertEqual(found?.qualifiedSQLIdentifier, "`proj-a.one.gcp_billing_export_v1_1`")
    }

    func testDiscoveryThrowsWhenLaterPageFailsAndNoTableIsFound() async {
        await assertDiscoveryThrows(.httpStatus(503, "datasets"), discoveryStub([
            "": projects("proj-a"),
            "/proj-a/datasets": datasets("one", next: "d2"),
            "/proj-a/datasets#d2": status(503, "datasets"),
            "/proj-a/datasets/one/tables": tables("other"),
        ]))
        await assertDiscoveryThrows(.httpStatus(503, "tables"), discoveryStub([
            "": projects("proj-a"),
            "/proj-a/datasets": datasets("one"),
            "/proj-a/datasets/one/tables": tables("other", next: "t2"),
            "/proj-a/datasets/one/tables#t2": status(503, "tables"),
        ]))
    }

    func testDiscoveryScansOnlyFirstTenListedProjects() async throws {
        let export = tables("gcp_billing_export_v1_1")
        func stub(exportProject: String) -> StubHTTPClient {
            discoveryStub([
                "": projects("p1", "p2", "p3", "p4", "p5", "p6", "p7", "p8", "p9", "p10", "p11"),
                "/\(exportProject)/datasets": datasets("one"),
                "/\(exportProject)/datasets/one/tables": export,
            ])
        }
        let tenth = try await discover(stub(exportProject: "p10"))
        XCTAssertEqual(tenth?.projectID, "p10")

        let http = stub(exportProject: "p11")
        let eleventh = try await discover(http)
        XCTAssertNil(eleventh)
        let requests = await http.requests
        XCTAssertFalse(requests.contains { $0.url?.path.contains("/p11/") == true })
    }

    func testDiscoveryPrefersResourceExportOnLaterPageOrDataset() async throws {
        let standard = "gcp_billing_export_v1_1"
        let resource = "gcp_billing_export_resource_v1_1"
        let laterPage = try await discover(discoveryStub([
            "/proj-a/datasets": datasets("one"),
            "/proj-a/datasets/one/tables": tables(standard, next: "t2"),
            "/proj-a/datasets/one/tables#t2": tables(resource),
        ]))
        XCTAssertEqual(laterPage?.tableID, resource)

        let laterDataset = try await discover(discoveryStub([
            "/proj-a/datasets": datasets("one", "two"),
            "/proj-a/datasets/one/tables": tables(standard),
            "/proj-a/datasets/two/tables": tables(resource),
        ]))
        XCTAssertEqual(laterDataset?.tableID, resource)
    }

    func testPollsUntilJobCompleteAndPaginatesRows() async throws {
        let page0Incomplete = """
        {
          "jobComplete": false,
          "jobReference": { "projectId": "query-proj", "jobId": "job-123", "location": "EU" }
        }
        """
        let page1 = """
        {
          "jobComplete": true,
          "jobReference": { "projectId": "query-proj", "jobId": "job-123", "location": "EU" },
          "pageToken": "tok-2",
          "rows": [
            { "f": [{ "v": "proj-a" }, { "v": "Alpha" }, { "v": "Compute Engine" }, { "v": "USD" }, { "v": "5.00" }, { "v": "0" }, { "v": "5.00" }, { "v": "10" }, { "v": "seconds" }, { "v": "0" }] }
          ]
        }
        """
        let page2 = """
        {
          "jobComplete": true,
          "jobReference": { "projectId": "query-proj", "jobId": "job-123", "location": "EU" },
          "rows": [
            { "f": [{ "v": "proj-b" }, { "v": "Beta" }, { "v": "Cloud Run" }, { "v": "USD" }, { "v": "3.25" }, { "v": "0" }, { "v": "3.25" }, { "v": "20" }, { "v": "requests" }, { "v": "0" }] }
          ]
        }
        """

        let http = StubHTTPClient { request in
            let url = request.url?.absoluteString ?? ""
            if request.httpMethod == "POST" {
                return HTTPResponse(statusCode: 200, data: Data(page0Incomplete.utf8))
            }
            if url.contains("pageToken=tok-2") {
                return HTTPResponse(statusCode: 200, data: Data(page2.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(page1.utf8))
        }

        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "billing-proj.billing_export.gcp_billing_export_v1_123456")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: table,
            queryProjectID: "query-proj",
            month: month,
            accessToken: "ya29.token"
        )

        XCTAssertEqual(snapshot.totalNetCost, 8.25, accuracy: 0.001)
        XCTAssertEqual(snapshot.projects.count, 2)
    }

    func testRejectsPathTraversalQueryProjectID() async throws {
        let http = StubHTTPClient { _ in
            XCTFail("Should not hit network for invalid project ID")
            return HTTPResponse(statusCode: 200, data: Data())
        }
        let client = BigQueryBillingClient(httpClient: http)
        let table = try BigQueryTableReference(rawValue: "p.d.t")
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        do {
            _ = try await client.fetchMonthlyBilling(
                tableReference: table,
                queryProjectID: "bad/../../project",
                month: month,
                accessToken: "t"
            )
            XCTFail("Expected invalid project ID error")
        } catch let error as GCPAPIError {
            guard case .invalidRequest = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testForbiddenAndNotFoundErrorMapping() async throws {
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let table = try BigQueryTableReference(rawValue: "p.d.t")

        let forbiddenClient = BigQueryBillingClient(httpClient: StubHTTPClient { _ in
            HTTPResponse(statusCode: 403, data: Data(#"{"error":{"message":"Access Denied"}}"#.utf8))
        })
        do {
            _ = try await forbiddenClient.fetchMonthlyBilling(
                tableReference: table,
                queryProjectID: "p",
                month: month,
                accessToken: "t"
            )
            XCTFail("Expected forbidden")
        } catch let error as GCPAPIError {
            XCTAssertEqual(error, .forbidden("Access Denied"))
        }

        let notFoundClient = BigQueryBillingClient(httpClient: StubHTTPClient { _ in
            HTTPResponse(statusCode: 404, data: Data(#"{"error":{"message":"Not found: Table p:d.t"}}"#.utf8))
        })
        do {
            _ = try await notFoundClient.fetchMonthlyBilling(
                tableReference: table,
                queryProjectID: "p",
                month: month,
                accessToken: "t"
            )
            XCTFail("Expected notFound")
        } catch let error as GCPAPIError {
            XCTAssertEqual(error, .notFound("Not found: Table p:d.t"))
        }
    }
    func testBillingCostRowRejectsWrongColumnCount() {
        XCTAssertThrowsError(try BillingCostRow(fields: Array(repeating: "0", count: 9))) { error in
            XCTAssertEqual(error as? BigQueryValidationError, .unexpectedColumnCount(expected: 10, actual: 9))
        }
    }

    func testPartitionFallbackRetriesWhenJobErrorMentionsPartitionTime() async throws {
        try await assertPartitionFallback(
            firstResponse: HTTPResponse(
                statusCode: 200,
                data: Data(#"{"jobComplete":true,"errors":[{"message":"Unrecognized name: _PARTITIONTIME"}]}"#.utf8)
            )
        )
    }

    func testPartitionFallbackRetriesOnHTTP400() async throws {
        try await assertPartitionFallback(
            firstResponse: HTTPResponse(
                statusCode: 400,
                data: Data(#"{"error":{"message":"Unrecognized name: _PARTITIONTIME at [12:7]"}}"#.utf8)
            )
        )
    }

    private func assertPartitionFallback(firstResponse: HTTPResponse) async throws {
        let rowsJSON = #"{"jobComplete":true,"rows":[{"f":[{"v":"p"},{"v":"P"},{"v":"Compute Engine"},{"v":"USD"},{"v":"3.00"},{"v":"0"},{"v":"3.00"},{"v":"1"},{"v":"seconds"},{"v":"0"}]}]}"#
        let bodies = QueryBodyRecorder()
        let http = StubHTTPClient { request in
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodies.append(body) == 1 {
                return firstResponse
            }
            return HTTPResponse(statusCode: 200, data: Data(rowsJSON.utf8))
        }
        let client = BigQueryBillingClient(httpClient: http)

        let snapshot = try await client.fetchMonthlyBilling(
            tableReference: try BigQueryTableReference(rawValue: "p.d.t"),
            queryProjectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            accessToken: "t"
        )

        XCTAssertEqual(snapshot.totalNetCost, 3.0, accuracy: 0.001)
        let recorded = bodies.all
        XCTAssertEqual(recorded.count, 2)
        XCTAssertTrue(recorded[0].contains("_PARTITIONTIME"))
        XCTAssertFalse(recorded[1].contains("_PARTITIONTIME"))
    }
    func testCreditGrantInitValidates() throws {
        XCTAssertThrowsError(try CreditGrantConfig(mode: .monthly, amount: 0, startDate: nil))
        XCTAssertThrowsError(try CreditGrantConfig(mode: .oneTime, amount: 300, startDate: "2026-13-40"))
        XCTAssertThrowsError(try CreditGrantConfig(mode: .oneTime, amount: 300, startDate: ""))
        XCTAssertThrowsError(try CreditGrantConfig(mode: .oneTime, amount: 300, startDate: nil))
        XCTAssertEqual(try CreditGrantConfig(mode: .monthly, amount: 10, startDate: "2026-01-01"), .monthly(amount: 10))
        XCTAssertEqual(
            try CreditGrantConfig(mode: .oneTime, amount: 300, startDate: " 2026-01-15 "),
            .oneTime(amount: 300, startDate: "2026-01-15")
        )
    }

    func testCreditBalanceRemainingNeverNegative() {
        let balance = CreditBalance(grant: .monthly(amount: 10), creditsUsed: 12)
        XCTAssertEqual(balance.remainingAmount, 0)
        XCTAssertEqual(balance.currency, "USD")
    }
}

private final class QueryBodyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String] = []

    func append(_ body: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        bodies.append(body)
        return bodies.count
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }
}
