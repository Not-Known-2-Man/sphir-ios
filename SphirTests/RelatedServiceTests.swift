//
//  RelatedServiceTests.swift
//  SphirTests
//
//  Tests for /api/v1/related API requests, decoding, picker filtering,
//  and RelatedCoordinator state/error handling.
//

import XCTest
import Foundation
@testable import Sphir

private final class RelatedStubURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class RelatedServiceTests: XCTestCase {

    override func tearDown() {
        RelatedStubURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeNetworkService() -> NetworkService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RelatedStubURLProtocol.self]
        return NetworkService(session: URLSession(configuration: config), allowsNetwork: true)
    }

    private func readBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }

    func testListRequestMethodPathQueryAndDecoding() async throws {
        var capturedRequest: URLRequest?
        RelatedStubURLProtocol.handler = { request in
            capturedRequest = request
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            let json = """
            {
              "related": [
                {
                  "kind": "card",
                  "id": 101,
                  "title": "Design Systems",
                  "image": "https://example.com/a.png",
                  "card_type": "bookmark"
                },
                {
                  "kind": "collection",
                  "id": "55",
                  "title": "Inspiration",
                  "image": null,
                  "card_type": null
                }
              ]
            }
            """
            return (response, Data(json.utf8))
        }

        let items = try await RelatedAPIService.list(kind: .card, id: "42", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.path, "/api/v1/related")
        let queryMap = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryMap["kind"], "card")
        XCTAssertEqual(queryMap["id"], "42")

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(
            items[0],
            RelatedItem(
                kind: .card,
                serverID: "101",
                title: "Design Systems",
                image: "https://example.com/a.png",
                cardType: "bookmark"
            )
        )
        XCTAssertEqual(
            items[1],
            RelatedItem(
                kind: .collection,
                serverID: "55",
                title: "Inspiration",
                image: nil,
                cardType: nil
            )
        )
    }

    func testAddRequestMethodPathAndBody() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        RelatedStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data("{}".utf8))
        }

        let payload = RelatedLinkRequest(cardID: "42", targetKind: .collection, targetID: "7")
        try await RelatedAPIService.add(payload, network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/v1/related")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["card_id"] as? String, "42")
        XCTAssertEqual(json["target_kind"] as? String, "collection")
        XCTAssertEqual(json["target_id"] as? String, "7")
    }

    func testRemoveRequestMethodPathAndBody() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        RelatedStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 204,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data())
        }

        let payload = RelatedLinkRequest(cardID: "42", targetKind: .card, targetID: "99")
        try await RelatedAPIService.remove(payload, network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "DELETE")
        XCTAssertEqual(req.url?.path, "/api/v1/related")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["card_id"] as? String, "42")
        XCTAssertEqual(json["target_kind"] as? String, "card")
        XCTAssertEqual(json["target_id"] as? String, "99")
    }

    func testPickerFilterExcludesSelfAlreadyLinkedAndMissingServerID() {
        let currentCard = Card(title: "Current Card", serverID: "1")
        let linkedCard = Card(title: "Already Linked Card", serverID: "2")
        let availableCard = Card(title: "Available Card", serverID: "3")
        let unsyncedCard = Card(title: "Local Only Card", serverID: nil)
        let emptyServerCard = Card(title: "Empty Server Card", serverID: "")

        let linkedCollection = Collection(name: "Linked Col", cardCount: 0, serverID: "10")
        let availableCollection = Collection(name: "Available Col", cardCount: 2, serverID: "11")
        let unsyncedCollection = Collection(name: "Local Col", cardCount: 1, serverID: nil)

        let linked = [
            RelatedItem(kind: .card, serverID: "2", title: "Already Linked Card"),
            RelatedItem(kind: .collection, serverID: "10", title: "Linked Col")
        ]

        let result = RelatedPickerFilter.candidates(
            for: currentCard,
            allCards: [currentCard, linkedCard, availableCard, unsyncedCard, emptyServerCard],
            allCollections: [linkedCollection, availableCollection, unsyncedCollection],
            linked: linked,
            query: ""
        )

        XCTAssertEqual(result.cards.map(\.serverID), ["3"])
        XCTAssertEqual(result.collections.map(\.serverID), ["11"])

        let filtered = RelatedPickerFilter.candidates(
            for: currentCard,
            allCards: [currentCard, linkedCard, availableCard],
            allCollections: [linkedCollection, availableCollection],
            linked: linked,
            query: "available col"
        )
        XCTAssertTrue(filtered.cards.isEmpty)
        XCTAssertEqual(filtered.collections.map(\.serverID), ["11"])
    }

    @MainActor
    func testErrorLeavesItemsUnchangedOnLoadAddAndRemove() async {
        let existing = RelatedItem(kind: .card, serverID: "2", title: "Existing")
        let coordinator = RelatedCoordinator(
            fetchRelated: { _, _ in [existing] },
            addLink: { _ in throw NetworkError.server(status: 422, body: nil) },
            removeLink: { _ in throw NetworkError.server(status: 404, body: nil) }
        )

        await coordinator.load(kind: .card, serverID: "1")
        XCTAssertEqual(coordinator.items, [existing])
        XCTAssertNil(coordinator.errorMessage)

        let added = await coordinator.add(cardID: "1", targetKind: .card, targetID: "3")
        XCTAssertFalse(added)
        XCTAssertEqual(coordinator.items, [existing])
        XCTAssertNotNil(coordinator.errorMessage)

        coordinator.dismissError()
        XCTAssertNil(coordinator.errorMessage)

        await coordinator.remove(from: .card, ownerServerID: "1", item: existing)
        XCTAssertEqual(coordinator.items, [existing])
        XCTAssertNotNil(coordinator.errorMessage)
    }

    @MainActor
    func testRemoveFromCollectionSendsCardIDAndCollectionTarget() async {
        let linkedCard = RelatedItem(kind: .card, serverID: "88", title: "Linked Card")
        var capturedRemove: RelatedLinkRequest?

        let coordinator = RelatedCoordinator(
            fetchRelated: { _, _ in [linkedCard] },
            addLink: { _ in },
            removeLink: { capturedRemove = $0 }
        )

        await coordinator.load(kind: .collection, serverID: "15")
        XCTAssertEqual(coordinator.items, [linkedCard])

        await coordinator.remove(from: .collection, ownerServerID: "15", item: linkedCard)
        XCTAssertEqual(
            capturedRemove,
            RelatedLinkRequest(cardID: "88", targetKind: .collection, targetID: "15")
        )
        XCTAssertTrue(coordinator.items.isEmpty)
        XCTAssertNil(coordinator.errorMessage)
    }

    /// Opening a card or collection offline: said in the section, never as an alert.
    @MainActor
    func testFailedLoadShowsNoAlertAndClearsWhenItWorks() async {
        var online = false
        let coordinator = RelatedCoordinator(
            fetchRelated: { _, _ in
                if !online { throw NetworkError.transport(URLError(.notConnectedToInternet)) }
                return []
            },
            addLink: { _ in },
            removeLink: { _ in }
        )

        await coordinator.load(kind: .collection, serverID: "1")
        XCTAssertNil(coordinator.errorMessage)
        XCTAssertNotNil(coordinator.loadError)

        online = true
        await coordinator.load(kind: .collection, serverID: "1")
        XCTAssertNil(coordinator.loadError)
    }

    @MainActor
    func testCancelledLoadShowsNoErrorAndKeepsItems() async {
        let existing = RelatedItem(kind: .card, serverID: "2", title: "Existing")
        var shouldCancel = false
        let coordinator = RelatedCoordinator(
            fetchRelated: { _, _ in
                if shouldCancel { throw CancellationError() }
                return [existing]
            },
            addLink: { _ in },
            removeLink: { _ in }
        )

        await coordinator.load(kind: .card, serverID: "1")
        shouldCancel = true
        await coordinator.load(kind: .card, serverID: "1")

        XCTAssertEqual(coordinator.items, [existing])
        XCTAssertNil(coordinator.errorMessage)
        XCTAssertFalse(coordinator.isLoading)
    }
}
