//
//  AddToCollectionsView.swift
//  Sphir
//
//  Multi-select of the user's collections for a saved card: checking adds the
//  card to a collection, unchecking takes it out. Works without internet.
//

import SwiftUI

struct AddToCollectionsView: View {
    let card: Card

    @EnvironmentObject private var appStore: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var selected: Set<UUID> = []

    private var current: Set<UUID> {
        Set(appStore.collections.filter { card.isIn(collectionID: $0.id, serverID: $0.serverID) }.map(\.id))
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowModalHeader(title: "Change collections") { dismiss() }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(appStore.collections) { collection in
                        Button {
                            selected.formSymmetricDifference([collection.id])
                        } label: {
                            HStack {
                                Text(collection.name)
                                    .font(SphirFont.body(15))
                                    .foregroundColor(SphirColor.textPrimary)
                                Spacer()
                                Image(systemName: selected.contains(collection.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(SphirColor.taupe)
                            }
                            .padding(.vertical, 14).padding(.horizontal, 16)
                            .contentShape(Rectangle())   // the empty middle of the row too
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("collectionChoice_\(collection.name)")
                        Divider()
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }

            Button(action: save) {
                Text("SAVE")
                .font(SphirFont.body(16, weight: .bold)).tracking(0.8)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Capsule().fill(SphirColor.taupe))
            }
            .buttonStyle(.plain)
            .disabled(selected.isEmpty || selected == current)
            .opacity(selected.isEmpty || selected == current ? 0.5 : 1)
            .accessibilityIdentifier("saveCollectionsButton")
            .padding(20)
        }
        .background(SphirColor.background.ignoresSafeArea())
        .onAppear { selected = current }
    }

    private func save() {
        appStore.setCardCollections(cardID: card.id, collectionIDs: FolderSelection.ordered(
            selected, primary: card.collectionID, order: appStore.collections.map(\.id)))
        dismiss()
    }
}
