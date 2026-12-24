//
//  BlockedAccountsView.swift
//  Sphir
//
//  List of blocked accounts opened from Settings (S2, S5).
//

import SwiftUI

struct BlockedAccountsView: View {
    @Environment(\.dismiss) private var dismiss

    enum Content: Equatable { case loading, failed(String), empty, list }

    @State private var blocked: [UserSummary] = []
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var mutatingUsername: String?
    @State private var errorMessage: String?
    @State private var reportTarget: ReportTarget?

    /// "No blocked accounts" is only true after a load that worked.
    static func content(isEmpty: Bool, hasLoaded: Bool, loadError: String?) -> Content {
        guard isEmpty else { return .list }
        if let loadError { return .failed(loadError) }
        return hasLoaded ? .empty : .loading
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Blocked accounts", backIdentifier: "blockedAccountsBackButton") {
                dismiss()
            }

            switch Self.content(isEmpty: blocked.isEmpty, hasLoaded: hasLoaded, loadError: loadError) {
            case .loading:
                Spacer()
                ProgressView()
                Spacer()
            case .failed(let message):
                Spacer()
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Couldn't load blocked accounts",
                    message: "\(message)"
                )
                Button("Try again") {
                    Task { await load() }
                }
                .font(SphirFont.body(15, weight: .semibold))
                .foregroundColor(SphirColor.taupe)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("blockedAccountsRetryButton")
                Spacer()
            case .empty:
                Spacer()
                EmptyStateView(
                    icon: "hand.raised.slash",
                    title: "No blocked accounts",
                    message: "Accounts you block will appear here."
                )
                Spacer()
            case .list:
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
                                    reportTarget = .profile(username: user.username)
                                } label: {
                                    Image(systemName: "flag")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(SphirColor.mutedText)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .padding(.vertical, -8)
                                .accessibilityLabel("Report")
                                .accessibilityIdentifier("blockedReportButton")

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
        .sheet(item: $reportTarget) { target in
            ReportSheet(target: target, offersBlock: false)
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
        loadError = nil
        do {
            blocked = try await SafetyService.blocked()
            hasLoaded = true
        } catch {
            // Superseded load (cancelled) yields nil: leave any message as is.
            guard let message = LoadErrorMessage.forLoad(error) else { return }
            if blocked.isEmpty { loadError = message } else { errorMessage = message }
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
