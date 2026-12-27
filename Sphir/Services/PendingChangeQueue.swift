//
//  PendingChangeQueue.swift
//  Sphir
//
//  Card edits, and card and collection deletes, the server does not have yet. Kept on disk, so closing
//  the app or losing the connection never loses them. AppStore sends them.
//

import CoreData
import Foundation

/// What the user changed on a card. The values themselves stay in Core Data.
struct PendingEdit: Codable, Equatable {
    /// The card's collections, which the server takes in a request of their own.
    static let collections = "folderIDsJSON"

    /// nil while the card is still being created on the server.
    var serverID: String?
    /// Core Data keys of the changed fields: a sync must not overwrite these.
    var fields: Set<String>
    /// Tells an edit made while an earlier one was being sent.
    var revision = 0
    /// Server ids of the collections the card had before the first unsent move.
    var previousFolderIDs: [String]?
}

@MainActor
final class PendingChangeQueue {
    static let key = "cards.pendingChanges"

    private struct Changes: Codable {
        var edits: [UUID: PendingEdit] = [:]
        var deletes: Set<String> = []
        var folderDeletes: Set<String> = []

        init() {}

        /// A missing field is empty: adding one must not discard a stored queue.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            edits = try c.decodeIfPresent([UUID: PendingEdit].self, forKey: .edits) ?? [:]
            deletes = try c.decodeIfPresent(Set<String>.self, forKey: .deletes) ?? []
            folderDeletes = try c.decodeIfPresent(Set<String>.self, forKey: .folderDeletes) ?? []
        }
    }

    private let defaults: UserDefaults?
    private var changes: Changes {
        didSet {
            if changes.edits.isEmpty, changes.deletes.isEmpty, changes.folderDeletes.isEmpty {
                defaults?.removeObject(forKey: Self.key)
            } else {
                defaults?.set(try? JSONEncoder().encode(changes), forKey: Self.key)
            }
        }
    }

    /// `defaults` nil keeps the queue in memory only.
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        changes = defaults?.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(Changes.self, from: $0) } ?? Changes()
    }

    /// The queue of the cards in `context`: it lasts as long as they do.
    convenience init(for context: NSManagedObjectContext) {
        let stores = context.persistentStoreCoordinator?.persistentStores ?? []
        let inMemory = stores.contains { $0.type == NSInMemoryStoreType }
        self.init(defaults: inMemory ? nil : .standard)
    }

    var edits: [UUID: PendingEdit] { changes.edits }
    /// Server ids of the cards to delete.
    var deletes: Set<String> { changes.deletes }
    /// Server ids of the collections to delete.
    var folderDeletes: Set<String> { changes.folderDeletes }

    func addEdit(_ id: UUID, serverID: String?, fields: Set<String>, previousFolderIDs: [String]? = nil) {
        var edit = changes.edits[id] ?? PendingEdit(fields: [])
        edit.serverID = serverID ?? edit.serverID
        if fields.contains(PendingEdit.collections),
           edit.serverID != nil,
           !edit.fields.contains(PendingEdit.collections),
           let previousFolderIDs {
            edit.previousFolderIDs = previousFolderIDs
        }
        edit.fields.formUnion(fields)
        edit.revision += 1
        changes.edits[id] = edit
    }

    /// Updates the remembered collections when a move succeeds while a newer one waits.
    func setPreviousFolderIDs(_ folderIDs: [String], for id: UUID) {
        guard var edit = changes.edits[id], edit.fields.contains(PendingEdit.collections) else { return }
        edit.previousFolderIDs = folderIDs
        changes.edits[id] = edit
    }

    func removeEdit(_ id: UUID) {
        if changes.edits[id] != nil { changes.edits[id] = nil }
    }

    /// The server has these fields, unless the card was edited again after `revision`.
    func removeFields(_ fields: Set<String>, from id: UUID, revision: Int) {
        guard var edit = changes.edits[id], edit.revision == revision else { return }
        edit.fields.subtract(fields)
        if fields.contains(PendingEdit.collections) {
            edit.previousFolderIDs = nil
        }
        changes.edits[id] = edit.fields.isEmpty ? nil : edit
    }

    /// Forgets an edit to a card the server does not have: creating the card sends it.
    /// Not its collections: a card is created in one only.
    func removeUncreatedEdit(_ id: UUID) {
        guard let edit = changes.edits[id], edit.serverID == nil else { return }
        removeFields(edit.fields.subtracting([PendingEdit.collections]), from: id, revision: edit.revision)
    }

    func addDelete(_ serverID: String) { changes.deletes.insert(serverID) }

    func removeDelete(_ serverID: String) {
        if changes.deletes.contains(serverID) { changes.deletes.remove(serverID) }
    }

    func addFolderDelete(_ serverID: String) { changes.folderDeletes.insert(serverID) }

    func removeFolderDelete(_ serverID: String) {
        if changes.folderDeletes.contains(serverID) { changes.folderDeletes.remove(serverID) }
    }

    func removeAll() { changes = Changes() }
}
