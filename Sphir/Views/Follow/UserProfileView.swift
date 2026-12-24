//
//  UserProfileView.swift
//  Sphir
//
//  Remote user profile (by @username) and visible public/connections collections (S3, S4, S5).
//

import SwiftUI

struct UserProfileView: View {
    let username: String

    @EnvironmentObject private var session: AuthSession
    @Environment(\.dismiss) private var dismiss

    @State private var profile: UserProfile?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var isMutatingFollow = false
    @State private var isBlocking = false
    @State private var notFound = false
    @State private var errorMessage: String?
    @State private var showUnfollowConfirm = false
    @State private var showBlockConfirm = false
    @State private var showSetUsernamePrompt = false
    @State private var showSetUsernameSheet = false
    @State private var reportTarget: ReportTarget?

    private var canModerateProfile: Bool {
        guard let profile else { return false }
        return !session.isGuest && profile.followStatus != .selfProfile
    }

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Profile", backIdentifier: "userProfileBackButton", onBack: {
                dismiss()
            }) {
                // Someone who blocked the user is "not found", and can still be reported.
                if canModerateProfile || (notFound && !session.isGuest) {
                    TopBarMenu {
                        Button {
                            reportTarget = .profile(username: profile?.username ?? username)
                        } label: {
                            Label("Report", systemImage: "flag")
                        }
                        .accessibilityIdentifier("profileReportButton")

                        if profile != nil {
                            Button(role: .destructive) {
                                showBlockConfirm = true
                            } label: {
                                Label("Block", systemImage: "hand.raised.slash")
                            }
                            .accessibilityIdentifier("profileBlockButton")
                        }
                    }
                    .accessibilityIdentifier("profileMoreMenu")
                }
            }

            if isLoading && profile == nil {
                Spacer()
                ProgressView()
                Spacer()
            } else if notFound {
                Spacer()
                EmptyStateView(
                    icon: "person.slash",
                    title: "User not found",
                    message: "This user doesn't exist or hasn't set a username yet."
                )
                Spacer()
            } else if let profile {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        profileHeader(profile)
                        collectionsSection(profile)
                    }
                    .padding(20)
                }
                .refreshable {
                    await load()
                }
            } else {
                Spacer()
                if let errorMessage {
                    Text(errorMessage)
                        .font(SphirFont.body(14))
                        .foregroundColor(.red)
                        .padding(.horizontal, 20)
                }
                Spacer()
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: username) {
            await load()
        }
        .alert("Unfollow @\(profile?.username ?? username)?", isPresented: $showUnfollowConfirm) {
            Button("Unfollow", role: .destructive) {
                Task { await cancelOrUnfollow() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will lose access to their connections-only collections.")
        }
        .alert("Set a username first", isPresented: $showSetUsernamePrompt) {
            Button("Set username") {
                showSetUsernameSheet = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You need an @username before you can find or follow people.")
        }
        .sheet(isPresented: $showSetUsernameSheet) {
            SetUsernameSheet()
                .environmentObject(session)
        }
        .sheet(item: $reportTarget) { target in
            ReportSheet(target: target, offersBlock: profile != nil)
        }
        .alert("Block @\(profile?.username ?? username)?", isPresented: $showBlockConfirm) {
            Button("Block", role: .destructive) {
                Task { await blockUser() }
            }
            .disabled(isBlocking)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will no longer see each other in Sphir, and you will stop following each other. They are not told.")
        }
        .alert(
            "Something went wrong",
            isPresented: Binding(get: { errorMessage != nil && profile != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func profileHeader(_ profile: UserProfile) -> some View {
        let presentation = UserPresentation(username: profile.username, displayName: profile.displayName)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Circle()
                    .fill(SphirColor.lightTaupe)
                    .frame(width: 56, height: 56)
                    .overlay(
                        Text(presentation.initial)
                            .font(SphirFont.heading(24, weight: .bold))
                            .foregroundColor(.white)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(presentation.title)
                        .font(SphirFont.heading(20, weight: .bold))
                        .foregroundColor(SphirColor.textPrimary)

                    if let handle = presentation.handle {
                        Text(handle)
                            .font(SphirFont.body(14))
                            .foregroundColor(SphirColor.mutedText)
                    }
                }

                Spacer()
            }

            HStack(spacing: 16) {
                Text("\(profile.followersCount) followers")
                    .font(SphirFont.body(13, weight: .semibold))
                    .foregroundColor(SphirColor.textPrimary)

                Text("\(profile.followingCount) following")
                    .font(SphirFont.body(13, weight: .semibold))
                    .foregroundColor(SphirColor.textPrimary)
            }

            if !session.isGuest && profile.followStatus != .selfProfile {
                followButton(for: profile.followStatus)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    @ViewBuilder
    private func followButton(for status: FollowStatus) -> some View {
        Button {
            handleFollowTap(status: status)
        } label: {
            HStack(spacing: 6) {
                if isMutatingFollow {
                    ProgressView()
                        .tint(status == .none ? .white : SphirColor.textPrimary)
                }
                Text(followButtonTitle(for: status))
                    .font(SphirFont.body(14, weight: .semibold))
                    .foregroundColor(status == .none ? .white : SphirColor.textPrimary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(status == .none ? SphirColor.taupe : SphirColor.cardBackgroundAlt)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(status == .none ? Color.clear : SphirColor.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isMutatingFollow)
        .accessibilityIdentifier("profileFollowButton")
    }

    private func followButtonTitle(for status: FollowStatus) -> LocalizedStringKey {
        switch status {
        case .none:
            return "Follow"
        case .pending:
            return "Requested"
        case .approved:
            return "Following"
        case .selfProfile:
            return "Following"
        }
    }

    private func collectionsSection(_ profile: UserProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Collections")
                .font(SphirFont.heading(18, weight: .bold))
                .foregroundColor(SphirColor.textPrimary)
                .accessibilityAddTraits(.isHeader)

            if profile.collections.isEmpty {
                EmptyStateView(
                    icon: "rectangle.stack",
                    title: "No visible collections",
                    message: "Public and shared collections will appear here."
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(profile.collections) { collection in
                        NavigationLink {
                            PublicCollectionDetailView(
                                username: profile.username,
                                collection: collection,
                                canReport: canModerateProfile
                            )
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(collection.name)
                                        .font(SphirFont.body(15, weight: .semibold))
                                        .foregroundColor(SphirColor.textPrimary)
                                        .lineLimit(1)

                                    HStack(spacing: 8) {
                                        PrivacyBadge(privacy: collection.privacy)
                                        if let count = collection.cardCount {
                                            Text(Collection.itemCountLabel(count))
                                                .font(SphirFont.body(12))
                                                .foregroundColor(SphirColor.mutedText)
                                        }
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
                        .buttonStyle(.plain)
                    }
                }

                if let nextOffset = profile.nextOffset {
                    Button {
                        Task { await loadMore(offset: nextOffset) }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoadingMore {
                                ProgressView()
                                    .tint(SphirColor.textPrimary)
                            }
                            Text("Load more")
                                .font(SphirFont.body(14, weight: .semibold))
                                .foregroundColor(SphirColor.textPrimary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackgroundAlt))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(isLoadingMore)
                    .accessibilityIdentifier("profileLoadMoreButton")
                }
            }
        }
    }

    private func handleFollowTap(status: FollowStatus) {
        switch status {
        case .none:
            guard session.username != nil else {
                showSetUsernamePrompt = true
                return
            }
            Task { await sendFollow() }
        case .pending:
            Task { await cancelOrUnfollow() }
        case .approved:
            showUnfollowConfirm = true
        case .selfProfile:
            break
        }
    }

    private func load() async {
        isLoading = true
        notFound = false
        errorMessage = nil
        defer { isLoading = false }

        do {
            profile = try await FollowService.profile(username)
        } catch let error as FollowServiceError where error == .notFound {
            profile = nil
            notFound = true
        } catch {
            // Superseded load (cancelled) yields nil: leave any message as is.
            if let message = LoadErrorMessage.forLoad(error) { errorMessage = message }
        }
    }

    private func loadMore(offset: Int) async {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let nextPage = try await FollowService.profile(username, offset: offset)
            profile?.collections.append(contentsOf: nextPage.collections)
            profile?.nextOffset = nextPage.nextOffset
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func sendFollow() async {
        guard !isMutatingFollow else { return }
        isMutatingFollow = true
        defer { isMutatingFollow = false }
        do {
            _ = try await FollowService.follow(username)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func cancelOrUnfollow() async {
        guard !isMutatingFollow else { return }
        isMutatingFollow = true
        defer { isMutatingFollow = false }
        do {
            try await FollowService.unfollow(username)
            await load()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func blockUser() async {
        guard !isBlocking else { return }
        isBlocking = true
        defer { isBlocking = false }
        do {
            try await SafetyService.block(profile?.username ?? username)
            dismiss()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct PublicCollectionDetailView: View {
    let username: String
    let collection: ProfileCollection
    var canReport: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var detail: ProfileCollectionDetail?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var reportTarget: ReportTarget?

    var body: some View {
        VStack(spacing: 0) {
            DetailTopBar(title: "Collection", backIdentifier: "publicCollectionBackButton", onBack: {
                dismiss()
            }) {
                if canReport {
                    TopBarMenu {
                        Button {
                            reportTarget = .collection(
                                username: username,
                                id: collection.id,
                                name: detail?.collection.name ?? collection.name
                            )
                        } label: {
                            Label("Report collection", systemImage: "flag")
                        }
                        .accessibilityIdentifier("collectionReportButton")
                    }
                    .accessibilityIdentifier("collectionMoreMenu")
                }
            }

            if isLoading && detail == nil {
                Spacer()
                ProgressView()
                Spacer()
            } else if let errorMessage {
                Spacer()
                Text(errorMessage)
                    .font(SphirFont.body(14))
                    .foregroundColor(.red)
                    .padding(.horizontal, 20)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(detail?.collection.name ?? collection.name)
                                .font(SphirFont.heading(24, weight: .bold))
                                .foregroundColor(SphirColor.textPrimary)

                            PrivacyBadge(privacy: detail?.collection.privacy ?? collection.privacy)
                        }

                        let cards = detail?.cards ?? []
                        if cards.isEmpty {
                            EmptyStateView(
                                icon: "tray",
                                title: "No cards yet",
                                message: "Nothing here yet"
                            )
                        } else {
                            LazyVStack(spacing: 10) {
                                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                                    PublicCardRow(
                                        card: card,
                                        canReport: canReport,
                                        onTap: { openCardURL(card) },
                                        onReport: { cardId in
                                            reportTarget = .card(
                                                username: username,
                                                collectionId: collection.id,
                                                id: cardId,
                                                title: card.title
                                            )
                                        }
                                    )
                                }
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: collection.id) {
            await load()
        }
        .sheet(item: $reportTarget) { target in
            ReportSheet(target: target)
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            detail = try await FollowService.collection(username: username, id: collection.id)
        } catch {
            // Superseded load (cancelled) yields nil: leave any message as is.
            if let message = LoadErrorMessage.forLoad(error) { errorMessage = message }
        }
    }

    private func openCardURL(_ card: PublicCard) {
        guard let raw = card.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        openURL(url)
    }
}

/// "•••" of a top bar: a full-size touch target that does not make the bar taller.
private struct TopBarMenu<Items: View>: View {
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(SphirColor.taupe)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More options")
        // Outside the menu: inside its label it would also shrink the touch area.
        .padding(.vertical, -12)
    }
}

private struct PublicCardRow: View {
    let card: PublicCard
    var canReport: Bool = false
    let onTap: () -> Void
    var onReport: ((Int) -> Void)? = nil

    private var hasWebURL: Bool {
        guard let raw = card.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                HStack(spacing: 12) {
                    thumbnail

                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.title)
                            .font(SphirFont.body(15, weight: .semibold))
                            .foregroundColor(SphirColor.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if let site = card.site, !site.isEmpty {
                            Text(site)
                                .font(SphirFont.body(12, weight: .medium))
                                .foregroundColor(SphirColor.taupe)
                                .lineLimit(1)
                        }

                        if let description = card.description, !description.isEmpty {
                            Text(description)
                                .font(SphirFont.body(12))
                                .foregroundColor(SphirColor.mutedText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }

                    Spacer()

                    if hasWebURL {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(SphirColor.mutedText)
                    }
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasWebURL)

            if canReport, let cardId = card.id {
                Menu {
                    Button {
                        onReport?(cardId)
                    } label: {
                        Label("Report", systemImage: "flag")
                    }
                    .accessibilityIdentifier("cardReportButton")
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(SphirColor.mutedText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More options")
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let imageString = card.image, let url = URL(string: imageString) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholderThumb
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            placeholderThumb
        }
    }

    private var placeholderThumb: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(SphirColor.cardBackgroundAlt)
            .frame(width: 48, height: 48)
            .overlay(
                Image(systemName: "link")
                    .font(.system(size: 15))
                    .foregroundColor(SphirColor.mutedText)
            )
    }
}
