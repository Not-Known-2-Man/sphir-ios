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
        var updateError: Error?
        /// Runs once, while the next card update is on its way.
        var duringUpdate: (() async throws -> Void)?
        var updates: [(serverID: String, title: String, content: String)] = []
        var duringAnswer: (() async -> Void)?
        var recognizeError: Error?
        /// The server's card list; keeps the local cache by default.
        var list: () async throws -> [BusinessDTO] = { throw URLError(.notConnectedToInternet) }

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
            fetchCards: { try await fake.list() },
            updateCardAPI: { serverID, card in
                try fake.connected()
                let hook = fake.duringUpdate
                fake.duringUpdate = nil
                try await hook?()
                if let error = fake.updateError { throw error }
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
                    await fake.duringAnswer?()
                    if let error = fake.recognizeError { throw error }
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

    private func sync() async {
        await store.syncCards()
        await store.photoCompletion?.value
    }

    /// Makes the next list answer only after `release`, like a slow request.
    private func holdList(_ json: String) throws -> (started: () -> Bool, release: () -> Void) {
        final class Gate { var started = false; var open = false }
        let gate = Gate()
        let list = try JSONDecoder().decode([BusinessDTO].self, from: Data(json.utf8))
        fake.list = {
            gate.started = true
            while !gate.open { try await Task.sleep(for: .milliseconds(5)) }
            return list
        }
        return ({ gate.started }, { gate.open = true })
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
        await sync()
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

        await sync()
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

        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        fake.online = true
        await sync()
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

    /// The server keeps the last update it gets, so the edit has to arrive after the AI's.
    @Test func anEditMadeWhileTheAnswerIsBeingSavedReachesTheServerLast() async {
        fake.duringUpdate = { [store] in
            guard var card = store.cards.first else { return }
            card.title = "Edited"
            store.updateCard(card)
            try? await Task.sleep(for: .milliseconds(50))
        }
        let id = await saveOfflineThenSync()
        #expect(await waitUntil { fake.updates.count == 2 })
        #expect(fake.updates.map(\.title) == ["Handheld console", "Edited"])
        #expect(fake.updates.last?.content == "A white console.\n\nCamera: iPhone")
        #expect(saved(id)?.title == "Edited")
        #expect(saved(id)?.content == "A white console.\n\nCamera: iPhone")
    }

    /// The third edit is made while the first one is being sent, after the answer was saved.
    @Test(arguments: [false, true])
    func editsMadeWhileTheAnswerIsBeingSavedKeepTheirOrder(answerFails: Bool) async {
        func edit(_ title: String) {
            guard var card = store.cards.first else { return }
            card.title = title
            store.updateCard(card)
        }
        fake.duringUpdate = { [fake] in
            edit("Edit 1")
            try? await Task.sleep(for: .milliseconds(20))
            edit("Edit 2")
            fake.duringUpdate = {
                edit("Edit 3")
                try? await Task.sleep(for: .milliseconds(50))
            }
            if answerFails { throw NetworkError.server(status: 500, body: nil) }
        }
        let id = await saveOfflineThenSync()
        #expect(await waitUntil { fake.updates.count == (answerFails ? 2 : 3) })
        #expect(fake.updates.map(\.title) == (answerFails ? [] : ["Handheld console"]) + ["Edit 2", "Edit 3"])
        #expect(saved(id)?.title == "Edit 3")
    }

    /// The edit screen keeps the values from when it opened: only what the user changed counts.
    @Test(arguments: [false, true])
    func anEditorOpenedBeforeTheAnswerDoesNotUndoIt(savedAfterTheAnswer: Bool) async throws {
        var opened: Card?
        func saveTags() {
            guard let opened else { return }
            var edited = opened
            edited.tags = ["mine"]
            store.updateCard(edited, from: opened)
        }
        fake.duringAnswer = { [store] in opened = store.cards.first }
        if !savedAfterTheAnswer { fake.duringUpdate = { saveTags() } }
        let id = await saveOfflineThenSync()
        if savedAfterTheAnswer { saveTags() }
        #expect(await waitUntil { fake.updates.count == 2 })
        #expect(fake.updates.map(\.title) == ["Handheld console", "Handheld console"])
        #expect(fake.updates.last?.content == "A white console.\n\nCamera: iPhone")
        #expect(saved(id)?.title == "Handheld console")
        #expect(saved(id)?.contentKind == .tool)
        #expect(saved(id)?.tags == ["mine"])
    }

    @Test func anEditIsStillSentWhenSavingTheAnswerFails() async {
        fake.duringUpdate = { [store] in
            guard var card = store.cards.first else { return }
            card.title = "Edited"
            store.updateCard(card)
            throw NetworkError.server(status: 500, body: nil)
        }
        let id = await saveOfflineThenSync()
        #expect(await waitUntil { fake.updates.contains { $0.title == "Edited" && $0.content == "A white console.\n\nCamera: iPhone" } })
        #expect(saved(id)?.title == "Edited")
    }

    @Test func withoutPermissionThePhotoIsNeverSent() async {
        fake.allowed = false
        let id = await saveOfflineThenSync()
        fake.allowed = true
        await sync()
        #expect(saved(id)?.title == "Photo")
        #expect(fake.asked == 0, "allowing photos later does not send older ones")
    }

    @Test func anUnansweredPermissionWaitsForTheAnswer() async {
        fake.allowed = nil
        let id = await saveOfflineThenSync()
        #expect(fake.asked == 0)
        fake.allowed = true
        await sync()
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func aFailedUpdateIsRetriedOnTheNextSync() async {
        fake.updateFails = true
        fake.list = { try JSONDecoder().decode([BusinessDTO].self, from: Data(#"[{"id":"C1","title":"Photo"}]"#.utf8)) }
        let id = await saveOfflineThenSync()
        #expect(fake.updates.isEmpty)
        fake.updateFails = false
        await sync()
        #expect(saved(id)?.title == "Handheld console")
        #expect(fake.updates.map(\.title) == ["Handheld console"])
        #expect(fake.asked == 1)
    }

    /// Closing the form always syncs, so a list requested before the save can arrive after it.
    @Test func aListRequestedBeforeTheSaveDoesNotRemoveTheCard() async throws {
        fake.online = true
        fake.allowed = false
        let list = try holdList("[]")
        let running = Task { await sync() }
        #expect(await waitUntil(list.started))
        let id = save()
        #expect(await waitUntil { saved(id)?.syncStatus == .synced })
        list.release()
        await running.value
        #expect(saved(id)?.imageData != nil)
    }

    @Test func aListRequestedBeforeTheAnswerDoesNotUndoIt() async throws {
        fake.online = true
        let list = try holdList(#"[{"id":"C1","title":"Photo","website":"Camera: iPhone"}]"#)
        var running: Task<Void, Never>?
        fake.duringAnswer = { [store] in
            running = running ?? Task { await store.syncCards() }
            while !list.started() { await Task.yield() }
        }
        let id = save()
        #expect(await waitUntil { saved(id)?.title == "Handheld console" })
        list.release()
        await running?.value
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func timeoutsAlsoStopAfterThreeTries() async {
        fake.recognizeError = NetworkError.transport(URLError(.timedOut))
        _ = await saveOfflineThenSync()
        for _ in 0..<4 { await sync() }
        #expect(fake.asked == 3)
    }

    @Test func aCancelledRequestIsNotATry() async {
        fake.recognizeError = CancellationError()
        let id = await saveOfflineThenSync()
        for _ in 0..<3 { await sync() }
        fake.recognizeError = nil
        await sync()
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func aNoneKindChosenByTheUserIsKept() async {
        let pending = PendingPhoto(title: "Photo", content: "", details: "", textRead: true, kindPicked: true)
        let id = store.addPhotoCard(title: "Photo", content: "", imageData: photo, pending: pending).id
        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        fake.online = true
        await sync()
        #expect(saved(id)?.title == "Handheld console")
        #expect(saved(id)?.contentKind == nil)
    }

    @Test(arguments: [NetworkError.server(status: 500, body: nil), .transport(URLError(.timedOut)),
                      .transport(URLError(.networkConnectionLost))])
    func aFailedUpdateNeverSendsThePhotoAgain(error: NetworkError) async {
        fake.updateError = error
        let id = await saveOfflineThenSync()
        for _ in 0..<4 { await sync() }
        #expect(fake.asked == 1)
        #expect(saved(id)?.title == "Handheld console")
    }

    @Test func aPhotoTheAICannotReadIsTriedThreeTimes() async {
        fake.answer = ScreenshotAIResponse(ai: false)
        _ = await saveOfflineThenSync()
        for _ in 0..<4 { await sync() }
        #expect(fake.asked == 3)
    }

    @Test func deletedCardsAndSignOutLeaveNothingWaiting() async {
        let id = save()
        #expect(await waitUntil { saved(id)?.syncStatus == .offline })
        store.deleteCard(id: id)
        fake.online = true
        await sync()
        #expect(fake.asked == 0)
        #expect(defaults.data(forKey: PendingPhotoQueue.key) == nil)

        fake.online = false
        _ = save()
        store.resetLocalData()
        #expect(defaults.data(forKey: PendingPhotoQueue.key) == nil)
    }
}
