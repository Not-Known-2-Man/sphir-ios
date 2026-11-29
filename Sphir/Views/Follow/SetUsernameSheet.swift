//
//  SetUsernameSheet.swift
//  Sphir
//
//  Modal sheet for setting or changing the current user's @username (S1).
//

import SwiftUI

struct SetUsernameSheet: View {
    @EnvironmentObject private var session: AuthSession
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    private var hasExistingUsername: Bool {
        session.username != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            FlowModalHeader(title: hasExistingUsername ? "Change username" : "Set username") {
                dismiss()
            }

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Username")
                        .font(SphirFont.body(13, weight: .semibold))
                        .foregroundColor(SphirColor.mutedText)

                    HStack(spacing: 6) {
                        Text("@")
                            .font(SphirFont.body(16, weight: .semibold))
                            .foregroundColor(SphirColor.mutedText)

                        TextField("@username", text: $input)
                            .textFieldStyle(.plain)
                            .font(SphirFont.body(16))
                            .foregroundColor(SphirColor.textPrimary)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($isFocused)
                            .onSubmit { save() }
                            .accessibilityIdentifier("usernameField")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))

                    Text("3–30 characters: letters, numbers, _ and .")
                        .font(SphirFont.body(12))
                        .foregroundColor(SphirColor.mutedText)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(SphirFont.body(13))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("usernameErrorText")
                }

                Spacer()

                Button(action: save) {
                    HStack {
                        if isSaving {
                            ProgressView()
                                .tint(.white)
                                .padding(.trailing, 4)
                        }
                        Text("Save")
                            .font(SphirFont.body(16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(isSaving ? SphirColor.taupe.opacity(0.6) : SphirColor.taupe)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isSaving)
                .accessibilityIdentifier("saveUsernameButton")
            }
            .padding(20)
        }
        .background(SphirColor.background.ignoresSafeArea())
        .onAppear {
            input = session.username ?? ""
            isFocused = true
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard let normalized = UsernameRule.normalize(input) else {
            errorMessage = String(localized: "Enter a valid username (3–30 characters: a–z, 0–9, _, .).")
            return
        }

        isSaving = true
        errorMessage = nil

        Task {
            defer { isSaving = false }
            do {
                let saved = try await FollowService.setUsername(normalized)
                session.updateUsername(saved)
                dismiss()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "Something went wrong. Please try again.")
            }
        }
    }
}

#Preview {
    SetUsernameSheet()
        .environmentObject(AuthSession())
}
