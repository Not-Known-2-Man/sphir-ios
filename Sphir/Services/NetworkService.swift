//
//  NetworkService.swift
//  Sphir
//
//  Thin async/await HTTP client for the Sphir API. Injects JSON + auth
//  headers, decodes into Decodable types, and signals a 401 by clearing the
//  Keychain and posting `.sphirUnauthorized` (AuthSession listens for it).
//

import Foundation

extension Notification.Name {
    /// Posted when the API returns 401; observers should sign the user out.
    static let sphirUnauthorized = Notification.Name("SphirUnauthorized")
}

enum HTTPMethod: String {
    case get = "GET", post = "POST", put = "PUT", delete = "DELETE"
}

enum NetworkError: Error, LocalizedError {
    case invalidURL
    case unauthorized
    case invalidCredentials
    case server(status: Int, body: String?)
    case decoding(Error)
    case transport(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:            return String(localized: "Invalid request URL.")
        case .unauthorized:          return String(localized: "Your session expired. Please sign in again.")
        case .invalidCredentials:    return String(localized: "Incorrect email or password.")
        case .server(let status, _): return String(localized: "The server returned an error (\(status)).")
        case .decoding:              return String(localized: "Couldn't read the server's response.")
        case .transport:             return String(localized: "Couldn't reach Sphir. Check your connection.")
        }
    }
}

/// Type-erased Encodable so callers can pass any request body.
struct AnyEncodable: Encodable {
    private let encodeTo: (Encoder) throws -> Void
    init(_ wrapped: Encodable) { encodeTo = wrapped.encode }
    func encode(to encoder: Encoder) throws { try encodeTo(encoder) }
}

/// Use as the response type for endpoints that return no meaningful body.
struct EmptyResponse: Decodable {}

final class NetworkService {
    /// XCTestConfigurationFilePath is also set in the app process under UI tests, so a UI test
    /// that launches with LOCAL_API (a DEBUG-only local API) keeps the network on.
    static let isRunningTests: Bool = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("LOCAL_API") { return false }
        #endif
        return true
    }()
    static let shared = NetworkService(allowsNetwork: !NetworkService.isRunningTests)

    let baseURL: URL = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("LOCAL_API") {
            return URL(string: "http://localhost:3000")!
        }
        #endif
        // Pilot backend: SphirAPIBaseURL in Info.plist. The fallback is the pilot API too,
        // never production (api.sphir.io).
        if let value = Bundle.main.object(forInfoDictionaryKey: "SphirAPIBaseURL") as? String,
           !value.isEmpty, let url = URL(string: value) {
            return url
        }
        return URL(string: "https://sphir-api.onrender.com")!
    }()
    private let session: URLSession
    private let allowsNetwork: Bool
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    /// Where `.sphirUnauthorized` is posted; tests pass their own center.
    private let notificationCenter: NotificationCenter

    init(session: URLSession = .shared, allowsNetwork: Bool = true,
         notificationCenter: NotificationCenter = .default) {
        self.session = session
        self.allowsNetwork = allowsNetwork
        self.notificationCenter = notificationCenter
        decoder = JSONDecoder()
        encoder = JSONEncoder()
    }

    /// Perform a request and decode the JSON body into `T`.
    @discardableResult
    func request<T: Decodable>(
        _ path: String,
        method: HTTPMethod = .get,
        query: [String: String] = [:],
        body: Encodable? = nil,
        authorized: Bool = true,
        percentEncodedPath: Bool = false
    ) async throws -> T {
        guard allowsNetwork else {
            throw NetworkError.transport(URLError(.notConnectedToInternet))
        }

        var components: URLComponents?
        if percentEncodedPath {
            var encodedComponents = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            let basePath = encodedComponents?.percentEncodedPath ?? ""
            let suffix = path.hasPrefix("/") ? path : "/" + path
            encodedComponents?.percentEncodedPath = (basePath == "/" ? "" : basePath) + suffix
            components = encodedComponents
        } else {
            components = URLComponents(
                url: baseURL.appendingPathComponent(path),
                resolvingAgainstBaseURL: false
            )
        }
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw NetworkError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://sphir.io",  forHTTPHeaderField: "Origin")
        request.setValue("https://sphir.io/", forHTTPHeaderField: "Referer")

        // Token this request is sent with; a 401 only counts if it is still stored.
        let requestToken = authorized ? KeychainService.load(.accessToken) : nil
        if authorized {
            // Authorization: Bearer <access_token>  +  uid: <uid>
            for (header, value) in KeychainService.authHeaders {
                request.setValue(value, forHTTPHeaderField: header)
            }
        }

        if let body {
            request.httpBody = try encoder.encode(AnyEncodable(body))
        }

        #if DEBUG
        // Never print request or response bodies: they carry passwords and tokens.
        print("[NET] \(method.rawValue) \(url.path)")
        #endif

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // A request superseded by its own Task (e.g. `.task(id:)` restarting) is not a connection
            // problem: surface it as cancellation so views ignore it. A URLError.cancelled while the
            // Task is still live (e.g. session invalidation) stays a transport error.
            if error is CancellationError || Task.isCancelled {
                throw CancellationError()
            }
            throw NetworkError.transport(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw NetworkError.server(status: -1, body: nil)
        }

        #if DEBUG
        print("[NET] Status: \(http.statusCode)")
        #endif

        if http.statusCode == 401 {
            if authorized {
                // Atomically compare and clear so a concurrent sign-in between
                // load and clear cannot have its new session wiped by a stale 401.
                if KeychainService.clearIfAccessToken(requestToken) {
                    notificationCenter.post(
                        name: .sphirUnauthorized,
                        object: nil,
                        userInfo: requestToken.map { ["token": $0] }
                    )
                }
                throw NetworkError.unauthorized
            } else {
                throw NetworkError.invalidCredentials
            }
        }

        guard (200..<300).contains(http.statusCode) else {
            throw NetworkError.server(status: http.statusCode, body: String(data: data, encoding: .utf8))
        }

        // Endpoints with no body (e.g. sign-out, delete).
        if T.self == EmptyResponse.self {
            return EmptyResponse() as! T
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw NetworkError.decoding(error)
        }
    }
}

extension NetworkService {
    /// GET /api/v1/preview?url=… (S8). Usable from the app and SphirShare.
    func preview(url: String, ai: Bool) async throws -> LinkPreview {
        var query = ["url": url]
        if !ai { query["ai"] = "false" }
        return try await request("/api/v1/preview", query: query)
    }

    /// POST /api/v1/preview {url, html} with the page Safari already loaded.
    /// Without HTML, or when the POST is rejected (older API without POST,
    /// body too large, …), uses GET. 401 and network errors are not retried.
    func preview(url: String, html: String?, ai: Bool) async throws -> LinkPreview {
        guard let html, !html.isEmpty else { return try await preview(url: url, ai: ai) }
        do {
            return try await request("/api/v1/preview", method: .post,
                                     body: PreviewHTMLRequest(url: url, html: html, ai: ai ? nil : false))
        } catch NetworkError.server {
            return try await preview(url: url, ai: ai)
        }
    }
}

private struct PreviewHTMLRequest: Encodable {
    let url: String
    let html: String
    let ai: Bool?
}
