//
//  PeopleSearchView.swift
//  Sphir
//
//  Search signed-in users by @username prefix (S2).
//

import SwiftUI

struct PeopleSearchView: View {
    @EnvironmentObject private var session: AuthSession
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [UserSummary] = []
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var showingSetUsername = false

    private var trimmedQuery: String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Find people", backIdentifier: "peopleSearchBackButton") {
                dismiss()
            }

            if session.isGuest {
                Spacer()
                EmptyStateView(
                    icon: "person.2",
                    title: "Find people",
                    message: "Sign in to find and follow people on Sphir."
                )
                Spacer()
            } else if session.username == nil {
                usernameRequiredView
            } else {
                VStack(spacing: 16) {
                    searchField
                        .padding(.horizontal, 20)
                        .padding(.top, 16)

                    resultsContent
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showingSetUsername) {
            SetUsernameSheet()
                .environmentObject(session)
        }
        .task(id: trimmedQuery) {
            await performDebouncedSearch()
        }
    }

    private var usernameRequiredView: some View {
        VStack(spacing: 16) {
            Spacer()
            EmptyStateView(
                icon: "at",
                title: "Set a username first",
                message: "You need an @username before you can find or follow people."
            )

            Button {
                showingSetUsername = true
            } label: {
                Text("Set username")
                    .font(SphirFont.body(15, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(SphirColor.taupe))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("searchSetUsernameButton")
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(SphirColor.mutedText)
            TextField("Search people by @username", text: $query)
                .font(SphirFont.body(15))
                .foregroundColor(SphirColor.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("peopleSearchField")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(SphirColor.mutedText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 20).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(SphirColor.border, lineWidth: 1))
    }

    @ViewBuilder
    private var resultsContent: some View {
        if isSearching && results.isEmpty {
            ProgressView()
                .padding(.top, 32)
        } else if let errorMessage {
            Text(errorMessage)
                .font(SphirFont.body(14))
                .foregroundColor(.red)
                .padding(.horizontal, 20)
                .padding(.top, 20)
        } else if trimmedQuery.isEmpty {
            EmptyStateView(
                icon: "person.2",
                title: "Find people",
                message: "Search by @username to view profiles and follow collections."
            )
        } else if results.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "No people found",
                message: "Try another username prefix."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(results) { user in
                        NavigationLink {
                            UserProfileView(username: user.username)
                        } label: {
                            UserSummaryRow(username: user.username, displayName: user.displayName)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func performDebouncedSearch() async {
        guard !session.isGuest, session.username != nil else { return }
        let term = trimmedQuery
        errorMessage = nil

        guard !term.isEmpty else {
            results = []
            isSearching = false
            return
        }

        isSearching = true
        do {
            try await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let fetched = try await FollowService.search(term)
            guard !Task.isCancelled else { return }
            results = fetched
            isSearching = false
        } catch is CancellationError {
            // Superseded by newer keystrokes.
        } catch {
            isSearching = false
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? String(localized: "Something went wrong. Please try again.")
        }
    }
}

struct UserSummaryRow: View {
    let username: String
    let displayName: String

    private var presentation: UserPresentation {
        UserPresentation(username: username, displayName: displayName)
    }

    var body: some View {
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
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }
}

#Preview {
    NavigationStack {
        PeopleSearchView()
            .environmentObject(AuthSession())
    }
}
