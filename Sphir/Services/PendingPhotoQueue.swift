//
//  PendingPhotoQueue.swift
//  Sphir
//
//  Photo cards saved before the AI answered: offline, or because the user saved
//  right away. AppStore completes them in the background.
//

import UIKit

/// What the app itself wrote on the card. A field the user changed no longer
/// matches it and is never overwritten.
struct PendingPhoto: Codable, Equatable {
    var title: String
    var content: String
    /// The photo's own data (date, place, camera), kept below the AI description.
    var details: String
    /// False when the card was saved before the on-device text was read.
    var textRead: Bool
    var attempts = 0
    /// True when the user touched the kind picker, even to choose none.
    var kindPicked: Bool?

    func isUntitled(_ card: Card) -> Bool { Self.same(card.title, title) }
    func isUndescribed(_ card: Card) -> Bool { Self.same(card.content, content) }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class PendingPhotoQueue {
    static let key = "photoAI.pending"
    static let maxAttempts = 3

    private let defaults: UserDefaults
    /// nil until the user answers the permission question.
    let photosAllowed: () -> Bool?
    let readText: (UIImage) async -> String
    let recognize: (Data) async throws -> ScreenshotAIResponse

    init(
        defaults: UserDefaults = .standard,
        photosAllowed: @escaping () -> Bool? = { UserDefaults.standard.object(forKey: PhotoAI.allowedKey) as? Bool },
        readText: @escaping (UIImage) async -> String = { await OCRService.recognizeText(in: $0) },
        recognize: @escaping (Data) async throws -> ScreenshotAIResponse = { try await PhotoRecognizer.shared.answer($0) }
    ) {
        self.defaults = defaults
        self.photosAllowed = photosAllowed
        self.readText = readText
        self.recognize = recognize
    }

    private var entries: [UUID: PendingPhoto] {
        get { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([UUID: PendingPhoto].self, from: $0) } ?? [:] }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.key)
            } else {
                defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.key)
            }
        }
    }

    var ids: [UUID] { Array(entries.keys) }

    subscript(id: UUID) -> PendingPhoto? {
        get { entries[id] }
        set { entries[id] = newValue }
    }

    func removeAll() {
        entries = [:]
        PhotoRecognizer.shared.forget()
    }

    /// Counts a try that got no usable answer and gives up after `maxAttempts`.
    func countFailure(_ id: UUID) {
        guard var entry = self[id] else { return }
        entry.attempts += 1
        self[id] = entry.attempts < Self.maxAttempts ? entry : nil
    }
}
