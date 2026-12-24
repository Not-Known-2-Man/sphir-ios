//
//  RelatedService.swift
//  Sphir
//
//  Calls /api/v1/related to list, add, and remove related cards and
//  collections (S3, S4, S5), plus picker filtering and state coordination.
//

import Combine
import Foundation

enum RelatedKind: String, Codable, Equatable, Hashable {
    case card
    case collection
}

struct RelatedItem: Decodable, Equatable, Hashable, Identifiable {
    let kind: RelatedKind
    let serverID: String
    let title: String
    let image: String?
    let cardType: String?

    var id: String { "\(kind.rawValue):\(serverID)" }

    enum CodingKeys: String, CodingKey {
        case kind
        case id
        case title
        case image
        case cardType = "card_type"
    }

    init(
        kind: RelatedKind,
        serverID: String,
        title: String,
        image: String? = nil,
        cardType: String? = nil
    ) {
        self.kind = kind
        self.serverID = serverID
        self.title = title
        self.image = image
        self.cardType = cardType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(RelatedKind.self, forKey: .kind)
        serverID = try container.decode(FlexibleID.self, forKey: .id).value
        title = try container.decode(String.self, forKey: .title)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        cardType = try container.decodeIfPresent(String.self, forKey: .cardType)
    }
}

struct RelatedListResponse: Decodable, Equatable {
    let related: [RelatedItem]
}

struct RelatedLinkRequest: Encodable, Equatable {
    let cardID: String
    let targetKind: RelatedKind
    let targetID: String

    enum CodingKeys: String, CodingKey {
        case cardID = "card_id"
        case targetKind = "target_kind"
        case targetID = "target_id"
    }
}

enum RelatedAPIService {
    /// GET /api/v1/related?kind=card|collection&id=<id>
    static func list(
        kind: RelatedKind,
        id: String,
        network: NetworkService = .shared
    ) async throws -> [RelatedItem] {
        let response: RelatedListResponse = try await network.request(
            "/api/v1/related",
            method: .get,
            query: ["kind": kind.rawValue, "id": id]
        )
        return response.related
    }

    /// POST /api/v1/related
    static func add(
        _ request: RelatedLinkRequest,
        network: NetworkService = .shared
    ) async throws {
        let _: EmptyResponse = try await network.request(
            "/api/v1/related",
            method: .post,
            body: request
        )
    }

    /// DELETE /api/v1/related
    static func remove(
        _ request: RelatedLinkRequest,
        network: NetworkService = .shared
    ) async throws {
        let _: EmptyResponse = try await network.request(
            "/api/v1/related",
            method: .delete,
            body: request
        )
    }
}

struct RelatedPickerCandidates: Equatable {
    let cards: [Card]
    let collections: [Collection]
}

enum RelatedPickerFilter {
    /// Filters the user's local cards and collections for the "Link related…" picker:
    /// requires a non-empty server id, excludes self, excludes already-linked items,
    /// and applies case-insensitive search filtering when `query` is non-empty.
    static func candidates(
        for card: Card,
        allCards: [Card],
        allCollections: [Collection],
        linked: [RelatedItem],
        query: String = ""
    ) -> RelatedPickerCandidates {
        let linkedCardIDs = Set(linked.filter { $0.kind == .card }.map(\.serverID))
        let linkedCollectionIDs = Set(linked.filter { $0.kind == .collection }.map(\.serverID))
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        let cards = allCards.filter { candidate in
            guard let sid = candidate.serverID, !sid.isEmpty else { return false }
            guard candidate.id != card.id, sid != card.serverID else { return false }
            guard !linkedCardIDs.contains(sid) else { return false }
            if !trimmedQuery.isEmpty {
                return candidate.title.localizedCaseInsensitiveContains(trimmedQuery)
            }
            return true
        }

        let collections = allCollections.filter { candidate in
            guard let sid = candidate.serverID, !sid.isEmpty else { return false }
            guard !linkedCollectionIDs.contains(sid) else { return false }
            if !trimmedQuery.isEmpty {
                return candidate.name.localizedCaseInsensitiveContains(trimmedQuery)
            }
            return true
        }

        return RelatedPickerCandidates(cards: cards, collections: collections)
    }
}

@MainActor
final class RelatedCoordinator: ObservableObject {
    @Published private(set) var items: [RelatedItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    /// An add or remove the user asked for failed; shown as an alert.
    @Published var errorMessage: String?
    /// The list could not be loaded; shown in the section, without interrupting.
    @Published private(set) var loadError: String?

    private let fetchRelated: (RelatedKind, String) async throws -> [RelatedItem]
    private let addLink: (RelatedLinkRequest) async throws -> Void
    private let removeLink: (RelatedLinkRequest) async throws -> Void

    init(
        fetchRelated: @escaping (RelatedKind, String) async throws -> [RelatedItem] = { kind, id in
            try await RelatedAPIService.list(kind: kind, id: id)
        },
        addLink: @escaping (RelatedLinkRequest) async throws -> Void = { request in
            try await RelatedAPIService.add(request)
        },
        removeLink: @escaping (RelatedLinkRequest) async throws -> Void = { request in
            try await RelatedAPIService.remove(request)
        }
    ) {
        self.fetchRelated = fetchRelated
        self.addLink = addLink
        self.removeLink = removeLink
    }

    func load(kind: RelatedKind, serverID: String) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            items = try await fetchRelated(kind, serverID)
            loadError = nil
        } catch is CancellationError {
            // Superseded load (`.task(id:)` restarted): not an error to show.
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @discardableResult
    func add(cardID: String, targetKind: RelatedKind, targetID: String) async -> Bool {
        guard !isMutating else { return false }
        isMutating = true
        defer { isMutating = false }

        do {
            try await addLink(
                RelatedLinkRequest(cardID: cardID, targetKind: targetKind, targetID: targetID)
            )
            items = try await fetchRelated(.card, cardID)
            loadError = nil
            return true
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    func remove(from kind: RelatedKind, ownerServerID: String, item: RelatedItem) async {
        guard !isMutating else { return }
        isMutating = true
        defer { isMutating = false }

        let request: RelatedLinkRequest
        switch kind {
        case .card:
            request = RelatedLinkRequest(cardID: ownerServerID, targetKind: item.kind, targetID: item.serverID)
        case .collection:
            request = RelatedLinkRequest(cardID: item.serverID, targetKind: .collection, targetID: ownerServerID)
        }

        do {
            try await removeLink(request)
            items.removeAll { $0.id == item.id }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func dismissError() {
        errorMessage = nil
    }
}
