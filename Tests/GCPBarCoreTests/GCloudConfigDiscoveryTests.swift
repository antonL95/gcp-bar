import XCTest
@testable import GCPBarCore

final class GCloudConfigDiscoveryTests: XCTestCase {
    func testDiscoversValidConfigurationsAndSkipsMissingProject() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gcpbar-gcloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try """
        [core]
        account = alice@example.com
        project = proj-alpha
        """.write(to: tempDir.appendingPathComponent("config_default"), atomically: true, encoding: .utf8)

        try """
        [core]
        project = proj-beta

        [compute]
        region = europe-west4
        """.write(to: tempDir.appendingPathComponent("config_personal"), atomically: true, encoding: .utf8)

        try """
        [core]
        account = empty@example.com
        """.write(to: tempDir.appendingPathComponent("config_noproject"), atomically: true, encoding: .utf8)

        try "ignored".write(to: tempDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let profiles = GCloudConfigDiscovery.discoverProfiles(in: tempDir)

        XCTAssertEqual(profiles.count, 2)
        XCTAssertEqual(profiles[0].id, "gcloud:default")
        XCTAssertEqual(profiles[0].displayName, "default")
        XCTAssertEqual(profiles[0].projectID, "proj-alpha")
        XCTAssertEqual(profiles[0].account, "alice@example.com")
        XCTAssertEqual(profiles[0].authMode, .gcloud(configurationName: "default"))
        XCTAssertTrue(profiles[0].isDiscovered)

        XCTAssertEqual(profiles[1].id, "gcloud:personal")
        XCTAssertEqual(profiles[1].displayName, "personal")
        XCTAssertEqual(profiles[1].projectID, "proj-beta")
        XCTAssertNil(profiles[1].account)
        XCTAssertEqual(profiles[1].authMode, .gcloud(configurationName: "personal"))
    }
}
