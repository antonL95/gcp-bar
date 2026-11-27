import Foundation

public protocol ComputeEngineFetching: Sendable {
    func fetchMonthlyCompute(
        projectID: String,
        month: YearMonth,
        vmNamePrefix: String,
        hourlyRateUSD: Double,
        accessToken: String,
        now: Date
    ) async throws -> ComputeSnapshot
}

public struct ComputeEngineClient: ComputeEngineFetching {
    private let httpClient: HTTPClient

    public init(httpClient: HTTPClient = URLSessionHTTPClient()) {
        self.httpClient = httpClient
    }

    public func fetchMonthlyCompute(
        projectID: String,
        month: YearMonth,
        vmNamePrefix: String,
        hourlyRateUSD: Double,
        accessToken: String,
        now: Date = Date()
    ) async throws -> ComputeSnapshot {
        async let runningVMsTask = fetchRunningVMs(
            projectID: projectID,
            vmNamePrefix: vmNamePrefix,
            accessToken: accessToken
        )
        async let operationsTask = fetchOperations(
            projectID: projectID,
            month: month,
            accessToken: accessToken
        )

        let runningVMs = try await runningVMsTask
        let operations = try await operationsTask

        var starts: [String: Date] = [:]
        var ends: [String: Date] = [:]

        for op in operations {
            if op.error != nil {
                continue
            }
            guard let targetLink = op.targetLink,
                  let targetName = targetLink.split(separator: "/").last.map(String.init),
                  !targetName.isEmpty else {
                continue
            }
            if !vmNamePrefix.isEmpty && !targetName.hasPrefix(vmNamePrefix) {
                continue
            }
            guard let rawTime = op.endTime ?? op.insertTime,
                  let timestamp = parseISO8601(rawTime) else {
                continue
            }

            switch op.operationType {
            case "insert":
                if let existing = starts[targetName] {
                    starts[targetName] = min(existing, timestamp)
                } else {
                    starts[targetName] = timestamp
                }
            case "delete":
                if let existing = ends[targetName] {
                    ends[targetName] = max(existing, timestamp)
                } else {
                    ends[targetName] = timestamp
                }
            default:
                continue
            }
        }

        let monthStart = month.startDateUTC
        let monthEnd = min(month.endDateUTC, now)

        var completedSeconds = 0.0
        var activeSeconds = 0.0
        var completedCount = 0
        var activeCount = 0

        if monthEnd > monthStart {
            for (name, start) in starts {
                let endCandidate = ends[name]
                let isCompleted = endCandidate.map { $0 >= start } ?? false
                let effectiveEnd = isCompleted ? endCandidate! : monthEnd

                guard effectiveEnd > monthStart, start < monthEnd else {
                    continue
                }

                let clampedStart = max(start, monthStart)
                let clampedEnd = min(effectiveEnd, monthEnd)
                let duration = max(60.0, clampedEnd.timeIntervalSince(clampedStart))

                if isCompleted && endCandidate! <= monthEnd {
                    completedSeconds += duration
                    completedCount += 1
                } else {
                    activeSeconds += duration
                    activeCount += 1
                }
            }
        }

        let completedMinutes = completedSeconds / 60.0
        let activeMinutes = activeSeconds / 60.0
        let totalMinutes = completedMinutes + activeMinutes
        let estimatedCostUSD = (totalMinutes / 60.0) * hourlyRateUSD

        return ComputeSnapshot(
            month: month,
            runningVMs: runningVMs,
            completedVMCount: completedCount,
            activeVMCount: activeCount,
            completedMinutes: completedMinutes,
            activeMinutes: activeMinutes,
            totalMinutes: totalMinutes,
            estimatedCostUSD: estimatedCostUSD,
            hourlyRateUSD: hourlyRateUSD,
            fetchedAt: now
        )
    }

    private func fetchRunningVMs(
        projectID: String,
        vmNamePrefix: String,
        accessToken: String
    ) async throws -> [RunningVM] {
        let encodedProject = projectID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectID
        var pageToken: String?
        var results: [RunningVM] = []

        repeat {
            var components = URLComponents(string: "https://compute.googleapis.com/compute/v1/projects/\(encodedProject)/aggregated/instances")!
            var queryItems = [URLQueryItem(name: "filter", value: "status=RUNNING")]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            var request = URLRequest(url: components.url!)
            request.httpMethod = "GET"
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

            let response = try await httpClient.send(request)
            if let apiError = GCPAPIError.from(response: response) {
                throw apiError
            }

            let decoded = try JSONDecoder().decode(AggregatedInstancesResponse.self, from: response.data)
            for (_, scopedList) in decoded.items ?? [:] {
                for instance in scopedList.instances ?? [] {
                    guard instance.status == "RUNNING" else { continue }
                    if !vmNamePrefix.isEmpty && !instance.name.hasPrefix(vmNamePrefix) {
                        continue
                    }
                    let zone = instance.zone?.split(separator: "/").last.map(String.init) ?? ""
                    let machineType = instance.machineType?.split(separator: "/").last.map(String.init) ?? ""
                    let startedAt = (instance.lastStartTimestamp ?? instance.creationTimestamp).flatMap(parseISO8601)
                    results.append(
                        RunningVM(
                            id: instance.id ?? instance.name,
                            name: instance.name,
                            zone: zone,
                            machineType: machineType,
                            startedAt: startedAt
                        )
                    )
                }
            }
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return results.sorted { $0.name < $1.name }
    }

    private func fetchOperations(
        projectID: String,
        month: YearMonth,
        accessToken: String
    ) async throws -> [RawOperation] {
        let encodedProject = projectID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectID
        let lookbackStart = month.startDateUTC.addingTimeInterval(-3 * 86_400)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        let filter = "(operationType=insert OR operationType=delete) AND insertTime>=\"\(isoFormatter.string(from: lookbackStart))\""

        var pageToken: String?
        var allOps: [RawOperation] = []

        repeat {
            var components = URLComponents(string: "https://compute.googleapis.com/compute/v1/projects/\(encodedProject)/aggregated/operations")!
            var queryItems = [URLQueryItem(name: "filter", value: filter)]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            var request = URLRequest(url: components.url!)
            request.httpMethod = "GET"
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

            let response = try await httpClient.send(request)
            if let apiError = GCPAPIError.from(response: response) {
                throw apiError
            }

            let decoded = try JSONDecoder().decode(AggregatedOperationsResponse.self, from: response.data)
            for (_, scopedList) in decoded.items ?? [:] {
                if let ops = scopedList.operations {
                    allOps.append(contentsOf: ops)
                }
            }
            pageToken = decoded.nextPageToken
        } while pageToken != nil

        return allOps
    }

    private func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    private struct AggregatedInstancesResponse: Decodable {
        struct ScopedList: Decodable {
            struct Instance: Decodable {
                let id: String?
                let name: String
                let status: String?
                let zone: String?
                let machineType: String?
                let lastStartTimestamp: String?
                let creationTimestamp: String?
            }
            let instances: [Instance]?
        }
        let items: [String: ScopedList]?
        let nextPageToken: String?
    }

    private struct AggregatedOperationsResponse: Decodable {
        struct ScopedList: Decodable {
            let operations: [RawOperation]?
        }
        let items: [String: ScopedList]?
        let nextPageToken: String?
    }

    private struct RawOperation: Decodable {
        struct OperationError: Decodable {}
        let operationType: String?
        let targetLink: String?
        let insertTime: String?
        let endTime: String?
        let error: OperationError?
    }
}
