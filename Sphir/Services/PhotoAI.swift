//
//  PhotoAI.swift
//  Sphir
//
//  Fills a photo or screenshot card with AI. With the user's permission Claude looks
//  at the photo; without it only the text read on the device is sent. Offline, the
//  card keeps that text.
//

import SwiftUI

enum PhotoAI {
    /// UserDefaults Bool: missing until the user answers, cleared when the session ends
    /// so another account on the same iPhone is asked again.
    nonisolated static let allowedKey = "photoAI.allowed"

    /// The AI's answer, or nil when there is nothing to send or no answer arrived.
    static func answer(
        imageData: Data?,
        ocrText: String,
        photosAllowed: Bool,
        fromImage: (Data) async throws -> ScreenshotAIResponse = { try await PhotoRecognizer.shared.answer($0) },
        fromText: (String) async throws -> ScreenshotAIResponse = { try await NetworkService.shared.cardFromText(text: $0) }
    ) async -> ScreenshotAIResponse? {
        if photosAllowed, let imageData, let jpeg = ImageCompression.jpegForUpload(imageData),
           let response = try? await fromImage(jpeg), response.ai {
            return response
        }
        guard !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let response = try? await fromText(ocrText), response.ai else { return nil }
        return response
    }

    /// Title and details of a photo card before any AI: the text found in the photo,
    /// if any, followed by the photo's own data (date, place, camera).
    static func photoDraft(ocrText: String, defaultTitle: String, metadata: String) -> (title: String, content: String) {
        let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstLine = text.split(whereSeparator: \.isNewline).first else { return (defaultTitle, metadata) }
        return (String(firstLine.prefix(80)), joined(text, metadata))
    }

    /// Paragraphs separated by an empty line, skipping empty ones.
    static func joined(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

/// Sends each photo to the AI once. The form and the card saved from it both ask: when
/// the user saves before the answer arrives, the card gets the answer the form asked for.
@MainActor
final class PhotoRecognizer {
    static let shared = PhotoRecognizer { try await NetworkService.shared.cardFromImage($0) }

    private let send: (Data) async throws -> ScreenshotAIResponse
    /// The last photo, while its answer is on its way or useful.
    private var last: (jpeg: Data, answer: Task<ScreenshotAIResponse, Error>)?

    init(send: @escaping (Data) async throws -> ScreenshotAIResponse) { self.send = send }

    /// A caller that stops waiting does not cancel the request.
    func answer(_ jpeg: Data) async throws -> ScreenshotAIResponse {
        if let last, last.jpeg == jpeg { return try await last.answer.value }
        let answer = Task {
            var isUseful = false
            defer { if !isUseful, last?.jpeg == jpeg { last = nil } }
            let response = try await send(jpeg)
            isUseful = response.ai
            return response
        }
        last = (jpeg, answer)
        return try await answer.value
    }

    /// Another account must not get this one's answer.
    func forget() { last = nil }
}

// Lives here, not in NetworkService.swift: that file is also compiled into SphirShare.
extension NetworkService {
    /// POST /api/v1/ai/card-from-image {data}
    func cardFromImage(_ jpeg: Data) async throws -> ScreenshotAIResponse {
        try await request(
            "/api/v1/ai/card-from-image",
            method: .post,
            body: CardFromImageRequest(data: "data:image/jpeg;base64,\(jpeg.base64EncodedString())")
        )
    }
}

private struct CardFromImageRequest: Encodable {
    let data: String
}

/// Asks once, inside the form, before any photo is sent to the AI.
struct PhotoAIConsentCard: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Let AI recognize your photos?", systemImage: "sparkles")
                .font(SphirFont.body(15, weight: .semibold))
                .foregroundColor(SphirColor.textPrimary)
            Text("Sphir sends the photo to Claude, an AI made by Anthropic, to fill in the card. If you choose text only, just the text found in the photo is sent. The names of your collections are sent too, to suggest one. You can change this in Settings.")
                .font(SphirFont.body(13))
                .foregroundColor(SphirColor.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                button("Text only", filled: false) { onAnswer(false) }
                    .accessibilityIdentifier("photoAITextOnly")
                button("Allow photos", filled: true) { onAnswer(true) }
                    .accessibilityIdentifier("photoAIAllow")
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(SphirColor.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SphirColor.border, lineWidth: 1))
    }

    private func button(_ title: LocalizedStringKey, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(SphirFont.body(14, weight: .semibold))
                .foregroundColor(filled ? .white : SphirColor.taupe)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 20).fill(filled ? SphirColor.taupe : SphirColor.cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(SphirColor.taupe, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// "Sphir AI is reading..." while waiting, then "Filled by AI".
struct PhotoAIStatus: View {
    let isLoading: Bool
    let isFilled: Bool

    var body: some View {
        if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(SphirColor.taupe)
                Text("Sphir AI is reading...")
                    .font(SphirFont.body(12, weight: .medium))
                    .foregroundColor(SphirColor.mutedText)
            }
        } else if isFilled {
            Label("Filled by AI · edit anything", systemImage: "sparkles")
                .font(SphirFont.body(11, weight: .medium))
                .foregroundColor(SphirColor.mutedText)
        }
    }
}
