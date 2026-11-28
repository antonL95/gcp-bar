import CryptoKit
import XCTest
@testable import GCPBarCore

private actor UpdaterStubHTTPClient: HTTPClient {
    var handler: @Sendable (URLRequest) throws -> HTTPResponse

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try handler(request)
    }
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
            release.dmgDownloadURL?.absoluteString,
            "https://github.com/antonL95/gcp-bar/releases/download/v0.2.0/GCPBar-v0.2.0.dmg"
        )
        XCTAssertEqual(
            release.sha256DownloadURL?.absoluteString,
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
}
