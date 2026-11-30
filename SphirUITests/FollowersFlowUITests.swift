//
//  FollowersFlowUITests.swift
//  SphirUITests
//
//  End-to-end UI test for S11 (followers flow against local API with screenshots).
//  Skips unless SPHIR_E2E_OWNER_EMAIL is set.
//

import XCTest

final class FollowersFlowUITests: XCTestCase {

    private var ownerEmail = ""
    private var ownerUsername = ""
    private var followerEmail = ""
    private var followerUsername = ""
    private var password = ""
    private var collectionName = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard let ownerEmail = env["SPHIR_E2E_OWNER_EMAIL"], !ownerEmail.isEmpty else {
            throw XCTSkip("Set SPHIR_E2E_OWNER_EMAIL and related SPHIR_E2E_* env vars to run FollowersFlowUITests.")
        }
        guard let ownerUsername = env["SPHIR_E2E_OWNER_USERNAME"], !ownerUsername.isEmpty,
              let followerEmail = env["SPHIR_E2E_FOLLOWER_EMAIL"], !followerEmail.isEmpty,
              let followerUsername = env["SPHIR_E2E_FOLLOWER_USERNAME"], !followerUsername.isEmpty,
              let password = env["SPHIR_E2E_PASSWORD"], !password.isEmpty,
              let collectionName = env["SPHIR_E2E_COLLECTION_NAME"], !collectionName.isEmpty else {
            throw XCTSkip("Missing one or more required SPHIR_E2E_* environment variables.")
        }

        self.ownerEmail = ownerEmail
        self.ownerUsername = ownerUsername
        self.followerEmail = followerEmail
        self.followerUsername = followerUsername
        self.password = password
        self.collectionName = collectionName
    }

    private func capture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Taps "Not Now" on the system "Save password?" prompt if it appears.
    private func dismissSavePasswordPrompt(_ app: XCUIApplication) {
        sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.626)).tap()
        sleep(1)
    }

    private func waitForDashboardOrSignIn(_ app: XCUIApplication) {
        let addCard = app.buttons["addCardButton"]
        let emailField = app.textFields["authEmailField"]
        let getStarted = app.buttons["getStartedButton"]
        let start = Date()
        while !addCard.exists && !emailField.exists && !getStarted.exists && Date().timeIntervalSince(start) < 20 {
            usleep(250_000)
        }
    }

    private func dismissOnboardingIfNeeded(_ app: XCUIApplication) {
        let getStarted = app.buttons["getStartedButton"]
        if getStarted.waitForExistence(timeout: 3) {
            for _ in 0..<5 where getStarted.exists {
                if !getStarted.isHittable {
                    dismissSavePasswordPrompt(app)
                }
                if getStarted.isHittable {
                    getStarted.tap()
                }
                sleep(1)
            }
        }
    }

    private func signOutIfSignedIn(_ app: XCUIApplication) {
        dismissOnboardingIfNeeded(app)
        let emailField = app.textFields["authEmailField"]
        if emailField.exists { return }

        let settingsButton = app.buttons["settingsButton"]
        if settingsButton.waitForExistence(timeout: 10) {
            settingsButton.tap()
            signOutFromSettings(app)
        }
    }

    private func signOutFromSettings(_ app: XCUIApplication) {
        let signOut = app.buttons["signOutButton"]
        for _ in 0..<4 where !signOut.exists || !signOut.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(signOut.waitForExistence(timeout: 8), "Sign Out button should be visible in Settings.")
        signOut.tap()

        let alertConfirm = app.alerts.buttons["Sign Out"]
        if alertConfirm.waitForExistence(timeout: 2) {
            alertConfirm.tap()
        }

        XCTAssertTrue(app.textFields["authEmailField"].waitForExistence(timeout: 15),
                      "Auth email field should appear after signing out.")
    }

    private func signIn(_ app: XCUIApplication, email: String, password: String) {
        let emailField = app.textFields["authEmailField"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 15), "Sign-in email field should appear.")
        emailField.tap()
        if !app.keyboards.element.waitForExistence(timeout: 2) { emailField.tap() }
        emailField.typeText(email)

        let passwordField = app.secureTextFields["authPasswordField"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        passwordField.tap()
        passwordField.typeText(password)

        app.buttons["authSubmitButton"].tap()

        let addCard = app.buttons["addCardButton"]
        let getStarted = app.buttons["getStartedButton"]
        let start = Date()
        while !addCard.exists && !getStarted.exists && Date().timeIntervalSince(start) < 25 {
            usleep(250_000)
        }
        dismissOnboardingIfNeeded(app)

        if !addCard.isHittable {
            dismissSavePasswordPrompt(app)
        }
        XCTAssertTrue(addCard.waitForExistence(timeout: 25), "Dashboard should appear after sign-in.")
    }

    private func openProfileViaSearch(_ app: XCUIApplication, username: String) {
        let findPeople = app.buttons["settingsFindPeopleRow"]
        XCTAssertTrue(findPeople.waitForExistence(timeout: 8), "Find people row should exist in Settings.")
        findPeople.tap()

        let searchField = app.textFields["peopleSearchField"]
        if !searchField.waitForExistence(timeout: 5), findPeople.exists {
            findPeople.tap() // the first tap can be swallowed while the Settings sheet settles
        }
        XCTAssertTrue(searchField.waitForExistence(timeout: 8), "People search field should appear.")
        searchField.tap()
        if !app.keyboards.element.waitForExistence(timeout: 2) { searchField.tap() }
        searchField.typeText(username)
        if (searchField.value as? String) != username {
            // Keystrokes can be dropped right after the keyboard appears; retype once.
            searchField.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
            searchField.typeText(username)
        }

        let resultRow = app.staticTexts["@\(username)"]
        XCTAssertTrue(resultRow.waitForExistence(timeout: 15), "Search should return @\(username).")
        resultRow.tap()

        let followButton = app.buttons["profileFollowButton"]
        XCTAssertTrue(followButton.waitForExistence(timeout: 15), "User profile should load.")
    }

    private func scrollUntilVisible(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 18) -> Bool {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable {
                return true
            }
            app.swipeUp()
        }
        return element.exists
    }

    private func scrollToTop(_ app: XCUIApplication, until element: XCUIElement, maxSwipes: Int = 18) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable {
                return
            }
            app.swipeDown()
        }
    }

    @MainActor
    func testFollowersEndToEndFlow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["LOCAL_API"]
        app.launch()

        waitForDashboardOrSignIn(app)
        signOutIfSignedIn(app)

        // 1. Sign in as follower
        signIn(app, email: followerEmail, password: password)
        capture("01-follower-dashboard")

        // 2. Settings shows follower's @username
        app.buttons["settingsButton"].tap()
        let followerHandle = app.staticTexts["@\(followerUsername)"]
        XCTAssertTrue(followerHandle.waitForExistence(timeout: 25),
                      "Settings should show follower handle @\(followerUsername).")
        capture("02-settings-follower-username")

        // 3. Search owner's username & open profile
        openProfileViaSearch(app, username: ownerUsername)

        // 4. Title is @owner exactly once, 50 collections then Load more, connections collection NOT listed
        let ownerHandlePredicate = NSPredicate(format: "label == %@", "@\(ownerUsername)")
        XCTAssertEqual(app.staticTexts.matching(ownerHandlePredicate).count, 1,
                       "Profile without display name should show @\(ownerUsername) exactly once.")
        XCTAssertFalse(app.staticTexts[collectionName].exists,
                       "Connections collection should not be visible before follow approval.")
        capture("03-owner-profile-before-follow")

        let loadMoreButton = app.buttons["profileLoadMoreButton"]
        XCTAssertTrue(scrollUntilVisible(loadMoreButton, in: app),
                      "Load more button should appear after the first 50 collections.")
        capture("04-owner-profile-load-more")

        loadMoreButton.tap()
        XCTAssertTrue(loadMoreButton.waitForNonExistence(timeout: 15),
                      "Load more button should disappear once all 55 collections are loaded.")
        XCTAssertFalse(app.staticTexts[collectionName].exists,
                       "Connections collection should still not be visible before follow approval.")
        capture("05-owner-profile-after-load-more")

        // 5. Scroll back up and tap Follow -> state shows Requested
        let followButton = app.buttons["profileFollowButton"]
        scrollToTop(app, until: followButton)
        followButton.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "profileFollowButton").matching(NSPredicate(format: "label == %@", "Requested")).firstMatch.waitForExistence(timeout: 10),
                      "Follow button should transition to Requested.")
        capture("06-follow-requested")

        // 6. Navigate back to Settings and sign out
        app.buttons["userProfileBackButton"].tap()
        app.buttons["peopleSearchBackButton"].tap()
        signOutFromSettings(app)
        capture("07-signed-out-follower")

        // 7. Sign in as owner -> Notifications inbox shows follower's request -> approve
        signIn(app, email: ownerEmail, password: password)
        app.buttons["notificationsButton"].tap()

        let requestHandle = app.staticTexts["@\(followerUsername)"]
        XCTAssertTrue(requestHandle.waitForExistence(timeout: 15),
                      "Notifications inbox should show follow request from @\(followerUsername).")
        capture("08-owner-inbox-request")

        let approveButton = app.buttons["Approve"].firstMatch
        XCTAssertTrue(approveButton.waitForExistence(timeout: 5))
        approveButton.tap()
        XCTAssertTrue(requestHandle.waitForNonExistence(timeout: 10),
                      "Approved follow request should leave the inbox.")
        capture("09-owner-approved")

        app.buttons["Close"].tap()
        app.buttons["settingsButton"].tap()
        signOutFromSettings(app)
        capture("10-signed-out-owner")

        // 8. Sign in as follower -> owner profile now lists connections collection
        signIn(app, email: followerEmail, password: password)
        app.buttons["settingsButton"].tap()
        openProfileViaSearch(app, username: ownerUsername)

        let connectionsCollection = app.staticTexts[collectionName]
        if !scrollUntilVisible(connectionsCollection, in: app) {
            if loadMoreButton.exists {
                loadMoreButton.tap()
                XCTAssertTrue(loadMoreButton.waitForNonExistence(timeout: 15))
            }
            _ = scrollUntilVisible(connectionsCollection, in: app)
        }
        XCTAssertTrue(connectionsCollection.exists,
                      "Connections collection '\(collectionName)' should now be visible.")
        capture("11-connections-collection-visible")

        // 9. Open connections collection: "Open card" visible, "Locked card" not present
        connectionsCollection.tap()
        XCTAssertTrue(app.staticTexts["Open card"].waitForExistence(timeout: 15),
                      "Unlocked card 'Open card' should be visible.")
        XCTAssertFalse(app.staticTexts["Locked card"].exists,
                       "Locked card 'Locked card' should not be visible.")
        capture("12-connections-collection-cards")

        // 10. Go back, unfollow -> connections collection is gone
        app.buttons["publicCollectionBackButton"].tap()
        scrollToTop(app, until: followButton)
        followButton.tap()

        let unfollowConfirm = app.alerts.buttons["Unfollow"]
        XCTAssertTrue(unfollowConfirm.waitForExistence(timeout: 5),
                      "Unfollow confirmation alert should appear.")
        unfollowConfirm.tap()

        XCTAssertTrue(app.buttons.matching(identifier: "profileFollowButton").matching(NSPredicate(format: "label == %@", "Follow")).firstMatch.waitForExistence(timeout: 15),
                      "Follow button should return to Follow after unfollowing.")
        XCTAssertFalse(connectionsCollection.exists,
                       "Connections collection should be gone after unfollowing.")
        capture("13-after-unfollow")
    }
}
