//
//  AuthAPIService.swift
//  Sphir
//
//  Auth endpoints. Tokens (token + uid) are persisted to the Keychain by
//  AuthSession after sign-in and cleared on sign-out. Protected requests use:
//    Authorization: Bearer <token>
//    uid: <uid>
//

import Foundation

// MARK: - DTOs

private struct SignInRequest: Encodable {
    let email: String
    let password: String
}

/// Flat sign-in / sign-up response: { token, uid, client, first_name, last_name, username }
private struct AuthResponse: Decodable {
    let token: String
    let uid: String
    let client: String?
    let firstName: String?
    let lastName: String?
    let username: String?

    enum CodingKeys: String, CodingKey {
        case token, uid, client, username
        case firstName = "first_name"
        case lastName  = "last_name"
    }
}

struct SignInResponse {
    let token: String
    let uid: String
    let client: String?
    let firstName: String?
    let lastName: String?
    let username: String?

    init(
        token: String,
        uid: String,
        client: String?,
        firstName: String?,
        lastName: String?,
        username: String? = nil
    ) {
        self.token = token
        self.uid = uid
        self.client = client
        self.firstName = firstName
        self.lastName = lastName
        self.username = username
    }
}

private struct SignUpRequest: Encodable {
    let email: String
    let password: String
    let passwordConfirmation: String
    let accountType: String
    let domain: String
    let firstName: String
    let lastName: String

    enum CodingKeys: String, CodingKey {
        case email, password, domain
        case passwordConfirmation = "password_confirmation"
        case accountType = "account_type"
        case firstName = "first_name"
        case lastName = "last_name"
    }
}

enum AuthAPIError: Error, Equatable {
    case incorrectPassword
}

private struct DeleteAccountRequest: Encodable {
    let password: String
}

// MARK: - Service

enum AuthAPIService {
    /// POST /api/v1/auth/sign_in — returns the credentials; AuthSession stores them.
    @discardableResult
    static func signIn(email: String, password: String) async throws -> SignInResponse {
        let auth: AuthResponse = try await NetworkService.shared.request(
            "/api/v1/auth/sign_in",
            method: .post,
            body: SignInRequest(email: email, password: password),
            authorized: false
        )
        // The caller stores the credentials (AuthSession.signIn), after it has
        // wiped another account's local data, so no sync can run in between.
        return SignInResponse(
            token: auth.token,
            uid: auth.uid,
            client: auth.client,
            firstName: auth.firstName,
            lastName: auth.lastName,
            username: auth.username
        )
    }

    /// POST /api/v1/auth — creates the account (does not sign in automatically).
    static func signUp(name: String, email: String, password: String) async throws {
        // "Ana Maria Lopez" -> first "Ana", last "Maria Lopez".
        let parts = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", maxSplits: 1)
            .map(String.init)
        let _: AuthResponse = try await NetworkService.shared.request(
            "/api/v1/auth",
            method: .post,
            body: SignUpRequest(
                email: email,
                password: password,
                passwordConfirmation: password,
                accountType: "personal",
                domain: "sphir.io",
                firstName: parts.first ?? "",
                lastName: parts.count > 1 ? parts[1] : ""
            ),
            authorized: false
        )
    }

    /// GET /api/v1/auth/guest — validates the guest endpoint; no credentials saved.
    static func continueAsGuest() async throws {
        let _: AuthResponse = try await NetworkService.shared.request(
            "/api/v1/auth/guest", method: .get, authorized: false
        )
    }

    /// DELETE /api/v1/auth/sign_out — best effort; always clears the Keychain.
    static func signOut() async {
        _ = try? await NetworkService.shared.request(
            "/api/v1/auth/sign_out",
            method: .delete
        ) as EmptyResponse
        KeychainService.clear()
    }

    /// DELETE /api/v1/auth — deletes the account permanently.
    static func deleteAccount(password: String) async throws {
        do {
            let _: EmptyResponse = try await NetworkService.shared.request(
                "/api/v1/auth",
                method: .delete,
                body: DeleteAccountRequest(password: password),
                authorized: true
            )
        } catch let NetworkError.server(status, _) where status == 422 {
            throw AuthAPIError.incorrectPassword
        }
    }
}
