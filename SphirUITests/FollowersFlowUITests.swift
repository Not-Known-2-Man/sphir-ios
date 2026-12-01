//
//  FollowersFlowUITests.swift
//  SphirUITests
//
//  End-to-end UI test for S11 (followers flow against local API with screenshots).
//  Skips unless SPHIR_E2E_OWNER_EMAIL is set.
//
//  Known issue: taps are occasionally swallowed while screens settle, so the flow can
//  still fail intermittently even with the retry helpers below.
//

import XCTest

final class FollowersFlowUITests: XCTestCase {

    private var ownerEmail = ""
    private var ownerUsername = ""
    private var followerEmail = ""
    private var followerUsername = ""
    private var password = ""
    private var collectionName = ""
    private var apiBaseURL = URL(string: "http://localhost:3000")!
    private var didDismissSavePasswordForCurrentSignIn = false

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
        if let rawBaseURL = env["LOCAL_API"],
           !rawBaseURL.isEmpty,
           let parsed = URL(string: rawBaseURL),
           parsed.scheme != nil,
           parsed.host != nil {
            self.apiBaseURL = parsed
        }

        try resetFollowRelationship()
    }

    // MARK: - API Precondition Reset

    private struct SignInRequestBody: Encodable {
        let email: String
        let password: String
    }

    private struct SignInResponseBody: Decodable {
        let token: String
        let uid: String
        let client: String?
    }

    private enum APIClientError: LocalizedError {
        case invalidURL(String)
        case timeout(String)
        case transport(Error)
        case unexpectedStatus(endpoint: String, status: Int, body: String?)

        var errorDescription: String? {
            switch self {
            case .invalidURL(let path):
                return "Invalid API URL for path: \(path)"
            case .timeout(let endpoint):
                return "Timed out waiting for API request: \(endpoint)"
            case .transport(let error):
                return "API transport error: \(error.localizedDescription)"
            case .unexpectedStatus(let endpoint, let status, let body):
                let detail = body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return detail.isEmpty
                    ? "\(endpoint) failed with HTTP status \(status)"
                    : "\(endpoint) failed with HTTP status \(status): \(detail)"
            }
        }
    }

    private static let usernamePathAllowed = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
    )

    private func encodeUsername(_ username: String) -> String {
        username.addingPercentEncoding(withAllowedCharacters: Self.usernamePathAllowed) ?? username
    }

    private func makeAPIURL(path: String, percentEncodedPath: Bool) throws -> URL {
        if percentEncodedPath {
            var components = URLComponents(url: apiBaseURL, resolvingAgainstBaseURL: false)
            let basePath = components?.percentEncodedPath ?? ""
            let suffix = path.hasPrefix("/") ? path : "/" + path
            components?.percentEncodedPath = (basePath == "/" ? "" : basePath) + suffix
            guard let url = components?.url else { throw APIClientError.invalidURL(path) }
            return url
        }
        guard let url = URLComponents(url: apiBaseURL.appendingPathComponent(path),
                                      resolvingAgainstBaseURL: false)?.url else {
            throw APIClientError.invalidURL(path)
        }
        return url
    }

    private func performSyncRequest(
        path: String,
        method: String,
        body: Data? = nil,
        authHeaders: [String: String] = [:],
        percentEncodedPath: Bool = false
    ) throws -> (status: Int, data: Data) {
        let url = try makeAPIURL(path: path, percentEncodedPath: percentEncodedPath)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://sphir.io", forHTTPHeaderField: "Origin")
        request.setValue("https://sphir.io/", forHTTPHeaderField: "Referer")
        for (header, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = body

        let semaphore = DispatchSemaphore(value: 0)
        var resultData = Data()
        var resultStatus = -1
        var resultError: Error?

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                resultError = error
            } else if let http = response as? HTTPURLResponse {
                resultStatus = http.statusCode
                resultData = data ?? Data()
            }
            semaphore.signal()
        }
        task.resume()

        if semaphore.wait(timeout: .now() + 15) == .timedOut {
            task.cancel()
            throw APIClientError.timeout("\(method) \(path)")
        }
        if let resultError {
            throw APIClientError.transport(resultError)
        }
        return (resultStatus, resultData)
    }

    private func signInViaAPI(email: String, password: String) throws -> [String: String] {
        let path = "/api/v1/auth/sign_in"
        let payload = try JSONEncoder().encode(SignInRequestBody(email: email, password: password))
        let (status, data) = try performSyncRequest(path: path, method: "POST", body: payload)
        guard (200..<300).contains(status) else {
            throw APIClientError.unexpectedStatus(
                endpoint: "POST \(path)",
                status: status,
                body: String(data: data, encoding: .utf8)
            )
        }
        let auth = try JSONDecoder().decode(SignInResponseBody.self, from: data)
        var headers = [
            "Authorization": "Bearer \(auth.token)",
            "uid": auth.uid
        ]
        if let client = auth.client {
            headers["client"] = client
        }
        return headers
    }

    private func deleteIgnoringNotFound(path: String, authHeaders: [String: String]) throws {
        let (status, data) = try performSyncRequest(
            path: path,
            method: "DELETE",
            authHeaders: authHeaders,
            percentEncodedPath: true
        )
        guard (200..<300).contains(status) || status == 404 else {
            throw APIClientError.unexpectedStatus(
                endpoint: "DELETE \(path)",
                status: status,
                body: String(data: data, encoding: .utf8)
            )
        }
    }

    /// Ensures no follow relationship or pending request exists between follower and owner
    /// so repeated test runs start from a clean state without manual reseeding.
    private func resetFollowRelationship() throws {
        let followerHeaders = try signInViaAPI(email: followerEmail, password: password)
        let ownerHeaders = try signInViaAPI(email: ownerEmail, password: password)

        try deleteIgnoringNotFound(
            path: "/api/v1/follows/\(encodeUsername(ownerUsername))",
            authHeaders: followerHeaders
        )
        try deleteIgnoringNotFound(
            path: "/api/v1/followers/\(encodeUsername(followerUsername))",
            authHeaders: ownerHeaders
        )
    }

    private func capture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func savePasswordDismissButton(in app: XCUIApplication) -> XCUIElement {
        let predicate = NSPredicate(format: "label IN %@", ["Not Now", "Ahora no"])
        return app.buttons.matching(predicate).firstMatch
    }

    private func tapSavePasswordDismissButtonIfHittable(_ button: XCUIElement) -> Bool {
        guard button.exists else { return false }
        if !button.isHittable {
            let hittableDeadline = Date().addingTimeInterval(1.0)
            while button.exists && !button.isHittable && Date() < hittableDeadline {
                usleep(100_000)
            }
        }
        guard button.exists && button.isHittable else { return false }
        button.tap()
        let disappearDeadline = Date().addingTimeInterval(1.5)
        while button.exists && Date() < disappearDeadline {
            usleep(100_000)
        }
        let dismissed = !button.exists
        if dismissed {
            didDismissSavePasswordForCurrentSignIn = true
        }
        return dismissed
    }

    /// Waits once after sign-in up to `timeout` for the in-app "Save password?" prompt ("Not Now" / "Ahora no")
    /// and dismisses it if it appears.
    private func dismissSavePasswordPrompt(_ app: XCUIApplication, timeout: TimeInterval = 8) {
        let button = savePasswordDismissButton(in: app)
        // The sheet lives in the app process and can appear a few seconds after the dashboard loads.
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if tapSavePasswordDismissButtonIfHittable(button) {
                return
            }
            usleep(200_000)
        } while Date() < deadline
    }

    /// True when the in-app "Save password?" prompt ("Not Now" / "Ahora no") is currently on screen.
    private func savePasswordSheetIsPresent(_ app: XCUIApplication) -> Bool {
        savePasswordDismissButton(in: app).exists
    }

    /// Dismisses the "Save password?" prompt only if its button already exists (no multi-second wait).
    private func dismissSavePasswordPromptIfPresent(_ app: XCUIApplication) {
        let button = savePasswordDismissButton(in: app)
        _ = tapSavePasswordDismissButtonIfHittable(button)
    }

    /// Taps `element` and verifies the tap had its effect (`effect` becomes true). A tap swallowed by the
    /// late "Save password?" sheet (or a settling transition) is retried, after dismissing the sheet if present.
    private func tapAndVerify(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 3,
                              effectTimeout: TimeInterval = 6, effect: () -> Bool) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element) should exist.")
        for _ in 0..<attempts {
            if savePasswordSheetIsPresent(app) {
                dismissSavePasswordPromptIfPresent(app)
            }
            // Wait (bounded) for the element to be hittable: taps during a screen transition are swallowed.
            let hittableDeadline = Date().addingTimeInterval(5)
            while !(element.exists && element.isHittable) && Date() < hittableDeadline && !effect() {
                usleep(200_000)
            }
            if effect() { return }
            // Let scroll deceleration / transitions finish: wait until the frame is unchanged between samples.
            var lastFrame = element.exists ? element.frame : .zero
            for _ in 0..<10 {
                usleep(250_000)
                let frame = element.exists ? element.frame : .zero
                if frame == lastFrame { break }
                lastFrame = frame
            }
            if savePasswordSheetIsPresent(app) {
                dismissSavePasswordPromptIfPresent(app)
            }
            if element.exists && element.isHittable {
                element.tap()
            }
            let deadline = Date().addingTimeInterval(effectTimeout)
            repeat {
                if effect() { return }
                usleep(250_000)
            } while Date() < deadline
        }
        XCTFail("Tap on \(element) had no effect after \(attempts) attempts.")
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
                if !getStarted.isHittable && savePasswordSheetIsPresent(app) {
                    dismissSavePasswordPromptIfPresent(app)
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
            tapAndVerify(settingsButton, in: app) {
                app.buttons["signOutButton"].exists || app.buttons["settingsFindPeopleRow"].exists
            }
            signOutFromSettings(app)
        }
    }

    private func signOutFromSettings(_ app: XCUIApplication) {
        let signOut = app.buttons["signOutButton"]
        for _ in 0..<4 where !signOut.exists || !signOut.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(signOut.waitForExistence(timeout: 8), "Sign Out button should be visible in Settings.")
        let emailField = app.textFields["authEmailField"]
        for _ in 0..<3 where !emailField.exists {
            if savePasswordSheetIsPresent(app) { dismissSavePasswordPromptIfPresent(app) }
            if signOut.exists && signOut.isHittable { signOut.tap() }
            let alertConfirm = app.alerts.buttons["Sign Out"]
            if alertConfirm.waitForExistence(timeout: 2) {
                alertConfirm.tap()
            }
            if emailField.waitForExistence(timeout: 8) { break }
        }
        XCTAssertTrue(emailField.waitForExistence(timeout: 5),
                      "Auth email field should appear after signing out.")
    }

    /// Taps a text field until it really has keyboard focus (a tap can be lost while the previous field settles).
    private func focus(_ field: XCUIElement) {
        for _ in 0..<4 {
            field.tap()
            let deadline = Date().addingTimeInterval(2)
            repeat {
                if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true { return }
                usleep(200_000)
            } while Date() < deadline
        }
    }

    private func signIn(_ app: XCUIApplication, email: String, password: String) {
        didDismissSavePasswordForCurrentSignIn = false
        let emailField = app.textFields["authEmailField"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 15), "Sign-in email field should appear.")
        focus(emailField)
        emailField.typeText(email)

        let passwordField = app.secureTextFields["authPasswordField"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        focus(passwordField)
        passwordField.typeText(password)

        let submit = app.buttons["authSubmitButton"]
        let addCard = app.buttons["addCardButton"]
        let getStarted = app.buttons["getStartedButton"]
        tapAndVerify(submit, in: app, effectTimeout: 15) { addCard.exists || getStarted.exists }
        let start = Date()
        while !addCard.exists && !getStarted.exists && Date().timeIntervalSince(start) < 25 {
            usleep(250_000)
        }
        dismissOnboardingIfNeeded(app)

        XCTAssertTrue(addCard.waitForExistence(timeout: 25), "Dashboard should appear after sign-in.")
        if !didDismissSavePasswordForCurrentSignIn {
            dismissSavePasswordPrompt(app)
        }
    }

    private func openProfileViaSearch(_ app: XCUIApplication, username: String) {
        let findPeople = app.buttons["settingsFindPeopleRow"]
        XCTAssertTrue(findPeople.waitForExistence(timeout: 8), "Find people row should exist in Settings.")
        let searchField = app.textFields["peopleSearchField"]
        tapAndVerify(findPeople, in: app) { searchField.exists }
        XCTAssertTrue(searchField.waitForExistence(timeout: 8), "People search field should appear.")
        focus(searchField)
        searchField.typeText(username)
        if (searchField.value as? String) != username {
            // Keystrokes can be dropped right after the keyboard appears; retype once.
            searchField.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
            searchField.typeText(username)
        }

        let resultRow = app.staticTexts["@\(username)"]
        // The app can show a transient "Couldn't reach Sphir" for a search; clear and retype to search again.
        let clearButton = app.buttons["xmark.circle.fill"]
        for _ in 0..<2 where !resultRow.waitForExistence(timeout: 8) {
            guard clearButton.exists && clearButton.isHittable else { break }
            clearButton.tap()
            focus(searchField)
            searchField.typeText(username)
        }
        XCTAssertTrue(resultRow.waitForExistence(timeout: 15), "Search should return @\(username).")
        let followButton = app.buttons["profileFollowButton"]
        tapAndVerify(resultRow, in: app, effectTimeout: 12) { followButton.exists }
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
        tapAndVerify(app.buttons["settingsButton"], in: app) { app.buttons["settingsFindPeopleRow"].exists }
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

        tapAndVerify(loadMoreButton, in: app, effectTimeout: 15) { !loadMoreButton.exists }
        XCTAssertTrue(loadMoreButton.waitForNonExistence(timeout: 15),
                      "Load more button should disappear once all 55 collections are loaded.")
        XCTAssertFalse(app.staticTexts[collectionName].exists,
                       "Connections collection should still not be visible before follow approval.")
        capture("05-owner-profile-after-load-more")

        // 5. Scroll back up and tap Follow -> state shows Requested
        let followButton = app.buttons["profileFollowButton"]
        scrollToTop(app, until: followButton)
        let requestedButton = app.buttons.matching(identifier: "profileFollowButton")
            .matching(NSPredicate(format: "label == %@", "Requested")).firstMatch
        tapAndVerify(followButton, in: app, effectTimeout: 10) { requestedButton.exists }
        XCTAssertTrue(requestedButton.waitForExistence(timeout: 10),
                      "Follow button should transition to Requested.")
        capture("06-follow-requested")

        // 6. Navigate back to Settings and sign out
        let profileBack = app.buttons["userProfileBackButton"]
        let searchBack = app.buttons["peopleSearchBackButton"]
        tapAndVerify(profileBack, in: app) { !profileBack.exists }
        tapAndVerify(searchBack, in: app) { !searchBack.exists }
        signOutFromSettings(app)
        capture("07-signed-out-follower")

        // 7. Sign in as owner -> Notifications inbox shows follower's request -> approve
        signIn(app, email: ownerEmail, password: password)
        tapAndVerify(app.buttons["notificationsButton"], in: app) { app.buttons["Close"].exists }

        let requestHandle = app.staticTexts["@\(followerUsername)"]
        XCTAssertTrue(requestHandle.waitForExistence(timeout: 15),
                      "Notifications inbox should show follow request from @\(followerUsername).")
        capture("08-owner-inbox-request")

        let approveButton = app.buttons["Approve"].firstMatch
        XCTAssertTrue(approveButton.waitForExistence(timeout: 5))
        tapAndVerify(approveButton, in: app) { !requestHandle.exists }
        XCTAssertTrue(requestHandle.waitForNonExistence(timeout: 10),
                      "Approved follow request should leave the inbox.")
        capture("09-owner-approved")

        let closeButton = app.buttons["Close"]
        tapAndVerify(closeButton, in: app) { !closeButton.exists }
        tapAndVerify(app.buttons["settingsButton"], in: app) { app.buttons["signOutButton"].exists || app.buttons["settingsFindPeopleRow"].exists }
        signOutFromSettings(app)
        capture("10-signed-out-owner")

        // 8. Sign in as follower -> owner profile now lists connections collection
        signIn(app, email: followerEmail, password: password)
        tapAndVerify(app.buttons["settingsButton"], in: app) { app.buttons["settingsFindPeopleRow"].exists }
        openProfileViaSearch(app, username: ownerUsername)

        let connectionsCollection = app.staticTexts[collectionName]
        if !scrollUntilVisible(connectionsCollection, in: app) {
            if loadMoreButton.exists {
                tapAndVerify(loadMoreButton, in: app, effectTimeout: 15) { !loadMoreButton.exists }
            }
            _ = scrollUntilVisible(connectionsCollection, in: app)
        }
        XCTAssertTrue(connectionsCollection.exists,
                      "Connections collection '\(collectionName)' should now be visible.")
        capture("11-connections-collection-visible")

        // 9. Open connections collection: "Open card" visible, "Locked card" not present
        tapAndVerify(connectionsCollection, in: app, effectTimeout: 12) { app.staticTexts["Open card"].exists }
        XCTAssertTrue(app.staticTexts["Open card"].waitForExistence(timeout: 15),
                      "Unlocked card 'Open card' should be visible.")
        XCTAssertFalse(app.staticTexts["Locked card"].exists,
                       "Locked card 'Locked card' should not be visible.")
        capture("12-connections-collection-cards")

        // 10. Go back, unfollow -> connections collection is gone
        let collectionBack = app.buttons["publicCollectionBackButton"]
        tapAndVerify(collectionBack, in: app) { !collectionBack.exists }
        scrollToTop(app, until: followButton)
        let unfollowConfirm = app.alerts.buttons["Unfollow"]
        tapAndVerify(followButton, in: app) { unfollowConfirm.exists }
        XCTAssertTrue(unfollowConfirm.waitForExistence(timeout: 5),
                      "Unfollow confirmation alert should appear.")
        tapAndVerify(unfollowConfirm, in: app) { !unfollowConfirm.exists }

        XCTAssertTrue(app.buttons.matching(identifier: "profileFollowButton").matching(NSPredicate(format: "label == %@", "Follow")).firstMatch.waitForExistence(timeout: 15),
                      "Follow button should return to Follow after unfollowing.")
        XCTAssertFalse(connectionsCollection.exists,
                       "Connections collection should be gone after unfollowing.")
        capture("13-after-unfollow")
    }
}
