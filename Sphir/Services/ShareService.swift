//
//  ShareService.swift
//  Sphir
//
//  Calls POST /api/v1/share to obtain the public /s/<token> link and drives
//  the S2 "Make public and share" confirmation flow when an item is private.
//

import Combine
import Foundation
import SwiftUI

enum ShareKind: String, Encodable, Equatable {
    case card
    case collection
}

struct ShareRequest: Encodable, Equatable {
    let kind: ShareKind
    let id: String
    /// Omitted when false; the API only accepts `true` when present (422 otherwise).
    let makePublic: Bool?

    init(kind: ShareKind, id: String, makePublic: Bool = false) {
        self.kind = kind
        self.id = id
        self.makePublic = makePublic ? true : nil
    }

    enum CodingKeys: String, CodingKey {
        case kind, id
        case makePublic = "make_public"
    }
}

struct ShareCollectionInfo: Decodable, Equatable {
    let id: FlexibleID?
    let name: String
}

struct ShareResponse: Decodable, Equatable {
    let token: String
    let visible: Bool
    let collection: ShareCollectionInfo?
}

enum ShareAPIService {
    static let webBaseURL = "https://sphir-web.onrender.com/s/"

    static func shareURL(token: String) -> URL? {
        guard !token.isEmpty else { return nil }
        return URL(string: webBaseURL + token)
    }

    /// POST /api/v1/share
    static func share(_ request: ShareRequest) async throws -> ShareResponse {
        try await NetworkService.shared.request(
            "/api/v1/share",
            method: .post,
            body: request
        )
    }
}

struct SharePrompt: Equatable, Identifiable {
    let id = UUID()
    let kind: ShareKind
    let serverID: String
    let collectionName: String?

    var titleKey: LocalizedStringKey {
        switch kind {
        case .card:
            return "This card is private"
        case .collection:
            return "This collection is private"
        }
    }

    var messageKey: LocalizedStringKey {
        switch kind {
        case .card:
            if let collectionName, !collectionName.isEmpty {
                return "To share it, the card will be unlocked and the collection \"\(collectionName)\" will become public. Other unlocked cards in that collection will be visible too."
            }
            return "To share it, the card will be unlocked and its collection will become public. Other unlocked cards in that collection will be visible too."
        case .collection:
            return "To share it, this collection will become public."
        }
    }

    static func == (lhs: SharePrompt, rhs: SharePrompt) -> Bool {
        lhs.kind == rhs.kind && lhs.serverID == rhs.serverID && lhs.collectionName == rhs.collectionName
    }
}

struct ShareSheetItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL

    static func == (lhs: ShareSheetItem, rhs: ShareSheetItem) -> Bool {
        lhs.url == rhs.url
    }
}

@MainActor
final class ShareCoordinator: ObservableObject {
    @Published var shareItem: ShareSheetItem?
    @Published var privatePrompt: SharePrompt?
    @Published var errorMessage: String?
    @Published private(set) var isLoading = false

    private let requestShare: (ShareRequest) async throws -> ShareResponse

    init(requestShare: @escaping (ShareRequest) async throws -> ShareResponse = { try await ShareAPIService.share($0) }) {
        self.requestShare = requestShare
    }

    func share(kind: ShareKind, serverID: String) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let response = try await requestShare(ShareRequest(kind: kind, id: serverID, makePublic: false))
            if response.visible {
                presentShareURL(token: response.token)
            } else {
                privatePrompt = SharePrompt(
                    kind: kind,
                    serverID: serverID,
                    collectionName: response.collection?.name
                )
            }
        } catch {
            shareItem = nil
            privatePrompt = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func confirmMakePublic() async {
        guard let prompt = privatePrompt, !isLoading else { return }
        privatePrompt = nil
        isLoading = true
        defer { isLoading = false }

        do {
            let response = try await requestShare(
                ShareRequest(kind: prompt.kind, id: prompt.serverID, makePublic: true)
            )
            presentShareURL(token: response.token)
        } catch {
            shareItem = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func cancelMakePublic() {
        privatePrompt = nil
    }

    func dismissError() {
        errorMessage = nil
    }

    private func presentShareURL(token: String) {
        if let url = ShareAPIService.shareURL(token: token) {
            shareItem = ShareSheetItem(url: url)
        } else {
            shareItem = nil
            errorMessage = NetworkError.invalidURL.errorDescription
        }
    }
}
