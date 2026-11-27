import Foundation
import Security

public struct ServiceAccountCredentials: Codable, Equatable, Sendable {
    public let projectID: String
    public let clientEmail: String
    public let privateKey: String
    public let tokenURI: String

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case clientEmail = "client_email"
        case privateKey = "private_key"
        case tokenURI = "token_uri"
    }

    public init(
        projectID: String,
        clientEmail: String,
        privateKey: String,
        tokenURI: String = "https://oauth2.googleapis.com/token"
    ) {
        self.projectID = projectID
        self.clientEmail = clientEmail
        self.privateKey = privateKey
        self.tokenURI = tokenURI
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(String.self, forKey: .projectID)
        clientEmail = try container.decode(String.self, forKey: .clientEmail)
        privateKey = try container.decode(String.self, forKey: .privateKey)
        tokenURI = try container.decodeIfPresent(String.self, forKey: .tokenURI) ?? "https://oauth2.googleapis.com/token"
    }

    public func validate() throws {
        guard !projectID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AuthError.invalidServiceAccountKey("Missing project_id")
        }
        guard !clientEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AuthError.invalidServiceAccountKey("Missing client_email")
        }
        guard let url = URL(string: tokenURI),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else {
            throw AuthError.invalidServiceAccountKey("token_uri must be a valid HTTPS URL")
        }
    }
}

public enum PKCS8RSAKeyParser {
    public static func extractPKCS1PrivateKey(fromPEM pem: String) throws -> Data {
        let normalized = pem.replacingOccurrences(of: "\\n", with: "\n")
        let lines = normalized
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----BEGIN") && !$0.hasPrefix("-----END") }

        guard let der = Data(base64Encoded: lines.joined()) else {
            throw AuthError.invalidServiceAccountKey("Invalid base64 in PEM private key")
        }

        if normalized.contains("BEGIN RSA PRIVATE KEY") {
            return der
        }

        var index = 0
        let outerSequence = try readDERElement(from: der, at: &index, expectedTag: 0x30)
        var innerIndex = 0
        _ = try readDERElement(from: outerSequence, at: &innerIndex, expectedTag: 0x02)
        _ = try readDERElement(from: outerSequence, at: &innerIndex, expectedTag: 0x30)
        let pkcs1 = try readDERElement(from: outerSequence, at: &innerIndex, expectedTag: 0x04)
        return pkcs1
    }

    private static func readDERElement(from data: Data, at index: inout Int, expectedTag: UInt8) throws -> Data {
        guard index < data.count, data[index] == expectedTag else {
            throw AuthError.invalidServiceAccountKey("Unexpected ASN.1 tag in private key")
        }
        index += 1
        let length = try readDERLength(from: data, at: &index)
        guard index + length <= data.count else {
            throw AuthError.invalidServiceAccountKey("Truncated ASN.1 element in private key")
        }
        let slice = data[index..<(index + length)]
        index += length
        return Data(slice)
    }

    private static func readDERLength(from data: Data, at index: inout Int) throws -> Int {
        guard index < data.count else {
            throw AuthError.invalidServiceAccountKey("Unexpected end of ASN.1 length")
        }
        let first = data[index]
        index += 1
        if first < 0x80 {
            return Int(first)
        }
        let byteCount = Int(first & 0x7F)
        guard byteCount > 0, byteCount <= 4, index + byteCount <= data.count else {
            throw AuthError.invalidServiceAccountKey("Invalid ASN.1 length encoding")
        }
        var length = 0
        for _ in 0..<byteCount {
            length = (length << 8) | Int(data[index])
            index += 1
        }
        return length
    }
}

public struct ServiceAccountTokenProvider: Sendable {
    private let keychain: KeychainStoring
    private let httpClient: HTTPClient
    private let scopes = "https://www.googleapis.com/auth/bigquery.readonly https://www.googleapis.com/auth/compute.readonly"

    public init(
        keychain: KeychainStoring = MacOSKeychainStore(),
        httpClient: HTTPClient = URLSessionHTTPClient()
    ) {
        self.keychain = keychain
        self.httpClient = httpClient
    }

    public func mintToken(keychainAccount: String, now: Date = Date()) async throws -> AccessToken {
        guard let data = try keychain.load(account: keychainAccount) else {
            throw AuthError.serviceAccountKeyNotFound
        }

        let credentials: ServiceAccountCredentials
        do {
            credentials = try JSONDecoder().decode(ServiceAccountCredentials.self, from: data)
        } catch {
            throw AuthError.invalidServiceAccountKey("Failed to decode Service Account JSON")
        }
        try credentials.validate()

        let assertion = try buildSignedJWT(credentials: credentials, now: now)
        guard let tokenURL = URL(string: credentials.tokenURI) else {
            throw AuthError.invalidServiceAccountKey("Invalid token_uri")
        }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let grantType = "urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer"
        request.httpBody = Data("grant_type=\(grantType)&assertion=\(assertion)".utf8)

        let response = try await httpClient.send(request)
        guard (200...299).contains(response.statusCode) else {
            let body = String(data: response.data, encoding: .utf8) ?? "HTTP \(response.statusCode)"
            throw AuthError.tokenExchangeFailed(body)
        }

        let decoded: TokenResponse
        do {
            decoded = try JSONDecoder().decode(TokenResponse.self, from: response.data)
        } catch {
            throw AuthError.tokenExchangeFailed("Invalid OAuth token response")
        }

        return AccessToken(
            value: decoded.accessToken,
            expiresAt: now.addingTimeInterval(TimeInterval(decoded.expiresIn))
        )
    }

    private func buildSignedJWT(credentials: ServiceAccountCredentials, now: Date) throws -> String {
        let headerJSON = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT"])
        let issuedAt = Int(now.timeIntervalSince1970)
        let expiresAt = issuedAt + 3600
        let claims: [String: Any] = [
            "iss": credentials.clientEmail,
            "scope": scopes,
            "aud": credentials.tokenURI,
            "iat": issuedAt,
            "exp": expiresAt
        ]
        let claimsJSON = try JSONSerialization.data(withJSONObject: claims)
        let signingInput = "\(base64URLEncode(headerJSON)).\(base64URLEncode(claimsJSON))"

        let pkcs1DER = try PKCS8RSAKeyParser.extractPKCS1PrivateKey(fromPEM: credentials.privateKey)
        let keyAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        var keyError: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(pkcs1DER as CFData, keyAttributes as CFDictionary, &keyError) else {
            let detail = keyError?.takeRetainedValue().localizedDescription ?? "Unable to construct RSA key"
            throw AuthError.invalidServiceAccountKey(detail)
        }

        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            secKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            Data(signingInput.utf8) as CFData,
            &signError
        ) as Data? else {
            let detail = signError?.takeRetainedValue().localizedDescription ?? "Unable to sign JWT"
            throw AuthError.invalidServiceAccountKey(detail)
        }

        return "\(signingInput).\(base64URLEncode(signature))"
    }

    private func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let expiresIn: Int

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
        }
    }
}
