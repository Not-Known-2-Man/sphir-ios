//
//  BlockedAccountsView.swift
//  Sphir
//
//  List of blocked accounts opened from Settings (S2, S5).
//

import SwiftUI

struct BlockedAccountsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var blocked: [UserSummary] = []
    @State private var isLoading = false
    @State private var mutatingUsername: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Blocked accounts", backIdentifier: "blockedAccountsBackButton") {
                dismiss()
            }

            if isLoading && blocked.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if blocked.isEmpty {
                Spacer()
                EmptyStateView(
                    icon: "hand.raised.slash",
                    title: "No blocked accounts",
                    message: "Accounts you block will appear here."
                )
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(blocked) { user in
                            let presentation = UserPresentation(username: user.username, displayName: user.displayName)
                            HStack(spacing: 12) {
                                UserAvatarCircle(displayName: user.displayName, username: user.username)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(presentation.title)
                                        .font(SphirFont.body(15, weight: .semibold))
                                        .foregroundColor(SphirColor.textPrimary)
                                        .lineLimit(1)

                                    if let handle = presentation.handle {
                                        Text(handle)
                                            .font(SphirFont.body(13))
                                            .foregroundColor(SphirColor.mutedText)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                Button {
                                    Task { await unblock(user) }
                                } label: {
                                    Text("Unblock")
                                        .font(SphirFont.body(12, weight: .semibold))
                                        .foregroundColor(SphirColor.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(SphirColor.cardBackgroundAlt))
                                }
                                .buttonStyle(.plain)
                                .disabled(mutatingUsername == user.username)
                                .accessibilityIdentifier("unblockButton")
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
                .refreshable {
                    await load()
                }
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await load()
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            blocked = try await SafetyService.blocked()
        } catch {
            // Superseded load (cancelled) yields nil: leave any message as is.
            if let message = LoadErrorMessage.forLoad(error) { errorMessage = message }
        }
    }

    private func unblock(_ user: UserSummary) async {
        guard mutatingUsername == nil else { return }
        mutatingUsername = user.username
        defer { mutatingUsername = nil }
        do {
            try await SafetyService.unblock(user.username)
            blocked.removeAll { $0.username == user.username }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        BlockedAccountsView()
    }
}
