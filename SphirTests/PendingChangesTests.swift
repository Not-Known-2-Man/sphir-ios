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
        struct Row { var title: String; var website = ""; var isPrivate = true; var image: String?; var folderIDs: [String] = [] }
        var online = true
        var status: Int?
        var rows: [String: Row] = [:]
        var created = 0
        var titlesReceived: [String] = []
        var deleteCalls = 0
        var updateCalls = 0
        /// Refusals of one endpoint only; `status` refuses everything.
        var updateStatus: Int?
        var deleteStatus: Int?
        var folders: [String: String] = [:]
        var defaultFolder: String?
        var folderDeleteStatus: Int?
        var folderCreateStatus: Int?
        var duringFolderCreate: (() async -> Void)?
        /// Every `folder_ids` body received, in order.
        var folderPuts: [[String]] = []
        var duringFolderPut: (() async -> Void)?
        var foldersCreated = 0
        var duringFolderList: (() async -> Void)?
        /// Card ids a list misses once, like a page shift while reading several pages.
        var skippedOnce: Set<String> = []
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
                dto["folder_id"] = row.folderIDs.first
                dto["folder_ids"] = row.folderIDs
                return dto
            }
            var answer = try JSONDecoder().decode([BusinessDTO].self, from: JSONSerialization.data(withJSONObject: json))
            answer.removeAll { skippedOnce.contains($0.serverID ?? "") }
            skippedOnce = []
            let hook = duringList
            duringList = nil
            await hook?()
            return answer
        }

        func listFolders() async throws -> [Collection] {
            try connected()
            let answer = folders.map { Collection(name: $1, cardCount: 0, serverID: $0, isDefault: $0 == defaultFolder) }
            let hook = duringFolderList
            duringFolderList = nil
            await hook?()
            return answer
        }

        func deleteFolder(_ id: String) throws {
            try connected()
            if let folderDeleteStatus { throw NetworkError.server(status: folderDeleteStatus, body: nil) }
            guard folders.removeValue(forKey: id) != nil else { throw NetworkError.server(status: 404, body: nil) }
        }

        func createFolder(_ name: String) async throws -> Collection {
            try connected()
            let hook = duringFolderCreate
            duringFolderCreate = nil
            await hook?()
            try connected()
            if let folderCreateStatus { throw NetworkError.server(status: folderCreateStatus, body: nil) }
            foldersCreated += 1
            let id = "NF\(foldersCreated)"
            folders[id] = name
            return Collection(name: name, cardCount: 0, serverID: id)
        }

        /// Like the API: unknown folders are refused, none means the default one.
        func setFolders(_ id: String, _ folderIDs: [String]) async throws -> BusinessDTO {
            try connected()
            let hook = duringFolderPut
            duringFolderPut = nil
            await hook?()
            folderPuts.append(folderIDs)
            guard folderIDs.allSatisfy({ folders[$0] != nil }) else { throw NetworkError.server(status: 422, body: nil) }
            guard rows[id] != nil else { throw NetworkError.server(status: 404, body: nil) }
            rows[id]?.folderIDs = folderIDs.isEmpty ? [defaultFolder].compactMap { $0 } : folderIDs
            return try JSONDecoder().decode(BusinessDTO.self, from: Data(#"{"id":"\#(id)","title":"t"}"#.utf8))
        }

        func update(_ id: String, _ card: Card, _ change: CardImageChange) async throws {
            updateCalls += 1
            try connected()
            if let updateStatus { throw NetworkError.server(status: updateStatus, body: nil) }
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

        func create(_ card: Card, in folder: String?) async throws -> Card {
            try connected()
            created += 1
            let id = "N\(created)"
            rows[id] = Row(title: card.title, website: card.content, isPrivate: card.isPrivate, folderIDs: [folder].compactMap { $0 })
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
            if let deleteStatus { throw NetworkError.server(status: deleteStatus, body: nil) }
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
            createFolder: { name, _, _ in try await server.createFolder(name) },
            createCard: { try await server.create($0, in: $1) },
            hasCredentials: { true },
            fetchFolders: { try await server.listFolders() },
            fetchCards: { try await server.list() },
            updateCardAPI: { try await server.update($0, $1, .unchanged) },
            updateCardImageAPI: { try await server.update($0, $1, $2) },
            deleteCardAPI: { try await server.delete($0) },
            deleteFolderAPI: { try server.deleteFolder($0) },
            setFoldersAPI: { try await server.setFolders($0, $1) },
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

    // MARK: - Edits the server always rejects (S8)

    @Test(arguments: [400, 422])
    func aRejectedEditIsKeptAndReportedButNotRepeated(status: Int) async throws {
        _ = try await syncedCard()
        server.updateStatus = status
        edit(store) { $0.title = "Mine" }
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(store.errorMessage?.contains("Mine") == true)
        store.errorMessage = nil
        for _ in 0..<3 { await store.syncCards() }
        #expect(server.updateCalls == 1)
        #expect(store.errorMessage == nil, "reported once")
        #expect(store.cards.map(\.title) == ["Mine"])
        #expect(store.unsyncedItemCount == 1)

        // Editing it again, or opening the app again, tries again.
        server.updateStatus = nil
        let reopened = relaunch()
        await reopened.syncCards()
        #expect(server.rows["C1"]?.title == "Mine")
    }

    @Test func editingARejectedCardAgainSendsIt() async throws {
        _ = try await syncedCard()
        server.updateStatus = 400
        edit(store) { $0.title = "Bad" }
        #expect(await waitUntil { store.errorMessage != nil })
        server.updateStatus = nil
        edit(store) { $0.title = "Good" }
        #expect(await waitUntil { server.rows["C1"]?.title == "Good" })
        await store.syncCards()
        #expect(store.cards.map(\.title) == ["Good"])
    }

    // MARK: - A list that misses a card (S10)

    @Test func aCardMissedByAListOfSeveralPagesKeepsItsRowAndEdit() async throws {
        for n in 1...101 { server.rows["C\(n)"] = .init(title: "Card \(n)") }
        await store.syncCards()
        let card = try #require(store.cards.first { $0.serverID == "C50" })
        server.updateStatus = 500
        var mine = card
        mine.title = "Mine"
        store.updateCard(mine)
        await settle()
        server.updateStatus = nil
        server.skippedOnce = ["C50"]
        await store.syncCards()
        #expect(store.cards.count == 101)
        #expect(store.cards.contains { $0.id == card.id && $0.title == "Mine" })
        #expect(server.rows["C50"]?.title == "Mine")
    }

    @Test func whenTheSecondReadFailsTheFirstListIsStillApplied() async throws {
        for n in 1...101 { server.rows["C\(n)"] = .init(title: "Card \(n)") }
        await store.syncCards()
        server.rows["C2"]?.title = "Changed on the web"
        server.skippedOnce = ["C50"]
        server.duringList = { [server] in server.online = false }
        await store.syncCards()
        #expect(store.cards.contains { $0.title == "Changed on the web" })
        #expect(store.cards.contains { $0.serverID == "C50" }, "not confirmed as deleted")

        // Really deleted: a list that can be confirmed removes it.
        server.online = true
        server.rows["C50"] = nil
        await store.syncCards()
        #expect(!store.cards.contains { $0.serverID == "C50" })
    }

    // MARK: - Collection deletes (S9)

    private func syncedCollection() async throws -> Collection {
        server.folders["F1"] = "Trip"
        await store.syncCollections()
        return try #require(store.collections.first)
    }

    @Test func anOfflineCollectionDeleteSurvivesClosingTheAppAndIsSentLater() async throws {
        let collection = try await syncedCollection()
        server.online = false
        store.deleteCollection(id: collection.id)
        await settle()
        let reopened = relaunch()
        server.online = true
        await reopened.syncCollections()
        #expect(reopened.collections.isEmpty)
        #expect(server.folders.isEmpty)
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aRefusedCollectionDeleteStaysHiddenUntilItWorks() async throws {
        let collection = try await syncedCollection()
        server.folderDeleteStatus = 500
        store.deleteCollection(id: collection.id)
        await settle()
        await store.syncCollections()
        #expect(store.collections.isEmpty)
        #expect(server.folders.count == 1)
        server.folderDeleteStatus = nil
        await store.syncCollections()
        #expect(server.folders.isEmpty)
    }

    @Test func cardsOfACollectionStillWaitingToBeDeletedAreNotLeftWithoutOne() async throws {
        server.folders = ["F0": "Unfiled Cards", "F1": "Trip", "F2": "Food"]
        server.defaultFolder = "F0"
        server.rows["C1"] = .init(title: "Only there", folderIDs: ["F1"])
        server.rows["C2"] = .init(title: "In two", folderIDs: ["F1", "F2"])
        await store.syncCollections()
        await store.syncCards()
        server.folderDeleteStatus = 500
        store.deleteCollection(id: try #require(store.collections.first { $0.serverID == "F1" }).id)
        await settle()
        await store.syncCollections()
        await store.syncCards()
        func names(_ serverID: String) -> [String] {
            store.collections.first { $0.serverID == serverID }.map { store.cards(in: $0.id).map(\.title) } ?? []
        }
        #expect(names("F0") == ["Only there"])
        #expect(names("F2") == ["In two"])
    }

    @Test func aCardListRequestedBeforeACollectionDeleteKeepsItsCardsInTheDefaultOne() async throws {
        server.folders = ["F0": "Unfiled Cards", "F1": "Trip"]
        server.defaultFolder = "F0"
        server.rows["C1"] = .init(title: "Card", folderIDs: ["F1"])
        await store.syncCollections()
        await store.syncCards()
        let trip = try #require(store.collections.first { $0.serverID == "F1" })
        server.duringList = { [self] in
            store.deleteCollection(id: trip.id)
            _ = await waitUntil { server.folders["F1"] == nil }
            await settle()
        }
        await store.syncCards()
        #expect(store.cards.first?.collectionID == store.defaultCollection?.id)
    }

    /// A field added to the queue later must not discard what is already stored.
    @Test func aStoredQueueWithoutTheNewerFieldsIsStillRead() throws {
        defaults.set(Data(#"{"deletes":["C9"]}"#.utf8), forKey: PendingChangeQueue.key)
        #expect(PendingChangeQueue(defaults: defaults).deletes == ["C9"])
    }

    @Test func theDefaultCollectionRefusedByTheServerComesBack() async throws {
        let collection = try await syncedCollection()
        server.online = false
        store.deleteCollection(id: collection.id)
        await settle()
        server.online = true
        server.folderDeleteStatus = 409
        await store.syncCollections()
        #expect(store.collections.map(\.name) == ["Trip"])
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aListRequestedBeforeACollectionDeleteDoesNotBringItBack() async throws {
        let collection = try await syncedCollection()
        server.duringFolderList = { [self] in
            store.deleteCollection(id: collection.id)
            _ = await waitUntil { server.folders.isEmpty }
            await settle()
        }
        await store.syncCollections()
        #expect(store.collections.isEmpty)
    }

    /// Card and folder ids come from different tables, so they can be equal.
    @Test func deletingACollectionDoesNotHideTheCardWithTheSameID() async throws {
        server.rows["7"] = .init(title: "Card")
        server.folders["7"] = "Trip"
        await store.syncCollections()
        await store.syncCards()
        server.folderDeleteStatus = 500
        store.deleteCollection(id: try #require(store.collections.first).id)
        await settle()
        await store.syncCards()
        #expect(store.cards.count == 1)
        #expect(server.rows.count == 1)
    }

    // MARK: - Changing a card's collections (S11)

    /// C1 in Trip, next to Food and the default collection.
    private func cardInTrip() async throws -> Card {
        server.folders = ["F0": "Unfiled Cards", "F1": "Trip", "F2": "Food"]
        server.defaultFolder = "F0"
        server.rows["C1"] = .init(title: "Card", folderIDs: ["F1"])
        await store.syncCollections()
        await store.syncCards()
        return try #require(store.cards.first)
    }

    private func collection(_ name: String, in store: AppStore) throws -> Collection {
        try #require(store.collections.first { $0.name == name })
    }

    private func move(_ card: Card, to names: String..., in store: AppStore) throws {
        store.setCardCollections(cardID: card.id, collectionIDs: try names.map { try collection($0, in: store).id })
    }

    private func names(in name: String, of store: AppStore) throws -> [String] {
        store.cards(in: try collection(name, in: store).id).map(\.title)
    }

    @Test func movingACardOfflineSurvivesClosingTheAppAndIsSentLater() async throws {
        let card = try await cardInTrip()
        server.online = false
        try move(card, to: "Food", in: store)
        await settle()
        #expect(try names(in: "Food", of: store) == ["Card"])
        #expect(try names(in: "Trip", of: store).isEmpty)

        let reopened = relaunch()
        server.online = true
        await reopened.syncCollections()
        await reopened.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F2"])
        #expect(server.updateCalls == 0, "the card itself did not change")
        #expect(try names(in: "Food", of: reopened) == ["Card"])
        #expect(try names(in: "Trip", of: reopened).isEmpty)
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aMoveMadeOnlineIsSentAtOnceWithThePrimaryFirst() async throws {
        let card = try await cardInTrip()
        try move(card, to: "Food", "Trip", in: store)
        #expect(await waitUntil { server.rows["C1"]?.folderIDs == ["F2", "F1"] })
    }

    @Test func aListDoesNotUndoAMoveThatWasNotSent() async throws {
        let card = try await cardInTrip()
        server.duringList = { [self] in
            server.online = false
            try? move(card, to: "Food", in: store)
            await settle()
        }
        await store.syncCards()
        #expect(try names(in: "Food", of: store) == ["Card"])
        #expect(try names(in: "Trip", of: store).isEmpty)
    }

    @Test func aCardMovedToACollectionCreatedOfflineGetsThereWhenItExists() async throws {
        let card = try await cardInTrip()
        server.online = false
        let created = store.addCollection(name: "New", privacy: .private)
        store.setCardCollections(cardID: card.id, collectionIDs: [try collection("Food", in: store).id, created.id])
        await settle()
        #expect(try names(in: "New", of: store) == ["Card"])

        let reopened = relaunch()
        server.online = true
        await reopened.syncCollections()
        await reopened.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F2", "NF1"])
        #expect(try names(in: "New", of: reopened) == ["Card"])
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aCardNeverUploadedKeepsAllTheCollectionsItWasGiven() async throws {
        _ = try await cardInTrip()
        server.online = false
        let own = store.addOwnCard(title: "Own", description: "", content: "", tagsText: "",
                                   collectionID: try collection("Trip", in: store).id)
        await settle()
        try move(own, to: "Food", "Trip", in: store)
        server.online = true
        await store.syncCards()
        #expect(await waitUntil { server.rows["N1"]?.folderIDs == ["F2", "F1"] })
        #expect(server.created == 1)
    }

    @Test func aCardMovedToACollectionThenDeletedEndsInTheDefaultOne() async throws {
        let card = try await cardInTrip()
        server.online = false
        try move(card, to: "Food", in: store)
        store.deleteCollection(id: try collection("Food", in: store).id)
        await settle()
        #expect(try names(in: "Unfiled Cards", of: store) == ["Card"])
        server.online = true
        await store.syncCollections()
        await store.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F0"])
        #expect(try names(in: "Unfiled Cards", of: store) == ["Card"])
    }

    @Test func aMoveToACollectionDeletedOnTheWebDoesNotGetStuck() async throws {
        let card = try await cardInTrip()
        server.online = false
        try move(card, to: "Food", in: store)
        await settle()
        server.folders["F2"] = nil
        server.online = true
        await store.syncCollections()
        await store.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F0"])
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
    }

    @Test func aRefusedMoveIsReportedAndTheServerListWins() async throws {
        let card = try await cardInTrip()
        server.folders["F2"] = nil      // deleted on the web, not known here yet
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(defaults.data(forKey: PendingChangeQueue.key) == nil)
        await store.syncCollections()
        await store.syncCards()
        #expect(try names(in: "Trip", of: store) == ["Card"])
    }

    @Test func aRefusedMoveRevertsCardAtOnceWithoutWaitingForNextSync() async throws {
        let card = try await cardInTrip()
        server.folders["F2"] = nil
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(try names(in: "Trip", of: store) == ["Card"])
        #expect(try names(in: "Food", of: store).isEmpty)
    }

    @Test func aRefusedMoveOfACardJustCreatedHereRevertsToItsCollection() async throws {
        let old = try await cardInTrip()
        store.deleteCard(id: old.id)
        await settle()
        let card = store.addOwnCard(title: "Fresh", description: "", content: "", tagsText: "",
                                    collectionID: try collection("Trip", in: store).id)
        #expect(await waitUntil { store.cards.first?.serverID != nil })
        await settle()
        server.folders["F2"] = nil
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(try names(in: "Trip", of: store) == ["Fresh"])
    }

    @Test func aRefusedMoveKeepsPendingTextEdits() async throws {
        let card = try await cardInTrip()
        server.online = false
        edit(store) { $0.title = "Edited" }
        await settle()
        server.online = true
        server.folders["F2"] = nil
        server.updateStatus = 500
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(try names(in: "Trip", of: store) == ["Edited"])
        server.updateStatus = nil
        await store.syncCards()
        #expect(server.rows["C1"]?.title == "Edited")
    }

    @Test func aRefusedMoveAfterAnEarlierSuccessfulMoveRevertsToTheEarlierMove() async throws {
        server.folders = ["F0": "Unfiled Cards", "F1": "Trip", "F2": "Food", "F3": "Work"]
        server.defaultFolder = "F0"
        server.rows["C1"] = .init(title: "Card", folderIDs: ["F1"])
        await store.syncCollections()
        await store.syncCards()
        let card = try #require(store.cards.first)

        server.duringFolderPut = { [self] in
            server.folders["F3"] = nil
            try? move(card, to: "Work", in: store)
        }
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(try names(in: "Food", of: store) == ["Card"])
        #expect(try names(in: "Trip", of: store).isEmpty)
    }

    @Test func aNewerMoveMadeWhileARefusedOneWasInFlightIsNotUndone() async throws {
        let card = try await cardInTrip()
        server.duringFolderPut = { [self] in try? move(card, to: "Unfiled Cards", in: store) }
        server.folders["F2"] = nil
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { server.folderPuts.count == 2 })
        await settle()
        #expect(server.rows["C1"]?.folderIDs == ["F0"])
        #expect(try names(in: "Unfiled Cards", of: store) == ["Card"])
    }

    @Test func aRefusedMoveSkipsMissingLocalCollectionsAndFallsBackToDefault() async throws {
        let card = try await cardInTrip()
        server.online = false
        try move(card, to: "Food", in: store)
        await settle()
        server.online = true
        store.deleteCollection(id: try collection("Trip", in: store).id)
        server.folders["F2"] = nil
        await store.syncCards()
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(try names(in: "Unfiled Cards", of: store) == ["Card"])
    }

    @Test func aStoredQueueWithoutPreviousFolderIDsStillDecodes() throws {
        let id = UUID()
        let json = #"{"edits":["\#(id.uuidString)",{"serverID":"C1","fields":["folderIDsJSON"],"revision":1}],"deletes":[],"folderDeletes":[]}"#
        defaults.set(Data(json.utf8), forKey: PendingChangeQueue.key)
        let queue = PendingChangeQueue(defaults: defaults)
        #expect(queue.edits[id]?.serverID == "C1")
        #expect(queue.edits[id]?.fields == [PendingEdit.collections])
        #expect(queue.edits[id]?.previousFolderIDs == nil)
    }

    // MARK: - Refused collection create (S2)

    @Test(arguments: [422, 500])
    func aRefusedCollectionCreateShowsErrorOnceUntilResetAndRetriesLater(status: Int) async throws {
        let card = try await cardInTrip()
        server.folderCreateStatus = status
        let created = store.addCollection(name: "New", privacy: .private)
        store.setCardCollections(cardID: card.id, collectionIDs: [created.id])
        #expect(await waitUntil { store.errorMessage != nil })
        #expect(store.errorMessage == String(localized: "Couldn't create the collection “New”. It stays on this iPhone and Sphir will try again. You can also delete it."))

        store.errorMessage = nil
        await store.syncCollections()
        #expect(store.errorMessage == nil)

        server.folderCreateStatus = nil
        await store.syncCollections()
        #expect(await waitUntil { server.rows["C1"]?.folderIDs == ["NF1"] })
    }

    @Test(arguments: [401, 408, 429])
    func transientFolderCreateErrorsDoNotShowErrorMessage(status: Int) async throws {
        _ = try await cardInTrip()
        server.folderCreateStatus = status
        _ = store.addCollection(name: "New", privacy: .private)
        await settle()
        #expect(store.errorMessage == nil)
    }

    @Test func offlineDeletedOrResetFolderCreateDoesNotShowErrorMessage() async throws {
        _ = try await cardInTrip()
        server.online = false
        _ = store.addCollection(name: "Offline", privacy: .private)
        await settle()
        #expect(store.errorMessage == nil)

        server.online = true
        server.folderCreateStatus = 500
        var createdID: UUID?
        server.duringFolderCreate = { [self] in
            if let id = createdID { store.deleteCollection(id: id) }
        }
        createdID = store.addCollection(name: "Deleted", privacy: .private).id
        await settle()
        #expect(store.errorMessage == nil)

        server.duringFolderCreate = { [self] in store.resetLocalData() }
        _ = store.addCollection(name: "Reset", privacy: .private)
        await settle()
        #expect(store.errorMessage == nil)
    }

    @Test func deletingARefusedCollectionSendsWaitingMoveWithoutIt() async throws {
        let card = try await cardInTrip()
        server.folderCreateStatus = 500
        let created = store.addCollection(name: "New", privacy: .private)
        store.setCardCollections(cardID: card.id, collectionIDs: [try collection("Food", in: store).id, created.id])
        #expect(await waitUntil { store.errorMessage != nil })

        store.deleteCollection(id: created.id)
        await store.syncCollections()
        await store.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F2"])
    }

    @Test func aRejectedEditDoesNotHoldBackAMove() async throws {
        let card = try await cardInTrip()
        server.online = false
        edit(store) { $0.title = "Bad" }
        try move(card, to: "Food", in: store)
        await settle()
        server.online = true
        server.updateStatus = 422
        await store.syncCards()
        #expect(server.rows["C1"]?.folderIDs == ["F2"])
        #expect(store.cards.first?.title == "Bad")
    }

    @Test func aSecondMoveWhileTheFirstIsBeingSentWins() async throws {
        let card = try await cardInTrip()
        server.duringFolderPut = { [self] in try? move(card, to: "Unfiled Cards", in: store) }
        try move(card, to: "Food", in: store)
        #expect(await waitUntil { server.folderPuts.count == 2 })
        #expect(server.rows["C1"]?.folderIDs == ["F0"])
    }

    @Test func thePrimaryCollectionStaysFirstUnlessItIsRemoved() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(FolderSelection.ordered([a, b, c], primary: b, order: [a, b, c]) == [b, a, c])
        #expect(FolderSelection.ordered([a, c], primary: b, order: [a, b, c]) == [a, c])
    }

    // MARK: - Deletes (S2)

    @Test func aDeleteStillRefusedKeepsTheCardHiddenFromTheList() async throws {
        let card = try await syncedCard()
        server.deleteStatus = 500
        store.deleteCard(id: card.id)
        await settle()
        await store.syncCards()
        #expect(store.cards.isEmpty)
        server.deleteStatus = nil
        await store.syncCards()
        #expect(server.rows.isEmpty)
    }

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
