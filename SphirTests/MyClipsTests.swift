//
//  MyClipsTests.swift
//  SphirTests
//
//  Temporary clips (odd/tasks/clips.md S4-S6): the share extension saves to
//  My clips unless a collection is picked; clips live in their own list and
//  never in a collection; saving a clip to collections makes it a regular card.
//

import Testing
import Foundation
import CoreData
@testable import Sphir

private func object(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func dto(_ json: String) throws -> BusinessDTO {
    try JSONDecoder().decode(BusinessDTO.self, from: Data(json.utf8))
}

struct ClipWireTests {
    @Test func dtoReadsClipExpiry() throws {
        let clip = try dto(#"{"id":7,"title":"T","clip_expires_at":"2026-12-31T10:20:30.456Z"}"#)
        let expected = Date(timeIntervalSince1970: 1_798_712_430.456)
        let read = try #require(clip.clipExpiresAt)
        #expect(abs(read.timeIntervalSince(expected)) < 0.001)
        #expect(clip.toCard().clipExpiresAt == read)
        #expect(clip.toCard().isClip)

        let noMillis = try dto(#"{"id":8,"title":"T","clip_expires_at":"2026-12-31T10:20:30Z"}"#)
        #expect(noMillis.clipExpiresAt != nil)
    }

    @Test func regularCardHasNoClipExpiry() throws {
        #expect(try dto(#"{"id":7,"title":"T","clip_expires_at":null}"#).clipExpiresAt == nil)
        #expect(try dto(#"{"id":7,"title":"T"}"#).toCard().isClip == false)
    }

    @Test func clipRequestSendsClipAndNoFolder() throws {
        let draft = ClipDraft(fallbackURL: "https://example.com/a", title: "A")
        let clip = try object(JSONEncoder().encode(draft.request(folderServerID: nil, clip: true)))
        #expect(clip["clip"] as? Bool == true)
        #expect(clip["folder_id"] == nil)

        let card = try object(JSONEncoder().encode(draft.request(folderServerID: "4")))
        #expect(card["clip"] == nil)
        #expect(card["folder_id"] as? String == "4")
    }

    @Test func savePathForClips() {
        #expect(ClipSavePath.choose(signedIn: true, folderServerID: nil, asClip: true) == .clip)
        #expect(ClipSavePath.choose(signedIn: false, folderServerID: nil, asClip: true) == .queue(.signedOut))
        #expect(ClipSavePath.choose(signedIn: true, folderServerID: "5", asClip: false) == .online(folderServerID: "5"))
        // In-app +Card (never a clip) keeps queueing without a collection.
        #expect(ClipSavePath.choose(signedIn: true, folderServerID: nil) == .queue(.noCollection))
    }

    @Test func extensionChipsCanBeClearedBackToMyClips() {
        #expect(CollectionSelection.toggle("1", in: ["1"], allowsEmpty: true) == [])
        #expect(CollectionSelection.toggle("1", in: ["1"]) == ["1"])
        #expect(CollectionSelection.toggle("2", in: [], allowsEmpty: true) == ["2"])
    }

    @Test func queuedClipRemembersItIsAClip() throws {
        let draft = ClipDraft(fallbackURL: "https://example.com/a", title: "A")
        let payload = draft.payload(collectionID: nil, imageData: nil, isClip: true)
        #expect(payload.isClip)
        #expect(draft.payload(collectionID: nil, imageData: nil).isClip == false)

        let queued = SharedCardDTO(id: UUID(), title: "A", collectionID: nil, createdAt: Date(), isClip: true)
        let round = try JSONDecoder().decode(SharedCardDTO.self, from: JSONEncoder().encode(queued))
        #expect(round.isClip == true)

        let old = #"{"id":"\#(UUID().uuidString)","title":"T","description":"","urlString":"","bodyText":"","sourceAppRaw":"safari","createdAt":0}"#
        #expect(try JSONDecoder().decode(SharedCardDTO.self, from: Data(old.utf8)).isClip == nil)
    }
}

// MARK: - Share flow (ClipFlowModel in the extension)

@MainActor
@Suite(.serialized)
struct ClipShareFlowTests {
    private struct Offline: Error {}

    private func makeModel(inApp: Bool = false, signedIn: Bool = true,
                           create: @escaping @MainActor (BusinessRequest) async throws -> BusinessDTO,
                           queue: @escaping @MainActor (SharePayload) -> UUID = { _ in UUID() }) -> ClipFlowModel {
        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://example.com/x"),
            sharedCollections: [], inApp: inApp, signedIn: signedIn,
            queue: queue, uploadImage: { _ in "https://img.test/a.jpg" }, createCardRequest: create)
        model.phase = .preview
        model.collections = [ClipCollection(name: "Unfiled Cards", serverID: "1", localID: nil),
                             ClipCollection(name: "Reading", serverID: "2", localID: nil)]
        return model
    }

    private func encoded(_ request: BusinessRequest) throws -> [String: Any] {
        try object(JSONEncoder().encode(request))
    }

    @Test func nothingPickedSavesOnlineAsAClip() async throws {
        var sent: BusinessRequest?
        let model = makeModel(create: { sent = $0; return try dto(#"{"id":"90","title":"T"}"#) })
        model.selectedIDs = []

        await model.save()

        let body = try encoded(try #require(sent))
        #expect(body["clip"] as? Bool == true)
        #expect(body["folder_id"] == nil)
        #expect(model.savedAsClip)
        #expect(model.savedServerID == "90")
        #expect(model.viewCardID == nil)
        #expect(model.viewCollectionID == nil)
        #expect(model.phase == .saved)
    }

    @Test func pickedCollectionSavesARegularCard() async throws {
        var sent: BusinessRequest?
        let model = makeModel(create: { sent = $0; return try dto(#"{"id":"91","title":"T"}"#) })
        model.selectedIDs = ["2"]

        await model.save()

        let body = try encoded(try #require(sent))
        #expect(body["clip"] == nil)
        #expect(body["folder_id"] as? String == "2")
        #expect(model.savedAsClip == false)
        #expect(model.viewCardID == "91")
    }

    @Test func failedClipIsQueuedAsAClip() async {
        var queued: SharePayload?
        let model = makeModel(create: { _ in throw Offline() }, queue: { queued = $0; return UUID() })
        model.selectedIDs = []

        await model.save()

        #expect(queued?.isClip == true)
        #expect(queued?.collectionID == nil)
    }

    @Test func signedOutWithNothingPickedQueuesAClip() async {
        var queued: SharePayload?
        var calls = 0
        let model = makeModel(signedIn: false, create: { _ in calls += 1; throw Offline() },
                              queue: { queued = $0; return UUID() })
        model.selectedIDs = []

        await model.save()

        #expect(calls == 0)
        #expect(queued?.isClip == true)
        #expect(model.queuedMessage == ClipSavePath.queuedMessage)
    }

    @Test func extensionChipCanBeUnselected() {
        let model = makeModel(create: { _ in throw Offline() })
        model.selectedIDs = ["2"]
        model.toggle(model.collections[1])
        #expect(model.selectedIDs.isEmpty)
        #expect(model.savesAsClip)
    }

    // L8: in-app "+ Card" also defaults to My clips; picking a collection makes a True Card.
    @Test func inAppAddCardWithNothingPickedSavesAClip() async throws {
        var sent: BusinessRequest?
        let model = makeModel(inApp: true, create: { sent = $0; return try dto(#"{"id":"92","title":"T"}"#) })
        model.selectedIDs = []
        #expect(model.savesAsClip)

        await model.save()

        let body = try encoded(try #require(sent))
        #expect(body["clip"] as? Bool == true)
        #expect(body["folder_id"] == nil)
        #expect(model.savedAsClip)
        #expect(model.phase == .saved)
    }

    @Test func inAppAddCardWithAPickedCollectionSavesARegularCard() async throws {
        var sent: BusinessRequest?
        let model = makeModel(inApp: true, create: { sent = $0; return try dto(#"{"id":"93","title":"T"}"#) })
        model.selectedIDs = ["2"]

        await model.save()

        let body = try encoded(try #require(sent))
        #expect(body["clip"] == nil)
        #expect(body["folder_id"] as? String == "2")
        #expect(model.savedAsClip == false)
    }

    @Test func inAppChipCanBeUnselectedBackToMyClips() {
        let model = makeModel(inApp: true, create: { _ in throw Offline() })
        model.selectedIDs = ["2"]
        model.toggle(model.collections[1])
        #expect(model.selectedIDs.isEmpty)
        #expect(model.savesAsClip)
    }

    @Test func inAppQueuedClipNeverBecomesARegularCard() async {
        let store = AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false)
        let id = store.addClipCard(SharePayload(collectionID: nil, title: "Offline clip", description: "",
                                                urlString: "https://a.test/clip", bodyText: nil, imageData: nil,
                                                tags: [], isClip: true))
        #expect(store.cards.isEmpty)
        let pending = SharedInbox.loadPendingCards().first { $0.id == id }
        #expect(pending?.isClip == true)
        SharedInbox.retainPendingCards { $0.id != id }
    }
}

// MARK: - App store (My clips)

@MainActor
@Suite(.serialized)
struct MyClipsStoreTests {
    private struct Boom: Error {}

    private func makeStore(
        fetchClips: @escaping AppStore.ClipFetcher = { [] },
        setFolders: @escaping AppStore.FolderSetter = { _, _ in throw Boom() },
        createClip: @escaping AppStore.ClipCreator = { _ in throw Boom() },
        deleted: @escaping (String) -> Void = { _ in },
        deleteFails: Bool = false
    ) -> AppStore {
        AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false,
                 createFolder: { name, _, _ in Collection(name: name, cardCount: 0, serverID: "3") },
                 createCard: { _, _ in throw Boom() },
                 hasCredentials: { true },
                 deleteCardAPI: { id in deleted(id); if deleteFails { throw Boom() } },
                 fetchClips: fetchClips, setFoldersAPI: setFolders, createClipAPI: createClip)
    }

    private func clipJSON(_ id: String, _ title: String) -> String {
        #"{"id":"\#(id)","title":"\#(title)","clip_expires_at":"2026-12-31T10:20:30.000Z"}"#
    }

    @Test func loadClipsKeepsThemOutOfCollections() async throws {
        let clip = try dto(clipJSON("50", "Lamp"))
        let store = makeStore(fetchClips: { [clip] })
        let unfiled = store.addCollection(name: "Unfiled Cards", privacy: .private)

        await store.loadClips()

        #expect(store.clips.map(\.title) == ["Lamp"])
        #expect(store.clips.first?.serverID == "50")
        #expect(store.cards.isEmpty)
        #expect(store.cards(in: unfiled.id).isEmpty)
    }

    @Test func reconcileNeverStoresAClip() throws {
        let store = makeStore()
        store.reconcileCards([try dto(clipJSON("51", "Clip")), try dto(#"{"id":"52","title":"Card"}"#)])
        #expect(store.cards.map(\.title) == ["Card"])
    }

    @Test func promoteMovesTheClipIntoTheCollection() async throws {
        var calls: [(String, [String])] = []
        let clip = try dto(clipJSON("60", "Book"))
        let store = makeStore(fetchClips: { [clip] }, setFolders: { id, folders in
            calls.append((id, folders))
            return try dto(#"{"id":"60","title":"Book","folder_id":"3","folder_ids":["3","4"],"clip_expires_at":null}"#)
        })
        let reading = await store.addCollectionAwaitingServer(name: "Reading")
        await store.loadClips()

        let ok = await store.promoteClip(try #require(store.clips.first), folderServerIDs: ["3", "4"])

        #expect(ok)
        #expect(calls.count == 1 && calls[0].0 == "60" && calls[0].1 == ["3", "4"])
        #expect(store.clips.isEmpty)
        let card = try #require(store.cards.first { $0.serverID == "60" })
        #expect(card.isClip == false)
        #expect(card.folderServerIDs == ["3", "4"])
        #expect(store.cards(in: reading.id).map(\.serverID) == ["60"])
    }

    @Test func failedPromoteKeepsTheClip() async throws {
        let clip = try dto(clipJSON("61", "Kept"))
        let store = makeStore(fetchClips: { [clip] })
        await store.loadClips()

        let ok = await store.promoteClip(try #require(store.clips.first), folderServerIDs: ["3"])

        #expect(ok == false)
        #expect(store.clips.map(\.serverID) == ["61"])
        #expect(store.cards.isEmpty)
    }

    @Test func deleteClipRemovesItAtOnce() async throws {
        var deleted: [String] = []
        let clip = try dto(clipJSON("70", "Gone"))
        let store = makeStore(fetchClips: { [clip] }, deleted: { deleted.append($0) })
        await store.loadClips()

        await store.deleteClip(try #require(store.clips.first))

        #expect(store.clips.isEmpty)
        #expect(deleted == ["70"])
    }

    @Test func failedDeleteBringsTheClipBack() async throws {
        let clip = try dto(clipJSON("71", "Back"))
        let store = makeStore(fetchClips: { [clip] }, deleteFails: true)
        await store.loadClips()

        await store.deleteClip(try #require(store.clips.first))

        #expect(store.clips.map(\.serverID) == ["71"])
        #expect(store.errorMessage != nil)
    }

    @Test func queuedClipsStayOutOfCollectionsAndUploadAsClips() async throws {
        var sent: [BusinessRequest] = []
        let store = makeStore(createClip: { sent.append($0); return try dto(#"{"id":"80","title":"Q"}"#) })
        _ = store.addCollection(name: "Unfiled Cards", privacy: .private)
        let clipID = UUID(), cardID = UUID()
        SharedInbox.enqueueCard(SharedCardDTO(id: clipID, title: "Queued clip", urlString: "https://q.test",
                                              collectionID: nil, createdAt: Date(), isClip: true))
        SharedInbox.enqueueCard(SharedCardDTO(id: cardID, title: "Queued card", urlString: "https://c.test",
                                              collectionID: nil, createdAt: Date()))

        store.importPendingSharedCards()

        #expect(store.cards.contains { $0.title == "Queued card" })
        #expect(!store.cards.contains { $0.title == "Queued clip" })
        #expect(SharedInbox.loadPendingCards().map(\.id).contains(clipID))
        #expect(!SharedInbox.loadPendingCards().map(\.id).contains(cardID))

        await store.uploadPendingClips()

        let body = try object(JSONEncoder().encode(try #require(sent.first { $0.title == "Queued clip" })))
        #expect(body["clip"] as? Bool == true)
        #expect(body["folder_id"] == nil)
        #expect(!SharedInbox.loadPendingCards().map(\.id).contains(clipID))
    }
}
