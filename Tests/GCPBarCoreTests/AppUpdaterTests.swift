import CryptoKit
import XCTest
@testable import GCPBarCore

private actor UpdaterStubHTTPClient: HTTPClient {
    var handler: @Sendable (URLRequest) throws -> HTTPResponse
    private(set) var requestedURLs: [String] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requestedURLs.append(request.url?.absoluteString ?? "")
        return try handler(request)
    }
}

private enum ProcessOutcome: Sendable {
    case output(ProcessOutput)
    case error(any Error)
}

private struct StubProcessError: Error, Equatable, Sendable {
    let label: String
}

private actor RecordingProcessRunner: ProcessRunning {
    private let attachOutcome: ProcessOutcome
    private let codesignOutcome: ProcessOutcome
    private let detachOutcome: ProcessOutcome
    private let createsAppOnAttach: Bool
    private(set) var calls: [(executable: String, arguments: [String])] = []
    private(set) var codesignArguments: [String]?
    private(set) var detachMountPointExisted: [Bool] = []

    init(
        attachOutcome: ProcessOutcome = .output(ProcessOutput(exitCode: 0, stdout: "", stderr: "")),
        codesignOutcome: ProcessOutcome = .output(ProcessOutput(exitCode: 1, stdout: "", stderr: "requirement not satisfied")),
        detachOutcome: ProcessOutcome = .output(ProcessOutput(exitCode: 0, stdout: "", stderr: "")),
        createsAppOnAttach: Bool = true
    ) {
        self.attachOutcome = attachOutcome
        self.codesignOutcome = codesignOutcome
        self.detachOutcome = detachOutcome
        self.createsAppOnAttach = createsAppOnAttach
    }

    var callCount: Int { calls.count }
    var detachCallCount: Int {
        calls.filter { $0.executable == "/usr/bin/hdiutil" && $0.arguments.first == "detach" }.count
    }

    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        calls.append((executableURL.path, arguments))
        switch executableURL.lastPathComponent {
        case "hdiutil":
            if arguments.first == "attach" {
                switch attachOutcome {
                case .output(let output):
                    if output.exitCode == 0,
                       createsAppOnAttach,
                       let index = arguments.firstIndex(of: "-mountpoint"),
                       index + 1 < arguments.count {
                        let app = URL(fileURLWithPath: arguments[index + 1]).appendingPathComponent("GCPBar.app")
                        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
                    }
                    return output
                case .error(let error):
                    throw error
                }
            }
            if arguments.first == "detach" {
                if arguments.count > 1 {
                    detachMountPointExisted.append(FileManager.default.fileExists(atPath: arguments[1]))
                }
                switch detachOutcome {
                case .output(let output):
                    return output
                case .error(let error):
                    throw error
                }
            }
            return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
        case "codesign":
            codesignArguments = arguments
            switch codesignOutcome {
            case .output(let output):
                return output
            case .error(let error):
                throw error
            }
        default:
            return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
        }
    }
}

private let releaseBase = "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0"

private func makeInstallableRelease() -> ReleaseInfo {
    ReleaseInfo(
        version: SemanticVersion("0.2.0")!,
        tagName: "v0.2.0",
        dmgURL: URL(string: "\(releaseBase)/GCPBar-v0.2.0.dmg")!,
        sha256URL: URL(string: "\(releaseBase)/GCPBar-v0.2.0.dmg.sha256")!
    )
}

private func makeTargetAppURL() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GCPBar.app")
}

private func makeValidDownloadHTTPClient() -> UpdaterStubHTTPClient {
    let dmgBytes = Data("dmg-bytes".utf8)
    let checksum = SHA256.hash(data: dmgBytes).map { String(format: "%02x", $0) }.joined()
    return UpdaterStubHTTPClient { request in
        if request.url?.absoluteString.hasSuffix(".sha256") == true {
            return HTTPResponse(statusCode: 200, data: Data("\(checksum)  GCPBar-v0.2.0.dmg\n".utf8))
        }
        return HTTPResponse(statusCode: 200, data: dmgBytes)
    }
}

private func makeTemporaryDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("gcpbar-updater-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func finishedProcessID() throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return process.processIdentifier
}

private func makeDummyApp(at url: URL, versionText: String) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try versionText.write(
        to: url.appendingPathComponent("version.txt"),
        atomically: true,
        encoding: .utf8
    )
}

private func runInstallScript(
    pid: Int32,
    stagedApp: URL,
    targetApp: URL,
    backupApp: URL,
    tempDir: URL
) throws -> Int32 {
    let scriptPath = tempDir.appendingPathComponent("install.sh")
    try AppUpdater.installScript.write(to: scriptPath, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath.path)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
        scriptPath.path,
        String(pid),
        stagedApp.path,
        targetApp.path,
        backupApp.path,
        tempDir.path,
        "/usr/bin/true"
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

final class AppUpdaterTests: XCTestCase {
    func testSemanticVersionParsingAndComparison() throws {
        let v1 = try XCTUnwrap(SemanticVersion("v0.1.2"))
        let v2 = try XCTUnwrap(SemanticVersion("0.1.10"))
        let v3 = try XCTUnwrap(SemanticVersion("v0.2.0"))
        let v4 = try XCTUnwrap(SemanticVersion("1.0.0"))

        XCTAssertLessThan(v1, v2)
        XCTAssertLessThan(v2, v3)
        XCTAssertLessThan(v3, v4)
        XCTAssertEqual(SemanticVersion("v0.1.2"), SemanticVersion("0.1.2"))
        XCTAssertNil(SemanticVersion("not-a-version"))
    }

    func testCheckForUpdatesReturnsReleaseWhenNewerAvailable() async throws {
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/antonL95/gcp-bar/releases/tag/v0.2.0",
          "body": "Added auto updates and app icon.",
          "assets": [
            {
              "name": "GCPBar-v0.2.0.dmg",
              "browser_download_url": "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0/GCPBar-v0.2.0.dmg"
            },
            {
              "name": "GCPBar-v0.2.0.dmg.sha256",
              "browser_download_url": "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0/GCPBar-v0.2.0.dmg.sha256"
            }
          ]
        }
        """

        let http = UpdaterStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(releaseJSON.utf8))
        }
        let updater = AppUpdater(httpClient: http)

        let available = try await updater.checkForUpdates(currentVersion: "0.1.2")
        let release = try XCTUnwrap(available)
        XCTAssertEqual(release.tagName, "v0.2.0")
        XCTAssertEqual(release.version, SemanticVersion("0.2.0"))
        XCTAssertEqual(
            release.dmgURL.absoluteString,
            "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0/GCPBar-v0.2.0.dmg"
        )
        XCTAssertEqual(
            release.sha256URL.absoluteString,
            "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0/GCPBar-v0.2.0.dmg.sha256"
        )

        let upToDate = try await updater.checkForUpdates(currentVersion: "0.2.0")
        XCTAssertNil(upToDate)
    }

    func testSHA256VerificationMatchesAndRejectsMismatch() throws {
        let data = Data("hello gcp-bar".utf8)
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(AppUpdater.verifySHA256(data: data, checksumText: "\(expected)  GCPBar-v0.2.0.dmg\n"))
        XCTAssertFalse(AppUpdater.verifySHA256(data: data, checksumText: "0000000000000000  GCPBar-v0.2.0.dmg\n"))
    }

    func testReleaseWithoutChecksumAssetIsNotOffered() async throws {
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "html_url": "https://github.com/antonL95/gcp-bar/releases/tag/v0.2.0",
          "assets": [
            {
              "name": "GCPBar-v0.2.0.dmg",
              "browser_download_url": "\(releaseBase)/GCPBar-v0.2.0.dmg"
            }
          ]
        }
        """
        let updater = AppUpdater(httpClient: UpdaterStubHTTPClient { _ in
            HTTPResponse(statusCode: 200, data: Data(releaseJSON.utf8))
        })

        let release = try await updater.checkForUpdates(currentVersion: "0.1.0")
        XCTAssertNil(release)
    }

    func testInstallRefusesWhenRunningAppHasNoTeamIdentifier() async throws {
        let http = UpdaterStubHTTPClient { _ in HTTPResponse(statusCode: 200, data: Data()) }
        let runner = RecordingProcessRunner()
        let updater = AppUpdater(httpClient: http, processRunner: runner, teamIdentifierProvider: { nil })

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected unsignedRunningApp")
        } catch AppUpdaterError.unsignedRunningApp {
        }
        let requested = await http.requestedURLs
        let runs = await runner.callCount
        XCTAssertTrue(requested.isEmpty)
        XCTAssertEqual(runs, 0)
    }

    func testInstallRefusesWhenFolderIsNotWritable() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("gcpbar-readonly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }

        let http = UpdaterStubHTTPClient { _ in HTTPResponse(statusCode: 200, data: Data()) }
        let runner = RecordingProcessRunner()
        let updater = AppUpdater(httpClient: http, processRunner: runner, teamIdentifierProvider: { "ABCDE12345" })
        let targetAppURL = folder.appendingPathComponent("GCPBar.app")

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: targetAppURL)
            XCTFail("Expected installLocationNotWritable")
        } catch AppUpdaterError.installLocationNotWritable {
        }
        let requested = await http.requestedURLs
        let runs = await runner.callCount
        XCTAssertTrue(requested.isEmpty)
        XCTAssertEqual(runs, 0)
    }

    func testInstallFailsClosedWhenChecksumUnavailable() async throws {
        let http = UpdaterStubHTTPClient { request in
            if request.url?.absoluteString.hasSuffix(".sha256") == true {
                return HTTPResponse(statusCode: 404, data: Data("Not Found".utf8))
            }
            return HTTPResponse(statusCode: 200, data: Data("dmg-bytes".utf8))
        }
        let runner = RecordingProcessRunner()
        let updater = AppUpdater(httpClient: http, processRunner: runner, teamIdentifierProvider: { "ABCDE12345" })

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected checksumUnavailable")
        } catch AppUpdaterError.checksumUnavailable {
        }
        let requested = await http.requestedURLs
        let runs = await runner.callCount
        XCTAssertFalse(requested.contains { $0.hasSuffix(".dmg") })
        XCTAssertEqual(runs, 0)
    }

    func testSignatureCheckPinsTeamIdentifier() async throws {
        let dmgBytes = Data("dmg-bytes".utf8)
        let checksum = SHA256.hash(data: dmgBytes).map { String(format: "%02x", $0) }.joined()
        let http = UpdaterStubHTTPClient { request in
            if request.url?.absoluteString.hasSuffix(".sha256") == true {
                return HTTPResponse(statusCode: 200, data: Data("\(checksum)  GCPBar-v0.2.0.dmg\n".utf8))
            }
            return HTTPResponse(statusCode: 200, data: dmgBytes)
        }
        let runner = RecordingProcessRunner()
        let updater = AppUpdater(httpClient: http, processRunner: runner, teamIdentifierProvider: { "ABCDE12345" })

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected signatureVerificationFailed")
        } catch AppUpdaterError.signatureVerificationFailed {
        }
        let captured = await runner.codesignArguments
        let arguments = try XCTUnwrap(captured)
        XCTAssertEqual(
            Array(arguments.prefix(4)),
            ["--verify", "--strict", "-R", "=anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\""]
        )
        XCTAssertEqual(arguments.last.map { URL(fileURLWithPath: $0).lastPathComponent }, "GCPBar.app")
    }

    func testFailedSignatureDetachesAndCleansUp() async throws {
        let tempRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let runner = RecordingProcessRunner(
            codesignOutcome: .output(ProcessOutput(exitCode: 1, stdout: "", stderr: "bad signature")),
            detachOutcome: .error(StubProcessError(label: "detach-failed"))
        )
        let updater = AppUpdater(
            httpClient: makeValidDownloadHTTPClient(),
            processRunner: runner,
            teamIdentifierProvider: { "ABCDE12345" },
            temporaryDirectory: tempRoot
        )

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected signatureVerificationFailed")
        } catch AppUpdaterError.signatureVerificationFailed {
        }

        let detachCount = await runner.detachCallCount
        let mountPointExisted = await runner.detachMountPointExisted
        XCTAssertEqual(detachCount, 1)
        XCTAssertEqual(mountPointExisted, [true])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
    }

    func testCodesignLaunchErrorDetachesAndCleansUp() async throws {
        let tempRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let expected = StubProcessError(label: "codesign-launch")
        let runner = RecordingProcessRunner(
            codesignOutcome: .error(expected),
            detachOutcome: .error(StubProcessError(label: "detach-failed"))
        )
        let updater = AppUpdater(
            httpClient: makeValidDownloadHTTPClient(),
            processRunner: runner,
            teamIdentifierProvider: { "ABCDE12345" },
            temporaryDirectory: tempRoot
        )

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected StubProcessError")
        } catch let error as StubProcessError {
            XCTAssertEqual(error, expected)
        }

        let detachCount = await runner.detachCallCount
        let mountPointExisted = await runner.detachMountPointExisted
        XCTAssertEqual(detachCount, 1)
        XCTAssertEqual(mountPointExisted, [true])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
    }

    func testMissingAppDetachesAndCleansUp() async throws {
        let tempRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let runner = RecordingProcessRunner(createsAppOnAttach: false)
        let updater = AppUpdater(
            httpClient: makeValidDownloadHTTPClient(),
            processRunner: runner,
            teamIdentifierProvider: { "ABCDE12345" },
            temporaryDirectory: tempRoot
        )

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected appNotFoundInDMG")
        } catch AppUpdaterError.appNotFoundInDMG {
        }

        let detachCount = await runner.detachCallCount
        let mountPointExisted = await runner.detachMountPointExisted
        XCTAssertEqual(detachCount, 1)
        XCTAssertEqual(mountPointExisted, [true])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
    }

    func testRejectedAttachCleansUp() async throws {
        let tempRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let runner = RecordingProcessRunner(
            attachOutcome: .output(ProcessOutput(exitCode: 1, stdout: "", stderr: "attach failed"))
        )
        let updater = AppUpdater(
            httpClient: makeValidDownloadHTTPClient(),
            processRunner: runner,
            teamIdentifierProvider: { "ABCDE12345" },
            temporaryDirectory: tempRoot
        )

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected mountFailed")
        } catch AppUpdaterError.mountFailed(let detail) {
            XCTAssertEqual(detail, "attach failed")
        }

        let detachCount = await runner.detachCallCount
        XCTAssertEqual(detachCount, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
    }

    func testAttachErrorStillTriesToDetach() async throws {
        let tempRoot = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let expected = StubProcessError(label: "attach-timeout")
        let runner = RecordingProcessRunner(
            attachOutcome: .error(expected),
            detachOutcome: .error(StubProcessError(label: "detach-failed"))
        )
        let updater = AppUpdater(
            httpClient: makeValidDownloadHTTPClient(),
            processRunner: runner,
            teamIdentifierProvider: { "ABCDE12345" },
            temporaryDirectory: tempRoot
        )

        do {
            try await updater.downloadAndInstall(release: makeInstallableRelease(), targetAppURL: makeTargetAppURL())
            XCTFail("Expected StubProcessError")
        } catch let error as StubProcessError {
            XCTAssertEqual(error, expected)
        }

        let detachCount = await runner.detachCallCount
        let mountPointExisted = await runner.detachMountPointExisted
        XCTAssertEqual(detachCount, 1)
        XCTAssertEqual(mountPointExisted, [true])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
    }

    func testInstallScriptReplacesApp() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let targetApp = root.appendingPathComponent("GCPBar.app", isDirectory: true)
        let tempDir = root.appendingPathComponent("temp", isDirectory: true)
        let stagedApp = tempDir.appendingPathComponent("GCPBar.app", isDirectory: true)
        let backupApp = root.appendingPathComponent(".GCPBar.app.previous-\(UUID().uuidString)", isDirectory: true)

        try makeDummyApp(at: targetApp, versionText: "old")
        try makeDummyApp(at: stagedApp, versionText: "new")

        let status = try runInstallScript(
            pid: try finishedProcessID(),
            stagedApp: stagedApp,
            targetApp: targetApp,
            backupApp: backupApp,
            tempDir: tempDir
        )

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupApp.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))
    }

    func testInstallScriptRestoresAppWhenReplacementFails() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let targetApp = root.appendingPathComponent("GCPBar.app", isDirectory: true)
        let tempDir = root.appendingPathComponent("temp", isDirectory: true)
        let stagedApp = tempDir.appendingPathComponent("GCPBar.app", isDirectory: true)
        let backupApp = root.appendingPathComponent(".GCPBar.app.previous-\(UUID().uuidString)", isDirectory: true)

        try makeDummyApp(at: targetApp, versionText: "old")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let status = try runInstallScript(
            pid: try finishedProcessID(),
            stagedApp: stagedApp,
            targetApp: targetApp,
            backupApp: backupApp,
            tempDir: tempDir
        )

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupApp.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))
    }

    func testInstallScriptHandlesSpacesAndQuotesInPaths() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let appsDir = root.appendingPathComponent(#"My "Apps" $HOME"#, isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        let targetApp = appsDir.appendingPathComponent("GCPBar.app", isDirectory: true)
        let tempDir = root.appendingPathComponent(#"temp "dir" $HOME"#, isDirectory: true)
        let stagedApp = tempDir.appendingPathComponent("GCPBar.app", isDirectory: true)
        let backupApp = appsDir.appendingPathComponent(".GCPBar.app.previous-\(UUID().uuidString)", isDirectory: true)

        try makeDummyApp(at: targetApp, versionText: "old")
        try makeDummyApp(at: stagedApp, versionText: "new")

        let status = try runInstallScript(
            pid: try finishedProcessID(),
            stagedApp: stagedApp,
            targetApp: targetApp,
            backupApp: backupApp,
            tempDir: tempDir
        )

        XCTAssertEqual(status, 0)
        XCTAssertEqual(try String(contentsOf: targetApp.appendingPathComponent("version.txt"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupApp.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))
    }
}
