//
//  ShareFlowModifier.swift
//  Sphir
//
//  Presents the iOS share sheet, the S2 "Make public and share" confirmation
//  dialog, and any share error alert driven by ShareCoordinator.
//

import Combine
import SwiftUI
import UIKit

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct ShareFlowModifier: ViewModifier {
    @ObservedObject var coordinator: ShareCoordinator

    func body(content: Content) -> some View {
        content
            .sheet(item: $coordinator.shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .alert(
                coordinator.privatePrompt?.titleKey ?? "",
                isPresented: Binding(
                    get: { coordinator.privatePrompt != nil },
                    set: { if !$0 { coordinator.cancelMakePublic() } }
                )
            ) {
                Button("Make public and share") {
                    Task { await coordinator.confirmMakePublic() }
                }
                Button("Cancel", role: .cancel) {
                    coordinator.cancelMakePublic()
                }
            } message: {
                if let prompt = coordinator.privatePrompt {
                    Text(prompt.messageKey)
                }
            }
            .alert(
                "Couldn't share",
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
}

extension View {
    /// Attaches the /api/v1/share sheet, S2 confirmation dialog, and error alert.
    func shareFlow(_ coordinator: ShareCoordinator) -> some View {
        modifier(ShareFlowModifier(coordinator: coordinator))
    }
}
