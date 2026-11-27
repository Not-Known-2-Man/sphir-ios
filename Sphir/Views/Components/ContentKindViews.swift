//
//  ContentKindViews.swift
//  Sphir
//
//  Views for the card's content kind (Book, Podcast, ...): the label on
//  tiles and rows, the filter chips and the picker used by the card forms.
//

import SwiftUI

/// The kind label on a tile or row; draws nothing when the card has no kind.
struct ContentKindBadge: View {
    let kind: ContentKind?

    var body: some View {
        if let kind {
            Text(kind.title)
                .font(SphirFont.body(10, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(SphirColor.cardBackgroundAlt))
                .overlay(Capsule().stroke(SphirColor.border, lineWidth: 1))
                .lineLimit(1)
                .accessibilityIdentifier("contentKindBadge")
        }
    }
}

/// "All" plus one chip per kind in `kinds`; `selection` nil is "All".
/// Draws nothing when no card has a kind.
struct ContentKindFilterBar: View {
    let kinds: [ContentKind]
    @Binding var selection: ContentKind?

    var body: some View {
        if !kinds.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(String(localized: "All"), isOn: selection == nil, id: "kindFilterAll") { selection = nil }
                    ForEach(kinds, id: \.self) { kind in
                        chip(kind.title, isOn: selection == kind, id: "kindFilter_\(kind.rawValue)") { selection = kind }
                    }
                }
            }
        }
    }

    private func chip(_ title: String, isOn: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(SphirFont.body(13, weight: .semibold))
                .foregroundColor(isOn ? .white : SphirColor.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(isOn ? SphirColor.taupe : SphirColor.cardBackground))
                .overlay(Capsule().stroke(SphirColor.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// Kind picker with a "None" option, shared by the create and edit forms.
struct ContentKindPicker: View {
    @Binding var kind: ContentKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Content kind")
                .font(SphirFont.body(13, weight: .semibold))
                .foregroundColor(SphirColor.mutedText)

            Menu {
                Picker("Content kind", selection: $kind) {
                    Text("None").tag(ContentKind?.none)
                    ForEach(ContentKind.allCases, id: \.self) { option in
                        Text(option.title).tag(ContentKind?.some(option))
                    }
                }
            } label: {
                HStack {
                    Text(kind?.title ?? String(localized: "None"))
                        .font(SphirFont.body(15))
                        .foregroundColor(kind == nil ? SphirColor.mutedText : SphirColor.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12))
                        .foregroundColor(SphirColor.mutedText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
            }
            .accessibilityIdentifier("contentKindPicker")
        }
    }
}
