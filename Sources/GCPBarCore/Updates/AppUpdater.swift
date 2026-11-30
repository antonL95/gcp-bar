import CryptoKit
import Foundation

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
    public let htmlURL: URL
    public let dmgDownloadURL: URL?
    public let sha256DownloadURL: URL?
    public let releaseNotes: String?

    public init(
        version: SemanticVersion,
        tagName: String,
        htmlURL: URL,
        dmgDownloadURL: URL?,
        sha256DownloadURL: URL?,
        releaseNotes: String?
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.dmgDownloadURL = dmgDownloadURL
        self.sha256DownloadURL = sha256DownloadURL
        self.releaseNotes = releaseNotes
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
    case mountFailed(String)
    case appNotFoundInDMG
    case signatureVerificationFailed
    case notRunningFromAppBundle

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Could not read GitHub release metadata."
        case .missingDMGAsset:
            return "No DMG installer attached to this release."
        case .checksumMismatch:
            return "Downloaded DMG failed SHA-256 verification."
        case .mountFailed(let detail):
            return "Could not mount update DMG: \(detail)"
        case .appNotFoundInDMG:
            return "GCPBar.app was not found inside the update DMG."
        case .signatureVerificationFailed:
            return "Update failed macOS code signature verification."
        case .notRunningFromAppBundle:
            return "In-app install requires running from GCPBar.app."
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

    public init(
        httpClient: HTTPClient = URLSessionHTTPClient(),
        repository: String = "antonL95/gcp-bar"
    ) {
        self.httpClient = httpClient
        self.repository = repository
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
        guard let latestVersion = SemanticVersion(decoded.tagName),
              let htmlURL = URL(string: decoded.htmlURL) else {
            throw AppUpdaterError.invalidResponse
        }
        guard latestVersion > current else {
            return nil
        }

        let dmgURL = decoded.assets
            .first(where: { $0.name.hasSuffix(".dmg") })
            .flatMap { URL(string: $0.browserDownloadURL) }
        let shaURL = decoded.assets
            .first(where: { $0.name.hasSuffix(".dmg.sha256") })
            .flatMap { URL(string: $0.browserDownloadURL) }

        return ReleaseInfo(
            version: latestVersion,
            tagName: decoded.tagName,
            htmlURL: htmlURL,
            dmgDownloadURL: dmgURL,
            sha256DownloadURL: shaURL,
            releaseNotes: decoded.body
        )
    }

    public func downloadAndInstall(release: ReleaseInfo, targetAppURL: URL) async throws {
        guard targetAppURL.pathExtension == "app" else {
            throw AppUpdaterError.notRunningFromAppBundle
        }
        guard let dmgURL = release.dmgDownloadURL else {
            throw AppUpdaterError.missingDMGAsset
        }

        var dmgRequest = URLRequest(url: dmgURL)
        dmgRequest.httpMethod = "GET"
        let dmgResponse = try await httpClient.send(dmgRequest)
        if let apiError = GCPAPIError.from(response: dmgResponse) {
            throw apiError
        }

        if let shaURL = release.sha256DownloadURL {
            var shaRequest = URLRequest(url: shaURL)
            shaRequest.httpMethod = "GET"
            let shaResponse = try await httpClient.send(shaRequest)
            if (200...299).contains(shaResponse.statusCode),
               let checksumText = String(data: shaResponse.data, encoding: .utf8) {
                guard Self.verifySHA256(data: dmgResponse.data, checksumText: checksumText) else {
                    throw AppUpdaterError.checksumMismatch
                }
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gcpbar-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dmgFile = tempDir.appendingPathComponent("GCPBar-\(release.tagName).dmg")
        try dmgResponse.data.write(to: dmgFile, options: .atomic)

        let mountPoint = tempDir.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)

        let runner = FoundationProcessRunner()
        let attachResult = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["attach", dmgFile.path, "-nobrowse", "-quiet", "-mountpoint", mountPoint.path]
        )
        guard attachResult.exitCode == 0 else {
            throw AppUpdaterError.mountFailed(attachResult.stderr)
        }

        let mountedApp = mountPoint.appendingPathComponent("GCPBar.app")
        guard FileManager.default.fileExists(atPath: mountedApp.path) else {
            _ = try? await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mountPoint.path, "-quiet", "-force"]
            )
            throw AppUpdaterError.appNotFoundInDMG
        }

        let verifyResult = try await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/codesign"),
            arguments: ["--verify", "--strict", mountedApp.path]
        )
        guard verifyResult.exitCode == 0 else {
            _ = try? await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
                arguments: ["detach", mountPoint.path, "-quiet", "-force"]
            )
            throw AppUpdaterError.signatureVerificationFailed
        }

        let stagedApp = tempDir.appendingPathComponent("GCPBar.app")
        try FileManager.default.copyItem(at: mountedApp, to: stagedApp)

        _ = try? await runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["detach", mountPoint.path, "-quiet", "-force"]
        )

        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptPath = tempDir.appendingPathComponent("install.sh")
        let script = """
        #!/bin/sh
        while kill -0 \(pid) 2>/dev/null; do
          sleep 0.2
        done
        rm -rf "\(targetAppURL.path)"
        mv "\(stagedApp.path)" "\(targetAppURL.path)"
        open "\(targetAppURL.path)"
        rm -rf "\(tempDir.path)"
        """
        try script.write(to: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = [scriptPath.path]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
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
        let htmlURL: String
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }
    }
}
