import XCTest
@testable import GCPBarCore

private actor ComputeStubHTTPClient: HTTPClient {
    var handler: @Sendable (URLRequest) throws -> HTTPResponse

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try handler(request)
    }
}

private let zoneURL = "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a"

private func operationsJSON(_ operations: [(type: String, name: String, endTime: String)]) -> String {
    let items = operations.map { op in
        #"{"operationType":"\#(op.type)","targetLink":"\#(zoneURL)/instances/\#(op.name)","endTime":"\#(op.endTime)"}"#
    }
    return #"{"items":{"zones/europe-west4-a":{"operations":[\#(items.joined(separator: ","))]}}}"#
}

private func instancesJSON(_ instances: [(name: String, lastStart: String)]) -> String {
    let items = instances.map { vm in
        #"{"id":"\#(vm.name)","name":"\#(vm.name)","status":"RUNNING","zone":"\#(zoneURL)","machineType":"\#(zoneURL)/machineTypes/e2-micro","lastStartTimestamp":"\#(vm.lastStart)"}"#
    }
    return #"{"items":{"zones/europe-west4-a":{"instances":[\#(items.joined(separator: ","))]}}}"#
}

private func fetchSnapshot(
    month: String,
    now: String,
    operations: [(type: String, name: String, endTime: String)],
    running: [(name: String, lastStart: String)] = []
) async throws -> ComputeSnapshot {
    let instances = instancesJSON(running)
    let ops = operationsJSON(operations)
    let http = ComputeStubHTTPClient { request in
        if request.url?.absoluteString.contains("/aggregated/instances") == true {
            return HTTPResponse(statusCode: 200, data: Data(instances.utf8))
        }
        return HTTPResponse(statusCode: 200, data: Data(ops.utf8))
    }
    return try await ComputeEngineClient(httpClient: http).fetchMonthlyCompute(
        projectID: "p",
        month: try XCTUnwrap(YearMonth(isoString: month)),
        vmNamePrefix: "",
        hourlyRateUSD: 0.059,
        accessToken: "t",
        now: try XCTUnwrap(ISO8601DateFormatter().date(from: now))
    )
}

final class ComputeEngineClientTests: XCTestCase {
    func testCompletedAndActiveVMCalculationMatchesUsageShSemantics() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-15T12:10:00Z"))
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let instancesJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "instances": [
                {
                  "id": "101",
                  "name": "ghr-active-1",
                  "status": "RUNNING",
                  "zone": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a",
                  "machineType": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/machineTypes/c3d-standard-4",
                  "lastStartTimestamp": "2026-11-15T12:05:00Z"
                },
                {
                  "id": "102",
                  "name": "web-1",
                  "status": "RUNNING",
                  "zone": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a",
                  "machineType": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/machineTypes/e2-micro",
                  "lastStartTimestamp": "2026-11-10T00:00:00Z"
                }
              ]
            }
          }
        }
        """

        let operationsJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-done-1",
                  "endTime": "2026-11-15T10:00:00Z"
                },
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-done-1",
                  "endTime": "2026-11-15T10:00:30Z"
                },
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-done-2",
                  "endTime": "2026-11-15T11:00:00Z"
                },
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-done-2",
                  "endTime": "2026-11-15T11:10:00Z"
                },
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-active-1",
                  "endTime": "2026-11-15T12:05:00Z"
                },
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/web-1",
                  "endTime": "2026-11-10T00:00:00Z"
                }
              ]
            }
          }
        }
        """

        let http = ComputeStubHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("/aggregated/instances") {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(operationsJSON.utf8))
        }

        let client = ComputeEngineClient(httpClient: http)
        let snapshot = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "ghr-",
            hourlyRateUSD: 0.059,
            accessToken: "token",
            now: now
        )

        XCTAssertEqual(snapshot.runningVMs.count, 1)
        XCTAssertEqual(snapshot.runningVMs[0].name, "ghr-active-1")
        XCTAssertEqual(snapshot.runningVMs[0].zone, "europe-west4-a")
        XCTAssertEqual(snapshot.runningVMs[0].machineType, "c3d-standard-4")

        XCTAssertEqual(snapshot.completedVMCount, 2)
        XCTAssertEqual(snapshot.completedMinutes, 11.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.activeMinutes, 5.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalMinutes, 16.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.estimatedCostUSD, (16.0 / 60.0) * 0.059, accuracy: 0.0001)
    }

    func testVMCrossingMonthBoundaryIsClampedToMonthWindow() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-02T00:00:00Z"))
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let operationsJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-cross-1",
                  "endTime": "2026-10-31T23:50:00Z"
                },
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/ghr-cross-1",
                  "endTime": "2026-11-01T00:20:00Z"
                }
              ]
            }
          }
        }
        """

        let http = ComputeStubHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("/aggregated/instances") {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(operationsJSON.utf8))
        }

        let client = ComputeEngineClient(httpClient: http)
        let snapshot = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "token",
            now: now
        )

        XCTAssertEqual(snapshot.completedVMCount, 1)
        XCTAssertEqual(snapshot.completedMinutes, 20.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalMinutes, 20.0, accuracy: 0.001)
    }

    func testPaginationAcrossNextPageToken() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-15T12:00:00Z"))
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let page1 = """
        {
          "nextPageToken": "page-2",
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/vm-1",
                  "endTime": "2026-11-15T10:00:00Z"
                }
              ]
            }
          }
        }
        """

        let page2 = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/vm-1",
                  "endTime": "2026-11-15T10:15:00Z"
                }
              ]
            }
          }
        }
        """

        let http = ComputeStubHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("/aggregated/instances") {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            if urlString.contains("pageToken=page-2") {
                return HTTPResponse(statusCode: 200, data: Data(page2.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(page1.utf8))
        }

        let client = ComputeEngineClient(httpClient: http)
        let snapshot = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "token",
            now: now
        )

        XCTAssertEqual(snapshot.completedVMCount, 1)
        XCTAssertEqual(snapshot.completedMinutes, 15.0, accuracy: 0.001)
    }

    func testIgnoresNonInstanceOpsSeedsLongRunningVMAndPairsReusedNameIntervals() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z"))
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let instancesJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "instances": [
                {
                  "id": "long-1",
                  "name": "bastion",
                  "status": "RUNNING",
                  "zone": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a",
                  "machineType": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/machineTypes/e2-micro",
                  "lastStartTimestamp": "2026-10-01T00:00:00Z"
                }
              ]
            }
          }
        }
        """

        let operationsJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/disks/disk-1",
                  "endTime": "2026-11-05T10:00:00Z"
                },
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/reused-vm",
                  "endTime": "2026-11-02T10:00:00Z"
                },
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/reused-vm",
                  "endTime": "2026-11-02T10:10:00Z"
                },
                {
                  "operationType": "insert",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/reused-vm",
                  "endTime": "2026-11-08T10:00:00Z"
                },
                {
                  "operationType": "delete",
                  "targetLink": "https://www.googleapis.com/compute/v1/projects/p/zones/europe-west4-a/instances/reused-vm",
                  "endTime": "2026-11-08T10:20:00Z"
                }
              ]
            }
          }
        }
        """

        let http = ComputeStubHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("/aggregated/instances") {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(operationsJSON.utf8))
        }

        let client = ComputeEngineClient(httpClient: http)
        let snapshot = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "token",
            now: now
        )

        XCTAssertEqual(snapshot.completedVMCount, 2)
        XCTAssertEqual(snapshot.completedMinutes, 30.0, accuracy: 0.001)
        let expectedBastionMinutes = now.timeIntervalSince(month.startDateUTC) / 60.0
        XCTAssertEqual(snapshot.activeMinutes, expectedBastionMinutes, accuracy: 0.001)
    }
    func testStoppedVMStopsAccruingActiveTime() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [("insert", "vm-a", "2026-11-15T10:00:00Z"), ("stop", "vm-a", "2026-11-15T11:00:00Z")]
        )
        XCTAssertEqual(snapshot.completedMinutes, 60, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testRestartedVMCountsOnlyRunningPeriods() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [
                ("insert", "vm-a", "2026-11-15T08:00:00Z"),
                ("stop", "vm-a", "2026-11-15T09:00:00Z"),
                ("start", "vm-a", "2026-11-15T11:00:00Z")
            ],
            running: [("vm-a", "2026-11-15T11:00:00Z")]
        )
        XCTAssertEqual(snapshot.completedMinutes, 60, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 60, accuracy: 0.01)
    }

    func testPreemptedSpotVMClosesInterval() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [
                ("insert", "vm-a", "2026-11-15T10:00:00Z"),
                ("compute.instances.preempted", "vm-a", "2026-11-15T10:30:00Z")
            ]
        )
        XCTAssertEqual(snapshot.completedMinutes, 30, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testOpenInsertWithoutRunningVMIsIgnoredInCurrentMonth() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [("insert", "vm-a", "2026-11-15T10:00:00Z")]
        )
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testOpenInsertInPastMonthCountsToMonthEnd() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-10",
            now: "2026-11-15T12:00:00Z",
            operations: [("insert", "vm-a", "2026-10-31T23:00:00Z")]
        )
        XCTAssertEqual(snapshot.activeMinutes, 60, accuracy: 0.01)
    }

    private actor RecordingHistoryStore: ComputeHistoryStoring {
        private(set) var calls: [(projectID: String, update: ComputeHistory, now: Date)] = []
        private var stored: [String: ComputeHistory] = [:]

        func merge(_ update: ComputeHistory, projectID: String, now: Date) async -> ComputeHistory {
            calls.append((projectID, update, now))
            var existing = stored[projectID] ?? ComputeHistory()
            existing.events.formUnion(update.events)
            for (key, date) in update.lastSeenRunning {
                if let current = existing.lastSeenRunning[key] {
                    existing.lastSeenRunning[key] = max(current, date)
                } else {
                    existing.lastSeenRunning[key] = date
                }
            }
            stored[projectID] = existing
            return existing
        }
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gcpbar-compute-client-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func isoDate(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    func testStoppedVMKeepsItsStartAfterGoogleDeletesIt() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = FileComputeHistory(directory: dir)
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let http1 = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON([("vm-1", "2026-11-02T00:00:00Z")]).utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        _ = try await ComputeEngineClient(httpClient: http1, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T00:00:00Z")
        )

        let http2 = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([("stop", "vm-1", "2026-11-20T00:00:00Z")]).utf8)
            )
        }
        let snapshot = try await ComputeEngineClient(httpClient: http2, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-21T00:00:00Z")
        )

        XCTAssertEqual(snapshot.completedVMCount, 1)
        XCTAssertEqual(snapshot.completedMinutes, 18 * 24 * 60, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testVMRunningLongerThanHistoryRetentionIsStillCounted() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let running = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON([("vm-1", "2025-01-01T00:00:00Z")]).utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let whileRunning = try await ComputeEngineClient(
            httpClient: running,
            history: FileComputeHistory(directory: dir)
        ).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T00:00:00Z")
        )
        XCTAssertEqual(whileRunning.activeMinutes, 9 * 24 * 60, accuracy: 0.01)

        let stopped = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([("stop", "vm-1", "2026-11-20T00:00:00Z")]).utf8)
            )
        }
        let afterStop = try await ComputeEngineClient(
            httpClient: stopped,
            history: FileComputeHistory(directory: dir)
        ).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-21T00:00:00Z")
        )
        XCTAssertEqual(afterStop.completedMinutes, 19 * 24 * 60, accuracy: 0.01)
        XCTAssertEqual(afterStop.activeMinutes, 0, accuracy: 0.01)
    }

    func testHistorySurvivesDeletedOperations() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let http1 = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([
                    ("insert", "vm-1", "2026-11-02T00:00:00Z"),
                    ("stop", "vm-1", "2026-11-20T00:00:00Z")
                ]).utf8)
            )
        }
        let first = try await ComputeEngineClient(
            httpClient: http1,
            history: FileComputeHistory(directory: dir)
        ).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-21T00:00:00Z")
        )

        let emptyHTTP = ComputeStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let second = try await ComputeEngineClient(
            httpClient: emptyHTTP,
            history: FileComputeHistory(directory: dir)
        ).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-29T00:00:00Z")
        )

        XCTAssertEqual(second.completedVMCount, first.completedVMCount)
        XCTAssertEqual(second.completedMinutes, first.completedMinutes, accuracy: 0.01)
        XCTAssertEqual(second.activeMinutes, 0, accuracy: 0.01)
    }

    func testMissedStopEndsWhenLastSeen() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = FileComputeHistory(directory: dir)
        let nov = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let dec = try XCTUnwrap(YearMonth(isoString: "2026-12"))

        let httpRunning = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON([("vm-1", "2026-11-02T00:00:00Z")]).utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        _ = try await ComputeEngineClient(httpClient: httpRunning, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: nov,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T00:00:00Z")
        )

        let emptyHTTP = ComputeStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let novSnapshot = try await ComputeEngineClient(httpClient: emptyHTTP, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: nov,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-30T00:00:00Z")
        )
        XCTAssertEqual(novSnapshot.completedVMCount, 1)
        XCTAssertEqual(novSnapshot.completedMinutes, 8 * 24 * 60, accuracy: 0.01)
        XCTAssertEqual(novSnapshot.activeMinutes, 0, accuracy: 0.01)

        let decSnapshot = try await ComputeEngineClient(httpClient: emptyHTTP, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: dec,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-12-05T00:00:00Z")
        )
        XCTAssertEqual(decSnapshot.completedVMCount, 0)
        XCTAssertEqual(decSnapshot.completedMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(decSnapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testPrefixFilterDoesNotLimitHistory() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = FileComputeHistory(directory: dir)
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let http1 = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(
                    statusCode: 200,
                    data: Data(instancesJSON([
                        ("ghr-1", "2026-11-10T10:00:00Z"),
                        ("web-1", "2026-11-10T10:00:00Z")
                    ]).utf8)
                )
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([
                    ("insert", "web-done", "2026-11-10T08:00:00Z"),
                    ("stop", "web-done", "2026-11-10T09:00:00Z")
                ]).utf8)
            )
        }

        let filtered = try await ComputeEngineClient(httpClient: http1, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "ghr-",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T11:00:00Z")
        )
        XCTAssertEqual(filtered.runningVMs.map(\.name), ["ghr-1"])
        XCTAssertEqual(filtered.completedVMCount, 0)
        XCTAssertEqual(filtered.activeMinutes, 60, accuracy: 0.01)

        let emptyHTTP = ComputeStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let unfiltered = try await ComputeEngineClient(httpClient: emptyHTTP, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T12:00:00Z")
        )
        XCTAssertEqual(unfiltered.completedVMCount, 3)
        XCTAssertEqual(unfiltered.completedMinutes, 180, accuracy: 0.01)
    }

    func testHistoryNotMergedWhenEitherFetchFails() async throws {
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))
        let now = try isoDate("2026-11-10T12:00:00Z")

        let history1 = RecordingHistoryStore()
        let failOps = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON([("vm-1", "2026-11-10T10:00:00Z")]).utf8))
            }
            return HTTPResponse(statusCode: 500, data: Data("boom".utf8))
        }
        do {
            _ = try await ComputeEngineClient(httpClient: failOps, history: history1).fetchMonthlyCompute(
                projectID: "p",
                month: month,
                vmNamePrefix: "",
                hourlyRateUSD: 0.06,
                accessToken: "t",
                now: now
            )
            XCTFail("Expected error")
        } catch {}
        let calls1 = await history1.calls
        XCTAssertTrue(calls1.isEmpty)

        let history2 = RecordingHistoryStore()
        let failVMs = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 503, data: Data("down".utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([("insert", "vm-1", "2026-11-10T10:00:00Z")]).utf8)
            )
        }
        do {
            _ = try await ComputeEngineClient(httpClient: failVMs, history: history2).fetchMonthlyCompute(
                projectID: "p",
                month: month,
                vmNamePrefix: "",
                hourlyRateUSD: 0.06,
                accessToken: "t",
                now: now
            )
            XCTFail("Expected error")
        } catch {}
        let calls2 = await history2.calls
        XCTAssertTrue(calls2.isEmpty)
    }

    func testTrimmedProjectIDIsUsedAsHistoryKey() async throws {
        let history = RecordingHistoryStore()
        let emptyHTTP = ComputeStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        _ = try await ComputeEngineClient(httpClient: emptyHTTP, history: history).fetchMonthlyCompute(
            projectID: "  my-proj  ",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T12:00:00Z")
        )
        let calls = await history.calls
        XCTAssertEqual(calls.map(\.projectID), ["my-proj"])
    }

    func testUnfinishedOperationsCountedButNotStored() async throws {
        let history = RecordingHistoryStore()
        let opsJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "\(zoneURL)/instances/vm-1",
                  "insertTime": "2026-11-10T10:00:00Z"
                }
              ]
            }
          }
        }
        """
        let http = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(opsJSON.utf8))
        }
        let snapshot = try await ComputeEngineClient(httpClient: http, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-12-01T00:00:00Z")
        )
        XCTAssertEqual(snapshot.activeMinutes, 20 * 24 * 60 + 14 * 60, accuracy: 0.01)
        let calls = await history.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls[0].update.events.isEmpty)
    }

    func testErroredOperationsNeitherCountedNorStored() async throws {
        let history = RecordingHistoryStore()
        let opsJSON = """
        {
          "items": {
            "zones/europe-west4-a": {
              "operations": [
                {
                  "operationType": "insert",
                  "targetLink": "\(zoneURL)/instances/vm-1",
                  "endTime": "2026-11-10T10:00:00Z",
                  "error": {}
                }
              ]
            }
          }
        }
        """
        let http = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(opsJSON.utf8))
        }
        let snapshot = try await ComputeEngineClient(httpClient: http, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-12-01T00:00:00Z")
        )
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
        let calls = await history.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls[0].update.events.isEmpty)
    }

    func testRealStopAppearingLaterReplacesLastSeenDate() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = FileComputeHistory(directory: dir)
        let month = try XCTUnwrap(YearMonth(isoString: "2026-11"))

        let http1 = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesJSON([("vm-1", "2026-11-02T00:00:00Z")]).utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        _ = try await ComputeEngineClient(httpClient: http1, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-10T00:00:00Z")
        )

        let emptyHTTP = ComputeStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let interim = try await ComputeEngineClient(httpClient: emptyHTTP, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-12T00:00:00Z")
        )
        XCTAssertEqual(interim.completedMinutes, 8 * 24 * 60, accuracy: 0.01)

        let httpWithStop = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([("stop", "vm-1", "2026-11-11T12:00:00Z")]).utf8)
            )
        }
        let finalSnapshot = try await ComputeEngineClient(httpClient: httpWithStop, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: month,
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-13T00:00:00Z")
        )
        XCTAssertEqual(finalSnapshot.completedVMCount, 1)
        XCTAssertEqual(finalSnapshot.completedMinutes, 9.5 * 24 * 60, accuracy: 0.01)
    }

    func testViewingPastMonthWhileVMRunsNowCountsToMonthEnd() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-10",
            now: "2026-11-15T12:00:00Z",
            operations: [],
            running: [("vm-1", "2026-10-31T22:00:00Z")]
        )
        XCTAssertEqual(snapshot.activeMinutes, 120, accuracy: 0.01)
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
    }

    func testOrphanedStartFromEarlierMonthIsNotCountedInLaterPastMonth() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let history = FileComputeHistory(directory: dir)
        let http = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
            return HTTPResponse(
                statusCode: 200,
                data: Data(operationsJSON([("insert", "vm-1", "2026-09-29T12:00:00Z")]).utf8)
            )
        }
        let snapshot = try await ComputeEngineClient(httpClient: http, history: history).fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-10")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-15T12:00:00Z")
        )
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testRunningVMWithStopAfterStartedAtIsNotCountedTwice() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [
                ("insert", "vm-1", "2026-11-15T10:00:00Z"),
                ("stop", "vm-1", "2026-11-15T11:00:00Z")
            ],
            running: [("vm-1", "2026-11-15T10:00:00Z")]
        )
        XCTAssertEqual(snapshot.completedVMCount, 1)
        XCTAssertEqual(snapshot.completedMinutes, 60, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 0, accuracy: 0.01)
    }

    func testRunningVMWithDifferentStartOpEndTimeIsNotCountedTwice() async throws {
        let snapshot = try await fetchSnapshot(
            month: "2026-11",
            now: "2026-11-15T12:00:00Z",
            operations: [
                ("insert", "vm-1", "2026-11-15T10:00:12Z")
            ],
            running: [("vm-1", "2026-11-15T10:00:00Z")]
        )
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
        XCTAssertEqual(snapshot.activeMinutes, 120, accuracy: 0.01)
    }

    func testRunningVMWithoutStartedAtCountsFromMonthStart() async throws {
        let instancesWithoutStart = """
        {
          "items": {
            "zones/europe-west4-a": {
              "instances": [
                {
                  "id": "vm-no-start",
                  "name": "vm-no-start",
                  "status": "RUNNING",
                  "zone": "\(zoneURL)",
                  "machineType": "\(zoneURL)/machineTypes/e2-micro"
                }
              ]
            }
          }
        }
        """
        let http = ComputeStubHTTPClient { request in
            if request.url?.absoluteString.contains("/aggregated/instances") == true {
                return HTTPResponse(statusCode: 200, data: Data(instancesWithoutStart.utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
        }
        let snapshot = try await ComputeEngineClient(httpClient: http).fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-01T02:00:00Z")
        )
        XCTAssertEqual(snapshot.activeMinutes, 120, accuracy: 0.01)
        XCTAssertEqual(snapshot.completedMinutes, 0, accuracy: 0.01)
    }

    func testOperationsFilterUsesEarlierOfThreeDaysBeforeMonthAndFourteenDaysBeforeNow() async throws {
        actor RecordingHTTPClient: HTTPClient {
            var filters: [String] = []
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                if let url = request.url,
                   url.absoluteString.contains("/aggregated/operations"),
                   let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let filter = components.queryItems?.first(where: { $0.name == "filter" })?.value {
                    filters.append(filter)
                }
                return HTTPResponse(statusCode: 200, data: Data(#"{"items":{}}"#.utf8))
            }
        }

        let http = RecordingHTTPClient()
        let client = ComputeEngineClient(httpClient: http)

        _ = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-02T00:00:00Z")
        )
        _ = try await client.fetchMonthlyCompute(
            projectID: "p",
            month: try XCTUnwrap(YearMonth(isoString: "2026-11")),
            vmNamePrefix: "",
            hourlyRateUSD: 0.06,
            accessToken: "t",
            now: try isoDate("2026-11-20T00:00:00Z")
        )

        let filters = await http.filters
        XCTAssertEqual(
            filters,
            [
                #"insertTime>="2026-10-19T00:00:00Z""#,
                #"insertTime>="2026-10-29T00:00:00Z""#
            ]
        )
    }
}
