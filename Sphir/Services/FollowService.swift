//
//  FollowService.swift
//  Sphir
//
//  Calls /api/v1/users and /api/v1/follows* endpoints (S1-S6).
//

import Foundation

enum FollowServiceError: Error, Equatable, LocalizedError {
    case usernameTaken
    case invalidUsername(String)
    case notFound

    var errorDescription: String? {
        switch self {
        case .usernameTaken:
            return String(localized: "That username is already taken.")
        case .invalidUsername(let message):
            return message.isEmpty
                ? String(localized: "Enter a valid username (3–30 characters: a–z, 0–9, _, .).")
                : message
        case .notFound:
            return String(localized: "User not found")
        }
    }
}

private struct SetUsernameRequest: Encodable {
    let username: String
}

private struct SetUsernameResponse: Decodable {
    let username: String
}

private struct FollowUsernameRequest: Encodable {
    let username: String
}

private struct APIErrorPayload: Decodable {
    let error: String?
}

enum FollowService {
    // Exclude "." from allowed path characters so usernames containing dots
    // are percent-encoded as "%2E" rather than interpreted as format extensions.
    private static let usernamePathAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
    )

    private static func encodeUsername(_ username: String) -> String {
        username.addingPercentEncoding(withAllowedCharacters: usernamePathAllowed) ?? username
    }

    private static func mapError(_ error: Error) -> Error {
        guard case let NetworkError.server(status, body) = error else {
            return error
        }
        switch status {
        case 409:
            return FollowServiceError.usernameTaken
        case 404:
            return FollowServiceError.notFound
        case 422:
            return FollowServiceError.invalidUsername(extractErrorMessage(from: body))
        default:
            return error
        }
    }

    private static func extractErrorMessage(from body: String?) -> String {
        if let body,
           let data = body.data(using: .utf8),
           let payload = try? JSONDecoder().decode(APIErrorPayload.self, from: data),
           let message = payload.error?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return message
        }
        if let body {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return String(localized: "Enter a valid username (3–30 characters: a–z, 0–9, _, .).")
    }

    /// GET /api/v1/users/me
    static func me(network: NetworkService = .shared) async throws -> CurrentUser {
        do {
            return try await network.request("/api/v1/users/me", method: .get)
        } catch {
            throw mapError(error)
        }
    }

    /// PUT /api/v1/users/me/username
    @discardableResult
    static func setUsername(_ username: String, network: NetworkService = .shared) async throws -> String {
        do {
            let response: SetUsernameResponse = try await network.request(
                "/api/v1/users/me/username",
                method: .put,
                body: SetUsernameRequest(username: username)
            )
            return response.username
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/users/search?q=
    static func search(_ query: String, network: NetworkService = .shared) async throws -> [UserSummary] {
        do {
            return try await network.request(
                "/api/v1/users/search",
                method: .get,
                query: ["q": query]
            )
        } catch {
            throw mapError(error)
        }
    }

    /// POST /api/v1/follows
    @discardableResult
    static func follow(_ username: String, network: NetworkService = .shared) async throws -> FollowEdge {
        do {
            return try await network.request(
                "/api/v1/follows",
                method: .post,
                body: FollowUsernameRequest(username: username)
            )
        } catch {
            throw mapError(error)
        }
    }

    /// DELETE /api/v1/follows/:username (cancel pending request or unfollow)
    static func unfollow(_ username: String, network: NetworkService = .shared) async throws {
        let encoded = encodeUsername(username)
        do {
            let _: EmptyResponse = try await network.request(
                "/api/v1/follows/\(encoded)",
                method: .delete,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/follows/requests
    static func requests(network: NetworkService = .shared) async throws -> [FollowRequest] {
        do {
            return try await network.request("/api/v1/follows/requests", method: .get)
        } catch {
            throw mapError(error)
        }
    }

    /// POST /api/v1/follows/requests/:username/approve
    @discardableResult
    static func approve(_ username: String, network: NetworkService = .shared) async throws -> FollowEdge {
        let encoded = encodeUsername(username)
        do {
            return try await network.request(
                "/api/v1/follows/requests/\(encoded)/approve",
                method: .post,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// POST /api/v1/follows/requests/:username/reject
    static func reject(_ username: String, network: NetworkService = .shared) async throws {
        let encoded = encodeUsername(username)
        do {
            let _: EmptyResponse = try await network.request(
                "/api/v1/follows/requests/\(encoded)/reject",
                method: .post,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/followers
    static func followers(network: NetworkService = .shared) async throws -> [UserSummary] {
        do {
            return try await network.request("/api/v1/followers", method: .get)
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/following
    static func following(network: NetworkService = .shared) async throws -> [FollowEdge] {
        do {
            return try await network.request("/api/v1/following", method: .get)
        } catch {
            throw mapError(error)
        }
    }

    /// DELETE /api/v1/followers/:username
    static func removeFollower(_ username: String, network: NetworkService = .shared) async throws {
        let encoded = encodeUsername(username)
        do {
            let _: EmptyResponse = try await network.request(
                "/api/v1/followers/\(encoded)",
                method: .delete,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/users/:username/profile
    static func profile(
        _ username: String,
        offset: Int? = nil,
        limit: Int? = nil,
        network: NetworkService = .shared
    ) async throws -> UserProfile {
        let encoded = encodeUsername(username)
        var query: [String: String] = [:]
        if let offset {
            query["offset"] = String(offset)
        }
        if let limit {
            query["limit"] = String(limit)
        }
        do {
            return try await network.request(
                "/api/v1/users/\(encoded)/profile",
                method: .get,
                query: query,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/users/:username/collections/:id
    static func collection(username: String, id: Int, network: NetworkService = .shared) async throws -> ProfileCollectionDetail {
        let encoded = encodeUsername(username)
        do {
            return try await network.request(
                "/api/v1/users/\(encoded)/collections/\(id)",
                method: .get,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }
}
