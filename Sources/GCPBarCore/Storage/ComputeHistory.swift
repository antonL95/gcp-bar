import Foundation

public struct ComputeEvent: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case opens
        case closes
    }

    public let instance: String
    public let timestamp: Date
    public let kind: Kind

    public init(instance: String, timestamp: Date, kind: Kind) {
        self.instance = instance
        self.timestamp = timestamp
        self.kind = kind
    }
}

public struct ComputeHistory: Codable, Equatable, Sendable {
    public var events: Set<ComputeEvent>
    public var lastSeenRunning: [String: Date]

    public init(events: Set<ComputeEvent> = [], lastSeenRunning: [String: Date] = [:]) {
        self.events = events
        self.lastSeenRunning = lastSeenRunning
    }
}

public protocol ComputeHistoryStoring: Sendable {
    func merge(_ update: ComputeHistory, projectID: String, now: Date) async -> ComputeHistory
}

public actor FileComputeHistory: ComputeHistoryStoring {
    private static let retentionInterval: TimeInterval = 400 * 86_400
    private static let allowedFilenameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_-"
    )

    private enum LoadResult {
        case missing
        case loaded(ComputeHistory)
        case corrupt
        case inaccessible
    }

    private let directory: URL
    private var inMemory: [String: ComputeHistory] = [:]
    private var persisted: [String: ComputeHistory] = [:]
    private var blockedProjects: Set<String> = []

    public init(directory: URL = FileComputeHistory.defaultDirectory()) {
        self.directory = directory
    }

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("GCPBar", isDirectory: true)
            .appendingPathComponent("compute-history", isDirectory: true)
    }

    public func merge(_ update: ComputeHistory, projectID: String, now: Date) async -> ComputeHistory {
        let url = fileURL(for: projectID)
        let existing: ComputeHistory

        if let cached = inMemory[projectID] {
            existing = cached
        } else {
            switch load(from: url) {
            case .missing:
                existing = ComputeHistory()
            case .loaded(let history):
                existing = history
                persisted[projectID] = history
            case .corrupt:
                if !renameCorruptFile(at: url) {
                    blockedProjects.insert(projectID)
                }
                existing = ComputeHistory()
            case .inaccessible:
                blockedProjects.insert(projectID)
                existing = ComputeHistory()
            }
        }

        let merged = Self.combine(existing, with: update, now: now)
        inMemory[projectID] = merged

        if !blockedProjects.contains(projectID) {
            let shouldWrite: Bool
            if let diskState = persisted[projectID] {
                shouldWrite = merged != diskState
            } else {
                shouldWrite = !merged.events.isEmpty || !merged.lastSeenRunning.isEmpty
            }

            if shouldWrite, write(merged, to: url) {
                persisted[projectID] = merged
            }
        }

        return merged
    }

    private func fileURL(for projectID: String) -> URL {
        let encoded = projectID.addingPercentEncoding(withAllowedCharacters: Self.allowedFilenameCharacters)
            ?? Data(projectID.utf8).map { String(format: "%%%02X", $0) }.joined()
        return directory.appendingPathComponent("\(encoded).json", isDirectory: false)
    }

    private func load(from url: URL) -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return isNotFoundError(error as NSError) ? .missing : .inaccessible
        }

        let decoder = JSONDecoder()
        if let history = try? decoder.decode(ComputeHistory.self, from: data) {
            return .loaded(history)
        }
        return .corrupt
    }

    private func isNotFoundError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isNotFoundError(underlying)
        }
        return false
    }

    private func renameCorruptFile(at url: URL) -> Bool {
        let fileManager = FileManager.default
        var destination = url.appendingPathExtension("unreadable")
        if fileManager.fileExists(atPath: destination.path) {
            destination = url.appendingPathExtension(UUID().uuidString).appendingPathExtension("unreadable")
        }
        do {
            try fileManager.moveItem(at: url, to: destination)
            return true
        } catch {
            return false
        }
    }

    private func write(_ history: ComputeHistory, to url: URL) -> Bool {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(history)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func combine(_ existing: ComputeHistory, with update: ComputeHistory, now: Date) -> ComputeHistory {
        let cutoff = now.addingTimeInterval(-retentionInterval)
        var lastSeen = existing.lastSeenRunning
        for (instance, date) in update.lastSeenRunning {
            if let current = lastSeen[instance] {
                if date > current {
                    lastSeen[instance] = date
                }
            } else {
                lastSeen[instance] = date
            }
        }
        lastSeen = lastSeen.filter { $0.value >= cutoff }

        var events: Set<ComputeEvent> = []
        var latestExpired: [String: ComputeEvent] = [:]
        for event in existing.events.union(update.events) {
            if event.timestamp >= cutoff {
                events.insert(event)
            } else if event.timestamp > latestExpired[event.instance]?.timestamp ?? .distantPast {
                latestExpired[event.instance] = event
            }
        }
        for (instance, event) in latestExpired where event.kind == .opens && lastSeen[instance] != nil {
            events.insert(event)
        }

        return ComputeHistory(events: events, lastSeenRunning: lastSeen)
    }
}
