//
//  ShareServiceTests.swift
//  SphirTests
//
//  Tests for the /api/v1/share helper and S1/S2 decision logic.
//

import XCTest
import Foundation
@testable import Sphir

final class ShareServiceTests: XCTestCase {

    @MainActor
    func testVisibleResponseProducesShareURL() async {
        var capturedRequests: [ShareRequest] = []
        let coordinator = ShareCoordinator { request in
            capturedRequests.append(request)
            return ShareResponse(token: "abc123_XYZ", visible: true, collection: nil)
        }

        await coordinator.share(kind: .card, serverID: "42")

        XCTAssertEqual(capturedRequests, [ShareRequest(kind: .card, id: "42", makePublic: false)])
        XCTAssertEqual(coordinator.shareItem?.url, URL(string: "https://sphir-web.onrender.com/s/abc123_XYZ"))
        XCTAssertNil(coordinator.privatePrompt)
        XCTAssertNil(coordinator.errorMessage)
    }

    @MainActor
    func testPrivateResponseProducesDialogStateWithCollectionName() async {
        let coordinator = ShareCoordinator { _ in
            ShareResponse(
                token: "privToken",
                visible: false,
                collection: ShareCollectionInfo(id: nil, name: "Design Inspo")
            )
        }

        await coordinator.share(kind: .card, serverID: "99")

        XCTAssertNil(coordinator.shareItem)
        XCTAssertEqual(
            coordinator.privatePrompt,
            SharePrompt(kind: .card, serverID: "99", collectionName: "Design Inspo")
        )
        XCTAssertNil(coordinator.errorMessage)
    }

    @MainActor
    func testConfirmMakePublicSendsMakePublicTrueInRequestBodyAndShares() async throws {
        var capturedBodies: [Data] = []
        let coordinator = ShareCoordinator { request in
            let body = try JSONEncoder().encode(request)
            capturedBodies.append(body)
            if request.makePublic == true {
                return ShareResponse(token: "nowPublicToken", visible: true, collection: nil)
            }
            return ShareResponse(
                token: "privToken",
                visible: false,
                collection: ShareCollectionInfo(id: nil, name: "Reading")
            )
        }

        await coordinator.share(kind: .card, serverID: "7")
        XCTAssertNotNil(coordinator.privatePrompt)

        await coordinator.confirmMakePublic()

        XCTAssertEqual(capturedBodies.count, 2)
        let firstJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: capturedBodies[0]) as? [String: Any])
        XCTAssertEqual(firstJSON["kind"] as? String, "card")
        XCTAssertEqual(firstJSON["id"] as? String, "7")
        XCTAssertNil(firstJSON["make_public"])

        let secondJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: capturedBodies[1]) as? [String: Any])
        XCTAssertEqual(secondJSON["kind"] as? String, "card")
        XCTAssertEqual(secondJSON["id"] as? String, "7")
        XCTAssertEqual(secondJSON["make_public"] as? Bool, true)

        XCTAssertNil(coordinator.privatePrompt)
        XCTAssertEqual(coordinator.shareItem?.url, URL(string: "https://sphir-web.onrender.com/s/nowPublicToken"))
        XCTAssertNil(coordinator.errorMessage)
    }

    @MainActor
    func testCancelMakePublicClearsPromptAndSharesNothing() async {
        let coordinator = ShareCoordinator { _ in
            ShareResponse(
                token: "privToken",
                visible: false,
                collection: ShareCollectionInfo(id: nil, name: "Reading")
            )
        }

        await coordinator.share(kind: .collection, serverID: "12")
        XCTAssertNotNil(coordinator.privatePrompt)

        coordinator.cancelMakePublic()

        XCTAssertNil(coordinator.privatePrompt)
        XCTAssertNil(coordinator.shareItem)
        XCTAssertNil(coordinator.errorMessage)
    }

    @MainActor
    func testErrorProducesErrorMessageAndNothingToShare() async {
        let coordinator = ShareCoordinator { _ in
            throw NetworkError.server(status: 500, body: nil)
        }

        await coordinator.share(kind: .card, serverID: "42")

        XCTAssertNil(coordinator.shareItem)
        XCTAssertNil(coordinator.privatePrompt)
        XCTAssertNotNil(coordinator.errorMessage)
    }
}
