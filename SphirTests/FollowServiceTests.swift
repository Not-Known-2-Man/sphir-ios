//
//  FollowServiceTests.swift
//  SphirTests
//
//  Tests for /api/v1 followers, username, follow requests, profile,
//  and public/connections collection detail requests and decoding (S1-S6).
//

import XCTest
import Foundation
@testable import Sphir

private final class FollowStubURLProtocol: URLProtocol, @unchecked Sendable {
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

final class FollowServiceTests: XCTestCase {

    override func tearDown() {
        FollowStubURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeNetworkService() -> NetworkService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FollowStubURLProtocol.self]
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

    private func httpResponse(for request: URLRequest, status: Int, headers: [String: String]? = ["Content-Type": "application/json"]) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
    }

    // MARK: - Current user & username (S1)

    func testMeRequestMethodPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            {
              "username": "alice_1",
              "display_name": "Alice"
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let me = try await FollowService.me(network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/v1/users/me")
        XCTAssertEqual(me.username, "alice_1")
        XCTAssertEqual(me.displayName, "Alice")
    }

    func testMeDecodesNullUsername() async throws {
        FollowStubURLProtocol.handler = { request in
            let json = """
            {
              "username": null,
              "display_name": "Alice"
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let me = try await FollowService.me(network: makeNetworkService())

        XCTAssertNil(me.username)
        XCTAssertEqual(me.displayName, "Alice")
    }

    func testSetUsernameRequestMethodPathBodyAndDecoding() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            let json = """
            {
              "username": "alice_1"
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let saved = try await FollowService.setUsername("alice_1", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "PUT")
        XCTAssertEqual(req.url?.path, "/api/v1/users/me/username")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["username"] as? String, "alice_1")
        XCTAssertEqual(saved, "alice_1")
    }

    func testSetUsername409MapsToUsernameTaken() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Username is already taken"}"#
            return (self.httpResponse(for: request, status: 409), Data(json.utf8))
        }

        do {
            _ = try await FollowService.setUsername("taken_name", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.usernameTaken")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .usernameTaken)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSetUsername422MapsToInvalidUsername() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Username must be 3-30 characters"}"#
            return (self.httpResponse(for: request, status: 422), Data(json.utf8))
        }

        do {
            _ = try await FollowService.setUsername("x", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.invalidUsername")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .invalidUsername("Username must be 3-30 characters"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Search (S2)

    func testSearchRequestMethodPathQueryAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            [
              {
                "username": "alice_1",
                "display_name": "Alice"
              },
              {
                "username": "ali.b",
                "display_name": "Ali B"
              }
            ]
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let results = try await FollowService.search("ali", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.path, "/api/v1/users/search")
        let queryMap = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(queryMap["q"], "ali")

        XCTAssertEqual(
            results,
            [
                UserSummary(username: "alice_1", displayName: "Alice"),
                UserSummary(username: "ali.b", displayName: "Ali B")
            ]
        )
    }

    // MARK: - Follow & unfollow (S3, S4)

    func testFollowRequestMethodPathBodyAndDecoding() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            let json = """
            {
              "username": "bob.smith",
              "display_name": "Bob Smith",
              "status": "pending",
              "created_at": "2026-11-29T12:00:00Z"
            }
            """
            return (self.httpResponse(for: request, status: 201), Data(json.utf8))
        }

        let edge = try await FollowService.follow("bob.smith", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/v1/follows")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["username"] as? String, "bob.smith")

        XCTAssertEqual(edge.username, "bob.smith")
        XCTAssertEqual(edge.displayName, "Bob Smith")
        XCTAssertEqual(edge.status, .pending)
    }

    func testFollow404MapsToNotFound() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Not found"}"#
            return (self.httpResponse(for: request, status: 404), Data(json.utf8))
        }

        do {
            _ = try await FollowService.follow("missing_user", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFollow422MapsToInvalidUsername() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Cannot follow yourself"}"#
            return (self.httpResponse(for: request, status: 422), Data(json.utf8))
        }

        do {
            _ = try await FollowService.follow("alice_1", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.invalidUsername")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .invalidUsername("Cannot follow yourself"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testUnfollowRequestMethodAndPercentEncodedPath() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            return (self.httpResponse(for: request, status: 204, headers: nil), Data())
        }

        try await FollowService.unfollow("alice.smith", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "DELETE")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/follows/alice%2Esmith")
    }

    func testUnfollow404MapsToNotFound() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Not found"}"#
            return (self.httpResponse(for: request, status: 404), Data(json.utf8))
        }

        do {
            try await FollowService.unfollow("nobody", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Follow requests inbox (S3, S6)

    func testRequestsMethodPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            [
              {
                "username": "carol",
                "display_name": "Carol",
                "created_at": "2026-11-29T12:00:00Z"
              }
            ]
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let pending = try await FollowService.requests(network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/v1/follows/requests")
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].username, "carol")
        XCTAssertEqual(pending[0].displayName, "Carol")
        XCTAssertEqual(pending[0].createdAt, "2026-11-29T12:00:00Z")
    }

    func testApproveRequestMethodPercentEncodedPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            {
              "username": "carol.j",
              "display_name": "Carol J",
              "status": "approved",
              "created_at": "2026-11-29T12:05:00Z"
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let edge = try await FollowService.approve("carol.j", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/follows/requests/carol%2Ej/approve")

        XCTAssertEqual(edge.username, "carol.j")
        XCTAssertEqual(edge.displayName, "Carol J")
        XCTAssertEqual(edge.status, .approved)
    }

    func testRejectRequestMethodAndPercentEncodedPath() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            return (self.httpResponse(for: request, status: 204, headers: nil), Data())
        }

        try await FollowService.reject("carol.j", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/follows/requests/carol%2Ej/reject")
    }

    // MARK: - Followers & following lists (S4)

    func testFollowersMethodPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            [
              {
                "username": "dave",
                "display_name": "Dave"
              }
            ]
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let list = try await FollowService.followers(network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/v1/followers")
        XCTAssertEqual(list, [UserSummary(username: "dave", displayName: "Dave")])
    }

    func testFollowingMethodPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            [
              {
                "username": "erin",
                "display_name": "Erin",
                "status": "approved"
              },
              {
                "username": "frank",
                "display_name": "Frank",
                "status": "pending"
              }
            ]
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let list = try await FollowService.following(network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/v1/following")
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].username, "erin")
        XCTAssertEqual(list[0].displayName, "Erin")
        XCTAssertEqual(list[0].status, .approved)
        XCTAssertEqual(list[1].username, "frank")
        XCTAssertEqual(list[1].status, .pending)
    }

    func testRemoveFollowerMethodAndPercentEncodedPath() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            return (self.httpResponse(for: request, status: 204, headers: nil), Data())
        }

        try await FollowService.removeFollower("dave.k", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "DELETE")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/followers/dave%2Ek")
    }

    // MARK: - Profile & public/connections collection detail (S5)

    func testProfileMethodPercentEncodedPathAndDecodingSelfStatus() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            {
              "username": "alice.smith",
              "display_name": "Alice Smith",
              "follow_status": "self",
              "followers_count": 3,
              "following_count": 5,
              "collections": [
                {
                  "id": 12,
                  "name": "Reading",
                  "privacy": "public",
                  "card_count": 4
                },
                {
                  "id": 19,
                  "name": "Team",
                  "privacy": "connections",
                  "card_count": 2
                }
              ]
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let profile = try await FollowService.profile("alice.smith", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/users/alice%2Esmith/profile")

        XCTAssertEqual(profile.username, "alice.smith")
        XCTAssertEqual(profile.displayName, "Alice Smith")
        XCTAssertEqual(profile.followStatus, .selfProfile)
        XCTAssertEqual(profile.followersCount, 3)
        XCTAssertEqual(profile.followingCount, 5)
        XCTAssertEqual(profile.collections.count, 2)
        XCTAssertEqual(profile.collections[0].id, 12)
        XCTAssertEqual(profile.collections[0].name, "Reading")
        XCTAssertEqual(profile.collections[0].privacy, .public)
        XCTAssertEqual(profile.collections[0].cardCount, 4)
        XCTAssertEqual(profile.collections[1].id, 19)
        XCTAssertEqual(profile.collections[1].privacy, .connections)
        XCTAssertEqual(profile.collections[1].cardCount, 2)
    }

    func testProfileDecodesAllFollowStatuses() throws {
        let cases: [(String, FollowStatus)] = [
            ("self", .selfProfile),
            ("approved", .approved),
            ("pending", .pending),
            ("none", .none)
        ]

        for (raw, expected) in cases {
            let json = """
            {
              "username": "bob",
              "display_name": "Bob",
              "follow_status": "\(raw)",
              "followers_count": 0,
              "following_count": 0,
              "collections": []
            }
            """
            let profile = try JSONDecoder().decode(UserProfile.self, from: Data(json.utf8))
            XCTAssertEqual(profile.followStatus, expected)
        }
    }

    func testProfile404MapsToNotFound() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Not found"}"#
            return (self.httpResponse(for: request, status: 404), Data(json.utf8))
        }

        do {
            _ = try await FollowService.profile("unknown.user", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCollectionMethodPercentEncodedPathAndDecodingIncludingNulls() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            {
              "collection": {
                "id": 12,
                "name": "Reading",
                "privacy": "public"
              },
              "cards": [
                {
                  "title": "Design Systems",
                  "url": "https://example.com/design",
                  "image": "https://example.com/cover.png",
                  "description": "A thorough guide.",
                  "site": "Example",
                  "tags": ["design", "ui"],
                  "type": "article",
                  "content_kind": "book",
                  "price": "$29.00",
                  "published": "2026-05-01"
                },
                {
                  "title": "Minimal Note",
                  "url": null,
                  "image": null,
                  "description": null,
                  "site": null,
                  "tags": null,
                  "type": null,
                  "content_kind": null,
                  "price": null,
                  "published": null
                }
              ]
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let detail = try await FollowService.collection(username: "alice.smith", id: 12, network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/users/alice%2Esmith/collections/12")

        XCTAssertEqual(detail.collection.id, 12)
        XCTAssertEqual(detail.collection.name, "Reading")
        XCTAssertEqual(detail.collection.privacy, .public)

        XCTAssertEqual(detail.cards.count, 2)

        let fullCard = detail.cards[0]
        XCTAssertEqual(fullCard.title, "Design Systems")
        XCTAssertEqual(fullCard.url, "https://example.com/design")
        XCTAssertEqual(fullCard.image, "https://example.com/cover.png")
        XCTAssertEqual(fullCard.description, "A thorough guide.")
        XCTAssertEqual(fullCard.site, "Example")
        XCTAssertEqual(fullCard.tags, ["design", "ui"])
        XCTAssertEqual(fullCard.type, "article")
        XCTAssertEqual(fullCard.contentKind, "book")
        XCTAssertEqual(fullCard.price, "$29.00")
        XCTAssertEqual(fullCard.published, "2026-05-01")

        let nullCard = detail.cards[1]
        XCTAssertEqual(nullCard.title, "Minimal Note")
        XCTAssertNil(nullCard.url)
        XCTAssertNil(nullCard.image)
        XCTAssertNil(nullCard.description)
        XCTAssertNil(nullCard.site)
        XCTAssertNil(nullCard.tags)
        XCTAssertNil(nullCard.type)
        XCTAssertNil(nullCard.contentKind)
        XCTAssertNil(nullCard.price)
        XCTAssertNil(nullCard.published)
    }

    func testCollection404MapsToNotFound() async {
        FollowStubURLProtocol.handler = { request in
            let json = #"{"error": "Not found"}"#
            return (self.httpResponse(for: request, status: 404), Data(json.utf8))
        }

        do {
            _ = try await FollowService.collection(username: "alice.smith", id: 999, network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Profile pagination (S9)

    func testProfileDecodesNextOffsetWhenPresentAndNull() throws {
        let withMoreJSON = """
        {
          "username": "owner",
          "display_name": "",
          "follow_status": "none",
          "followers_count": 1,
          "following_count": 0,
          "collections": [],
          "next_offset": 50
        }
        """
        let withMore = try JSONDecoder().decode(UserProfile.self, from: Data(withMoreJSON.utf8))
        XCTAssertEqual(withMore.nextOffset, 50)

        let noMoreJSON = """
        {
          "username": "owner",
          "display_name": "",
          "follow_status": "none",
          "followers_count": 1,
          "following_count": 0,
          "collections": [],
          "next_offset": null
        }
        """
        let noMore = try JSONDecoder().decode(UserProfile.self, from: Data(noMoreJSON.utf8))
        XCTAssertNil(noMore.nextOffset)
    }

    func testProfileWithOffsetSendsOffsetQueryParameter() async throws {
        var capturedRequest: URLRequest?
        FollowStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            {
              "username": "owner.one",
              "display_name": "",
              "follow_status": "none",
              "followers_count": 0,
              "following_count": 0,
              "collections": [],
              "next_offset": null
            }
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let page = try await FollowService.profile("owner.one", offset: 50, network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/users/owner%2Eone/profile")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "offset", value: "50")])
        XCTAssertNil(page.nextOffset)
    }
}
