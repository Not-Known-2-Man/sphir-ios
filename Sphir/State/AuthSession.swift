//
//  AuthSession.swift
//  Sphir
//
//  Authentication state. Talks to the real API (AuthAPIService) with tokens
//  in the Keychain; falls back to a deterministic mock under UITEST so UI
//  tests don't hit the network. The cached display name/email live in
//  UserDefaults so a returning user is greeted before the first fetch.
//

import SwiftUI
import Combine

enum DeleteAccountResult: Equatable {
    case success
    case incorrectPassword
    case failed
}

@MainActor
final class AuthSession: ObservableObject {
    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var isGuest: Bool
    @Published private(set) var userName: String
    @Published private(set) var userEmail: String
    @Published private(set) var username: String?
    /// Whether the user has completed onboarding (persists across sign-out).
    @Published private(set) var hasSeenOnboarding: Bool

    typealias DeleteAccountRequest = (_ password: String) async throws -> Void
    typealias WipeLocalData = () -> Void
    typealias KeychainClearer = () -> Void
    typealias SignInRequest = (_ email: String, _ password: String) async throws -> SignInResponse
    typealias SignOutRequest = () async -> Void
    typealias CredentialSaver = (SignInResponse) -> Void
    typealias MeRequest = () async throws -> CurrentUser

    private let isMock: Bool
    private let nameKey = "auth.userName"
    private let emailKey = "auth.userEmail"
    private let usernameKey = "auth.username"
    private let onboardingKey = "onboarding.hasSeen"
    private let ownerKey = "auth.dataOwner"
    /// Owner of data from an install that never cached its email: matches no
    /// account (it has no "@"), so the next sign-in starts clean.
    private static let unknownOwner = "unknown-owner"
    private let defaults: UserDefaults
    private let sharedDefaults: UserDefaults

    private let deleteAccountRequest: DeleteAccountRequest
    private let wipeLocalData: WipeLocalData
    private let clearKeychain: KeychainClearer
    private let signInRequest: SignInRequest
    private let signOutRequest: SignOutRequest
    private let saveCredentials: CredentialSaver
    private let meRequest: MeRequest
    private let unsyncedItemCount: () -> Int

    init(
        isLoggedIn: Bool? = nil,
        userName: String? = nil,
        userEmail: String? = nil,
        username: String? = nil,
        isMock: Bool? = nil,
        deleteAccountRequest: @escaping DeleteAccountRequest = { password in
            try await AuthAPIService.deleteAccount(password: password)
        },
        wipeLocalData: @escaping WipeLocalData = {
            PersistenceController.shared.wipeAllData()
            SharedInbox.clearPendingCards()
        },
        clearKeychain: @escaping KeychainClearer = {
            KeychainService.clear()
        },
        signInRequest: @escaping SignInRequest = { email, password in
            try await AuthAPIService.signIn(email: email, password: password)
        },
        signOutRequest: @escaping SignOutRequest = {
            await AuthAPIService.signOut()
        },
        saveCredentials: @escaping CredentialSaver = { response in
            KeychainService.saveCredentials(accessToken: response.token, uid: response.uid, client: response.client)
        },
        meRequest: @escaping MeRequest = {
            try await FollowService.me()
        },
        unsyncedItemCount: @escaping () -> Int = { 0 },
        defaults: UserDefaults = .standard,
        sharedDefaults: UserDefaults = AIConsent.store
    ) {
        self.saveCredentials = saveCredentials
        self.meRequest = meRequest
        self.unsyncedItemCount = unsyncedItemCount
        self.defaults = defaults
        self.sharedDefaults = sharedDefaults
        self.signInRequest = signInRequest
        self.signOutRequest = signOutRequest
        self.deleteAccountRequest = deleteAccountRequest
        self.wipeLocalData = wipeLocalData
        self.clearKeychain = clearKeychain
        self.isGuest = false

        let args = ProcessInfo.processInfo.arguments
        let forceOnboarding = args.contains("SHOW_ONBOARDING")

        if let explicitMock = isMock {
            self.isMock = explicitMock
            self.isLoggedIn = isLoggedIn ?? false
            self.userName = userName ?? ""
            self.userEmail = userEmail ?? ""
            self.username = Self.normalizedOptionalUsername(username)
            self.hasSeenOnboarding = !forceOnboarding
            if !explicitMock { recordOwnerIfMissing() }
            return
        }

        if args.contains("LOGGED_OUT") {
            self.isMock = true
            self.isLoggedIn = false
            self.userName = ""
            self.userEmail = ""
            self.username = nil
            self.hasSeenOnboarding = !forceOnboarding
            return
        }
        if args.contains("UITEST") {
            self.isMock = true
            self.isLoggedIn = true
            self.userName = "Alex"
            self.userEmail = "alex@sphir.app"
            self.username = "alex"
            self.hasSeenOnboarding = !forceOnboarding
            return
        }

        self.isMock = false
        self.isLoggedIn = isLoggedIn ?? KeychainService.hasCredentials
        self.userName = userName ?? (defaults.string(forKey: nameKey) ?? "")
        self.userEmail = userEmail ?? (defaults.string(forKey: emailKey) ?? "")
        self.username = Self.normalizedOptionalUsername(username ?? defaults.string(forKey: usernameKey))
        self.hasSeenOnboarding = defaults.bool(forKey: onboardingKey)

        // Installs from before owner tracking: the cached account owns the data.
        recordOwnerIfMissing()

        // Sign out if the API rejects the token (401).
        NotificationCenter.default.addObserver(
            forName: .sphirUnauthorized, object: nil, queue: .main
        ) { [weak self] note in
            let token = note.userInfo?["token"] as? String
            Task { @MainActor in self?.handleUnauthorized(token: token) }
        }
    }

    // MARK: - Derived

    var displayName: String { userName.isEmpty ? "there" : userName }
    /// Mock sessions (UI tests) keep their seeded data and skip the sign-out confirmation.
    var isMockSession: Bool { isMock }

    var initial: String { String(displayName.first ?? "S").uppercased() }

    // MARK: - Actions

    func signIn(email: String, password: String) async throws {
        guard !isMock else { mockSignIn(email: email); return }

        let response = try await signInRequest(email, password)
        let name = [response.firstName, response.lastName]
            .compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " ")
        userName = name.isEmpty ? Self.name(fromEmail: email) : name
        userEmail = email
        username = Self.normalizedOptionalUsername(response.username)
        // Another account's data must be gone before the UI (and sync) can see
        // it, and before the new token is stored: sync runs only with a token.
        let owner = Self.normalized(email)
        if let recorded = defaults.string(forKey: ownerKey), recorded != owner {
            wipeLocalData()
        }
        // The share extension can end a session without clearSession running.
        if defaults.string(forKey: ownerKey) != owner {
            sharedDefaults.removeObject(forKey: AIConsent.key)
        }
        // Owner before token: a crash in between leaves a logged-out device
        // whose data is already tied to the account that signed in.
        defaults.set(owner, forKey: ownerKey)
        saveCredentials(response)
        isLoggedIn = true
        isGuest = false
        cacheProfile()
    }

    /// Items not uploaded yet that signing in as `email` would delete (another
    /// account's data). 0 when the same account signs in or no owner is known.
    func unsyncedItemsLost(signingInAs email: String) -> Int {
        guard !isMock,
              let recorded = defaults.string(forKey: ownerKey),
              recorded != Self.normalized(email) else { return 0 }
        return unsyncedItemCount()
    }

    func signUp(name: String, email: String, password: String) async throws {
        guard !isMock else { mockSignUp(name: name, email: email); return }

        try await AuthAPIService.signUp(name: name, email: email, password: password)
        // Account created → sign in automatically.
        try await signIn(email: email, password: password)
    }

    func continueAsGuest() async throws {
        guard !isMock else {
            userName = "Guest"
            username = nil
            isLoggedIn = true
            isGuest = true
            return
        }
        try await AuthAPIService.continueAsGuest()
        userName = "Guest"
        userEmail = ""
        username = nil
        defaults.removeObject(forKey: usernameKey)
        isLoggedIn = true
        isGuest = true
        // Guest session is not persisted to Keychain — next launch shows AuthView again.
    }

    /// Update the cached username after a successful PUT /users/me/username.
    func updateUsername(_ newUsername: String) {
        let normalized = Self.normalizedOptionalUsername(newUsername)
        username = normalized
        if let normalized {
            defaults.set(normalized, forKey: usernameKey)
        } else {
            defaults.removeObject(forKey: usernameKey)
        }
    }

    /// Refresh the current user's @username from GET /users/me (signed-in non-guest only).
    func refreshUsername() async {
        guard isLoggedIn, !isGuest, !isMock else { return }
        do {
            let current = try await meRequest()
            let normalized = Self.normalizedOptionalUsername(current.username)
            username = normalized
            if let normalized {
                defaults.set(normalized, forKey: usernameKey)
            } else {
                defaults.removeObject(forKey: usernameKey)
            }
        } catch {
            // Keep cached username on transient/offline failure.
        }
    }

    func signOut() async {
        if !isMock {
            await signOutRequest()
        }
        clearSession()
        // Wipe first: if the app dies in between, the data keeps its owner.
        if !isMock { wipeLocalData() }
        defaults.removeObject(forKey: ownerKey)
    }

    /// Delete account and all associated data permanently.
    func deleteAccount(password: String) async -> DeleteAccountResult {
        guard !isMock else {
            clearSession()
            wipeLocalData()
            defaults.removeObject(forKey: ownerKey)
            return .success
        }
        do {
            try await deleteAccountRequest(password)
            clearSession()
            wipeLocalData()
            defaults.removeObject(forKey: ownerKey)
            return .success
        } catch let error as AuthAPIError where error == .incorrectPassword {
            return .incorrectPassword
        } catch let NetworkError.server(status, _) where status == 422 {
            return .incorrectPassword
        } catch {
            return .failed
        }
    }

    /// Mark onboarding complete (after the user taps "Get Started").
    func completeOnboarding() {
        hasSeenOnboarding = true
        defaults.set(true, forKey: onboardingKey)
    }

    /// Debug helper to replay the onboarding flow without reinstalling.
    func resetOnboarding() {
        hasSeenOnboarding = false
        defaults.removeObject(forKey: onboardingKey)
    }

    // MARK: - Private

    private func recordOwnerIfMissing() {
        guard isLoggedIn, defaults.string(forKey: ownerKey) == nil else { return }
        let owner = Self.normalized(userEmail)
        defaults.set(owner.isEmpty ? Self.unknownOwner : owner, forKey: ownerKey)
    }

    /// Internal so tests can drive the 401 path without the global notification.
    /// `token` is the one the rejected request used: if a newer token was saved
    /// since, the 401 is stale and the session stays.
    func handleUnauthorized(token: String? = nil) {
        guard isLoggedIn else { return }
        if let token, let stored = KeychainService.load(.accessToken), stored != token { return }
        // NetworkService already cleared the rejected token atomically; only reset
        // in-memory/profile state so an unconditional clear cannot wipe a newer sign-in.
        clearSession(clearCredentials: false)
    }

    private func clearSession(clearCredentials: Bool = true) {
        isLoggedIn = false
        isGuest = false
        userName = ""
        userEmail = ""
        username = nil
        if clearCredentials {
            clearKeychain()
            // The next account on this iPhone answers the AI question itself. After a 401
            // the answer stays: signIn removes it if another account signs in.
            sharedDefaults.removeObject(forKey: AIConsent.key)
        }
        defaults.removeObject(forKey: nameKey)
        defaults.removeObject(forKey: emailKey)
        defaults.removeObject(forKey: usernameKey)
    }

    private func cacheProfile() {
        defaults.set(userName, forKey: nameKey)
        defaults.set(userEmail, forKey: emailKey)
        if let username {
            defaults.set(username, forKey: usernameKey)
        } else {
            defaults.removeObject(forKey: usernameKey)
        }
    }

    // MARK: - Mock (UITEST)

    private func mockSignIn(email: String) {
        let stored = defaults.string(forKey: nameKey)
        userEmail = email
        userName = (stored?.isEmpty == false) ? stored! : Self.name(fromEmail: email)
        isLoggedIn = true
        isGuest = false
    }

    private func mockSignUp(name: String, email: String) {
        userName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        userEmail = email
        isLoggedIn = true
        isGuest = false
    }

    // MARK: - Helpers

    private static func splitName(_ name: String) -> (first: String, last: String) {
        let parts = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    private static func normalized(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedOptionalUsername(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func name(fromEmail email: String) -> String {
        let local = email.split(separator: "@").first.map(String.init) ?? "there"
        return local.isEmpty ? "there" : local.capitalized
    }
}
