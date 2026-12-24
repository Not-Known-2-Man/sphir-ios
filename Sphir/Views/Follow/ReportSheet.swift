//
//  ReportSheet.swift
//  Sphir
//
//  Modal sheet for reporting a profile, collection, or card (S3, S5).
//

import SwiftUI

struct ReportSheet: View {
    @Environment(\.dismiss) private var dismiss

    let target: ReportTarget
    /// false when there is no profile to block from: the person is already blocked, or not found.
    var offersBlock = true

    @State private var selectedReason: ReportReason?
    @State private var details = ""
    @State private var isSending = false
    @State private var didSend = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            FlowModalHeader(title: "Report") {
                dismiss()
            }

            if didSend {
                confirmationView
            } else {
                formView
            }
        }
        .background(SphirColor.background.ignoresSafeArea())
    }

    private var formView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                targetSummary

                VStack(alignment: .leading, spacing: 10) {
                    Text("Why are you reporting this?")
                        .font(SphirFont.body(13, weight: .semibold))
                        .foregroundColor(SphirColor.mutedText)

                    VStack(spacing: 8) {
                        ForEach(ReportReason.allCases) { reason in
                            reasonRow(reason)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    TextField("Details (optional)", text: $details, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(SphirFont.body(15))
                        .foregroundColor(SphirColor.textPrimary)
                        .lineLimit(3...6)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
                        .onChange(of: details) { _, newValue in
                            let limited = SafetyService.limitedDetails(newValue)
                            if limited != newValue { details = limited }
                        }
                        .accessibilityIdentifier("reportDetailsField")
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(SphirFont.body(13))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("reportErrorText")
                }

                Button(action: submit) {
                    HStack {
                        if isSending {
                            ProgressView()
                                .tint(.white)
                                .padding(.trailing, 4)
                        }
                        Text("Send report")
                            .font(SphirFont.body(16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(selectedReason == nil || isSending ? SphirColor.taupe.opacity(0.6) : SphirColor.taupe)
                    )
                }
                .buttonStyle(.plain)
                .disabled(selectedReason == nil || isSending)
                .accessibilityIdentifier("sendReportButton")
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var targetSummary: some View {
        HStack(spacing: 10) {
            Image(systemName: targetIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(SphirColor.taupe)

            Text(targetLabel)
                .font(SphirFont.body(14, weight: .semibold))
                .foregroundColor(SphirColor.textPrimary)
                .lineLimit(2)

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    private var targetIcon: String {
        switch target {
        case .profile:
            return "person"
        case .collection:
            return "rectangle.stack"
        case .card:
            return "doc.text"
        }
    }

    private var targetLabel: String {
        switch target {
        case .profile(let username):
            return "@\(username)"
        case .collection(let username, _, let name):
            return "\(name) · @\(username)"
        case .card(let username, _, _, let title):
            return "\(title) · @\(username)"
        }
    }

    private func reasonRow(_ reason: ReportReason) -> some View {
        let isSelected = selectedReason == reason
        return Button {
            selectedReason = reason
        } label: {
            HStack(spacing: 12) {
                Text(reason.title)
                    .font(SphirFont.body(15, weight: .medium))
                    .foregroundColor(SphirColor.textPrimary)
                    .multilineTextAlignment(.leading)

                Spacer()

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundColor(isSelected ? SphirColor.taupe : SphirColor.mutedText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? SphirColor.taupe : SphirColor.border, lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var confirmationView: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundColor(SphirColor.taupe)

            VStack(spacing: 8) {
                Text("Thanks for telling us")
                    .font(SphirFont.heading(20, weight: .bold))
                    .foregroundColor(SphirColor.textPrimary)
                    .multilineTextAlignment(.center)

                Text(offersBlock
                     ? "We review every report. You can also block this person from their profile."
                     : "We review every report.")
                    .font(SphirFont.body(14))
                    .foregroundColor(SphirColor.mutedText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(SphirFont.body(16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.taupe))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reportDoneButton")
        }
        .padding(20)
    }

    private func submit() {
        guard !isSending, let reason = selectedReason else { return }
        isSending = true
        errorMessage = nil

        Task {
            defer { isSending = false }
            do {
                try await SafetyService.report(target: target, reason: reason, details: details)
                didSend = true
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "Something went wrong. Please try again.")
            }
        }
    }
}

#Preview {
    ReportSheet(target: .profile(username: "alice.smith"))
}
