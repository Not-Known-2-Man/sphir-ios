//
//  PhotoAI.swift
//  Sphir
//
//  Fills a photo or screenshot card with AI, only as far as the user allowed it
//  (AIConsent): the photo, just the text read on the device, or nothing. Without an
//  answer the card keeps that text.
//

import SwiftUI

enum PhotoAI {
    /// Whether `answer` has anything to ask, so a missing answer means the AI failed.
    static func hasSomethingToSend(imageData: Data?, ocrText: String, consent: AIConsent) -> Bool {
        guard consent.allowsAI else { return false }
        return (consent.allowsPhotos && imageData != nil)
            || !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The AI's answer, or nil when there is nothing to send or no answer arrived.
    static func answer(
        imageData: Data?,
        ocrText: String,
        consent: AIConsent,
        fromImage: (Data) async throws -> ScreenshotAIResponse = { try await PhotoRecognizer.shared.answer($0) },
        fromText: (String) async throws -> ScreenshotAIResponse = { try await NetworkService.shared.cardFromText(text: $0) }
    ) async -> ScreenshotAIResponse? {
        guard consent.allowsAI else { return nil }
        if consent.allowsPhotos, let imageData, let jpeg = ImageCompression.jpegForUpload(imageData),
           let response = try? await fromImage(jpeg), response.ai {
            return response
        }
        guard !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let response = try? await fromText(ocrText), response.ai else { return nil }
        return response
    }

    /// How long the form shows it is waiting. The server gives the AI 15 seconds; a stalled
    /// connection can take minutes to fail.
    static let patience: Duration = .seconds(20)

    /// Calls `onSlow` when `work` takes longer than `patience`. The work goes on: a late
    /// answer is still returned.
    @MainActor
    static func answer(
        patience: Duration = patience,
        onSlow: @escaping @MainActor () -> Void,
        _ work: () async -> ScreenshotAIResponse?
    ) async -> ScreenshotAIResponse? {
        let timer = Task { @MainActor in
            guard (try? await Task.sleep(for: patience)) != nil, !Task.isCancelled else { return }
            onSlow()
        }
        defer { timer.cancel() }
        return await work()
    }

    /// Title and details of a photo card before any AI: the text found in the photo,
    /// if any, followed by the photo's own data (date, camera).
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
    private var last: (id: UUID, jpeg: Data, answer: Task<ScreenshotAIResponse, Error>)?

    init(send: @escaping (Data) async throws -> ScreenshotAIResponse) { self.send = send }

    /// A caller that stops waiting does not cancel the request.
    func answer(_ jpeg: Data) async throws -> ScreenshotAIResponse {
        if let last, last.jpeg == jpeg { return try await last.answer.value }
        let id = UUID()
        let answer = Task {
            var isUseful = false
            // Only clear if this exact request is still the active one (not replaced after forget()).
            defer { if !isUseful, last?.id == id { last = nil } }
            let response = try await send(jpeg)
            isUseful = response.ai
            return response
        }
        last = (id, jpeg, answer)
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

/// "Sphir AI is reading..." while waiting, then "Filled by AI", or that no answer arrived.
struct PhotoAIStatus: View {
    let isLoading: Bool
    let isFilled: Bool
    let isMissed: Bool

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
        } else if isMissed {
            Label("Sphir AI didn’t answer · check the title and text", systemImage: "exclamationmark.circle")
                .font(SphirFont.body(11, weight: .medium))
                .foregroundColor(SphirColor.mutedText)
        }
    }
}
