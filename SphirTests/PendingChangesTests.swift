//
//  PendingChangesTests.swift
//  SphirTests
//
//  Card edits and deletes are kept until the server has them
//  (odd/tasks/durable-card-changes.md).
//

import CoreData
import Foundation
import Testing
@testable import Sphir

@MainActor
@Suite(.serialized)
struct PendingChangesTests {
    /// A server with real state, so the tests check what it ends up with.
    private final class Server {
        struct Row { var title: String; var website = ""; var isPrivate = true; var image: String? }
        var online = true
        var status: Int?
        var rows: [String: Row] = [:]
        var created = 0
        var titlesReceived: [String] = []
        var deleteCalls = 0
        /// Run once, while the next request of that kind is on its way.
        var duringUpdate: (() async -> Void)?
        var duringCreate: (() async -> Void)?
        var duringList: (() async -> Void)?
        /// Runs once, after a card is deleted and before the answer arrives.
        var afterDelete: (() async -> Void)?

        func connected() throws {
            if !online { throw NetworkError.transport(URLError(.notConnectedToInternet)) }
            if let status { throw NetworkError.server(status: status, body: nil) }
        }

        func list() async throws -> [BusinessDTO] {
            try connected()
            let json = rows.map { id, row -> [String: Any] in
                var dto: [String: Any] = ["id": id, "title": row.title, "website": row.website, "is_private": row.isPrivate]
                dto["og_image"] = row.image
                return dto
            }
            let answer = try JSONDecoder().decode([BusinessDTO].self, from: JSONSerialization.data(withJSONObject: json))
            let hook = duringList
            duringList = nil
            await hook?()
            return answer
        }

        func update(_ id: String, _ card: Card, _ change: CardImageChange) async throws {
            try connected()
            let hook = duringUpdate
            duringUpdate = nil
            await hook?()
            try connected()
            guard rows[id] != nil else { throw NetworkError.server(status: 404, body: nil) }
            titlesReceived.append(card.title)
            rows[id]?.title = card.title
            rows[id]?.website = card.content
            rows[id]?.isPrivate = card.isPrivate
            if change != .unchanged { rows[id]?.image = change == .removed ? nil : card.imageURL }
        }

        func create(_ card: Card) async throws -> Card {
            try connected()
            created += 1
            let id = "N\(created)"
            rows[id] = Row(title: card.title, website: card.content, isPrivate: card.isPrivate)
            let hook = duringCreate
            duringCreate = nil
            await hook?()
            var remote = card
            remote.serverID = id
            return remote
        }

        func delete(_ id: String) async throws {
            deleteCalls += 1
            try connected()
            guard rows.removeValue(forKey: id) != nil else { throw NetworkError.server(status: 404, body: nil) }
            let hook = afterDelete
            afterDelete = nil
            await hook?()
        }
    }

    private let server = Server()
    private let persistence = PersistenceController(inMemory: true)
    private let defaults: UserDefaults
    private let store: AppStore

    init() throws {
        let name = "PendingChangesTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        store = Self.launch(server, persistence, defaults)
    }

    private static func launch(_ server: Server, _ persistence: PersistenceController, _ defaults: UserDefaults) -> AppStore {
        AppStore(
            context: persistence.container.viewContext,
            seedIfEmpty: false,
            createCard: { card, _ in try await server.create(card) },
            hasCredentials: { true },
            fetchCards: { try await server.list() },
            updateCardAPI: { try await server.update($0, $1, .unchanged) },
            updateCardImageAPI: { try await server.update($0, $1, $2) },
            deleteCardAPI: { try await server.delete($0) },
            pendingChanges: PendingChangeQueue(defaults: defaults)
        )
    }

    /// The app closed and opened again: same data on disk, nothing in memory.
    private func relaunch() -> AppStore { Self.launch(server, persistence, defaults) }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(50)) }

    /// One card, C1, on the server and on the phone.
    private func syncedCard() async throws -> Card {
        server.rows["C1"] = .init(title: "Old", website: "https://a.test")
        await store.syncCards()
        return try #require(store.cards.first)
    }

    private func edit(_ store: AppStore, _ change: (inout Card) -> Void) {
        guard var card = store.cards.first else { return }
        change(&card)
        store.updateCard(card)
    }

    // MARK: - Edits (S1, S4, S6)

    @Test func anOfflineEditSurvivesClosingTheAppAndIsSentLater() async throws {
        _ = try await syncedCard()
        server.online = false
        edit(store) { $0.title = "Mine" }
        await settle()

        let reopened = relaunch()
        server.online = true
        await reopened.syncCards()
        #expect(reopened.cards.map(\.title) == ["Mine"])
        #expect(server.rows["C1"]?.title == "Mine")
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)

        await reopened.syncCards()
        #expect(server.titlesReceived == ["Mine"], "sent once")
    }

    @Test(arguments: [401, 429, 500])
    func anEditTheServerRefusedIsTriedAgain(status: Int) async throws {
        _ = try await syncedCard()
        server.status = status
        edit(store) { $0.title = "Mine" }
        await settle()
        server.status = nil
        await store.syncCards()
        #expect(store.cards.map(\.title) == ["Mine"])
        #expect(server.rows["C1"]?.title == "Mine")
    }

    @Test func aPendingEditKeepsWhatChangedElsewhereInOtherFields() async throws {
        _ = try await syncedCard()
        server.online = false
        edit(store) { $0.title = "Mine" }
        await settle()
        server.rows["C1"]?.website = "https://web.test"
        server.rows["C1"]?.isPrivate = false
        server.online = true
        await store.syncCards()
        #expect(server.rows["C1"]?.title == "Mine")
        #expect(server.rows["C1"]?.website == "https://web.test")
        #expect(server.rows["C1"]?.isPrivate == false)
        #expect(store.cards.first?.content == "https://web.test")
    }

    @Test(arguments: [nil, "https://img.test/new.jpg"])
    func anOfflineImageChangeIsSentLater(url: String?) async throws {
        server.rows["C1"] = .init(title: "Old", image: "https://img.test/old.jpg")
        await store.syncCards()
        var card = try #require(store.cards.first)
        server.online = false
        card.imageURL = url
        store.updateCard(card, imageChange: url == nil ? .removed : .replaced)
        edit(store) { $0.title = "Mine" }
        await settle()
        server.online = true
        await store.syncCards()
        #expect(server.rows["C1"]?.image == url)
        #expect(server.rows["C1"]?.title == "Mine")
        #expect(store.cards.first?.imageURL == url)
    }

    @Test func anEditMadeWhileAnotherIsSentArrivesLast() async throws {
        _ = try await syncedCard()
        server.duringUpdate = { [self] in
            edit(store) { $0.title = "Second" }
            edit(store) { $0.title = "Third" }
            await settle()
        }
        edit(store) { $0.title = "First" }
        #expect(await waitUntil { server.titlesReceived.count == 2 })
        #expect(server.titlesReceived == ["First", "Third"])
    }

    @Test func aListRequestedBeforeAnEditDoesNotUndoIt() async throws {
        _ = try await syncedCard()
        server.duringList = { [self] in
            edit(store) { $0.title = "Mine" }
            _ = await waitUntil { server.titlesReceived == ["Mine"] }
            await settle()
        }
        await store.syncCards()
        #expect(store.cards.map(\.title) == ["Mine"])
    }

    @Test func aCardDeletedOnTheWebIsNotBroughtBackByAnEdit() async throws {
        _ = try await syncedCard()
        server.online = false
        edit(store) { $0.title = "Mine" }
        await settle()
        server.rows["C1"] = nil
        server.online = true
        await store.syncCards()
        #expect(store.cards.isEmpty)
        #expect(server.rows.isEmpty)
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    // MARK: - Deletes (S2)

    @Test func anOfflineDeleteSurvivesClosingTheAppAndIsSentLater() async throws {
        let card = try await syncedCard()
        server.online = false
        store.deleteCard(id: card.id)
        await settle()

        let reopened = relaunch()
        server.online = true
        await reopened.syncCards()
        #expect(reopened.cards.isEmpty)
        #expect(server.rows.isEmpty)
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aDeleteTheServerRefusesStaysHiddenAndIsTriedAgain() async throws {
        let card = try await syncedCard()
        server.status = 500
        store.deleteCard(id: card.id)
        await settle()
        server.status = nil
        server.online = true
        await store.syncCards()
        #expect(store.cards.isEmpty)
        #expect(server.rows.isEmpty)
    }

    @Test func aListRequestedBeforeADeleteDoesNotBringTheCardBack() async throws {
        let card = try await syncedCard()
        server.duringList = { [self] in
            store.deleteCard(id: card.id)
            _ = await waitUntil { server.rows.isEmpty }
            await settle()
        }
        await store.syncCards()
        #expect(store.cards.isEmpty)
    }

    @Test func anOlderListArrivingLastDoesNotBringADeletedCardBack() async throws {
        let card = try await syncedCard()
        var answered = false
        server.afterDelete = { while !answered { try? await Task.sleep(for: .milliseconds(5)) } }
        server.duringList = { [self] in
            store.deleteCard(id: card.id)
            _ = await waitUntil { server.rows.isEmpty }
            await store.syncCards()   // a newer list, already without the card
        }
        await store.syncCards()
        #expect(store.cards.isEmpty)
        answered = true
        await settle()
        #expect(store.cards.isEmpty)
    }

    @Test func aDeleteAlreadyDoneOnTheServerLeavesNothingWaiting() async throws {
        let card = try await syncedCard()
        server.online = false
        store.deleteCard(id: card.id)
        await settle()
        server.rows["C1"] = nil
        server.online = true
        await store.syncCards()
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
        let calls = server.deleteCalls
        await store.syncCards()
        #expect(server.deleteCalls == calls)
    }

    // MARK: - While the card is being created (S3)

    private func addCard() -> Card {
        store.addCard(title: "New", description: "", urlText: "https://a.test", tagsText: "", type: .text, source: .url)
    }

    @Test(arguments: [false, true])
    func anEditMadeWhileTheCardIsCreatedReachesTheServer(bySync: Bool) async throws {
        server.online = !bySync
        server.duringCreate = { [self] in edit(store) { $0.title = "Mine" } }
        _ = addCard()
        if bySync {
            await settle()
            server.online = true
            await store.syncCards()
        }
        #expect(await waitUntil { server.rows["N1"]?.title == "Mine" })
        await store.syncCards()
        #expect(store.cards.map(\.title) == ["Mine"])
        #expect(server.created == 1)
    }

    @Test(arguments: [false, true])
    func aCardDeletedWhileItIsCreatedDoesNotComeBack(bySync: Bool) async throws {
        server.online = !bySync
        server.duringCreate = { [self] in store.cards.first.map { store.deleteCard(id: $0.id) } }
        _ = addCard()
        if bySync {
            await settle()
            server.online = true
            await store.syncCards()
        }
        #expect(await waitUntil { server.created == 1 && server.rows.isEmpty })
        await store.syncCards()
        #expect(store.cards.isEmpty)
    }

    @Test func aListOlderThanTheCardDoesNotForgetItsDelete() async throws {
        server.duringList = { [self] in
            let card = addCard()
            _ = await waitUntil { store.cards.first?.serverID == "N1" }
            server.status = 500
            store.deleteCard(id: card.id)
            await settle()
            server.status = nil
        }
        await store.syncCards()
        #expect(server.rows.count == 1)
        await store.syncCards()
        #expect(store.cards.isEmpty)
        #expect(server.rows.isEmpty)
    }

    // MARK: - Sign-out (S5)

    @Test func signingOutClearsTheQueueAndTheWarningCountsUnsentEdits() async throws {
        server.rows["C2"] = .init(title: "Other")
        _ = try await syncedCard()
        #expect(store.unsyncedItemCount == 0)
        server.online = false
        edit(store) { $0.title = "Mine" }
        await settle()
        #expect(store.unsyncedItemCount == 1)
        store.deleteCard(id: try #require(store.cards.last).id)
        await settle()
        #expect(defaults.data(forKey: PendingChangeQueue.key) != nil)

        store.resetLocalData()
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
        server.online = true
        await settle()
        #expect(server.rows.count == 2)
        #expect(server.titlesReceived.isEmpty)
    }

    @Test func aCardStillBeingCreatedAtSignOutIsNotDeletedFromTheAccount() async throws {
        server.duringCreate = { [self] in store.resetLocalData() }
        _ = addCard()
        #expect(await waitUntil { server.created == 1 })
        await settle()
        #expect(server.rows.count == 1)
        #expect(server.deleteCalls == 0)
    }
}
