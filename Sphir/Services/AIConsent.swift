//
//  AIConsent.swift
//  Sphir + SphirShare
//
//  One shared consent for all AI uses (links, photos, screenshots), stored in
//  the App Group so the app and SphirShare share the user's choice.
//

import SwiftUI

enum AIConsent: String, Sendable {
    case off, textOnly, all

    /// Missing until the user answers; cleared on sign-out and account switch.
    nonisolated static let key = "ai.consent"

    nonisolated static var store: UserDefaults {
        UserDefaults(suiteName: SharedInbox.appGroupID) ?? .standard
    }

    nonisolated static func current(in defaults: UserDefaults = store) -> AIConsent? {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:))
    }

    var allowsAI: Bool { self != .off }
    var allowsPhotos: Bool { self == .all }
}

/// Asks once before any link, photo, or screenshot is sent to the AI.
struct AIConsentCard: View {
    let onAnswer: (AIConsent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Let AI fill in your cards?", systemImage: "sparkles")
                .font(ShareFont.body(15, weight: .semibold))
                .foregroundColor(ShareColor.textPrimary)
            Text("Sphir can send the links you save and their page text, your photos and the text in them to Claude, an AI made by Anthropic, to suggest a title, a description and a collection. The names of your collections are sent too. Your name and email are not. You can change this in Settings.")
                .font(ShareFont.body(13))
                .foregroundColor(ShareColor.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                button("No AI", filled: false) { onAnswer(.off) }
                    .accessibilityIdentifier("aiConsentDecline")
                button("Allow", filled: true) { onAnswer(.all) }
                    .accessibilityIdentifier("aiConsentAllow")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(ShareColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ShareColor.border, lineWidth: 1))
    }

    private func button(_ title: LocalizedStringKey, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(ShareFont.body(14, weight: .semibold))
                .foregroundColor(filled ? .white : ShareColor.taupe)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 20).fill(filled ? ShareColor.taupe : ShareColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(ShareColor.taupe, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
