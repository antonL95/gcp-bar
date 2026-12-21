import XCTest
import Security
@testable import GCPBarCore

private actor MockProcessRunner: ProcessRunning {
    var handler: @Sendable (URL, [String]) throws -> ProcessOutput
    private(set) var callCount = 0

    init(handler: @escaping @Sendable (URL, [String]) throws -> ProcessOutput) {
        self.handler = handler
    }

    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        callCount += 1
        return try handler(executableURL, arguments)
    }
}

private final class InMemoryKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func save(data: Data, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = data
    }

    func load(account: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    func delete(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}

private actor MockHTTPClient: HTTPClient {
    var handler: @Sendable (URLRequest) throws -> HTTPResponse
    private(set) var requests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        requests.append(request)
        return try handler(request)
    }
}

private actor GatedProcessRunner: ProcessRunning {
    private(set) var callCount = 0
    private var openOutput: ProcessOutput?
    private var waiters: [CheckedContinuation<ProcessOutput, Never>] = []

    func run(executableURL: URL, arguments: [String]) async throws -> ProcessOutput {
        callCount += 1
        if let openOutput {
            return openOutput
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open(with output: ProcessOutput) {
        openOutput = output
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: output)
        }
    }
}

private func makeGCloudComposite(runner: ProcessRunning) -> CompositeTokenProvider {
    CompositeTokenProvider(
        gcloudProvider: GCloudTokenProvider(
            processRunner: runner,
            executablePathProvider: { "/opt/homebrew/bin/gcloud" }
        ),
        serviceAccountProvider: ServiceAccountTokenProvider(keychain: InMemoryKeychainStore())
    )
}

private let personalMode = AuthMode.gcloud(configurationName: "personal")

final class AuthTests: XCTestCase {
    @MainActor func testNeutralDirectoryAndEOF() async throws {
        let runner = FoundationProcessRunner(timeout: 3, currentDirectoryURL: URL(fileURLWithPath: "/"))
        let output = try await runner.run(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "read x && exit 1; pwd; head -c 262144 /dev/zero >&2"])
        XCTAssertEqual(output.stdout, "/\n")
        XCTAssertEqual(output.stderr.utf8.count, 262144)
    }

    func testGCloudTokenProviderReturnsTrimmedToken() async throws {
        let runner = MockProcessRunner { _, args in
            XCTAssertEqual(args, ["auth", "print-access-token", "--configuration=personal"])
            return ProcessOutput(exitCode: 0, stdout: "ya29.test-token\n", stderr: "")
        }
        let provider = GCloudTokenProvider(
            processRunner: runner,
            executablePathProvider: { "/opt/homebrew/bin/gcloud" }
        )

        let token = try await provider.accessToken(forConfiguration: "personal")
        XCTAssertEqual(token, "ya29.test-token")
    }

    func testGCloudPathExpandsTilde() {
        let expected = NSHomeDirectory() + "/bin/gcloud"
        XCTAssertEqual(
            GCloudTokenProvider.resolveGCloudPath(customPath: "~/bin/gcloud", executable: { $0 == expected }),
            expected
        )
    }

    func testProcessRunnerPrependsHomebrewPathsAndSetsCloudSDKPython() {
        let baseEnv = ["PATH": "/usr/bin:/bin"]
        let env = FoundationProcessRunner.augmentedEnvironment(
            base: baseEnv,
            isExecutable: { path in path == "/opt/homebrew/bin/python3" }
        )
        let path = env["PATH"] ?? ""
        XCTAssertTrue(path.hasPrefix("/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:"))
        XCTAssertTrue(path.hasSuffix("/usr/bin:/bin"))
        XCTAssertEqual(env["CLOUDSDK_PYTHON"], "/opt/homebrew/bin/python3")

        let preserved = FoundationProcessRunner.augmentedEnvironment(
            base: ["PATH": "/usr/bin", "CLOUDSDK_PYTHON": "/custom/python3"],
            isExecutable: { _ in true }
        )
        XCTAssertEqual(preserved["CLOUDSDK_PYTHON"], "/custom/python3")
    }

    func testGCloudTokenProviderDetectsReauthRequired() async throws {
        let runner = MockProcessRunner { _, _ in
            ProcessOutput(
                exitCode: 1,
                stdout: "",
                stderr: "ERROR: (gcloud.auth.print-access-token) Reauthentication failed. Please run `gcloud auth login`."
            )
        }
        let provider = GCloudTokenProvider(
            processRunner: runner,
            executablePathProvider: { "/opt/homebrew/bin/gcloud" }
        )

        do {
            _ = try await provider.accessToken(forConfiguration: "personal")
            XCTFail("Expected AuthError.reauthRequired")
        } catch let error as AuthError {
            XCTAssertEqual(error, .reauthRequired(configurationName: "personal"))
        }
    }

    func testServiceAccountSignsPKCS8KeyAndExchangesTokenWithCaching() async throws {
        let (pkcs8PEM, publicKey) = try generateTestPKCS8RSAKeyPair()
        let credentials = ServiceAccountCredentials(
            projectID: "proj-test",
            clientEmail: "monitor@proj-test.iam.gserviceaccount.com",
            privateKey: pkcs8PEM,
            tokenURI: "https://oauth2.googleapis.com/token"
        )
        let keychain = InMemoryKeychainStore()
        let jsonData = try JSONEncoder().encode(credentials)
        try keychain.save(data: jsonData, account: "sa:test")

        let httpClient = MockHTTPClient { request in
            XCTAssertEqual(request.url?.absoluteString, "https://oauth2.googleapis.com/token")
            let responseJSON = #"{"access_token":"ya29.sa-token","expires_in":3600,"token_type":"Bearer"}"#
            return HTTPResponse(statusCode: 200, data: Data(responseJSON.utf8))
        }

        let saProvider = ServiceAccountTokenProvider(keychain: keychain, httpClient: httpClient)
        let composite = CompositeTokenProvider(
            gcloudProvider: GCloudTokenProvider(
                processRunner: MockProcessRunner { _, _ in ProcessOutput(exitCode: 1, stdout: "", stderr: "") },
                executablePathProvider: { nil }
            ),
            serviceAccountProvider: saProvider
        )

        let mode = AuthMode.serviceAccount(
            keychainAccount: "sa:test",
            clientEmail: "monitor@proj-test.iam.gserviceaccount.com"
        )
        let first = try await composite.accessToken(for: mode)
        let second = try await composite.accessToken(for: mode)
        XCTAssertEqual(first, "ya29.sa-token")
        XCTAssertEqual(second, "ya29.sa-token")

        let requests = await httpClient.requests
        XCTAssertEqual(requests.count, 1)

        let body = String(data: try XCTUnwrap(requests[0].httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(body.contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer"))
        let assertion = try XCTUnwrap(
            body.split(separator: "&")
                .first { $0.hasPrefix("assertion=") }
                .map { String($0.dropFirst("assertion=".count)) }
        )
        let jwtParts = assertion.split(separator: ".")
        XCTAssertEqual(jwtParts.count, 3)

        let signingInput = Data("\(jwtParts[0]).\(jwtParts[1])".utf8)
        let signature = try XCTUnwrap(Self.base64URLDecode(String(jwtParts[2])))
        var verifyError: Unmanaged<CFError>?
        let verified = SecKeyVerifySignature(
            publicKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            signingInput as CFData,
            signature as CFData,
            &verifyError
        )
        XCTAssertTrue(verified, "RS256 JWT signature failed verification")
    }

    func testServiceAccountRejectsNonHTTPSTokenURI() async throws {
        let (pkcs8PEM, _) = try generateTestPKCS8RSAKeyPair()
        let credentials = ServiceAccountCredentials(
            projectID: "proj-test",
            clientEmail: "monitor@proj-test.iam.gserviceaccount.com",
            privateKey: pkcs8PEM,
            tokenURI: "http://evil.example.com/token"
        )
        let keychain = InMemoryKeychainStore()
        try keychain.save(data: try JSONEncoder().encode(credentials), account: "sa:http")

        let httpClient = MockHTTPClient { _ in
            XCTFail("Should never POST signed JWT over cleartext HTTP")
            return HTTPResponse(statusCode: 200, data: Data())
        }
        let saProvider = ServiceAccountTokenProvider(keychain: keychain, httpClient: httpClient)

        do {
            _ = try await saProvider.mintToken(keychainAccount: "sa:http")
            XCTFail("Expected invalidServiceAccountKey for non-HTTPS token_uri")
        } catch let error as AuthError {
            guard case .invalidServiceAccountKey = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    private func generateTestPKCS8RSAKeyPair() throws -> (String, SecKey) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = ["genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)

        let pemData = pipe.fileHandleForReading.readDataToEndOfFile()
        let pem = try XCTUnwrap(String(data: pemData, encoding: .utf8))
        let pkcs1DER = try PKCS8RSAKeyParser.extractPKCS1PrivateKey(fromPEM: pem)
        let keyAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        var error: Unmanaged<CFError>?
        let privateKey = try XCTUnwrap(SecKeyCreateWithData(pkcs1DER as CFData, keyAttributes as CFDictionary, &error))
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(privateKey))
        return (pem, publicKey)
    }

    private static func base64URLDecode(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
    func testConcurrentTokenRequestsShareOneGCloudCall() async throws {
        let runner = GatedProcessRunner()
        let composite = makeGCloudComposite(runner: runner)

        async let first = composite.accessToken(for: personalMode)
        async let second = composite.accessToken(for: personalMode)
        while await runner.callCount < 1 {
            await Task.yield()
        }
        for _ in 0..<50 {
            await Task.yield()
        }
        await runner.open(with: ProcessOutput(exitCode: 0, stdout: "ya29.a", stderr: ""))

        let tokens = try await [first, second]
        XCTAssertEqual(tokens, ["ya29.a", "ya29.a"])
        let calls = await runner.callCount
        XCTAssertEqual(calls, 1)
    }

    func testInvalidateDuringRefreshForcesNewToken() async throws {
        let runner = GatedProcessRunner()
        let composite = makeGCloudComposite(runner: runner)

        let pending = Task { try await composite.accessToken(for: personalMode) }
        while await runner.callCount < 1 {
            await Task.yield()
        }
        await composite.invalidate(for: personalMode)
        await runner.open(with: ProcessOutput(exitCode: 0, stdout: "ya29.a", stderr: ""))
        _ = try await pending.value
        await runner.open(with: ProcessOutput(exitCode: 0, stdout: "ya29.b", stderr: ""))

        let token = try await composite.accessToken(for: personalMode)
        XCTAssertEqual(token, "ya29.b")
        let calls = await runner.callCount
        XCTAssertEqual(calls, 2)
    }

    func testFailedRefreshIsNotCached() async throws {
        let calls = AuthCallCounter()
        let runner = MockProcessRunner { _, _ in
            if calls.next() == 1 {
                return ProcessOutput(exitCode: 1, stdout: "", stderr: "ERROR: invalid_grant")
            }
            return ProcessOutput(exitCode: 0, stdout: "ya29.ok", stderr: "")
        }
        let composite = makeGCloudComposite(runner: runner)

        do {
            _ = try await composite.accessToken(for: personalMode)
            XCTFail("Expected reauthRequired")
        } catch AuthError.reauthRequired {
        }
        let token = try await composite.accessToken(for: personalMode)
        XCTAssertEqual(token, "ya29.ok")
        let runs = await runner.callCount
        XCTAssertEqual(runs, 2)
    }

    func testProcessRunnerTimesOut() async throws {
        let runner = FoundationProcessRunner(timeout: 0.2)
        let started = Date()
        do {
            _ = try await runner.run(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"])
            XCTFail("Expected timeout")
        } catch let error as ProcessRunnerError {
            XCTAssertEqual(error, .timedOut(seconds: 0.2))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }
}

private final class AuthCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
