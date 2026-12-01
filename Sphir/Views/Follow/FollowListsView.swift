//
//  FollowListsView.swift
//  Sphir
//
//  Followers and Following lists opened from Settings (S4).
//

import SwiftUI

struct FollowersListView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var followers: [UserSummary] = []
    @State private var isLoading = false
    @State private var mutatingUsername: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Followers", backIdentifier: "followersBackButton") {
                dismiss()
            }

            if isLoading && followers.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if followers.isEmpty {
                Spacer()
                EmptyStateView(
                    icon: "person.2",
                    title: "No followers yet",
                    message: "People approved to follow you will appear here."
                )
                Spacer()
            } else {
                List {
                    ForEach(followers) { user in
                        ZStack {
                            NavigationLink {
                                UserProfileView(username: user.username)
                            } label: {
                                EmptyView()
                            }
                            .opacity(0)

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
                                    Task { await removeFollower(user) }
                                } label: {
                                    Text("Remove follower")
                                        .font(SphirFont.body(12, weight: .semibold))
                                        .foregroundColor(.red)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(Color.red.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                                .disabled(mutatingUsername == user.username)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task { await removeFollower(user) }
                            } label: {
                                Label("Remove follower", systemImage: "person.badge.minus")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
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
            followers = try await FollowService.followers()
        } catch is CancellationError {
            // Superseded load: not an error to show.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func removeFollower(_ user: UserSummary) async {
        guard mutatingUsername == nil else { return }
        mutatingUsername = user.username
        defer { mutatingUsername = nil }
        do {
            try await FollowService.removeFollower(user.username)
            followers.removeAll { $0.username == user.username }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct FollowingListView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var following: [FollowEdge] = []
    @State private var isLoading = false
    @State private var mutatingUsername: String?
    @State private var confirmUnfollowUser: FollowEdge?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Following", backIdentifier: "followingBackButton") {
                dismiss()
            }

            if isLoading && following.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if following.isEmpty {
                Spacer()
                EmptyStateView(
                    icon: "person.crop.circle.badge.plus",
                    title: "Not following anyone yet",
                    message: "Search by @username to follow people and see their collections."
                )
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(following) { edge in
                            HStack(spacing: 12) {
                                NavigationLink {
                                    UserProfileView(username: edge.username)
                                } label: {
                                    let presentation = UserPresentation(username: edge.username, displayName: edge.displayName)
                                    HStack(spacing: 12) {
                                        UserAvatarCircle(displayName: edge.displayName, username: edge.username)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(presentation.title)
                                                .font(SphirFont.body(15, weight: .semibold))
                                                .foregroundColor(SphirColor.textPrimary)
                                                .lineLimit(1)

                                            HStack(spacing: 6) {
                                                if let handle = presentation.handle {
                                                    Text(handle)
                                                        .font(SphirFont.body(13))
                                                        .foregroundColor(SphirColor.mutedText)
                                                        .lineLimit(1)

                                                    Text("·")
                                                        .font(SphirFont.body(12))
                                                        .foregroundColor(SphirColor.mutedText)
                                                }

                                                Text(edge.status == .pending ? "Requested" : "Following")
                                                    .font(SphirFont.body(12, weight: .medium))
                                                    .foregroundColor(edge.status == .pending ? SphirColor.mutedText : SphirColor.taupe)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if edge.status == .pending {
                                        Task { await unfollow(edge) }
                                    } else {
                                        confirmUnfollowUser = edge
                                    }
                                } label: {
                                    Text(edge.status == .pending ? "Cancel request" : "Unfollow")
                                        .font(SphirFont.body(12, weight: .semibold))
                                        .foregroundColor(edge.status == .pending ? SphirColor.mutedText : .red)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule().fill(
                                                edge.status == .pending
                                                    ? SphirColor.cardBackgroundAlt
                                                    : Color.red.opacity(0.08)
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(mutatingUsername == edge.username)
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
            "Unfollow @\(confirmUnfollowUser?.username ?? "")?",
            isPresented: Binding(
                get: { confirmUnfollowUser != nil },
                set: { if !$0 { confirmUnfollowUser = nil } }
            )
        ) {
            Button("Unfollow", role: .destructive) {
                if let edge = confirmUnfollowUser {
                    confirmUnfollowUser = nil
                    Task { await unfollow(edge) }
                }
            }
            Button("Cancel", role: .cancel) {
                confirmUnfollowUser = nil
            }
        } message: {
            Text("You will lose access to their connections-only collections.")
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
            following = try await FollowService.following()
        } catch is CancellationError {
            // Superseded load: not an error to show.
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func unfollow(_ edge: FollowEdge) async {
        guard mutatingUsername == nil else { return }
        mutatingUsername = edge.username
        defer { mutatingUsername = nil }
        do {
            try await FollowService.unfollow(edge.username)
            following.removeAll { $0.username == edge.username }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private struct UserAvatarCircle: View {
    let displayName: String
    let username: String

    private var initial: String {
        let source = displayName.isEmpty ? username : displayName
        return String(source.first ?? "S").uppercased()
    }

    var body: some View {
        Circle()
            .fill(SphirColor.lightTaupe)
            .frame(width: 40, height: 40)
            .overlay(
                Text(initial)
                    .font(SphirFont.body(16, weight: .bold))
                    .foregroundColor(.white)
            )
    }
}
