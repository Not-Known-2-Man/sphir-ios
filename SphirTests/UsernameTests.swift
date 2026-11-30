//
//  UsernameTests.swift
//  SphirTests
//
//  Tests for UsernameRule normalization and validation (S1).
//

import XCTest
@testable import Sphir

final class UsernameTests: XCTestCase {

    func testValidUsernamesNormalizeToLowercase() {
        XCTAssertEqual(UsernameRule.normalize("alice"), "alice")
        XCTAssertEqual(UsernameRule.normalize("abc"), "abc")
        XCTAssertEqual(UsernameRule.normalize("user_1.name"), "user_1.name")
        XCTAssertEqual(UsernameRule.normalize("ALICE.99_"), "alice.99_")

        let thirty = String(repeating: "a", count: 30)
        XCTAssertEqual(UsernameRule.normalize(thirty), thirty)
    }

    func testLeadingAtIsStrippedAndLowercased() {
        XCTAssertEqual(UsernameRule.normalize("@Alice_1"), "alice_1")
        XCTAssertEqual(UsernameRule.normalize("@abc"), "abc")

        let thirty = String(repeating: "x", count: 30)
        XCTAssertEqual(UsernameRule.normalize("@" + thirty), thirty)
    }

    func testMultipleLeadingAtsReturnNil() {
        XCTAssertNil(UsernameRule.normalize("@@alice"))
    }

    func testTooShortOrEmptyReturnsNil() {
        XCTAssertNil(UsernameRule.normalize(""))
        XCTAssertNil(UsernameRule.normalize("@"))
        XCTAssertNil(UsernameRule.normalize("ab"))
        XCTAssertNil(UsernameRule.normalize("@ab"))
    }

    func testTooLongReturnsNil() {
        let thirtyOne = String(repeating: "a", count: 31)
        XCTAssertNil(UsernameRule.normalize(thirtyOne))
        XCTAssertNil(UsernameRule.normalize("@" + thirtyOne))
    }

    func testSpaceDashAndEmojiReturnNil() {
        XCTAssertNil(UsernameRule.normalize("alice bob"))
        XCTAssertNil(UsernameRule.normalize(" alice"))
        XCTAssertNil(UsernameRule.normalize("alice "))
        XCTAssertNil(UsernameRule.normalize("   "))
        XCTAssertNil(UsernameRule.normalize("alice-bob"))
        XCTAssertNil(UsernameRule.normalize("-alice"))
        XCTAssertNil(UsernameRule.normalize("alice😀"))
        XCTAssertNil(UsernameRule.normalize("🔥fire"))
        XCTAssertNil(UsernameRule.normalize("alice!1"))
        XCTAssertNil(UsernameRule.normalize("alice@bob"))
        XCTAssertNil(UsernameRule.normalize("alice/bob"))
    }

    // MARK: - UserPresentation (S10)

    func testUserPresentationWithoutDisplayNameShowsHandleOnceAsTitle() {
        let empty = UserPresentation(username: "owner", displayName: "")
        XCTAssertEqual(empty.title, "@owner")
        XCTAssertNil(empty.handle)

        let whitespace = UserPresentation(username: "owner", displayName: "   \n ")
        XCTAssertEqual(whitespace.title, "@owner")
        XCTAssertNil(whitespace.handle)
    }

    func testUserPresentationWithDisplayNameKeepsTitleAndHandle() {
        let named = UserPresentation(username: "alice.smith", displayName: "Alice Smith")
        XCTAssertEqual(named.title, "Alice Smith")
        XCTAssertEqual(named.handle, "@alice.smith")
    }
}
