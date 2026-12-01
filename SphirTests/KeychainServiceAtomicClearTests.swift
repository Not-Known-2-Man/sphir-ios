//
//  KeychainServiceAtomicClearTests.swift
//  SphirTests
//
//  Tests for atomic compare-and-clear credential handling in KeychainService.
//

import XCTest
@testable import Sphir

final class KeychainServiceAtomicClearTests: XCTestCase {

    override func setUp() {
        super.setUp()
        KeychainService.clear()
    }

    override func tearDown() {
        KeychainService.clear()
        super.tearDown()
    }

    // R1: matching token clears credentials and returns true.
    func testClearIfAccessTokenClearsCredentialsWhenTokenMatches() {
        KeychainService.saveCredentials(accessToken: "token-A", uid: "uid-1", client: "client-1")

        let cleared = KeychainService.clearIfAccessToken("token-A")

        XCTAssertTrue(cleared)
        XCTAssertNil(KeychainService.load(.accessToken))
        XCTAssertNil(KeychainService.load(.uid))
        XCTAssertNil(KeychainService.load(.client))
        XCTAssertFalse(KeychainService.hasCredentials)
    }

    // R1: different stored token leaves credentials intact and returns false.
    func testClearIfAccessTokenKeepsCredentialsWhenStoredTokenDiffers() {
        KeychainService.saveCredentials(accessToken: "token-B", uid: "uid-2", client: "client-2")

        let cleared = KeychainService.clearIfAccessToken("token-A")

        XCTAssertFalse(cleared)
        XCTAssertEqual(KeychainService.load(.accessToken), "token-B")
        XCTAssertEqual(KeychainService.load(.uid), "uid-2")
        XCTAssertEqual(KeychainService.load(.client), "client-2")
        XCTAssertTrue(KeychainService.hasCredentials)
    }

    // R1: nothing stored returns false.
    func testClearIfAccessTokenReturnsFalseWhenNothingStored() {
        let cleared = KeychainService.clearIfAccessToken("token-A")

        XCTAssertFalse(cleared)
        XCTAssertNil(KeychainService.load(.accessToken))
        XCTAssertFalse(KeychainService.hasCredentials)
    }

    // R1, R3: concurrent saveCredentials(newToken) and clearIfAccessToken(oldToken)
    // must never leave the new session cleared after the save completes.
    func testConcurrentSaveAndClearIfAccessTokenNeverWipesNewSession() {
        let iterations = 100
        let saveQueue = DispatchQueue(label: "KeychainServiceAtomicClearTests.save")
        let clearQueue = DispatchQueue(label: "KeychainServiceAtomicClearTests.clear")

        for i in 0..<iterations {
            let oldToken = "old-token-\(i)"
            let newToken = "new-token-\(i)"
            let newUID = "uid-new-\(i)"
            let newClient = "client-new-\(i)"

            KeychainService.clear()
            KeychainService.saveCredentials(accessToken: oldToken, uid: "uid-old-\(i)", client: "client-old-\(i)")

            let startGate = DispatchSemaphore(value: 0)
            let group = DispatchGroup()

            group.enter()
            saveQueue.async {
                startGate.wait()
                KeychainService.saveCredentials(accessToken: newToken, uid: newUID, client: newClient)
                group.leave()
            }

            group.enter()
            clearQueue.async {
                startGate.wait()
                _ = KeychainService.clearIfAccessToken(oldToken)
                group.leave()
            }

            startGate.signal()
            startGate.signal()
            group.wait()

            XCTAssertEqual(KeychainService.load(.accessToken), newToken, "Iteration \(i): new token was wiped")
            XCTAssertEqual(KeychainService.load(.uid), newUID, "Iteration \(i): new uid was wiped")
            XCTAssertEqual(KeychainService.load(.client), newClient, "Iteration \(i): new client was wiped")
            XCTAssertTrue(KeychainService.hasCredentials, "Iteration \(i): credentials missing")
        }
    }
}
