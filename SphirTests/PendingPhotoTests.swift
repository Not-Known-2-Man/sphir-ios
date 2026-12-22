//
//  PendingPhotoTests.swift
//  SphirTests
//
//  A photo saved before the AI answered (offline, or a quick Save) is completed
//  later without asking the user for anything (odd/tasks/photo-ai.md S7).
//

import CoreData
import Foundation
import Testing
import UIKit
@testable import Sphir

@MainActor
@Suite(.serialized)
struct PendingPhotoTests {
    private final class Fake {
        var online = false
        var allowed: Bool? = true
        var text = ""
        var answer = ScreenshotAIResponse(ai: true, title: "Handheld console", description: "A white console.",
                                          suggestedCollectionID: "9", contentKind: .tool)
        var asked = 0
        var updateFails = false
        var updates: [(serverID: String, title: String, content: String)] = []
        var duringAnswer: (() -> Void)?

        func connected() throws {
            if !online { throw NetworkError.transport(URLError(.notConnectedToInternet)) }
        }
    }

    private let fake = Fake()
    private let store: AppStore
    private let defaults: UserDefaults
    private let photo: Data

    init() throws {
        let fake = fake
        let name = "PendingPhotoTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        store = AppStore(
            context: PersistenceController(inMemory: true).container.viewContext,
            seedIfEmpty: false,
            createCard: { card, _ in
                try fake.connected()
                var remote = card
                remote.serverID = "C1"
                return remote
            },
            hasCredentials: { true },
            fetchCards: { throw URLError(.notConnectedToInternet) },
            updateCardAPI: { serverID, card in
                try fake.connected()
                if fake.updateFails { throw NetworkError.server(status: 500, body: nil) }
                fake.updates.append((serverID, card.title, card.content))
            },
            uploadImage: { _ in try fake.connected(); return "https://img.test/p.jpg" },
            pendingPhotos: PendingPhotoQueue(
                defaults: defaults,
                photosAllowed: { fake.allowed },
                readText: { _ in fake.text },
                recognize: { _ in
                    try fake.connected()
                    fake.asked += 1
                    fake.duringAnswer?()
                    return fake.answer
                }
            )
        )
        photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func saved(_ id: UUID) -> Card? { store.cards.first { $0.id == id } }

    private func save(title: String = "Photo", content: String = "Camera: iPhone", textRead: Bool = true) -> UUID {
        store.addPhotoCard(
            title: title, content: content, imageData: photo,
            pending: PendingPhoto(title: "Photo", content: "Camera: iPhone", details: "Camera: iPhone", textRead: textRead)
        ).id
    }

    /// Saves without internet, then gets it back and syncs.
    private func saveOfflineThenSync(title: String = "Photo", content: String = "Camera: iPhone") async -> UUID {
        let id = save(title: title, content: content)
        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        fake.online = true
        await store.syncCards()
        return id
    }

    @Test func aPhotoSavedOfflineIsCompletedWhenTheInternetIsBack() async {
        let id = await saveOfflineThenSync()
        #expect(saved(id)?.title == "Handheld console")
        #expect(saved(id)?.content == "A white console.\n\nCamera: iPhone")
        #expect(saved(id)?.contentKind == .tool)
        #expect(saved(id)?.collectionID == nil)
        #expect(fake.updates.map(\.title) == ["Handheld console"])
        #expect(fake.updates.map(\.serverID) == ["C1"])

        await store.syncCards()
        #expect(fake.asked == 1, "a completed photo is not sent again")
    }

    @Test func aQuickSaveOnlineIsCompletedByItself() async {
        fake.online = true
        let id = save(textRead: false)
        #expect(await waitUntil { saved(id)?.title == "Handheld console" })
        #expect(fake.asked == 1)
    }

    @Test func offlineTheTextIsReadAfterAQuickSave() async {
        fake.text = "Meta Quest 3S\n128 GB"
        let id = save(textRead: false)
        #expect(await waitUntil { saved(id)?.title == "Meta Quest 3S" })
        #expect(saved(id)?.content == "Meta Quest 3S\n128 GB\n\nCamera: iPhone")

        fake.online = true
        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        await store.syncCards()
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func whatTheUserWroteIsKept() async {
        let id = await saveOfflineThenSync(title: "My console")
        #expect(saved(id)?.title == "My console")
        #expect(saved(id)?.content == "A white console.\n\nCamera: iPhone")
    }

    @Test func aFullyEditedCardIsNotSentToTheAI() async {
        let id = await saveOfflineThenSync(title: "My console", content: "Mine")
        #expect(saved(id)?.content == "Mine")
        #expect(fake.asked == 0)
    }

    @Test func anEditMadeWhileTheAILooksIsKept() async {
        fake.duringAnswer = { [store] in
            guard var card = store.cards.first else { return }
            card.title = "Edited"
            store.updateCard(card)
        }
        let id = await saveOfflineThenSync()
        #expect(saved(id)?.title == "Edited")
    }

    @Test func withoutPermissionThePhotoIsNeverSent() async {
        fake.allowed = false
        let id = await saveOfflineThenSync()
        fake.allowed = true
        await store.syncCards()
        #expect(saved(id)?.title == "Photo")
        #expect(fake.asked == 0, "allowing photos later does not send older ones")
    }

    @Test func anUnansweredPermissionWaitsForTheAnswer() async {
        fake.allowed = nil
        let id = await saveOfflineThenSync()
        #expect(fake.asked == 0)
        fake.allowed = true
        await store.syncCards()
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func aFailedUpdateIsRetriedOnTheNextSync() async {
        fake.updateFails = true
        let id = await saveOfflineThenSync()
        #expect(saved(id)?.title == "Photo")
        fake.updateFails = false
        await store.syncCards()
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func anUpdateTheServerKeepsRejectingStopsAfterThreeTries() async {
        fake.updateFails = true
        _ = await saveOfflineThenSync()
        for _ in 0..<4 { await store.syncCards() }
        #expect(fake.asked == 3)
    }

    @Test func aPhotoTheAICannotReadIsTriedThreeTimes() async {
        fake.answer = ScreenshotAIResponse(ai: false)
        _ = await saveOfflineThenSync()
        for _ in 0..<4 { await store.syncCards() }
        #expect(fake.asked == 3)
    }

    @Test func deletedCardsAndSignOutLeaveNothingWaiting() async {
        let id = save()
        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        store.deleteCard(id: id)
        fake.online = true
        await store.syncCards()
        #expect(fake.asked == 0)
        #expect(defaults.data(forKey: PendingPhotoQueue.key) == nil)

        fake.online = false
        _ = save()
        store.resetLocalData()
        #expect(defaults.data(forKey: PendingPhotoQueue.key) == nil)
    }
}
