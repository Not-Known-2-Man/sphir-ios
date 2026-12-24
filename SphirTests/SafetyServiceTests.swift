//
//  SafetyServiceTests.swift
//  SphirTests
//
//  Tests for /api/v1/blocks and /api/v1/reports requests, decoding,
//  error mapping, and PublicCard.id compatibility (S2, S3, S5).
//

import XCTest
import Foundation
@testable import Sphir

private final class SafetyStubURLProtocol: URLProtocol, @unchecked Sendable {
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

final class SafetyServiceTests: XCTestCase {

    override func tearDown() {
        SafetyStubURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeNetworkService() -> NetworkService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SafetyStubURLProtocol.self]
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

    private func httpResponse(
        for request: URLRequest,
        status: Int,
        headers: [String: String]? = ["Content-Type": "application/json"]
    ) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
    }

    // MARK: - Block / Unblock / Blocked

    func testBlockRequestMethodPathBodyAndDecoding() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        SafetyStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            let json = """
            {
              "username": "alice.smith",
              "display_name": "Alice Smith"
            }
            """
            return (self.httpResponse(for: request, status: 201), Data(json.utf8))
        }

        let blocked = try await SafetyService.block("alice.smith", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/v1/blocks")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["username"])
        XCTAssertEqual(json["username"] as? String, "alice.smith")

        XCTAssertEqual(blocked, UserSummary(username: "alice.smith", displayName: "Alice Smith"))
    }

    func testUnblockRequestMethodAndPercentEncodedDotPath() async throws {
        var capturedRequest: URLRequest?
        SafetyStubURLProtocol.handler = { request in
            capturedRequest = request
            return (self.httpResponse(for: request, status: 204, headers: nil), Data())
        }

        try await SafetyService.unblock("alice.smith", network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "DELETE")
        let components = try XCTUnwrap(req.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        XCTAssertEqual(components.percentEncodedPath, "/api/v1/blocks/alice%2Esmith")
    }

    func testBlockedListRequestMethodPathAndDecoding() async throws {
        var capturedRequest: URLRequest?
        SafetyStubURLProtocol.handler = { request in
            capturedRequest = request
            let json = """
            [
              {
                "username": "bob.two",
                "display_name": "Bob Two"
              },
              {
                "username": "alice.one",
                "display_name": ""
              }
            ]
            """
            return (self.httpResponse(for: request, status: 200), Data(json.utf8))
        }

        let list = try await SafetyService.blocked(network: makeNetworkService())

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path, "/api/v1/blocks")
        XCTAssertEqual(
            list,
            [
                UserSummary(username: "bob.two", displayName: "Bob Two"),
                UserSummary(username: "alice.one", displayName: "")
            ]
        )
    }

    func test404MapsToFollowServiceErrorNotFound() async {
        SafetyStubURLProtocol.handler = { request in
            let json = #"{"error": "Not found"}"#
            return (self.httpResponse(for: request, status: 404), Data(json.utf8))
        }

        do {
            _ = try await SafetyService.block("missing.user", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            try await SafetyService.unblock("missing.user", network: makeNetworkService())
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await SafetyService.report(
                target: .profile(username: "missing.user"),
                reason: .spam,
                network: makeNetworkService()
            )
            XCTFail("Expected FollowServiceError.notFound")
        } catch let error as FollowServiceError {
            XCTAssertEqual(error, .notFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Report

    func testReportProfileOmitsCollectionCardAndDetailsKeys() async throws {
        var capturedRequest: URLRequest?
        var capturedBody: Data?
        SafetyStubURLProtocol.handler = { request in
            capturedRequest = request
            capturedBody = self.readBody(from: request)
            return (self.httpResponse(for: request, status: 201), Data(#"{"id": 17}"#.utf8))
        }

        let reportId = try await SafetyService.report(
            target: .profile(username: "alice.smith"),
            reason: .spam,
            details: nil,
            network: makeNetworkService()
        )

        let req = try XCTUnwrap(capturedRequest)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path, "/api/v1/reports")

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["username", "reason"])
        XCTAssertEqual(json["username"] as? String, "alice.smith")
        XCTAssertEqual(json["reason"] as? String, "spam")
        XCTAssertEqual(reportId, 17)
    }

    func testReportCollectionOmitsCardIdAndBlankDetails() async throws {
        var capturedBody: Data?
        SafetyStubURLProtocol.handler = { request in
            capturedBody = self.readBody(from: request)
            return (self.httpResponse(for: request, status: 200), Data(#"{"id": 23}"#.utf8))
        }

        let reportId = try await SafetyService.report(
            target: .collection(username: "alice.smith", id: 12, name: "Reading"),
            reason: .harassment,
            details: "   \n  ",
            network: makeNetworkService()
        )

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["username", "collection_id", "reason"])
        XCTAssertEqual(json["username"] as? String, "alice.smith")
        XCTAssertEqual(json["collection_id"] as? Int, 12)
        XCTAssertEqual(json["reason"] as? String, "harassment")
        XCTAssertEqual(reportId, 23)
    }

    func testReportCardIncludesCollectionIdCardIdAndDetails() async throws {
        var capturedBody: Data?
        SafetyStubURLProtocol.handler = { request in
            capturedBody = self.readBody(from: request)
            return (self.httpResponse(for: request, status: 201), Data(#"{"id": 31}"#.utf8))
        }

        let reportId = try await SafetyService.report(
            target: .card(username: "alice.smith", collectionId: 12, id: 99, title: "Bad Card"),
            reason: .other,
            details: "  Inappropriate link  ",
            network: makeNetworkService()
        )

        let bodyData = try XCTUnwrap(capturedBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["username", "collection_id", "card_id", "reason", "details"])
        XCTAssertEqual(json["username"] as? String, "alice.smith")
        XCTAssertEqual(json["collection_id"] as? Int, 12)
        XCTAssertEqual(json["card_id"] as? Int, 99)
        XCTAssertEqual(json["reason"] as? String, "other")
        XCTAssertEqual(json["details"] as? String, "Inappropriate link")
        XCTAssertEqual(reportId, 31)
    }

    func testDetailsLimitCountsLikeTheAPI() {
        XCTAssertEqual(SafetyService.limitedDetails("short"), "short")
        XCTAssertEqual(SafetyService.limitedDetails(String(repeating: "a", count: 1200)).utf16.count, 1000)
        let emoji = SafetyService.limitedDetails(String(repeating: "👍", count: 1000))
        XCTAssertEqual(emoji, String(repeating: "👍", count: 500))
    }

    func testReportReasonRawValuesMatchContract() {
        XCTAssertEqual(
            ReportReason.allCases.map(\.rawValue),
            ["spam", "harassment", "sexual", "violence", "illegal", "other"]
        )
    }

    // MARK: - PublicCard.id compatibility

    func testCollectionDecodesCardsWithAndWithoutId() throws {
        let json = """
        {
          "collection": {
            "id": 12,
            "name": "Reading",
            "privacy": "public",
            "card_count": 2
          },
          "cards": [
            {
              "id": 42,
              "title": "With ID",
              "url": "https://example.com/with-id"
            },
            {
              "title": "Without ID",
              "url": "https://example.com/without-id"
            }
          ]
        }
        """

        let detail = try JSONDecoder().decode(ProfileCollectionDetail.self, from: Data(json.utf8))
        XCTAssertEqual(detail.cards.count, 2)
        XCTAssertEqual(detail.cards[0].id, 42)
        XCTAssertEqual(detail.cards[0].title, "With ID")
        XCTAssertNil(detail.cards[1].id)
        XCTAssertEqual(detail.cards[1].title, "Without ID")
    }

    // MARK: - Blocked accounts screen

    @MainActor
    func testBlockedAccountsSaysEmptyOnlyAfterALoadThatWorked() {
        XCTAssertEqual(BlockedAccountsView.content(isEmpty: true, hasLoaded: false, loadError: nil), .loading)
        XCTAssertEqual(BlockedAccountsView.content(isEmpty: true, hasLoaded: false, loadError: "Offline"), .failed("Offline"))
        XCTAssertEqual(BlockedAccountsView.content(isEmpty: true, hasLoaded: true, loadError: nil), .empty)
        XCTAssertEqual(BlockedAccountsView.content(isEmpty: false, hasLoaded: true, loadError: nil), .list)
    }
}
