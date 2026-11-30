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
        let encodedProject = try Self.validatedProjectPathSegment(projectID)

        async let runningVMsTask = fetchRunningVMs(
            encodedProject: encodedProject,
            vmNamePrefix: vmNamePrefix,
            accessToken: accessToken
        )
        async let operationsTask = fetchOperations(
            encodedProject: encodedProject,
            month: month,
            accessToken: accessToken
        )

        let runningVMs = try await runningVMsTask
        let operations = try await operationsTask

        enum EventKind: Int {
            case opens = 0
            case closes = 1
        }

        struct InstanceEvent {
            let timestamp: Date
            let kind: EventKind
        }

        var eventsByInstanceKey: [String: [InstanceEvent]] = [:]

        for op in operations {
            if op.error != nil {
                continue
            }
            guard let targetLink = op.targetLink,
                  targetLink.contains("/instances/"),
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

            let kind: EventKind
            switch op.operationType {
            case "insert", "start", "resume":
                kind = .opens
            case "delete", "stop", "suspend", "compute.instances.preempted", "compute.instances.guestTerminate":
                kind = .closes
            default:
                continue
            }

            let key = instanceKey(fromTargetLink: targetLink, fallbackName: targetName)
            eventsByInstanceKey[key, default: []].append(InstanceEvent(timestamp: timestamp, kind: kind))
        }

        let monthStart = month.startDateUTC
        let monthEnd = min(month.endDateUTC, now)

        var completedSeconds = 0.0
        var activeSeconds = 0.0
        var completedCount = 0
        var activeCount = 0
        var openInstanceKeys: Set<String> = []
        let monthContainsNow = monthStart <= now && now < month.endDateUTC
        let runningKeys = Set(runningVMs.map { "\($0.zone)/\($0.name)" })
        let runningNames = Set(runningVMs.map(\.name))
        func isRunning(_ key: String) -> Bool {
            key.hasPrefix("/") ? runningNames.contains(String(key.dropFirst())) : runningKeys.contains(key)
        }

        if monthEnd > monthStart {
            for (key, rawEvents) in eventsByInstanceKey {
                let sorted = rawEvents.sorted {
                    if $0.timestamp != $1.timestamp {
                        return $0.timestamp < $1.timestamp
                    }
                    return $0.kind.rawValue < $1.kind.rawValue
                }

                var currentStart: Date?
                for event in sorted {
                    switch event.kind {
                    case .opens:
                        if currentStart == nil {
                            currentStart = event.timestamp
                        }
                    case .closes:
                        guard let start = currentStart else {
                            continue
                        }
                        currentStart = nil
                        let end = event.timestamp
                        guard end > monthStart, start < monthEnd else {
                            continue
                        }
                        let clampedStart = max(start, monthStart)
                        let clampedEnd = min(end, monthEnd)
                        let duration = max(60.0, clampedEnd.timeIntervalSince(clampedStart))
                        if end <= monthEnd {
                            completedSeconds += duration
                            completedCount += 1
                        } else {
                            activeSeconds += duration
                            activeCount += 1
                        }
                    }
                }

                if let start = currentStart, start < monthEnd, !monthContainsNow || isRunning(key) {
                    openInstanceKeys.insert(key)
                    let clampedStart = max(start, monthStart)
                    let duration = max(60.0, monthEnd.timeIntervalSince(clampedStart))
                    activeSeconds += duration
                    activeCount += 1
                }
            }

            for vm in runningVMs {
                let key = "\(vm.zone)/\(vm.name)"
                guard !openInstanceKeys.contains(key) else {
                    continue
                }
                let start = vm.startedAt ?? monthStart
                guard start < monthEnd else {
                    continue
                }
                let clampedStart = max(start, monthStart)
                let duration = max(60.0, monthEnd.timeIntervalSince(clampedStart))
                activeSeconds += duration
                activeCount += 1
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

    private func instanceKey(fromTargetLink targetLink: String, fallbackName: String) -> String {
        let parts = targetLink.split(separator: "/").map(String.init)
        if let zonesIndex = parts.firstIndex(of: "zones"),
           zonesIndex + 1 < parts.count,
           let name = parts.last {
            return "\(parts[zonesIndex + 1])/\(name)"
        }
        return "/\(fallbackName)"
    }

    private func fetchRunningVMs(
        encodedProject: String,
        vmNamePrefix: String,
        accessToken: String
    ) async throws -> [RunningVM] {
        var pageToken: String?
        var results: [RunningVM] = []

        repeat {
            guard var components = URLComponents(
                string: "https://compute.googleapis.com/compute/v1/projects/\(encodedProject)/aggregated/instances"
            ) else {
                throw GCPAPIError.httpStatus(0, "Invalid Compute Engine URL")
            }
            var queryItems = [URLQueryItem(name: "filter", value: "status=RUNNING")]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            guard let url = components.url else {
                throw GCPAPIError.httpStatus(0, "Invalid Compute Engine URL")
            }

            var request = URLRequest(url: url)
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
        encodedProject: String,
        month: YearMonth,
        accessToken: String
    ) async throws -> [RawOperation] {
        let lookbackStart = month.startDateUTC.addingTimeInterval(-3 * 86_400)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        let filter = "insertTime>=\"\(isoFormatter.string(from: lookbackStart))\""

        var pageToken: String?
        var allOps: [RawOperation] = []

        repeat {
            guard var components = URLComponents(
                string: "https://compute.googleapis.com/compute/v1/projects/\(encodedProject)/aggregated/operations"
            ) else {
                throw GCPAPIError.httpStatus(0, "Invalid Compute Engine URL")
            }
            var queryItems = [URLQueryItem(name: "filter", value: filter)]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            components.queryItems = queryItems

            guard let url = components.url else {
                throw GCPAPIError.httpStatus(0, "Invalid Compute Engine URL")
            }

            var request = URLRequest(url: url)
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

    private static func validatedProjectPathSegment(_ projectID: String) throws -> String {
        let trimmed = projectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[A-Za-z0-9:._-]+$"#
        guard !trimmed.isEmpty,
              !trimmed.contains(".."),
              trimmed.range(of: pattern, options: .regularExpression) != nil else {
            throw GCPAPIError.httpStatus(0, "Invalid GCP project ID")
        }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw GCPAPIError.httpStatus(0, "Invalid GCP project ID")
        }
        return encoded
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
