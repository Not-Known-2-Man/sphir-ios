//
//  RelatedSectionView.swift
//  Sphir
//
//  Displays related cards/collections on CardDetailView and CollectionDetailView,
//  plus the searchable "Link related…" picker sheet (S3, S4, S5).
//

import SwiftUI

struct RelatedSectionView: View {
    @ObservedObject var coordinator: RelatedCoordinator
    let kind: RelatedKind
    let ownerServerID: String
    let title: LocalizedStringKey
    let emptyMessage: LocalizedStringKey
    var showsLinkButton: Bool = false
    var onLinkTap: (() -> Void)? = nil

    @EnvironmentObject private var appStore: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(SphirFont.body(13, weight: .semibold))
                    .foregroundColor(SphirColor.mutedText)

                Spacer()

                if showsLinkButton {
                    Button {
                        onLinkTap?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "link.badge.plus")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Link related…")
                                .font(SphirFont.body(13, weight: .semibold))
                        }
                        .foregroundColor(SphirColor.taupe)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("linkRelatedButton")
                }
            }

            if coordinator.isLoading && coordinator.items.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else if coordinator.items.isEmpty {
                (coordinator.loadError.map { Text($0) } ?? Text(emptyMessage))
                    .font(SphirFont.body(14))
                    .foregroundColor(SphirColor.mutedText.opacity(0.8))
            } else {
                VStack(spacing: 8) {
                    ForEach(coordinator.items) { item in
                        relatedRow(item)
                    }
                }
            }
        }
        .accessibilityIdentifier("relatedSection")
        .task(id: ownerServerID) {
            await coordinator.load(kind: kind, serverID: ownerServerID)
        }
        .alert(
            "Couldn't update related items",
            isPresented: Binding(
                get: { coordinator.errorMessage != nil },
                set: { if !$0 { coordinator.dismissError() } }
            )
        ) {
            Button("OK", role: .cancel) {
                coordinator.dismissError()
            }
        } message: {
            Text(coordinator.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func relatedRow(_ item: RelatedItem) -> some View {
        HStack(spacing: 10) {
            navigableRowContent(item)

            Button {
                Task {
                    await coordinator.remove(from: kind, ownerServerID: ownerServerID, item: item)
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundColor(SphirColor.mutedText)
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isMutating)
            .accessibilityLabel(Text("Remove related link"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    @ViewBuilder
    private func navigableRowContent(_ item: RelatedItem) -> some View {
        switch item.kind {
        case .card:
            if let localCard = appStore.cards.first(where: { $0.serverID == item.serverID }) {
                NavigationLink(value: localCard) {
                    rowLabel(item, isNavigable: true)
                }
                .buttonStyle(.plain)
            } else {
                rowLabel(item, isNavigable: false)
            }
        case .collection:
            if let localCollection = appStore.collections.first(where: { $0.serverID == item.serverID }) {
                NavigationLink(value: localCollection) {
                    rowLabel(item, isNavigable: true)
                }
                .buttonStyle(.plain)
            } else {
                rowLabel(item, isNavigable: false)
            }
        }
    }

    private func rowLabel(_ item: RelatedItem, isNavigable: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: iconName(for: item))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(SphirColor.taupe)
                .frame(width: 20)

            Text(item.title)
                .font(SphirFont.body(14, weight: .medium))
                .foregroundColor(SphirColor.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 0)

            if isNavigable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(SphirColor.mutedText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func iconName(for item: RelatedItem) -> String {
        switch item.kind {
        case .collection:
            return "rectangle.stack"
        case .card:
            return CardType(rawValue: item.cardType ?? "")?.iconName ?? "doc.text"
        }
    }
}

struct LinkRelatedSheet: View {
    let card: Card
    let cardServerID: String
    @ObservedObject var coordinator: RelatedCoordinator

    @EnvironmentObject private var appStore: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var candidates: RelatedPickerCandidates {
        RelatedPickerFilter.candidates(
            for: card,
            allCards: appStore.cards,
            allCollections: appStore.collections,
            linked: coordinator.items,
            query: searchText
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if candidates.cards.isEmpty && candidates.collections.isEmpty {
                    Text("No matching items")
                        .font(SphirFont.body(14))
                        .foregroundColor(SphirColor.mutedText)
                } else {
                    if !candidates.cards.isEmpty {
                        Section(header: Text("Cards")) {
                            ForEach(candidates.cards) { candidate in
                                if let targetID = candidate.serverID, !targetID.isEmpty {
                                    Button {
                                        Task {
                                            let ok = await coordinator.add(
                                                cardID: cardServerID,
                                                targetKind: .card,
                                                targetID: targetID
                                            )
                                            if ok { dismiss() }
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: candidate.cardType.iconName)
                                                .foregroundColor(SphirColor.taupe)
                                            Text(candidate.title)
                                                .font(SphirFont.body(15))
                                                .foregroundColor(SphirColor.textPrimary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .disabled(coordinator.isMutating)
                                }
                            }
                        }
                    }

                    if !candidates.collections.isEmpty {
                        Section(header: Text("Collections")) {
                            ForEach(candidates.collections) { collection in
                                if let targetID = collection.serverID, !targetID.isEmpty {
                                    Button {
                                        Task {
                                            let ok = await coordinator.add(
                                                cardID: cardServerID,
                                                targetKind: .collection,
                                                targetID: targetID
                                            )
                                            if ok { dismiss() }
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "rectangle.stack")
                                                .foregroundColor(SphirColor.taupe)
                                            Text(collection.name)
                                                .font(SphirFont.body(15))
                                                .foregroundColor(SphirColor.textPrimary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .disabled(coordinator.isMutating)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(Text("Link related…"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: Text("Search cards and collections"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
    }
}
