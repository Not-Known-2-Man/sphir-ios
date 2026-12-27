//
//  AppStore.swift
//  Sphir
//
//  CoreData-backed repository for collections and cards. Views observe the
//  published struct projections; every mutation writes to CoreData, saves,
//  and refreshes the projections so state survives relaunches.
//

import SwiftUI
import CoreData
import Combine
import os

private let syncLog = Logger(subsystem: "com.Sphir", category: "sync")

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var collections: [Collection] = []
    @Published private(set) var cards: [Card] = []
    /// The user's temporary clips (GET /api/v1/clips), newest first. Kept in
    /// memory only: never in Core Data, so never in a collection.
    @Published private(set) var clips: [Card] = []
    /// Set when an operation fails; views present it as an alert.
    @Published var errorMessage: String?

    private let context: NSManagedObjectContext
    /// Timestamp of the last successful API sync (drives the 5-min refresh).
    private var lastSyncedAt: Date?

    /// Network seams (default to the real API services) so tests can hold a
    /// request in flight without touching the network.
    typealias FolderCreator = (_ name: String, _ description: String, _ privacy: String) async throws -> Collection
    typealias CardCreator = (_ card: Card, _ folderServerID: String?) async throws -> Card
    private let createFolder: FolderCreator
    private let createCard: CardCreator
    private let hasCredentials: () -> Bool
    typealias FolderFetcher = () async throws -> [Collection]
    typealias CardFetcher = () async throws -> [BusinessDTO]
    private let fetchFolders: FolderFetcher
    private let fetchRemoteCards: CardFetcher
    typealias CardUpdater = (_ serverID: String, _ card: Card) async throws -> Void
    typealias RemoteDeleter = (_ serverID: String) async throws -> Void
    /// Update that also carries an image change (replaced / removed).
    typealias CardImageUpdater = (_ serverID: String, _ card: Card, _ imageChange: CardImageChange) async throws -> Void
    private let updateCardAPI: CardUpdater
    private let updateCardImageAPI: CardImageUpdater
    /// Uploads a JPEG and returns the URL to store as the card's image.
    typealias ImageUploader = (_ jpeg: Data) async throws -> String
    private let uploadImage: ImageUploader
    private let deleteCardAPI: RemoteDeleter
    private let deleteFolderAPI: RemoteDeleter
    typealias ClipFetcher = () async throws -> [BusinessDTO]
    typealias FolderSetter = (_ serverID: String, _ folderServerIDs: [String]) async throws -> BusinessDTO
    typealias ClipCreator = @MainActor (BusinessRequest) async throws -> BusinessDTO
    private let fetchClips: ClipFetcher
    private let setFoldersAPI: FolderSetter
    private let createClipAPI: ClipCreator
    /// True while queued clips are being uploaded, so two syncs never POST them twice.
    private var isUploadingClips = false
    /// Wait between attempts to delete the server folder of a collection removed mid-create.
    private let orphanDeleteRetryDelay: Duration
    /// Collection creates still in flight (local id -> resulting folder id), so a
    /// card added meanwhile can wait for its folder. Entries are removed when done.
    private var pendingFolderCreates: [UUID: Task<String?, Never>] = [:]
    /// Cards whose upload is owned by a running pushNewCard or syncCards, so no
    /// second path POSTs the same card. Entries are removed when that path ends.
    private var inFlightCardUploads: Set<UUID> = []
    private let pendingPhotos: PendingPhotoQueue
    /// Edits and deletes the server does not have yet.
    private let pendingChanges: PendingChangeQueue
    private var isCompletingPhotos = false
    /// The running (or last) background completion; tests wait for it.
    private(set) var photoCompletion: Task<Void, Never>?
    private var photoCompletionRequested = false
    /// Cards with an edit on its way, so the edits of a card never overtake each other.
    private var sendingEdits: Set<UUID> = []
    private var sendingDeletes: Set<String> = []
    private var sendingFolderDeletes: Set<String> = []
    /// Edits the server rejected for what they say. Not sent again until the user edits the
    /// card or opens the app again.
    private var rejectedEdits: Set<UUID> = []
    /// Collections whose create failure was already shown, cleared on resetLocalData().
    private var reportedFolderCreateErrors: Set<UUID> = []
    /// When each card last reached the server, on a counter: a list requested before
    /// that is older than the card and must not overwrite or delete it.
    private var serverWriteCount = 0
    private var lastServerWrite: [UUID: Int] = [:]
    /// The same for deleted cards, by server id: an older list must not bring them back.
    private var lastServerDelete: [String: Int] = [:]
    private var lastServerFolderDelete: [String: Int] = [:]
    /// Bumped by resetLocalData(); a sync that started before a reset drops its API response.
    private var resetGeneration = 0

    init(
        context: NSManagedObjectContext = PersistenceController.shared.container.viewContext,
        seedIfEmpty: Bool = true,
        createFolder: @escaping FolderCreator = { name, description, privacy in
            try await CollectionAPIService.createCollection(name: name, description: description, privacy: privacy)
        },
        createCard: @escaping CardCreator = { card, folderServerID in
            try await CardAPIService.createCard(card, folderServerID: folderServerID)
        },
        hasCredentials: @escaping () -> Bool = { KeychainService.hasCredentials },
        fetchFolders: @escaping FolderFetcher = { try await CollectionAPIService.fetchCollections() },
        fetchCards: @escaping CardFetcher = { try await CardAPIService.fetchAllCards() },
        updateCardAPI: @escaping CardUpdater = { serverID, card in
            try await CardAPIService.updateCard(serverID: serverID, card: card)
        },
        updateCardImageAPI: @escaping CardImageUpdater = { serverID, card, change in
            try await CardAPIService.updateCard(serverID: serverID, card: card, imageChange: change)
        },
        deleteCardAPI: @escaping RemoteDeleter = { try await CardAPIService.deleteCard(serverID: $0) },
        deleteFolderAPI: @escaping RemoteDeleter = { try await CollectionAPIService.deleteCollection(serverID: $0) },
        orphanDeleteRetryDelay: Duration = .seconds(2),
        fetchClips: @escaping ClipFetcher = { try await CardAPIService.fetchClips() },
        setFoldersAPI: @escaping FolderSetter = { try await CardAPIService.setFolders(serverID: $0, folderIDs: $1) },
        createClipAPI: @escaping ClipCreator = { try await CardAPIService.createCard($0) },
        uploadImage: @escaping ImageUploader = { try await CardAPIService.uploadImage($0) },
        pendingPhotos: PendingPhotoQueue? = nil,
        pendingChanges: PendingChangeQueue? = nil
    ) {
        self.pendingChanges = pendingChanges ?? PendingChangeQueue(for: context)
        self.pendingPhotos = pendingPhotos ?? PendingPhotoQueue()
        self.uploadImage = uploadImage
        self.fetchClips = fetchClips
        self.setFoldersAPI = setFoldersAPI
        self.createClipAPI = createClipAPI
        self.context = context
        self.createFolder = createFolder
        self.createCard = createCard
        self.hasCredentials = hasCredentials
        self.fetchFolders = fetchFolders
        self.fetchRemoteCards = fetchCards
        self.updateCardAPI = updateCardAPI
        self.updateCardImageAPI = updateCardImageAPI
        self.deleteCardAPI = deleteCardAPI
        self.deleteFolderAPI = deleteFolderAPI
        self.orphanDeleteRetryDelay = orphanDeleteRetryDelay
        if seedIfEmpty { seedIfNeeded() }
        importPendingSharedCards()
        reload()
        publishCollectionsToSharedInbox()
    }

    // MARK: - Queries

    /// Cards belonging to a given collection (as primary or as an extra
    /// collection), newest first.
    func cards(in collectionID: UUID) -> [Card] {
        let serverID = collections.first { $0.id == collectionID }?.serverID
        return cards
            .filter { $0.isIn(collectionID: collectionID, serverID: serverID) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - Mutations

    @discardableResult
    func addCard(
        title: String,
        description: String,
        urlText: String,
        tagsText: String,
        type: CardType,
        source: CardSource,
        collectionID: UUID? = nil,
        imageData: Data? = nil,
        contentKind: ContentKind? = nil
    ) -> Card {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let card = Card(
            title: title,
            description: description,
            content: source == .url ? urlText : "",
            cardType: type,
            sourceApp: source.mappedSourceApp,
            imageData: imageData,
            tags: tags,
            collectionID: resolveCollectionID(collectionID),
            contentKind: contentKind
        )
        insert(card)
        save()
        reload()
        pushNewCard(card)
        return card
    }

    /// A card the user wrote themselves ("Write your own").
    @discardableResult
    func addOwnCard(title: String, description: String, content: String, tagsText: String,
                    collectionID: UUID? = nil, isPrivate: Bool = true,
                    contentKind: ContentKind? = nil) -> Card {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let card = Card(
            title: title,
            description: description,
            content: content,
            cardType: .originalScribe,
            sourceApp: .own,
            tags: tags,
            collectionID: resolveCollectionID(collectionID),
            isPrivate: isPrivate,
            contentKind: contentKind
        )
        insert(card)
        save()
        reload()
        pushNewCard(card)
        return card
    }

    /// A pasted-link clip that could not be created online (offline, signed
    /// out, API error): kept locally with its type, price and cover, and
    /// pushed by the normal sync. Returns the new card's local id.
    func addClipCard(_ payload: SharePayload) -> UUID {
        // A clip waits in the shared inbox for `uploadPendingClips`, never as a regular card.
        if payload.isClip {
            let queued = SharedCardDTO(
                id: UUID(), title: payload.title, description: payload.description,
                urlString: payload.urlString ?? "", bodyText: payload.bodyText ?? "",
                imageData: payload.imageData, collectionID: nil, createdAt: Date(),
                tags: payload.tags, cardTypeRaw: payload.cardTypeRaw, price: payload.price,
                site: payload.site, published: payload.published, imageURL: payload.imageURL,
                contentKindRaw: payload.contentKindRaw, isClip: true)
            SharedInbox.enqueueCard(queued)
            return queued.id
        }
        let dto = SharedCardDTO(
            id: UUID(), title: payload.title, description: payload.description,
            urlString: payload.urlString ?? "", bodyText: payload.bodyText ?? "",
            imageData: payload.imageData, collectionID: payload.collectionID, createdAt: Date(),
            tags: payload.tags, cardTypeRaw: payload.cardTypeRaw, price: payload.price,
            site: payload.site, published: payload.published, imageURL: payload.imageURL,
            contentKindRaw: payload.contentKindRaw)
        let card = Self.card(fromShared: dto, collectionID: resolveCollectionID(payload.collectionID))
        insert(card)
        save()
        reload()
        pushNewCard(card)
        return card.id
    }

    @discardableResult
    func addScreenshotCard(title: String, content: String, imageData: Data?, collectionID: UUID? = nil,
                           contentKind: ContentKind? = nil, pending: PendingPhoto? = nil) -> Card {
        addImageCard(
            title: title.isEmpty ? "Screenshot" : title,
            content: content,
            imageData: imageData,
            sourceApp: .screenshot,
            collectionID: collectionID,
            contentKind: contentKind,
            pending: pending
        )
    }

    @discardableResult
    func addPhotoCard(title: String, content: String, imageData: Data?, collectionID: UUID? = nil,
                      contentKind: ContentKind? = nil, pending: PendingPhoto? = nil) -> Card {
        addImageCard(
            title: title.isEmpty ? "Photo" : title,
            content: content,
            imageData: imageData,
            sourceApp: .photos,
            collectionID: collectionID,
            contentKind: contentKind,
            pending: pending
        )
    }

    @discardableResult
    private func addImageCard(
        title: String,
        content: String,
        imageData: Data?,
        sourceApp: SourceApp,
        collectionID: UUID?,
        contentKind: ContentKind? = nil,
        pending: PendingPhoto? = nil
    ) -> Card {
        let card = Card(
            title: title,
            content: content,
            cardType: .text,
            sourceApp: sourceApp,
            imageData: imageData,
            collectionID: resolveCollectionID(collectionID),
            contentKind: contentKind
        )
        pendingPhotos[card.id] = pending
        insert(card)
        save()
        reload()
        if pending?.textRead == false {
            // Read the text first, so the card is created with it.
            inFlightCardUploads.insert(card.id)
            Task {
                await readPendingText(card.id)
                inFlightCardUploads.remove(card.id)
                pushNewCard(card)
            }
        } else {
            pushNewCard(card)
        }
        return card
    }

    // MARK: - Photos completed after saving

    /// Completes the photo cards saved before the AI answered. Runs after uploads and
    /// syncs, so it only touches cards the server already has.
    /// Its own task: a sync neither waits for the AI nor cancels it.
    private func completePendingPhotos() {
        guard hasCredentials() else { return }
        photoCompletionRequested = true
        guard !isCompletingPhotos else { return }
        isCompletingPhotos = true
        photoCompletion = Task {
            defer { isCompletingPhotos = false }
            while photoCompletionRequested {
                photoCompletionRequested = false
                for id in pendingPhotos.ids {
                    guard await completePendingPhoto(id) else { return }
                }
            }
        }
    }

    /// False when there is no connection: the rest waits for the next sync.
    private func completePendingPhoto(_ id: UUID) async -> Bool {
        guard cdCard(id: id) != nil else { pendingPhotos[id] = nil; return true }
        guard !inFlightCardUploads.contains(id) else { return true }
        await readPendingText(id)
        guard let allowed = pendingPhotos.photosAllowed() else { return true }
        guard let entry = pendingPhotos[id], let card = cdCard(id: id).map(card(from:)), allowed,
              entry.isUntitled(card) || entry.isUndescribed(card),
              let jpeg = card.imageData.flatMap(ImageCompression.jpegForUpload) else {
            pendingPhotos[id] = nil
            return true
        }
        guard card.serverID != nil else { return true }

        let response: ScreenshotAIResponse
        do {
            response = try await pendingPhotos.recognize(jpeg)
        } catch is CancellationError {
            return false
        } catch NetworkError.transport(let error) {
            // After a timeout the photo may already have been sent.
            if (error as? URLError)?.code == .timedOut { pendingPhotos.countFailure(id) }
            return false
        } catch {
            pendingPhotos.countFailure(id)
            return true
        }
        guard response.ai else {
            pendingPhotos.countFailure(id)
            return true
        }
        // Re-read: the user may have edited or deleted the card meanwhile.
        guard let current = cdCard(id: id).map(self.card(from:)) else { pendingPhotos[id] = nil; return true }
        var completed = current
        if entry.isUntitled(current), !response.title.isEmpty { completed.title = response.title }
        if entry.isUndescribed(current), !response.description.isEmpty {
            completed.content = PhotoAI.joined(response.description, entry.details)
        }
        if entry.kindPicked != true { completed.contentKind = current.contentKind ?? response.contentKind }
        storeAndQueueEdit(completed)
        pendingPhotos[id] = nil
        return await sendEdit(id)
    }

    private func markServerWrite(_ id: UUID) {
        serverWriteCount += 1
        lastServerWrite[id] = serverWriteCount
    }

    /// Adds the on-device text to a card saved before it was read.
    private func readPendingText(_ id: UUID) async {
        guard var entry = pendingPhotos[id], !entry.textRead,
              let image = cdCard(id: id).map(card(from:))?.imageData.flatMap(UIImage.init(data:)) else { return }
        let text = await pendingPhotos.readText(image)
        guard var card = cdCard(id: id).map(card(from:)) else { return }
        let draft = PhotoAI.photoDraft(ocrText: text, defaultTitle: entry.title, metadata: entry.details)
        if entry.isUntitled(card) { card.title = draft.title }
        if entry.isUndescribed(card) { card.content = draft.content }
        storeEdits(card)
        entry.title = draft.title
        entry.content = draft.content
        entry.textRead = true
        pendingPhotos[id] = entry
    }

    /// Update the editable fields of an existing card. `imageChange` says whether the
    /// card's `imageURL` / `imageData` changed (replaced or removed); only then are they
    /// stored and sent, so a text-only edit never touches the image.
    /// `original` is the card as the edit screen opened it: a field the user left alone keeps
    /// its stored value, which a sync or the photo AI may have changed meanwhile.
    func updateCard(_ card: Card, from original: Card? = nil, imageChange: CardImageChange = .unchanged) {
        guard storeAndQueueEdit(card, from: original, imageChange: imageChange) else { return }
        Task { await sendEdit(card.id) }
    }

    /// Stores an edit and queues it until the server has it. False when the card is gone.
    /// A card that was never sent needs no queue: its upload sends what is stored.
    @discardableResult
    private func storeAndQueueEdit(_ card: Card, from original: Card? = nil, imageChange: CardImageChange = .unchanged) -> Bool {
        guard let stored = cdCard(id: card.id).map(self.card(from:)) else { return false }
        let serverID = stored.serverID ?? card.serverID
        let fields = Self.changedFields(from: original ?? stored, to: card, imageChange: imageChange)
        if !fields.isEmpty, serverID != nil || inFlightCardUploads.contains(card.id) {
            pendingChanges.addEdit(card.id, serverID: serverID, fields: fields)
            rejectedEdits.remove(card.id)
        }
        var card = card
        if !fields.contains("title") { card.title = stored.title }
        if !fields.contains("cardDescription") { card.description = stored.description }
        if !fields.contains("content") { card.content = stored.content }
        if !fields.contains("tagsJSON") { card.tags = stored.tags }
        if !fields.contains("isPrivate") { card.isPrivate = stored.isPrivate }
        if !fields.contains("contentKind") { card.contentKind = stored.contentKind }
        return storeEdits(card, imageChange: imageChange)
    }

    /// Core Data keys of the editable fields that differ.
    private static func changedFields(from old: Card, to new: Card, imageChange: CardImageChange) -> Set<String> {
        func visible(_ tags: [String]) -> [String] { tags.filter { !$0.hasPrefix("_") } }
        var fields: Set<String> = []
        if old.title != new.title { fields.insert("title") }
        if old.description != new.description { fields.insert("cardDescription") }
        if old.content != new.content { fields.insert("content") }
        if visible(old.tags) != visible(new.tags) { fields.insert("tagsJSON") }
        if old.isPrivate != new.isPrivate { fields.insert("isPrivate") }
        if old.contentKind != new.contentKind { fields.insert("contentKind") }
        if imageChange != .unchanged { fields.insert("imageURL") }
        return fields
    }

    /// Sends the card as it is now until the server has its last edit. A failed edit stays
    /// queued for the next sync. False when there is no connection.
    @discardableResult
    private func sendEdit(_ id: UUID) async -> Bool {
        guard !rejectedEdits.contains(id), sendingEdits.insert(id).inserted else { return true }
        defer { sendingEdits.remove(id) }
        while hasCredentials(), let edit = pendingChanges.edits[id] {
            guard let card = cdCard(id: id).map(card(from:)) else {
                pendingChanges.removeEdit(id)
                return true
            }
            // Still being created: the upload sends the edit when it ends.
            guard let serverID = card.serverID ?? edit.serverID else { return true }
            let fields = edit.fields.subtracting([PendingEdit.collections])
            let folderServerIDs = edit.fields.contains(PendingEdit.collections) ? serverCollections(of: card) : nil
            // Only waiting for a new collection: its create sends the edit when it ends.
            guard folderServerIDs != nil || !fields.isEmpty else { return true }
            do {
                if let folderServerIDs {
                    do {
                        _ = try await setFoldersAPI(serverID, folderServerIDs)
                        markServerWrite(id)
                        pendingChanges.setPreviousFolderIDs(folderServerIDs, for: id)
                    } catch where Self.isRejection(error) && pendingChanges.edits[id]?.revision == edit.revision {
                        // One of them is gone from the server: go back to the server's collections.
                        errorMessage = String(localized: "Couldn't change the collections of “\(card.title)”. Please try again.")
                        if let previous = edit.previousFolderIDs {
                            revertCardCollections(cardID: id, to: previous)
                        }
                    }
                    pendingChanges.removeFields([PendingEdit.collections], from: id, revision: edit.revision)
                }
                if !fields.isEmpty {
                    if fields.contains("imageURL") {
                        try await updateCardImageAPI(serverID, card, (card.imageURL ?? "").isEmpty ? .removed : .replaced)
                    } else {
                        try await updateCardAPI(serverID, card)
                    }
                    markServerWrite(id)
                    pendingChanges.removeFields(fields, from: id, revision: edit.revision)
                }
            } catch {
                // Edited again meanwhile: try once more with the new values.
                guard let latest = pendingChanges.edits[id], latest.revision != edit.revision else {
                    if pendingChanges.edits[id] != nil, Self.isRejection(error) {
                        rejectedEdits.insert(id)
                        errorMessage = String(localized: "Couldn't save your changes to “\(card.title)”. Edit the card and save it again.")
                    }
                    return !Self.isConnectionFailure(error)
                }
            }
        }
        return true
    }

    /// Deletes a queued card on the server. A failed delete stays queued until it works or a
    /// list no longer has the card. False when there is no connection.
    @discardableResult
    private func sendDelete(_ serverID: String) async -> Bool {
        guard hasCredentials(), pendingChanges.deletes.contains(serverID),
              sendingDeletes.insert(serverID).inserted else { return true }
        defer { sendingDeletes.remove(serverID) }
        do {
            try await deleteCardAPI(serverID)
        } catch {
            return !Self.isConnectionFailure(error)
        }
        deleteIsDone(serverID)
        return true
    }

    private func deleteIsDone(_ serverID: String) {
        serverWriteCount += 1
        lastServerDelete[serverID] = serverWriteCount
        pendingChanges.removeDelete(serverID)
    }

    /// Refused for its content, so sending the same again cannot work. A missing card (404)
    /// is left to the next list, and these others can work later.
    private static func isRejection(_ error: Error) -> Bool {
        guard case NetworkError.server(let status, _) = error else { return false }
        return (400..<500).contains(status) && ![401, 404, 408, 429].contains(status)
    }

    private static func isConnectionFailure(_ error: Error) -> Bool {
        if case NetworkError.transport = error { return true }
        return error is CancellationError
    }

    /// The server created a card. One the user deleted meanwhile is deleted there too,
    /// and an edit made meanwhile is sent.
    private func cardWasCreated(_ id: UUID, serverID: String) {
        guard let object = cdCard(id: id) else {
            // A list may have brought it back before its id was known here.
            if let copy = cdCard(serverID: serverID) { context.delete(copy) }
            pendingChanges.addDelete(serverID)
            Task { await sendDelete(serverID) }
            return
        }
        object.setValue(serverID, forKey: "serverID")
        object.setValue(SyncStatus.synced.rawValue, forKey: "syncStatus")
        markServerWrite(id)
        Task { await sendEdit(id) }
    }

    /// Stores the editable fields on this device only. False when the card is gone.
    @discardableResult
    private func storeEdits(_ card: Card, imageChange: CardImageChange = .unchanged) -> Bool {
        guard let object = cdCard(id: card.id) else { return false }
        object.setValue(card.title, forKey: "title")
        object.setValue(card.description, forKey: "cardDescription")
        object.setValue(card.content, forKey: "content")
        object.setValue(encodeTags(card.tags), forKey: "tagsJSON")
        object.setValue(card.isPrivate, forKey: "isPrivate")
        object.setValue(card.contentKind?.rawValue, forKey: "contentKind")
        if imageChange != .unchanged {
            object.setValue(card.imageURL, forKey: "imageURL")
            object.setValue(card.imageData, forKey: "imageData")
        }
        save()
        reload()
        return true
    }

    func deleteCard(id: UUID) {
        guard let object = cdCard(id: id) else { return }
        let serverID = object.value(forKey: "serverID") as? String
        if let serverID { pendingChanges.addDelete(serverID) }
        pendingChanges.removeEdit(id)
        context.delete(object)
        save()
        reload()

        if let serverID { Task { await sendDelete(serverID) } }
    }

    @discardableResult
    func addCollection(name: String, description: String = "", privacy: CollectionPrivacy) -> Collection {
        let collection = Collection(name: name, description: description, cardCount: 0, privacy: privacy)
        insert(collection)                 // CoreData first — instant UI update
        save()
        reload()
        publishCollectionsToSharedInbox()
        pushNewCollection(collection)      // then push to the API (if logged in)
        return collection
    }

    /// Like addCollection, but waits for the folder to exist on the API (when
    /// signed in and online) so the result carries its server id.
    func addCollectionAwaitingServer(name: String) async -> Collection {
        let created = addCollection(name: name, privacy: .private)
        if let create = pendingFolderCreates[created.id] { _ = await create.value }
        return collections.first { $0.id == created.id } ?? created
    }

    /// The user's default "Unfiled Cards" collection, once known.
    var defaultCollection: Collection? { collections.first { $0.isDefault } }

    /// The API refuses to delete or rename the default collection with a 409.
    nonisolated static func isDefaultCollectionConflict(_ error: Error) -> Bool {
        if case NetworkError.server(let status, _) = error { return status == 409 }
        return false
    }

    /// Delete a collection locally, then on the backend. The default
    /// collection can't be deleted.
    func deleteCollection(id: UUID) {
        guard collections.first(where: { $0.id == id })?.isDefault != true else { return }
        let serverID = collections.first(where: { $0.id == id })?.serverID
        if let serverID { pendingChanges.addFolderDelete(serverID) }
        if let object = cdCollection(id: id) {
            detachCards(fromCollection: id, serverID: object.value(forKey: "serverID") as? String)
            context.delete(object)
            save()
            reload()
            publishCollectionsToSharedInbox()
        }
        guard let serverID else { return }
        Task {
            await sendFolderDelete(serverID)
            // The server kept it (it is the default): show the real list again.
            if !pendingChanges.folderDeletes.contains(serverID), lastServerFolderDelete[serverID] == nil {
                await syncCollections()
            }
        }
    }

    /// Like `sendDelete`, for a collection. The default one is refused for good.
    @discardableResult
    private func sendFolderDelete(_ serverID: String) async -> Bool {
        guard hasCredentials(), pendingChanges.folderDeletes.contains(serverID),
              sendingFolderDeletes.insert(serverID).inserted else { return true }
        defer { sendingFolderDeletes.remove(serverID) }
        do {
            try await deleteFolderAPI(serverID)
        } catch where Self.isDefaultCollectionConflict(error) {
            pendingChanges.removeFolderDelete(serverID)
            return true
        } catch {
            return !Self.isConnectionFailure(error)
        }
        folderDeleteIsDone(serverID)
        return true
    }

    private func folderDeleteIsDone(_ serverID: String) {
        serverWriteCount += 1
        lastServerFolderDelete[serverID] = serverWriteCount
        pendingChanges.removeFolderDelete(serverID)
    }

    /// Cards and collections that exist only on this device (offline or never
    /// uploaded), plus cards with an edit the server does not have. A pending
    /// delete is not counted: losing it brings the card back, so nothing is lost.
    var unsyncedItemCount: Int {
        let cards = fetchCards().filter {
            ($0.value(forKey: "syncStatus") as? String) == SyncStatus.offline.rawValue
                || ($0.value(forKey: "serverID") as? String) == nil
                || ($0.value(forKey: "id") as? UUID).map { pendingChanges.edits[$0] != nil } == true
        }.count
        let collections = fetchCollections().filter {
            ($0.value(forKey: "serverID") as? String) == nil
        }.count
        return cards + collections
    }

    /// Wipes all collections and cards from this store's Core Data context,
    /// clears in-flight sync sets, and reloads published projections so in-memory
    /// state is empty.
    func resetLocalData() {
        resetGeneration += 1
        pendingFolderCreates.values.forEach { $0.cancel() }
        pendingFolderCreates.removeAll()
        inFlightCardUploads.removeAll()
        lastSyncedAt = nil
        clips = []
        pendingPhotos.removeAll()
        pendingChanges.removeAll()
        rejectedEdits.removeAll()
        reportedFolderCreateErrors.removeAll()
        lastServerWrite.removeAll()
        lastServerDelete.removeAll()
        lastServerFolderDelete.removeAll()

        for entity in ["CDCard", "CDCollection"] {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            if let objects = try? context.fetch(request) {
                for object in objects {
                    context.delete(object)
                }
            }
        }
        try? context.save()
        reload()
        SharedInbox.clearPendingCards()
        publishCollectionsToSharedInbox()
    }

    /// Drop a collection that is about to be deleted from its cards, so none
    /// points at it: each card falls back to its next collection, or to
    /// the default collection (Unfiled Cards) when it has none left.
    private func detachCards(fromCollection id: UUID, serverID: String?) {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCard")
        for card in (try? context.fetch(request)) ?? [] {
            let memberships = decodeTags(card.value(forKey: "folderIDsJSON") as? String)
            let remaining = memberships.filter { $0 != serverID && $0 != id.uuidString }
            guard (card.value(forKey: "collectionID") as? UUID) == id || remaining != memberships else { continue }
            card.setValue(encodeTags(remaining), forKey: "folderIDsJSON")
            if (card.value(forKey: "collectionID") as? UUID) == id {
                card.setValue(primaryCollectionID(for: remaining) ?? defaultCollection?.id, forKey: "collectionID")
            }
            // A move not confirmed by the server is sent again without this collection.
            if let cardID = card.value(forKey: "id") as? UUID, let edit = pendingChanges.edits[cardID],
               edit.fields.contains(PendingEdit.collections) {
                pendingChanges.addEdit(cardID, serverID: edit.serverID, fields: [PendingEdit.collections])
            }
        }
    }

    // MARK: - Collections API sync

    /// Fetch folders from the API, wipe all local CoreData collections, and
    /// insert the fresh API response. This prevents duplicates from stale cache
    /// or seed data — MySQL is the single source of truth.
    func syncCollections() async {
        guard hasCredentials() else { return }
        let generation = resetGeneration
        
        // 1. Upload local collections that haven't been synced yet
        // Objects are re-fetched by id after every await: one deleted meanwhile is skipped.
        let unsyncedIDs = fetchCollections().compactMap { object -> UUID? in
            (object.value(forKey: "serverID") as? String) == nil ? object.value(forKey: "id") as? UUID : nil
        }
        for id in unsyncedIDs {
            // A create already in flight (just added) is awaited, never repeated.
            if let pending = pendingFolderCreates[id] {
                _ = await pending.value
                continue
            }
            guard let object = cdCollection(id: id), (object.value(forKey: "serverID") as? String) == nil else { continue }
            let name = object.value(forKey: "name") as? String ?? ""
            let desc = object.value(forKey: "collectionDescription") as? String ?? ""
            let privacy = object.value(forKey: "privacy") as? String ?? "private"
            // Registered like a push, so an overlapping sync or a card waits for it.
            _ = await startFolderCreate(id: id, name: name, description: desc, privacy: privacy).value
        }
        save()
        
        // 2. Fetch and reconcile
        do {
            for serverID in pendingChanges.folderDeletes {
                guard await sendFolderDelete(serverID) else { break }
            }
            let requestedAt = serverWriteCount
            let waitingDeletes = pendingChanges.folderDeletes
            let listed = try await fetchFolders()
            guard generation == resetGeneration else { return }
            // Deleted here: waiting to be sent, or sent after this list was requested.
            let remote = listed.filter { collection in
                guard let id = collection.serverID else { return true }
                return !pendingChanges.folderDeletes.contains(id) && (lastServerFolderDelete[id] ?? 0) <= requestedAt
            }
            // Already gone from the server: nothing left to delete.
            waitingDeletes.subtracting(listed.compactMap(\.serverID)).forEach(folderDeleteIsDone)
            
            let existingCollections = fetchCollections()
            var existingByServerID: [String: NSManagedObject] = [:]
            for object in existingCollections {
                if let sID = object.value(forKey: "serverID") as? String {
                    existingByServerID[sID] = object
                }
            }
            
            let remoteServerIDs = Set(remote.compactMap { $0.serverID })
            
            // Delete local synced collections that are no longer on the server
            for (sID, object) in existingByServerID {
                if !remoteServerIDs.contains(sID) {
                    context.delete(object)
                }
            }
            
            // Update fields of existing collections (preserving local UUID/id) or insert new ones
            for collection in remote {
                if let sID = collection.serverID, let existingObject = existingByServerID[sID] {
                    existingObject.setValue(collection.name, forKey: "name")
                    existingObject.setValue(collection.description, forKey: "collectionDescription")
                    existingObject.setValue(collection.privacy.rawValue, forKey: "privacy")
                    existingObject.setValue(collection.isDefault, forKey: "isDefault")
                } else {
                    insert(collection)
                }
            }
            save()
            reload()
            publishCollectionsToSharedInbox()
        } catch {
            // Offline / unreachable → keep the cached collections.
        }
    }

    private func pushNewCollection(_ collection: Collection) {
        guard hasCredentials() else { return }
        _ = startFolderCreate(id: collection.id, name: collection.name,
                              description: collection.description, privacy: collection.privacy.rawValue)
    }

    /// Create the folder for a local collection and record it in
    /// `pendingFolderCreates` until it ends (success or failure).
    @discardableResult
    private func startFolderCreate(id: UUID, name: String, description: String, privacy: String) -> Task<String?, Never> {
        let generation = resetGeneration
        let task = Task { () -> String? in
            defer { pendingFolderCreates[id] = nil }
            do {
                let remote = try await createFolder(name, description, privacy)
                if let serverID = remote.serverID, let object = cdCollection(id: id) {
                    object.setValue(serverID, forKey: "serverID")
                    collectionWasCreated(id, serverID: serverID)
                    save()
                    reload()
                    return serverID
                }
                if let serverID = remote.serverID, cdCollection(id: id) == nil {
                    // The collection was deleted while the create was in flight:
                    // remove the folder just created so it is not orphaned.
                    if hasCredentials() { await deleteOrphanFolder(serverID) }
                }
            } catch NetworkError.server(let status, _) where ![401, 408, 429].contains(status) {
                if generation == resetGeneration, cdCollection(id: id) != nil,
                   reportedFolderCreateErrors.insert(id).inserted {
                    errorMessage = String(localized: "Couldn't create the collection “\(name)”. It stays on this iPhone and Sphir will try again. You can also delete it.")
                }
            } catch {
                // Stays local; a later sync/retry will reconcile it.
            }
            return nil
        }
        pendingFolderCreates[id] = task
        return task
    }

    /// Delete a server folder whose local collection is gone. Tries up to 3 times,
    /// then logs and leaves it to the next sync.
    private func deleteOrphanFolder(_ serverID: String) async {
        let attempts = 3
        let generation = resetGeneration
        for attempt in 1...attempts {
            do {
                try await deleteFolderAPI(serverID)
                return
            } catch {
                if attempt == attempts {
                    if generation == resetGeneration { pendingChanges.addFolderDelete(serverID) }
                    syncLog.error("Orphan folder \(serverID, privacy: .public) not deleted after \(attempts) attempts: \(error.localizedDescription, privacy: .public)")
                    return
                }
                try? await Task.sleep(for: orphanDeleteRetryDelay)
            }
        }
    }

    // MARK: - Cards API sync

    /// Fetch cards from the API, wipe all local CoreData cards, and insert the
    /// fresh API response. Must run after syncCollections() so folder lookups
    /// by serverID resolve against the freshly inserted collections.
    func syncCards() async {
        guard hasCredentials() else { return }
        let generation = resetGeneration
        
        // 1. Upload local cards that are offline or haven't been synced yet
        // Objects are re-fetched by id after every await: one deleted meanwhile is skipped.
        let pendingIDs = fetchCards().compactMap { object -> UUID? in
            let status = object.value(forKey: "syncStatus") as? String
            let serverID = object.value(forKey: "serverID") as? String
            return status == SyncStatus.offline.rawValue || serverID == nil ? object.value(forKey: "id") as? UUID : nil
        }
        for id in pendingIDs {
            // A card another push/sync is uploading right now is not ours to POST.
            guard !inFlightCardUploads.contains(id), let object = cdCard(id: id) else { continue }
            let status = object.value(forKey: "syncStatus") as? String
            guard status == SyncStatus.offline.rawValue || (object.value(forKey: "serverID") as? String) == nil else { continue }
            inFlightCardUploads.insert(id)
            defer { inFlightCardUploads.remove(id) }
            do {
                await readPendingText(id)
                try await uploadPhotoIfNeeded(cardID: id)
                guard let object = cdCard(id: id) else { continue }
                let card = card(from: object)
                let folderServerID = card.collectionID
                    .flatMap { cdCollection(id: $0)?.value(forKey: "serverID") as? String }
                pendingChanges.removeUncreatedEdit(id)   // sent with the card itself
                let remote = try await createCard(card, folderServerID)
                guard generation == resetGeneration else { return }
                if let remoteServerID = remote.serverID { cardWasCreated(id, serverID: remoteServerID) }
            } catch {
                // Skip if upload fails; keep it local/offline
            }
        }
        save()
        reload()   // uploads must show even when the fetch below fails
        
        // 2. Deletes the server does not have yet
        for serverID in pendingChanges.deletes {
            guard await sendDelete(serverID) else { break }
        }

        // 3. Fetch and reconcile, then send the waiting edits: this way an old edit
        // carries what changed elsewhere in the fields the user did not touch.
        do {
            let requestedAt = serverWriteCount
            let waitingDeletes = pendingChanges.deletes
            var remote = try await fetchRemoteCards()
            // A card deleted elsewhere while the pages were read shifts the rest, so a list of
            // several pages can miss one that exists. Only a card missing twice is gone.
            let listed = Set(remote.compactMap(\.serverID))
            let known = waitingDeletes.union(cards.compactMap(\.serverID))
            var unconfirmed = Set<String>()
            if remote.count >= 100, !known.isSubset(of: listed) {
                if let again = try? await fetchRemoteCards() {
                    remote += again.filter { !listed.contains($0.serverID ?? "") }
                } else {
                    unconfirmed = known.subtracting(listed)
                }
            }
            guard generation == resetGeneration else { return }
            reconcileCards(remote, requestedAt: requestedAt, unconfirmed: unconfirmed)
            // Already gone from the server: nothing left to delete.
            waitingDeletes.subtracting(remote.compactMap(\.serverID)).subtracting(unconfirmed).forEach(deleteIsDone)
            for id in pendingChanges.edits.keys {
                guard await sendEdit(id) else { break }
            }
        } catch {
            // Offline / unreachable → keep the cached cards.
        }
        completePendingPhotos()
    }

    /// Push a just-created card to the API: mark syncing, then synced/offline.
    /// Resolves the collection's MySQL serverID on the main actor before entering
    /// the async Task so the POST body carries the correct folder_id.
    private func pushNewCard(_ card: Card) {
        guard hasCredentials() else { return }
        let generation = resetGeneration
        setSyncStatus(.syncing, for: card.id)
        inFlightCardUploads.insert(card.id)
        // A collection without a folder id yet: wait for its in-flight create, or
        // (no create / it failed) stay offline so syncCards uploads the card later
        // with its folder instead of dropping it in Uncategorized. The card is
        // re-read after every wait: deleted -> never POSTed; edits and collection
        // changes made meanwhile are what gets sent.
        Task {
            defer { inFlightCardUploads.remove(card.id) }
            do {
                try await uploadPhotoIfNeeded(cardID: card.id)
            } catch {
                setSyncStatus(.offline, for: card.id)
                return
            }
            while true {
                guard let object = cdCard(id: card.id) else { return }
                let current = self.card(from: object)
                let collection = current.collectionID.flatMap { cdCollection(id: $0) }
                let folderServerID = collection?.value(forKey: "serverID") as? String
                if folderServerID == nil, collection != nil {
                    if let pending = current.collectionID.flatMap({ pendingFolderCreates[$0] }) {
                        _ = await pending.value
                        continue
                    }
                    setSyncStatus(.offline, for: card.id)
                    return
                }
                do {
                    pendingChanges.removeUncreatedEdit(card.id)   // sent with the card itself
                    let remote = try await createCard(current, folderServerID)
                    guard generation == resetGeneration else { return }
                    if let serverID = remote.serverID {
                        cardWasCreated(card.id, serverID: serverID)
                        save()
                        reload()
                        inFlightCardUploads.remove(card.id)
                        completePendingPhotos()
                    }
                } catch {
                    setSyncStatus(.offline, for: card.id)
                }
                return
            }
        }
    }

    /// Uploads the picture of a photo or screenshot card that has no image URL yet and
    /// stores the URL on the card, so a retry never uploads it twice. Throws when the
    /// upload should be retried later; an image the server refuses is skipped, so the
    /// card itself still gets created.
    private func uploadPhotoIfNeeded(cardID: UUID) async throws {
        guard let object = cdCard(id: cardID) else { return }
        let card = card(from: object)
        guard card.sourceApp == .photos || card.sourceApp == .screenshot,
              (card.imageURL ?? "").isEmpty,
              let imageData = card.imageData,
              let jpeg = ImageCompression.jpegForUpload(imageData) else { return }
        let url: String
        do {
            url = try await uploadImage(jpeg)
        } catch NetworkError.server(let status, _) where (400..<500).contains(status) && ![408, 429].contains(status) {
            return
        }
        // Deleted, or its image changed, while uploading: leave it as it is now.
        guard let object = cdCard(id: cardID), object.value(forKey: "imageData") as? Data == imageData else { return }
        object.setValue(url, forKey: "imageURL")
        save()
        reload()
    }

    private func setSyncStatus(_ status: SyncStatus, for id: UUID) {
        guard let object = cdCard(id: id) else { return }
        object.setValue(status.rawValue, forKey: "syncStatus")
        save()
        reload()
    }

    /// Files the card in these collections only (primary first), here at once and
    /// on the server when it can be reached.
    func setCardCollections(cardID: UUID, collectionIDs: [UUID]) {
        let keys = collectionIDs.compactMap { id in
            cdCollection(id: id).map { $0.value(forKey: "serverID") as? String ?? id.uuidString }
        }
        guard !keys.isEmpty, let object = cdCard(id: cardID) else { return }
        let serverID = object.value(forKey: "serverID") as? String
        var current = decodeTags(object.value(forKey: "folderIDsJSON") as? String)
        if current.isEmpty, let primary = (object.value(forKey: "collectionID") as? UUID).flatMap(cdCollection(id:)) {
            // A card created here has no list until the next sync: it is in its primary collection.
            current = [primary.value(forKey: "serverID") as? String].compactMap { $0 }
        }
        pendingChanges.addEdit(cardID, serverID: serverID, fields: [PendingEdit.collections], previousFolderIDs: current)
        rejectedEdits.remove(cardID)
        applyCardCollections(cardID: cardID, folderServerIDs: keys)
        Task { await sendEdit(cardID) }
    }

    private func revertCardCollections(cardID: UUID, to previous: [String]) {
        let remaining = previous.filter { cdCollection(serverID: $0) != nil }
        if !remaining.isEmpty {
            applyCardCollections(cardID: cardID, folderServerIDs: remaining)
        } else if let defaultServerID = defaultCollection?.serverID {
            applyCardCollections(cardID: cardID, folderServerIDs: [defaultServerID])
        } else if let object = cdCard(id: cardID) {
            object.setValue(encodeTags([]), forKey: "folderIDsJSON")
            object.setValue(defaultCollection?.id, forKey: "collectionID")
            save()
            reload()
        }
    }

    /// The card's collections as the server knows them, without the ones that no longer
    /// exist (none means the default one). nil while one is still to be created there.
    private func serverCollections(of card: Card) -> [String]? {
        guard !card.folderServerIDs.contains(where: { UUID(uuidString: $0).flatMap(cdCollection(id:)) != nil }) else { return nil }
        return card.folderServerIDs.filter { cdCollection(serverID: $0) != nil }
    }

    /// The server created a collection: the cards moved to it meanwhile use its id there.
    private func collectionWasCreated(_ id: UUID, serverID: String) {
        for card in fetchCards() {
            let keys = decodeTags(card.value(forKey: "folderIDsJSON") as? String)
            guard keys.contains(id.uuidString) else { continue }
            card.setValue(encodeTags(keys.map { $0 == id.uuidString ? serverID : $0 }), forKey: "folderIDsJSON")
            if let cardID = card.value(forKey: "id") as? UUID { Task { await sendEdit(cardID) } }
        }
    }

    /// Store the card's collections (primary first) locally, and
    /// point its local primary at the first one known on this device.
    func applyCardCollections(cardID: UUID, folderServerIDs: [String]) {
        guard let object = cdCard(id: cardID) else { return }
        object.setValue(encodeTags(folderServerIDs), forKey: "folderIDsJSON")
        object.setValue(primaryCollectionID(for: folderServerIDs), forKey: "collectionID")
        save()
        reload()
    }

    /// Local id of the first collection in `folderServerIDs` that exists on
    /// this device (the API lists the primary first); nil when none does.
    private func primaryCollectionID(for folderServerIDs: [String]) -> UUID? {
        folderServerIDs.lazy
            .compactMap { (self.cdCollection(serverID: $0) ?? UUID(uuidString: $0).flatMap(self.cdCollection(id:)))?.value(forKey: "id") as? UUID }
            .first
    }

    // MARK: - Combined sync

    /// Pull collections then cards from the API (order matters so cards can be
    /// filed under their folders).
    func syncFromAPI() async {
        guard KeychainService.hasCredentials else { return }
        await syncCollections()
        await syncCards()
        await uploadPendingClips()
        await loadClips()
        lastSyncedAt = Date()
    }

    /// Re-sync only if it's been more than 5 minutes (used on foreground).
    func syncIfNeeded() async {
        guard KeychainService.hasCredentials else { return }
        if let last = lastSyncedAt, Date().timeIntervalSince(last) < 300 { return }
        await syncFromAPI()
    }

    // MARK: - Share Extension Bridge

    func publishCollectionsToSharedInbox() {
        SharedInbox.saveCollections(Self.sharedCollections(from: collections))
    }

    /// What the extension sees: each collection with its API folder id, so it
    /// no longer has to match folders by name.
    nonisolated static func sharedCollections(from collections: [Collection]) -> [SharedCollectionDTO] {
        collections.map { SharedCollectionDTO(id: $0.id, name: $0.name, serverID: $0.serverID) }
    }

    /// A queued clip as a card: keeps the type, price and cover URL the clip
    /// flow queued; older queued cards (no type) stay plain text.
    nonisolated static func card(fromShared dto: SharedCardDTO, collectionID: UUID?) -> Card {
        let isLink = !dto.urlString.isEmpty
        return Card(
            title: dto.title.isEmpty ? (isLink ? "Shared Link" : "Shared Text") : dto.title,
            description: dto.description,
            content: isLink ? dto.urlString : dto.bodyText,
            cardType: dto.cardTypeRaw.flatMap(CardType.init(rawValue:)) ?? .text,
            sourceApp: SourceApp(rawValue: dto.sourceAppRaw) ?? .safari,
            imageURL: dto.imageURL,
            imageData: dto.imageData,
            price: dto.price ?? "",
            site: dto.site ?? "",
            published: dto.published ?? "",
            tags: dto.tags ?? [],
            collectionID: collectionID,
            contentKind: ContentKind(apiValue: dto.contentKindRaw)
        )
    }

    /// Files the cards the extension queued. Queued clips stay in the inbox
    /// until `uploadPendingClips` creates them in My clips.
    func importPendingSharedCards() {
        let pending = SharedInbox.loadPendingCards().filter { $0.isClip != true }
        guard !pending.isEmpty else { return }

        for dto in pending {
            insert(Self.card(fromShared: dto, collectionID: resolveCollectionID(dto.collectionID)))
        }
        let imported = Set(pending.map(\.id))
        SharedInbox.retainPendingCards { !imported.contains($0.id) }
        save()
        reload()
    }

    // MARK: - My clips

    /// Creates the clips the extension queued (offline or signed out) as
    /// temporary clips; each leaves the inbox once the API has it.
    func uploadPendingClips() async {
        guard hasCredentials(), !isUploadingClips else { return }
        let queued = SharedInbox.loadPendingCards().filter { $0.isClip == true }
        guard !queued.isEmpty else { return }
        isUploadingClips = true
        defer { isUploadingClips = false }
        var uploaded = Set<UUID>()
        for dto in queued {
            let card = Self.card(fromShared: dto, collectionID: nil)
            if (try? await createClipAPI(BusinessRequest(card: card, clip: true))) != nil {
                uploaded.insert(dto.id)
            }
        }
        if !uploaded.isEmpty { SharedInbox.retainPendingCards { !uploaded.contains($0.id) } }
    }

    /// Refreshes My clips from the API; keeps the current list when it fails.
    func loadClips() async {
        guard hasCredentials() else { return }
        let generation = resetGeneration
        guard let remote = try? await fetchClips(), generation == resetGeneration else { return }
        clips = remote.filter { $0.clipExpiresAt != nil }.map { $0.toCard() }
    }

    /// "Save to collection(s)": files the clip in these collections (primary
    /// first). It leaves My clips and becomes a regular card. False (nothing
    /// changed) when the API refuses.
    func promoteClip(_ clip: Card, folderServerIDs: [String]) async -> Bool {
        guard hasCredentials(), let serverID = clip.serverID, !folderServerIDs.isEmpty else { return false }
        guard let dto = try? await setFoldersAPI(serverID, folderServerIDs) else { return false }
        clips.removeAll { $0.serverID == serverID }
        guard cdCard(serverID: serverID) == nil else { return true }
        var card = dto.toCard()
        card.clipExpiresAt = nil
        if card.folderServerIDs.isEmpty { card.folderServerIDs = folderServerIDs }
        card.collectionID = primaryCollectionID(for: card.folderServerIDs)
        insert(card)
        save()
        reload()
        return true
    }

    /// Sphir Clip opened from My clips: saves the user's edits first (the card is still
    /// a clip if that fails), then files it in the collections, which makes it a regular card.
    func saveClip(_ clip: Card, edited: Card, imageChanged: Bool, folderServerIDs: [String]) async -> Bool {
        guard hasCredentials(), let serverID = clip.serverID, !folderServerIDs.isEmpty else { return false }
        do {
            try await updateCardImageAPI(serverID, edited, imageChanged ? .replaced : .unchanged)
        } catch {
            return false
        }
        return await promoteClip(clip, folderServerIDs: folderServerIDs)
    }

    /// "Delete clip": gone from the list at once; it comes back if the API fails.
    func deleteClip(_ clip: Card) async {
        guard let serverID = clip.serverID, let index = clips.firstIndex(where: { $0.serverID == serverID }) else { return }
        clips.remove(at: index)
        do {
            try await deleteCardAPI(serverID)
        } catch {
            clips.insert(clip, at: min(index, clips.count))
            errorMessage = String(localized: "Couldn't delete the clip. Please try again.")
        }
    }

    // MARK: - Seeding

    private func seedIfNeeded() {
        // Sample data exists only for the mock UI-test experience. Never seed
        // in real mode: after sign-up, syncCollections uploads every local
        // collection without a serverID, which would push the samples into
        // the user's real account.
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("UITEST") || args.contains("LOGGED_OUT") else { return }

        #if DEBUG
        // Under UI tests, CoreData persists across test runs on the simulator.
        // Reset to deterministic state so every test sees identical mock data.
        if ProcessInfo.processInfo.arguments.contains("UITEST") {
            fetchCards().forEach { context.delete($0) }
            fetchCollections().forEach { context.delete($0) }
            save()
        }
        #endif

        guard fetchCollections().isEmpty else { return }
        for mock in Collection.mockCollections {
            insert(mock)
            for card in Card.seededCards(for: mock) {
                insert(card)
            }
        }
        save()
    }

    /// Reconciles local CoreData cards against a remote card list.
    /// `requestedAt` is the write count when the list was requested; cards written to the
    /// server after it keep their local state until the next list.
    /// `unconfirmed` are cards missing from the list that may still exist: they stay.
    func reconcileCards(_ remote: [BusinessDTO], requestedAt: Int? = nil, unconfirmed: Set<String> = []) {
        let localCards = fetchCards()
        func isNewerThanList(_ object: NSManagedObject) -> Bool {
            guard let requestedAt, let id = object.value(forKey: "id") as? UUID, let write = lastServerWrite[id] else { return false }
            return write > requestedAt
        }
        var remoteServerIDs = Set<String>()
        
        // A clip is never a collection card (get_businesses should not send one).
        for dto in remote where dto.clipExpiresAt == nil {
            guard let remoteID = dto.serverID else { continue }
            remoteServerIDs.insert(remoteID)
            // Deleted here: waiting to be sent, or sent after this list was requested.
            if pendingChanges.deletes.contains(remoteID) { continue }
            if let requestedAt, let delete = lastServerDelete[remoteID], delete > requestedAt { continue }

            let place = place(of: dto, requestedAt: requestedAt)
            if let existingObject = localCards.first(where: { ($0.value(forKey: "serverID") as? String) == remoteID }) {
                if isNewerThanList(existingObject) { continue }
                // Update text fields of the existing local card, leaving imageData untouched!
                // Fields with an edit the server does not have yet keep the user's value.
                let edited = (existingObject.value(forKey: "id") as? UUID).flatMap { pendingChanges.edits[$0]?.fields } ?? []
                let values: [String: Any?] = [
                    "title": dto.title.isEmpty ? "Untitled" : dto.title,
                    "cardDescription": dto.description,
                    "content": dto.website,
                    "tagsJSON": encodeTags(dto.tags),
                    "price": dto.price,
                    "site": dto.site,
                    "published": dto.published,
                    "isPrivate": dto.isPrivate,
                    "contentKind": dto.contentKind?.rawValue,
                    "folderIDsJSON": encodeTags(place.folderServerIDs),
                    "imageURL": dto.imageURL,
                ]
                for (key, value) in values where !edited.contains(key) {
                    existingObject.setValue(value, forKey: key)
                }

                if !edited.contains(PendingEdit.collections) { existingObject.setValue(place.collectionID, forKey: "collectionID") }
                existingObject.setValue(SyncStatus.synced.rawValue, forKey: "syncStatus")
            } else {
                // Create new local card
                var card = dto.toCard()
                card.collectionID = place.collectionID
                card.folderServerIDs = place.folderServerIDs
                insert(card)
            }
        }
        
        // Delete local cards that were deleted on the server
        for object in localCards {
            let status = object.value(forKey: "syncStatus") as? String
            let serverID = object.value(forKey: "serverID") as? String
            
            if status == SyncStatus.synced.rawValue, let sid = serverID, !remoteServerIDs.contains(sid), !unconfirmed.contains(sid),
               !isNewerThanList(object) {
                (object.value(forKey: "id") as? UUID).map(pendingChanges.removeEdit)
                context.delete(object)
            }
        }
        
        save()
        reload()
    }

    /// Where a listed card goes on this device. A collection waiting to be deleted on the
    /// server, or deleted after the list was requested, no longer counts: as in `detachCards`, the next one or the default takes over.
    private func place(of dto: BusinessDTO, requestedAt: Int?) -> (collectionID: UUID?, folderServerIDs: [String]) {
        let deleted = pendingChanges.folderDeletes
            .union(lastServerFolderDelete.filter { $0.value > (requestedAt ?? .max) }.keys)
        let remaining = dto.folderServerIDs.filter { !deleted.contains($0) }
        guard let primary = dto.folderServerID else { return (nil, remaining) }
        if deleted.contains(primary) {
            return (primaryCollectionID(for: remaining) ?? defaultCollection?.id, remaining)
        }
        return (cdCollection(serverID: primary)?.value(forKey: "id") as? UUID, remaining)
    }

    // MARK: - CoreData helpers

    private func resolveCollectionID(_ id: UUID?) -> UUID? {
        let collections = fetchCollections()
        if let id, collections.contains(where: { ($0.value(forKey: "id") as? UUID) == id }) {
            return id
        }
        // No (or unknown) collection: the default one, else the first.
        return collections.first { ($0.value(forKey: "isDefault") as? Bool) == true }?.value(forKey: "id") as? UUID
            ?? collections.first?.value(forKey: "id") as? UUID
    }

    private func fetchCollections() -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCollection")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    private func fetchCards() -> [NSManagedObject] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCard")
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    private func cdCard(id: UUID) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCard")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    private func cdCard(serverID: String) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCard")
        request.predicate = NSPredicate(format: "serverID == %@", serverID)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    private func cdCollection(id: UUID) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCollection")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    private func cdCollection(serverID: String) -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "CDCollection")
        request.predicate = NSPredicate(format: "serverID == %@", serverID)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    private func insert(_ collection: Collection) {
        let object = NSEntityDescription.insertNewObject(forEntityName: "CDCollection", into: context)
        object.setValue(collection.id, forKey: "id")
        object.setValue(collection.name, forKey: "name")
        object.setValue(collection.description, forKey: "collectionDescription")
        object.setValue(collection.privacy.rawValue, forKey: "privacy")
        object.setValue(collection.createdAt, forKey: "createdAt")
        object.setValue(collection.serverID, forKey: "serverID")
        object.setValue(collection.isDefault, forKey: "isDefault")
    }

    private func insert(_ card: Card) {
        let object = NSEntityDescription.insertNewObject(forEntityName: "CDCard", into: context)
        object.setValue(card.id, forKey: "id")
        object.setValue(card.title, forKey: "title")
        object.setValue(card.description, forKey: "cardDescription")
        object.setValue(card.content, forKey: "content")
        object.setValue(card.cardType.rawValue, forKey: "cardType")
        object.setValue(card.sourceApp.rawValue, forKey: "sourceApp")
        object.setValue(card.imageURL, forKey: "imageURL")
        object.setValue(card.imageData, forKey: "imageData")
        object.setValue(encodeTags(card.tags), forKey: "tagsJSON")
        object.setValue(card.syncStatus.rawValue, forKey: "syncStatus")
        object.setValue(card.createdAt, forKey: "createdAt")
        object.setValue(card.collectionID, forKey: "collectionID")
        object.setValue(card.serverID, forKey: "serverID")
        object.setValue(card.price, forKey: "price")
        object.setValue(card.site, forKey: "site")
        object.setValue(card.published, forKey: "published")
        object.setValue(encodeTags(card.folderServerIDs), forKey: "folderIDsJSON")
        object.setValue(card.isPrivate, forKey: "isPrivate")
        object.setValue(card.contentKind?.rawValue, forKey: "contentKind")
    }

    private func save() {
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            print("Sphir CoreData save failed: \(error)")
            errorMessage = String(localized: "Couldn't save your changes. Please try again.")
        }
    }

    /// Rebuild the published projections from CoreData.
    private func reload() {
        let cardObjects = fetchCards()
        let mappedCards = cardObjects.map(card(from:))
        self.cards = mappedCards

        let collectionObjects = fetchCollections()
        var countByCollection: [UUID: Int] = [:]
        for object in collectionObjects {
            guard let id = object.value(forKey: "id") as? UUID else { continue }
            let serverID = object.value(forKey: "serverID") as? String
            countByCollection[id] = mappedCards.filter { $0.isIn(collectionID: id, serverID: serverID) }.count
        }

        self.collections = collectionObjects.map { object in
            let id = object.value(forKey: "id") as? UUID ?? UUID()
            return Collection(
                id: id,
                name: object.value(forKey: "name") as? String ?? "",
                description: object.value(forKey: "collectionDescription") as? String ?? "",
                cardCount: countByCollection[id] ?? 0,
                privacy: CollectionPrivacy(rawValue: object.value(forKey: "privacy") as? String ?? "") ?? .private,
                createdAt: object.value(forKey: "createdAt") as? Date ?? Date(),
                serverID: object.value(forKey: "serverID") as? String,
                isDefault: object.value(forKey: "isDefault") as? Bool ?? false
            )
        }
    }

    private func card(from object: NSManagedObject) -> Card {
        Card(
            id: object.value(forKey: "id") as? UUID ?? UUID(),
            title: object.value(forKey: "title") as? String ?? "",
            description: object.value(forKey: "cardDescription") as? String ?? "",
            content: object.value(forKey: "content") as? String ?? "",
            cardType: CardType(rawValue: object.value(forKey: "cardType") as? String ?? "") ?? .text,
            sourceApp: SourceApp(rawValue: object.value(forKey: "sourceApp") as? String ?? "") ?? .safari,
            imageURL: object.value(forKey: "imageURL") as? String,
            imageData: object.value(forKey: "imageData") as? Data,
            price: object.value(forKey: "price") as? String ?? "",
            site: object.value(forKey: "site") as? String ?? "",
            published: object.value(forKey: "published") as? String ?? "",
            tags: decodeTags(object.value(forKey: "tagsJSON") as? String),
            syncStatus: SyncStatus(rawValue: object.value(forKey: "syncStatus") as? String ?? "") ?? .synced,
            createdAt: object.value(forKey: "createdAt") as? Date ?? Date(),
            collectionID: object.value(forKey: "collectionID") as? UUID,
            serverID: object.value(forKey: "serverID") as? String,
            folderServerIDs: decodeTags(object.value(forKey: "folderIDsJSON") as? String),
            isPrivate: object.value(forKey: "isPrivate") as? Bool ?? true,
            contentKind: ContentKind(apiValue: object.value(forKey: "contentKind") as? String)
        )
    }

    private func encodeTags(_ tags: [String]) -> String {
        guard let data = try? JSONEncoder().encode(tags),
              let string = String(data: data, encoding: .utf8) else { return "[]" }
        return string
    }

    private func decodeTags(_ json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8),
              let tags = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return tags
    }
}

extension CardSource {
    /// Best-effort mapping from a capture method to a stored provenance value.
    var mappedSourceApp: SourceApp {
        switch self {
        case .photos:      return .photos
        case .camera:      return .photos
        case .url:         return .safari
        case .screenshots: return .screenshot
        }
    }
}
