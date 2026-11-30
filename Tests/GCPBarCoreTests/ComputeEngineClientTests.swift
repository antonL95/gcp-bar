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
        XCTAssertEqual(snapshot.activeVMCount, 1)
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
        XCTAssertEqual(snapshot.activeVMCount, 1)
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
}
