//
//  DashboardView.swift
//  Sphir
//
//  Home dashboard: My clips, Cards, Collections.
//

import SwiftUI

struct DashboardView: View {

    /// Which top-level tab is active, in display order (Alissa): My clips,
    /// Cards, Collections. Spaces (formerly Groups) lives in the bottom bar.
    enum DashboardTab: String, CaseIterable {
        case clips = "My clips"
        case cards = "Cards"
        case collections = "Collections"
    }

    /// The Cards tab: every saved card (never a clip), newest first.
    static func cardsNewestFirst(_ cards: [Card]) -> [Card] {
        cards.filter { !$0.isClip }.sorted { $0.createdAt > $1.createdAt }
    }

    /// The dashboard opens on My clips.
    static let initialTab: DashboardTab = .clips

    @EnvironmentObject private var appStore: AppStore
    @EnvironmentObject private var router: NavigationRouter
    @EnvironmentObject private var session: AuthSession
    @State private var selectedTab: DashboardTab = DashboardView.initialTab
    @State private var searchText: String = ""
    @State private var kindFilter: ContentKind?
    @State private var showCollectionFlow = false
    @State private var showSettings = false
    @State private var showNotifications = false
    @State private var showOnboarding = false
    @State private var didCheckOnboarding = false
    @StateObject private var cardFlow = CardFlowCoordinator()

    private let gridColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        NavigationStack(path: $router.path) {
            VStack(spacing: 0) {
                header

                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        greeting
                        searchBar
                        tabSelector

                        ZStack {
                            switch selectedTab {
                            case .collections:
                                collectionsContent
                                    .transition(.move(edge: .leading).combined(with: .opacity))
                            case .cards:
                                cardsContent
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            case .clips:
                                MyClipsView()
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await appStore.syncFromAPI()
                }
            }
            .background(SphirColor.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Collection.self) { collection in
                CollectionDetailView(collection: collection)
            }
            .navigationDestination(for: Card.self) { card in
                CardDetailView(card: card)
            }
            // Test hook: simulate an incoming deep link at launch.
            .onAppear {
                if let deeplink = ProcessInfo.processInfo.environment["DEEPLINK"],
                   let url = URL(string: deeplink) {
                    router.handle(url, store: appStore)
                }
            }
        }
        // The one-screen "+Card" flow. When it closes, pull the new card (saved
        // online by the clip flow) and open it if "View card" was tapped.
        .sheet(isPresented: $cardFlow.showAdd, onDismiss: cardFlowDidClose) {
            AddCardView()
                .environmentObject(cardFlow)
                .environmentObject(appStore)
        }
        // "+Collection" flow.
        .sheet(isPresented: $showCollectionFlow) {
            CreateCollectionView()
                .environmentObject(appStore)
        }
        // Settings.
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(session)
                .environmentObject(appStore)
        }
        // Notifications.
        .sheet(isPresented: $showNotifications) {
            NotificationsView()
                .environmentObject(session)
        }
        // First-launch onboarding (shown once, after login).
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView {
                session.completeOnboarding()
                showOnboarding = false
            }
        }
        .onAppear {
            guard !didCheckOnboarding else { return }
            didCheckOnboarding = true
            showOnboarding = !session.hasSeenOnboarding
        }
        // Pull collections + cards from the API on login (no-op offline/mock).
        .task {
            await appStore.syncFromAPI()
        }
        // User-friendly error surface (e.g. storage failures).
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { appStore.errorMessage != nil },
                set: { if !$0 { appStore.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { appStore.errorMessage = nil }
        } message: {
            Text(appStore.errorMessage ?? "")
        }
    }

    // MARK: - Sticky Header

    private var header: some View {
        HStack(spacing: 12) {
            Image("SphirLogo")
                .resizable()
                .scaledToFit()
                .frame(height: 20)
                .layoutPriority(-1)
                .accessibilityLabel("Sphir")
                .accessibilityAddTraits(.isHeader)

            Spacer()

            addCardButton
            addCollectionButton

            Button {
                showNotifications = true
            } label: {
                Image(systemName: "bell")
                    .font(.system(size: 18))
                    .foregroundColor(SphirColor.textPrimary)
            }
            .accessibilityIdentifier("notificationsButton")
            .accessibilityLabel("Notifications")

            Button {
                showSettings = true
            } label: {
                Circle()
                    .fill(SphirColor.lightTaupe)
                    .frame(width: 32, height: 32)
                    .overlay(
                        Text(session.initial)
                            .font(SphirFont.body(14, weight: .semibold))
                            .foregroundColor(.white)
                    )
            }
            .accessibilityIdentifier("settingsButton")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(
            SphirColor.background
                .overlay(
                    Rectangle()
                        .fill(SphirColor.border)
                        .frame(height: 1),
                    alignment: .bottom
                )
        )
    }

    /// Runs when the +Card sheet is gone.
    private func cardFlowDidClose() {
        if let id = cardFlow.pendingCardLink, let url = Card.deepLinkURL(serverID: id) {
            cardFlow.pendingCardLink = nil
            router.handle(url, store: appStore)   // syncs first when the card is not local yet
        } else if let id = cardFlow.pendingCollectionLink, let url = Self.collectionURL(for: id) {
            cardFlow.pendingCollectionLink = nil
            router.handle(url, store: appStore)   // syncs first when the collection is not local yet
            // A local collection opens at once; sync so the card just clipped shows up in it.
            Task { await appStore.syncFromAPI() }
        } else {
            Task { await appStore.syncFromAPI() }
        }
    }

    /// sphir://collection/<id> for an API id (digits) or a local UUID.
    private static func collectionURL(for id: String) -> URL? {
        URL(string: "sphir://collection/\(id)")
    }

    private var addCardButton: some View {
        Button {
            print("Card tapped")
            cardFlow.start()
        } label: {
            Text("+ Card")
                .font(SphirFont.body(13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(SphirColor.taupe))
        }
        .accessibilityIdentifier("addCardButton")
    }

    private var addCollectionButton: some View {
        Button {
            print("Collection tapped")
            showCollectionFlow = true
        } label: {
            Text("+ Collection")
                .font(SphirFont.body(13, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(SphirColor.taupe)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule()
                        .fill(SphirColor.cardBackground)
                        .overlay(Capsule().stroke(SphirColor.taupe, lineWidth: 1))
                )
        }
        .accessibilityIdentifier("addCollectionButton")
    }

    // MARK: - Greeting

    private var greeting: some View {
        Text("Good morning, \(session.displayName)")
            .font(SphirFont.heading(20, weight: .bold))
            .foregroundColor(SphirColor.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(SphirColor.mutedText)
            TextField("Search Sphirs and cards...", text: $searchText)
                .font(SphirFont.body(15))
                .foregroundColor(SphirColor.textPrimary)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("searchField")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(SphirColor.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(SphirColor.border, lineWidth: 1)
        )
    }

    // MARK: - Tabs

    private var tabSelector: some View {
        HStack(spacing: 4) {
            ForEach(DashboardTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(LocalizedStringKey(tab.rawValue))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .font(SphirFont.body(14, weight: .semibold))
                        .foregroundColor(selectedTab == tab ? SphirColor.textPrimary : SphirColor.mutedText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            Capsule()
                                .fill(selectedTab == tab ? SphirColor.cardBackground : Color.clear)
                        )
                }
                .accessibilityIdentifier("dashboardTab_\(tab)")
            }
        }
        .padding(4)
        .background(
            Capsule().fill(SphirColor.cardBackgroundAlt)
        )
        .overlay(
            Capsule().stroke(SphirColor.border, lineWidth: 1)
        )
    }

    // MARK: - Collections + Search

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var filteredCollections: [Collection] {
        guard isSearching else { return appStore.collections }
        return appStore.collections.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
                || $0.description.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    /// Cards matching the search text, before the kind filter.
    private var textMatchedCards: [Card] {
        guard isSearching else { return [] }
        return appStore.cards
            .filter {
                $0.title.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.content.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.description.localizedCaseInsensitiveContains(trimmedQuery)
                    || $0.tags.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var kindsPresent: [ContentKind] { ContentKindFilter.kinds(in: textMatchedCards) }

    /// The kind filter combined with the search text; a kind none of the
    /// matches has falls back to All.
    private var matchingCards: [Card] {
        ContentKindFilter.apply(textMatchedCards, kind: kindFilter.flatMap { kindsPresent.contains($0) ? $0 : nil })
    }

    private var collectionsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if isSearching {
                searchResults
            } else if !filteredCollections.isEmpty {
                collectionsGrid
            } else {
                EmptyStateView(
                    icon: "square.stack.3d.up",
                    title: "No collections yet",
                    message: "Tap \"+Collection\" to create your first one."
                )
            }
        }
    }

    /// Cards first (what people usually look for), then matching Sphirs.
    /// The empty state only shows when nothing matches at all.
    @ViewBuilder
    private var searchResults: some View {
        if matchingCards.isEmpty && filteredCollections.isEmpty {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "No results",
                message: "No Sphirs or cards match \"\(trimmedQuery)\"."
            )
        } else {
            if !matchingCards.isEmpty {
                matchingCardsSection
            }
            if !filteredCollections.isEmpty {
                Text("Sphirs")
                    .font(SphirFont.body(14, weight: .semibold))
                    .foregroundColor(SphirColor.mutedText)
                collectionsGrid
            }
        }
    }

    private var collectionsGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 16) {
            ForEach(filteredCollections) { collection in
                NavigationLink(value: collection) {
                    CollectionCardView(
                        collection: collection,
                        covers: CollectionCover.sources(for: appStore.cards(in: collection.id))
                    )
                }
                .buttonStyle(.plain)
                .collectionActions(collection)
            }
        }
    }

    // MARK: - Cards tab

    /// Saved cards, narrowed by the search text when there is one.
    private var cardsTabCards: [Card] {
        Self.cardsNewestFirst(isSearching ? textMatchedCards : appStore.cards)
    }

    private var cardsTabKinds: [ContentKind] { ContentKindFilter.kinds(in: cardsTabCards) }

    @ViewBuilder
    private var cardsContent: some View {
        let cards = cardsTabCards
        if cards.isEmpty {
            EmptyStateView(
                icon: isSearching ? "magnifyingglass" : "rectangle.stack",
                title: isSearching ? "No results" : "No cards yet",
                message: isSearching
                    ? "No Sphirs or cards match \"\(trimmedQuery)\"."
                    : "Save a clip to a collection and it shows up here."
            )
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ContentKindFilterBar(kinds: cardsTabKinds, selection: $kindFilter)
                ForEach(ContentKindFilter.apply(cards, kind: kindFilter.flatMap { cardsTabKinds.contains($0) ? $0 : nil })) { card in
                    NavigationLink(value: card) {
                        CardRowView(card: card)
                    }
                    .buttonStyle(.plain)
                    .cardActions(card, menuAlignment: .trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var matchingCardsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cards")
                .font(SphirFont.body(14, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)

            ContentKindFilterBar(kinds: kindsPresent, selection: $kindFilter)

            ForEach(matchingCards) { card in
                NavigationLink(value: card) {
                    CardRowView(card: card)
                }
                .buttonStyle(.plain)
                .cardActions(card, menuAlignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    DashboardView()
        .environmentObject(AppStore())
        .environmentObject(NavigationRouter())
        .environmentObject(AuthSession())
}
