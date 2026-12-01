//
//  NotificationsView.swift
//  Sphir
//
//  In-app inbox showing pending follow requests with Approve / Reject (S6).
//

import SwiftUI

struct NotificationsView: View {
    @EnvironmentObject private var session: AuthSession
    @Environment(\.dismiss) private var dismiss

    @State private var requests: [FollowRequest] = []
    @State private var isLoading = false
    @State private var mutatingUsername: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            FlowModalHeader(title: "Notifications") { dismiss() }

            if session.isGuest || !session.isLoggedIn || session.isMockSession {
                emptyState
            } else if isLoading && requests.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if requests.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Follow requests")
                            .font(SphirFont.heading(18, weight: .bold))
                            .foregroundColor(SphirColor.textPrimary)
                            .accessibilityAddTraits(.isHeader)

                        LazyVStack(spacing: 10) {
                            ForEach(requests) { request in
                                requestRow(request)
                            }
                        }
                    }
                    .padding(20)
                }
                .refreshable {
                    await load()
                }
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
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

    private var emptyState: some View {
        VStack {
            Spacer()
            EmptyStateView(
                icon: "bell",
                title: "No follow requests",
                message: "You're all caught up."
            )
            Spacer()
        }
    }

    private func requestRow(_ request: FollowRequest) -> some View {
        let presentation = UserPresentation(username: request.username, displayName: request.displayName)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Circle()
                    .fill(SphirColor.lightTaupe)
                    .frame(width: 40, height: 40)
                    .overlay(
                        Text(presentation.initial)
                            .font(SphirFont.body(16, weight: .bold))
                            .foregroundColor(.white)
                    )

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

                    Text("Wants to follow you")
                        .font(SphirFont.body(12))
                        .foregroundColor(SphirColor.mutedText)
                }

                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    Task { await approve(request) }
                } label: {
                    Text("Approve")
                        .font(SphirFont.body(14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(SphirColor.taupe))
                }
                .buttonStyle(.plain)
                .disabled(mutatingUsername == request.username)

                Button {
                    Task { await reject(request) }
                } label: {
                    Text("Reject")
                        .font(SphirFont.body(14, weight: .semibold))
                        .foregroundColor(SphirColor.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(SphirColor.cardBackgroundAlt))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(SphirColor.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(mutatingUsername == request.username)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    private func load() async {
        guard !session.isGuest, session.isLoggedIn, !session.isMockSession else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            requests = try await FollowService.requests()
        } catch is CancellationError {
            // Superseded load: not an error to show.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func approve(_ request: FollowRequest) async {
        guard mutatingUsername == nil else { return }
        mutatingUsername = request.username
        defer { mutatingUsername = nil }
        do {
            _ = try await FollowService.approve(request.username)
            requests.removeAll { $0.username == request.username }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func reject(_ request: FollowRequest) async {
        guard mutatingUsername == nil else { return }
        mutatingUsername = request.username
        defer { mutatingUsername = nil }
        do {
            try await FollowService.reject(request.username)
            requests.removeAll { $0.username == request.username }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

#Preview {
    NotificationsView()
        .environmentObject(AuthSession())
}
