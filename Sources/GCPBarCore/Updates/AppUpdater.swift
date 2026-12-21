import CryptoKit
import Foundation
import Security

public struct SemanticVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        let core = stripped.split(separator: "-").first.map(String.init) ?? stripped
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else {
            return nil
        }
        self.major = parts[0]
        self.minor = parts[1]
        self.patch = parts[2]
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let dmgURL: URL
    public let sha256URL: URL

    public init(version: SemanticVersion, tagName: String, dmgURL: URL, sha256URL: URL) {
        self.version = version
        self.tagName = tagName
        self.dmgURL = dmgURL
        self.sha256URL = sha256URL
    }
}

public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(ReleaseInfo)
    case installing(ReleaseInfo)
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }
}

public enum AppUpdaterError: Error, LocalizedError, Sendable {
    case invalidResponse
    case missingDMGAsset
    case checksumMismatch
    case checksumUnavailable
    case unsignedRunningApp
    case mountFailed(String)
    case appNotFoundInDMG
    case signatureVerificationFailed
    case notRunningFromAppBundle
    case installLocationNotWritable

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Could not read GitHub release metadata."
        case .missingDMGAsset:
            return "No DMG installer attached to this release."
        case .checksumMismatch:
            return "Downloaded DMG failed SHA-256 verification."
        case .checksumUnavailable:
            return "Could not download the update checksum."
        case .unsignedRunningApp:
            return "In-app updates require a signed GCPBar.app."
        case .mountFailed(let detail):
            return "Could not mount update DMG: \(detail)"
        case .appNotFoundInDMG:
            return "GCPBar.app was not found inside the update DMG."
        case .signatureVerificationFailed:
            return "Update failed macOS code signature verification."
        case .notRunningFromAppBundle:
            return "In-app install requires running from GCPBar.app."
        case .installLocationNotWritable:
            return "GCPBar cannot replace itself in this folder. Move it to a folder you can write to, or install the update manually."
        }
    }
}

public protocol AppUpdating: Sendable {
    func checkForUpdates(currentVersion: String) async throws -> ReleaseInfo?
    func downloadAndInstall(release: ReleaseInfo, targetAppURL: URL) async throws
}

public struct AppUpdater: AppUpdating {
    private let httpClient: HTTPClient
    private let repository: String
    private let processRunner: ProcessRunning
    private let teamIdentifierProvider: @Sendable () -> String?
    private let temporaryDirectory: URL

    public init(
        httpClient: HTTPClient = URLSessionHTTPClient(),
        repository: String = "antonL95/gcp-bar",
        processRunner: ProcessRunning = FoundationProcessRunner(),
        teamIdentifierProvider: @escaping @Sendable () -> String? = { AppUpdater.runningTeamIdentifier() },
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.httpClient = httpClient
        self.repository = repository
        self.processRunner = processRunner
        self.teamIdentifierProvider = teamIdentifierProvider
        self.temporaryDirectory = temporaryDirectory
    }

    public static func runningTeamIdentifier(bundleURL: URL = Bundle.main.bundleURL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return nil
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &information
        ) == errSecSuccess,
              let info = information as? [String: Any],
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return team
    }

    static let installScript = #"""
    #!/bin/sh
    pid="$1"
    staged="$2"
    target="$3"
    backup="$4"
    temp_dir="$5"
    open_cmd="${6:-/usr/bin/open}"

    while kill -0 "$pid" 2>/dev/null; do
      sleep 0.2
    done

    if mv -- "$target" "$backup" 2>/dev/null; then
      if mv -- "$staged" "$target" 2>/dev/null; then
        rm -rf -- "$backup"
      else
        rm -rf -- "$target"
        mv -- "$backup" "$target" 2>/dev/null || true
      fi
    fi

    "$open_cmd" "$target"
    rm -rf -- "$temp_dir"
    """#

    static func signatureRequirement(teamIdentifier: String) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    public static func currentAppVersion(bundle: Bundle = .main) -> String {
        (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }

    public static func verifySHA256(data: Data, checksumText: String) -> Bool {
        guard let expected = checksumText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map({ String($0).lowercased() }),
              !expected.isEmpty else {
            return false
        }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == expected
    }

    public func checkForUpdates(currentVersion: String) async throws -> ReleaseInfo? {
        guard let current = SemanticVersion(currentVersion),
              let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw AppUpdaterError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("GCPBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let response = try await httpClient.send(request)
        if response.statusCode == 404 {
            return nil
        }
        if let apiError = GCPAPIError.from(response: response) {
            throw apiError
        }

        let decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: response.data)
        guard let latestVersion = SemanticVersion(decoded.tagName) else {
            throw AppUpdaterError.invalidResponse
        }
        guard latestVersion > current else {
            return nil
        }

        guard let dmgURL = decoded.assets
            .first(where: { $0.name.hasSuffix(".dmg") })
            .flatMap({ URL(string: $0.browserDownloadURL) }),
              let shaURL = decoded.assets
            .first(where: { $0.name.hasSuffix(".dmg.sha256") })
            .flatMap({ URL(string: $0.browserDownloadURL) }) else {
            return nil
        }

        return ReleaseInfo(
            version: latestVersion,
            tagName: decoded.tagName,
            dmgURL: dmgURL,
            sha256URL: shaURL
        )
    }

    public func downloadAndInstall(release: ReleaseInfo, targetAppURL: URL) async throws {
        guard targetAppURL.pathExtension == "app" else {
            throw AppUpdaterError.notRunningFromAppBundle
        }
        guard let teamIdentifier = teamIdentifierProvider() else {
            throw AppUpdaterError.unsignedRunningApp
        }
        guard FileManager.default.isWritableFile(atPath: targetAppURL.deletingLastPathComponent().path) else {
            throw AppUpdaterError.installLocationNotWritable
        }

        var shaRequest = URLRequest(url: release.sha256URL)
        shaRequest.httpMethod = "GET"
        let shaResponse = try await httpClient.send(shaRequest)
        guard (200...299).contains(shaResponse.statusCode),
              let checksumText = String(data: shaResponse.data, encoding: .utf8) else {
            throw AppUpdaterError.checksumUnavailable
        }

        var dmgRequest = URLRequest(url: release.dmgURL)
        dmgRequest.httpMethod = "GET"
        let dmgResponse = try await httpClient.send(dmgRequest)
        if let apiError = GCPAPIError.from(response: dmgResponse) {
            throw apiError
        }
        guard Self.verifySHA256(data: dmgResponse.data, checksumText: checksumText) else {
            throw AppUpdaterError.checksumMismatch
        }

        let tempDir = temporaryDirectory
            .appendingPathComponent("gcpbar-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        do {
            let dmgFile = tempDir.appendingPathComponent("GCPBar-\(release.tagName).dmg")
            try dmgResponse.data.write(to: dmgFile, options: .atomic)

            let mountPoint = tempDir.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

            let stagedApp = tempDir.appendingPathComponent("GCPBar.app")
            try await withMountedImage(dmgFile: dmgFile, mountPoint: mountPoint) { mountedVolume in
                let mountedApp = mountedVolume.appendingPathComponent("GCPBar.app")
                guard FileManager.default.fileExists(atPath: mountedApp.path) else {
                    throw AppUpdaterError.appNotFoundInDMG
                }

                let verifyResult = try await processRunner.run(
                    executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
                    arguments: [
                        "--verify",
                        "--strict",
                        "-R",
                        "=" + Self.signatureRequirement(teamIdentifier: teamIdentifier),
                        mountedApp.path
                    ]
                )
                guard verifyResult.exitCode == 0 else {
                    throw AppUpdaterError.signatureVerificationFailed
                }

                try FileManager.default.copyItem(at: mountedApp, to: stagedApp)
            }

            let pid = ProcessInfo.processInfo.processIdentifier
            let backupApp = targetAppURL
                .deletingLastPathComponent()
                .appendingPathComponent(".\(targetAppURL.lastPathComponent).previous-\(UUID().uuidString)")
            let scriptPath = tempDir.appendingPathComponent("install.sh")
            try Self.installScript.write(to: scriptPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath.path)

            let launcher = Process()
            launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
            launcher.arguments = [
                scriptPath.path,
                String(pid),
                stagedApp.path,
                targetAppURL.path,
                backupApp.path,
                tempDir.path
            ]
            launcher.standardInput = FileHandle.nullDevice
            launcher.standardOutput = FileHandle.nullDevice
            launcher.standardError = FileHandle.nullDevice
            try launcher.run()
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    private func detachImage(at mountPoint: URL) async {
        _ = try? await processRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["detach", mountPoint.path, "-quiet", "-force"]
        )
    }

    private func withMountedImage<T: Sendable>(
        dmgFile: URL,
        mountPoint: URL,
        body: (URL) async throws -> T
    ) async throws -> T {
        let attachResult: ProcessOutput
        do {
            attachResult = try await processRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["attach", dmgFile.path, "-nobrowse", "-quiet", "-mountpoint", mountPoint.path]
            )
        } catch {
            await detachImage(at: mountPoint)
            throw error
        }

        guard attachResult.exitCode == 0 else {
            throw AppUpdaterError.mountFailed(attachResult.stderr)
        }

        do {
            let result = try await body(mountPoint)
            await detachImage(at: mountPoint)
            return result
        } catch {
            await detachImage(at: mountPoint)
            throw error
        }
    }

    private struct GitHubReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: String

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }
        let tagName: String
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case assets
        }
    }
}
