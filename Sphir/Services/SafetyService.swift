//
//  SafetyService.swift
//  Sphir
//
//  Calls /api/v1/blocks and /api/v1/reports endpoints (S2, S3, S5).
//

import Foundation

enum ReportReason: String, CaseIterable, Codable, Hashable, Identifiable {
    case spam
    case harassment
    case sexual
    case violence
    case illegal
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam:
            return String(localized: "Spam")
        case .harassment:
            return String(localized: "Harassment or bullying")
        case .sexual:
            return String(localized: "Sexual content")
        case .violence:
            return String(localized: "Violence")
        case .illegal:
            return String(localized: "Illegal content")
        case .other:
            return String(localized: "Something else")
        }
    }
}

enum ReportTarget: Identifiable, Hashable {
    case profile(username: String)
    case collection(username: String, id: Int, name: String)
    case card(username: String, collectionId: Int, id: Int, title: String)

    var id: String {
        switch self {
        case .profile(let username):
            return "profile:\(username)"
        case .collection(let username, let id, _):
            return "collection:\(username):\(id)"
        case .card(let username, let collectionId, let id, _):
            return "card:\(username):\(collectionId):\(id)"
        }
    }
}

private struct BlockUsernameRequest: Encodable {
    let username: String
}

private struct ReportRequest: Encodable {
    let username: String
    let collectionId: Int?
    let cardId: Int?
    let reason: String
    let details: String?

    enum CodingKeys: String, CodingKey {
        case username
        case collectionId = "collection_id"
        case cardId = "card_id"
        case reason
        case details
    }
}

private struct ReportResponse: Decodable {
    let id: Int
}

enum SafetyService {
    private static func mapError(_ error: Error) -> Error {
        guard case let NetworkError.server(status, _) = error, status == 404 else {
            return error
        }
        return FollowServiceError.notFound
    }

    /// POST /api/v1/blocks
    @discardableResult
    static func block(_ username: String, network: NetworkService = .shared) async throws -> UserSummary {
        do {
            return try await network.request(
                "/api/v1/blocks",
                method: .post,
                body: BlockUsernameRequest(username: username)
            )
        } catch {
            throw mapError(error)
        }
    }

    /// DELETE /api/v1/blocks/:username
    static func unblock(_ username: String, network: NetworkService = .shared) async throws {
        let encoded = FollowService.encodeUsername(username)
        do {
            let _: EmptyResponse = try await network.request(
                "/api/v1/blocks/\(encoded)",
                method: .delete,
                percentEncodedPath: true
            )
        } catch {
            throw mapError(error)
        }
    }

    /// GET /api/v1/blocks
    static func blocked(network: NetworkService = .shared) async throws -> [UserSummary] {
        do {
            return try await network.request("/api/v1/blocks", method: .get)
        } catch {
            throw mapError(error)
        }
    }

    /// The API accepts 1000 characters and counts UTF-16 units: an emoji is two or more.
    static func limitedDetails(_ text: String) -> String {
        var limited = String(text.prefix(1000))
        while limited.utf16.count > 1000 { limited.removeLast() }
        return limited
    }

    /// POST /api/v1/reports
    @discardableResult
    static func report(
        target: ReportTarget,
        reason: ReportReason,
        details: String? = nil,
        network: NetworkService = .shared
    ) async throws -> Int {
        let username: String
        let collectionId: Int?
        let cardId: Int?
        switch target {
        case .profile(let targetUsername):
            username = targetUsername
            collectionId = nil
            cardId = nil
        case .collection(let targetUsername, let targetCollectionId, _):
            username = targetUsername
            collectionId = targetCollectionId
            cardId = nil
        case .card(let targetUsername, let targetCollectionId, let targetCardId, _):
            username = targetUsername
            collectionId = targetCollectionId
            cardId = targetCardId
        }

        let trimmed = limitedDetails(details ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let body = ReportRequest(
            username: username,
            collectionId: collectionId,
            cardId: cardId,
            reason: reason.rawValue,
            details: trimmed.isEmpty ? nil : trimmed
        )

        do {
            let response: ReportResponse = try await network.request(
                "/api/v1/reports",
                method: .post,
                body: body
            )
            return response.id
        } catch {
            throw mapError(error)
        }
    }
}
