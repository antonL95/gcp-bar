import Foundation
import XCTest
@testable import GCPBarCore

final class ComputeHistoryTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gcpbar-compute-history-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func removeTempDirectory(_ dir: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        if let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in items {
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: item.path)
            }
        }
        try? FileManager.default.removeItem(at: dir)
    }

    func testInitDoesNotTouchDisk() throws {
        let root = try makeTempDirectory()
        defer { removeTempDirectory(root) }

        let historyDir = root.appendingPathComponent("nested/compute-history", isDirectory: true)
        _ = FileComputeHistory(directory: historyDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: historyDir.path))
    }

    func testMergedEventsSurviveReloadWithExactDates() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000.456789)
        let eventTime = Date(timeIntervalSince1970: 1_762_732_800.123456)
        let lastSeen = Date(timeIntervalSince1970: 1_762_799_000.987654)
        let event = ComputeEvent(instance: "us-central1-a/runner-1", timestamp: eventTime, kind: .opens)
        let update = ComputeHistory(events: [event], lastSeenRunning: ["us-central1-a/runner-1": lastSeen])

        let store1 = FileComputeHistory(directory: dir)
        let first = await store1.merge(update, projectID: "my-proj", now: now)
        XCTAssertEqual(first, update)

        let store2 = FileComputeHistory(directory: dir)
        let reloaded = await store2.merge(ComputeHistory(), projectID: "my-proj", now: now)
        XCTAssertEqual(reloaded, update)
        XCTAssertEqual(reloaded.events.first?.timestamp, eventTime)
        XCTAssertEqual(reloaded.lastSeenRunning["us-central1-a/runner-1"], lastSeen)
    }

    func testMergingSameUpdateTwiceChangesNothingAndDoesNotDuplicateAfterReload() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000.5)
        let eventTime = Date(timeIntervalSince1970: 1_762_732_800.123456)
        let event = ComputeEvent(instance: "us-central1-a/vm-1", timestamp: eventTime, kind: .opens)
        let update = ComputeHistory(events: [event], lastSeenRunning: ["us-central1-a/vm-1": now])

        let store1 = FileComputeHistory(directory: dir)
        _ = await store1.merge(update, projectID: "same-proj", now: now)

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let fileURL = try XCTUnwrap(files.first)

        let markerDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: markerDate], ofItemAtPath: fileURL.path)

        let second = await store1.merge(update, projectID: "same-proj", now: now)
        XCTAssertEqual(second.events.count, 1)
        let mtimeAfterSecond = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
        XCTAssertEqual(mtimeAfterSecond, markerDate)

        let store2 = FileComputeHistory(directory: dir)
        let third = await store2.merge(update, projectID: "same-proj", now: now)
        XCTAssertEqual(third.events.count, 1)
        let mtimeAfterReload = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
        XCTAssertEqual(mtimeAfterReload, markerDate)
    }

    func testDistinctProjectsDoNotMixOrShareFile() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let e1 = ComputeEvent(instance: "us-central1-a/vm-1", timestamp: now.addingTimeInterval(-100), kind: .opens)
        let e2 = ComputeEvent(instance: "us-central1-a/vm-2", timestamp: now.addingTimeInterval(-200), kind: .opens)
        let e3 = ComputeEvent(instance: "us-central1-a/vm-3", timestamp: now.addingTimeInterval(-300), kind: .opens)
        let e4 = ComputeEvent(instance: "us-central1-a/vm-4", timestamp: now.addingTimeInterval(-400), kind: .opens)

        let store = FileComputeHistory(directory: dir)
        _ = await store.merge(ComputeHistory(events: [e1]), projectID: "proj-a", now: now)
        _ = await store.merge(ComputeHistory(events: [e2]), projectID: "proj-b", now: now)
        _ = await store.merge(ComputeHistory(events: [e3]), projectID: "Proj-A", now: now)
        _ = await store.merge(ComputeHistory(events: [e4]), projectID: "a%2Fb", now: now)
        _ = await store.merge(ComputeHistory(events: [e1]), projectID: "a/b", now: now)

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 5)

        let reloaded = FileComputeHistory(directory: dir)
        let a = await reloaded.merge(ComputeHistory(), projectID: "proj-a", now: now)
        let b = await reloaded.merge(ComputeHistory(), projectID: "proj-b", now: now)
        let upperA = await reloaded.merge(ComputeHistory(), projectID: "Proj-A", now: now)
        let encoded = await reloaded.merge(ComputeHistory(), projectID: "a%2Fb", now: now)
        let slash = await reloaded.merge(ComputeHistory(), projectID: "a/b", now: now)

        XCTAssertEqual(a.events, [e1])
        XCTAssertEqual(b.events, [e2])
        XCTAssertEqual(upperA.events, [e3])
        XCTAssertEqual(encoded.events, [e4])
        XCTAssertEqual(slash.events, [e1])
    }

    func testLastSeenRunningKeepsLatestDate() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let t1 = now.addingTimeInterval(-3600)
        let t2 = now.addingTimeInterval(-1800)
        let t3 = now.addingTimeInterval(-600)

        let store = FileComputeHistory(directory: dir)
        let first = await store.merge(
            ComputeHistory(lastSeenRunning: ["us-central1-a/vm-1": t2]),
            projectID: "proj",
            now: now
        )
        XCTAssertEqual(first.lastSeenRunning["us-central1-a/vm-1"], t2)

        let second = await store.merge(
            ComputeHistory(lastSeenRunning: ["us-central1-a/vm-1": t1]),
            projectID: "proj",
            now: now
        )
        XCTAssertEqual(second.lastSeenRunning["us-central1-a/vm-1"], t2)

        let third = await store.merge(
            ComputeHistory(lastSeenRunning: ["us-central1-a/vm-1": t3]),
            projectID: "proj",
            now: now
        )
        XCTAssertEqual(third.lastSeenRunning["us-central1-a/vm-1"], t3)
    }

    func testEntriesOlderThan400DaysAreDropped() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-400 * 86_400)

        let oldEvent = ComputeEvent(instance: "z/vm-old", timestamp: cutoff.addingTimeInterval(-1), kind: .opens)
        let boundaryEvent = ComputeEvent(instance: "z/vm-boundary", timestamp: cutoff, kind: .opens)
        let recentEvent = ComputeEvent(instance: "z/vm-recent", timestamp: cutoff.addingTimeInterval(1), kind: .closes)

        let store = FileComputeHistory(directory: dir)
        let merged = await store.merge(
            ComputeHistory(
                events: [oldEvent, boundaryEvent, recentEvent],
                lastSeenRunning: [
                    "z/vm-old": cutoff.addingTimeInterval(-1),
                    "z/vm-boundary": cutoff,
                    "z/vm-recent": cutoff.addingTimeInterval(1)
                ]
            ),
            projectID: "proj-prune",
            now: now
        )

        XCTAssertEqual(merged.events, [boundaryEvent, recentEvent])
        XCTAssertEqual(
            merged.lastSeenRunning,
            [
                "z/vm-boundary": cutoff,
                "z/vm-recent": cutoff.addingTimeInterval(1)
            ]
        )

        let later = now.addingTimeInterval(1)
        let prunedAgain = await FileComputeHistory(directory: dir).merge(
            ComputeHistory(),
            projectID: "proj-prune",
            now: later
        )
        XCTAssertEqual(prunedAgain.events, [recentEvent])
        XCTAssertEqual(prunedAgain.lastSeenRunning, ["z/vm-recent": cutoff.addingTimeInterval(1)])
    }

    func testOldStartIsKeptOnlyForRunStillOpenAtRetentionCutoff() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cutoff = now.addingTimeInterval(-400 * 86_400)
        let openStart = ComputeEvent(instance: "z/vm-open", timestamp: cutoff.addingTimeInterval(-100), kind: .opens)
        let closedStart = ComputeEvent(instance: "z/vm-closed", timestamp: cutoff.addingTimeInterval(-100), kind: .opens)
        let closedStop = ComputeEvent(instance: "z/vm-closed", timestamp: cutoff.addingTimeInterval(-50), kind: .closes)

        let merged = await FileComputeHistory(directory: dir).merge(
            ComputeHistory(
                events: [openStart, closedStart, closedStop],
                lastSeenRunning: ["z/vm-open": now, "z/vm-closed": now]
            ),
            projectID: "proj",
            now: now
        )

        XCTAssertEqual(merged.events, [openStart])
    }

    func testUnreadableFileIsRenamedWithoutOverwritingEarlierUnreadableFiles() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let e1 = ComputeEvent(instance: "z/vm-1", timestamp: now.addingTimeInterval(-60), kind: .opens)
        let e2 = ComputeEvent(instance: "z/vm-2", timestamp: now.addingTimeInterval(-30), kind: .closes)

        let store1 = FileComputeHistory(directory: dir)
        _ = await store1.merge(ComputeHistory(events: [e1]), projectID: "proj-corrupt", now: now)

        let initialFiles = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(initialFiles.count, 1)
        let fileURL = try XCTUnwrap(initialFiles.first)

        let corrupt1 = Data("first-corrupt".utf8)
        try corrupt1.write(to: fileURL)

        let store2 = FileComputeHistory(directory: dir)
        let merged1 = await store2.merge(ComputeHistory(events: [e2]), projectID: "proj-corrupt", now: now)
        XCTAssertEqual(merged1.events, [e2])

        let afterFirstCorrupt = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let unreadableAfterFirst = afterFirstCorrupt.filter { $0.lastPathComponent.hasSuffix(".unreadable") }
        XCTAssertEqual(unreadableAfterFirst.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(unreadableAfterFirst.first)), corrupt1)

        let corrupt2 = Data("second-corrupt".utf8)
        try corrupt2.write(to: fileURL)

        let store3 = FileComputeHistory(directory: dir)
        let merged2 = await store3.merge(ComputeHistory(events: [e1]), projectID: "proj-corrupt", now: now)
        XCTAssertEqual(merged2.events, [e1])

        let afterSecondCorrupt = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let unreadableAfterSecond = afterSecondCorrupt.filter { $0.lastPathComponent.hasSuffix(".unreadable") }
        XCTAssertEqual(unreadableAfterSecond.count, 2)
        let unreadableContents = Set(try unreadableAfterSecond.map { try Data(contentsOf: $0) })
        XCTAssertEqual(unreadableContents, [corrupt1, corrupt2])
    }

    func testPermissionDeniedFileIsNotTreatedAsCorruptOrReplaced() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let e1 = ComputeEvent(instance: "z/vm-1", timestamp: now.addingTimeInterval(-120), kind: .opens)
        let e2 = ComputeEvent(instance: "z/vm-2", timestamp: now.addingTimeInterval(-60), kind: .opens)
        let e3 = ComputeEvent(instance: "z/vm-3", timestamp: now.addingTimeInterval(-30), kind: .closes)

        let setupStore = FileComputeHistory(directory: dir)
        _ = await setupStore.merge(ComputeHistory(events: [e1]), projectID: "proj-perm", now: now)

        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let fileURL = try XCTUnwrap(files.first)
        let originalBytes = try Data(contentsOf: fileURL)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        }

        let store = FileComputeHistory(directory: dir)
        let first = await store.merge(ComputeHistory(events: [e2]), projectID: "proj-perm", now: now)
        XCTAssertEqual(first.events, [e2])

        let second = await store.merge(ComputeHistory(events: [e3]), projectID: "proj-perm", now: now)
        XCTAssertEqual(second.events, [e2, e3])

        let currentFiles = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(currentFiles.count, 1)
        XCTAssertTrue(currentFiles.allSatisfy { !$0.lastPathComponent.hasSuffix(".unreadable") })

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        XCTAssertEqual(try Data(contentsOf: fileURL), originalBytes)
    }

    func testProjectIDWithDomainColonWorks() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let event = ComputeEvent(instance: "us-central1-a/vm-1", timestamp: now.addingTimeInterval(-60), kind: .opens)
        let update = ComputeHistory(events: [event], lastSeenRunning: ["us-central1-a/vm-1": now])

        let store1 = FileComputeHistory(directory: dir)
        let merged = await store1.merge(update, projectID: "example.com:proj", now: now)
        XCTAssertEqual(merged, update)

        let store2 = FileComputeHistory(directory: dir)
        let reloaded = await store2.merge(ComputeHistory(), projectID: "example.com:proj", now: now)
        XCTAssertEqual(reloaded, update)
    }

    func testFileNameCannotEscapeFolder() async throws {
        let root = try makeTempDirectory()
        defer { removeTempDirectory(root) }

        let dir = root.appendingPathComponent("history", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let event = ComputeEvent(instance: "z/vm-1", timestamp: now, kind: .opens)

        let store = FileComputeHistory(directory: dir)
        let trickyIDs = ["../escaped", "../../outside", "..", ".", "sub/dir/proj"]
        for id in trickyIDs {
            let result = await store.merge(ComputeHistory(events: [event]), projectID: id, now: now)
            XCTAssertEqual(result.events, [event])
        }

        let rootContents = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertEqual(rootContents.map(\.lastPathComponent), ["history"])

        let historyContents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(historyContents.count, trickyIDs.count)
    }

    func testUnwritableDirectoryReturnsMergedHistoryAndKeepsDataInMemory() async throws {
        let dir = try makeTempDirectory()
        defer { removeTempDirectory(dir) }

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }

        let now = Date(timeIntervalSince1970: 1_762_800_000)
        let e1 = ComputeEvent(instance: "z/vm-1", timestamp: now.addingTimeInterval(-120), kind: .opens)
        let e2 = ComputeEvent(instance: "z/vm-2", timestamp: now.addingTimeInterval(-60), kind: .closes)

        let store = FileComputeHistory(directory: dir)
        let first = await store.merge(
            ComputeHistory(events: [e1], lastSeenRunning: ["z/vm-1": now.addingTimeInterval(-100)]),
            projectID: "proj-ro",
            now: now
        )
        XCTAssertEqual(first.events, [e1])
        XCTAssertEqual(first.lastSeenRunning, ["z/vm-1": now.addingTimeInterval(-100)])

        let second = await store.merge(
            ComputeHistory(events: [e2], lastSeenRunning: ["z/vm-1": now]),
            projectID: "proj-ro",
            now: now
        )
        XCTAssertEqual(second.events, [e1, e2])
        XCTAssertEqual(second.lastSeenRunning, ["z/vm-1": now])
    }
}
