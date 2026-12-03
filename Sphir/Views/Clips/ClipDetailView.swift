//
//  ClipDetailView.swift
//  Sphir
//
//  The expanded clip (odd/tasks/clips.md S5, S6): "Save to collection(s)"
//  turns it into a regular card, "Back" leaves it in My clips, "Delete clip"
//  deletes it now.
//

import SwiftUI

struct ClipDetailView: View {
    let clip: Card

    @EnvironmentObject private var appStore: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var choosingCollections = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ClipImage(url: clip.imageURL, type: clip.cardType)
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 14))

                    Text(clip.title)
                        .font(SphirFont.heading(22, weight: .bold))
                        .foregroundColor(SphirColor.textPrimary)

                    if let expires = clip.clipExpiresAt {
                        ClipSunsetLabel(expiresAt: expires)
                        if ClipLifetime.warningLevel(expiresAt: expires) == .urgent {
                            Text("Save it to a collection to keep it.")
                                .font(SphirFont.body(13, weight: .semibold))
                                .foregroundColor(.red)
                        }
                    }
                    if !clip.description.isEmpty {
                        Text(clip.description)
                            .font(SphirFont.body(15))
                            .foregroundColor(SphirColor.textPrimary)
                    }
                    if let link = URL(string: clip.content), link.scheme?.hasPrefix("http") == true {
                        Link(clip.content, destination: link)
                            .font(SphirFont.body(13))
                            .lineLimit(1)
                    }
                }
                .padding(20)
            }

            VStack(spacing: 10) {
                actionButton("Save to collection(s)", filled: true, id: "clipSaveToCollectionsButton") {
                    choosingCollections = true
                }
                actionButton("Back", filled: false, id: "clipBackButton") { dismiss() }
                Button(role: .destructive) {
                    let clip = clip
                    dismiss()
                    Task { await appStore.deleteClip(clip) }
                } label: {
                    Text("Delete clip")
                        .font(SphirFont.body(15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("clipDeleteButton")
            }
            .padding(20)
        }
        .background(SphirColor.background.ignoresSafeArea())
        .sheet(isPresented: $choosingCollections) {
            ClipCollectionsPicker(clip: clip) { dismiss() }
                .environmentObject(appStore)
        }
    }

    private func actionButton(_ title: LocalizedStringKey, filled: Bool, id: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(SphirFont.body(16, weight: .bold))
                .foregroundColor(filled ? .white : SphirColor.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(filled ? SphirColor.taupe : SphirColor.cardBackground))
                .overlay(Capsule().stroke(SphirColor.border, lineWidth: filled ? 0 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

/// Multi-select of the user's collections (Unfiled Cards included). Saving
/// files the clip in them; it then leaves My clips as a regular card.
private struct ClipCollectionsPicker: View {
    let clip: Card
    let onSaved: () -> Void

    @EnvironmentObject private var appStore: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var saving = false
    @State private var failed = false

    /// Collections that exist on the API (only those can hold the card).
    private var choices: [Collection] { appStore.collections.filter { !($0.serverID ?? "").isEmpty } }

    var body: some View {
        VStack(spacing: 0) {
            FlowModalHeader(title: "Save to collection(s)") { dismiss() }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(choices) { collection in
                        let sid = collection.serverID ?? ""
                        Button {
                            if selected.contains(sid) { selected.remove(sid) } else { selected.insert(sid) }
                        } label: {
                            HStack {
                                Text(collection.name)
                                    .font(SphirFont.body(15))
                                    .foregroundColor(SphirColor.textPrimary)
                                Spacer()
                                Image(systemName: selected.contains(sid) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(SphirColor.taupe)
                            }
                            .padding(.vertical, 14).padding(.horizontal, 16)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("clipCollectionChoice_\(collection.name)")
                        Divider()
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }

            if failed {
                Text("Couldn't save the clip. Try again.")
                    .font(SphirFont.body(13)).foregroundColor(.red).padding(.top, 8)
            }

            Button {
                Task { await save() }
            } label: {
                Group {
                    if saving { ProgressView().tint(.white) } else { Text("Save") }
                }
                .font(SphirFont.body(16, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Capsule().fill(SphirColor.taupe))
            }
            .buttonStyle(.plain)
            .disabled(saving || selected.isEmpty)
            .opacity(saving || selected.isEmpty ? 0.5 : 1)
            .accessibilityIdentifier("clipSaveCollectionsButton")
            .padding(20)
        }
        .background(SphirColor.background.ignoresSafeArea())
    }

    private func save() async {
        saving = true
        failed = false
        let order = choices.compactMap(\.serverID)
        let ids = FolderSelection.compose(primary: order.first { selected.contains($0) } ?? "",
                                          extras: selected, order: order)
        if await appStore.promoteClip(clip, folderServerIDs: ids) {
            onSaved()   // closes the clip, and this picker with it
        } else {
            failed = true
        }
        saving = false
    }
}
