import Foundation

public struct HTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPResponse
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> HTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GCPAPIError.httpStatus(0, "Invalid HTTP response")
        }
        return HTTPResponse(statusCode: http.statusCode, data: data)
    }
}

public enum GCPAPIError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case httpStatus(Int, String)
    case invalidRequest(String)

    public static func from(response: HTTPResponse) -> GCPAPIError? {
        guard !(200...299).contains(response.statusCode) else {
            return nil
        }
        let message = extractMessage(from: response.data)
        switch response.statusCode {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden(message)
        case 404:
            return .notFound(message)
        default:
            return .httpStatus(response.statusCode, message)
        }
    }

    private static func extractMessage(from data: Data) -> String {
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
           let message = envelope.error?.message,
           !message.isEmpty {
            return message
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return String(raw.prefix(240))
        }
        return "Request failed"
    }

    private struct ErrorEnvelope: Decodable {
        struct InnerError: Decodable {
            let message: String?
        }
        let error: InnerError?
    }
}
