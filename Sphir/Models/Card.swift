//
//  Card.swift
//  Sphir
//
//  Mock data model representing a captured content card.
//

import Foundation

/// The app a card was captured from.
enum SourceApp: String, CaseIterable, Codable {
    case safari
    case mail
    case messages
    case photos
    case screenshot
    /// Written by the user in the app ("Write your own").
    case own
}

/// Sync state of a card relative to the backend.
enum SyncStatus: String, CaseIterable, Codable {
    case synced
    case syncing
    case offline
}

/// A single captured piece of content.
struct Card: Identifiable, Hashable {
    let id: UUID
    var title: String
    var description: String
    var content: String
    var cardType: CardType
    var sourceApp: SourceApp
    var imageURL: String?
    /// Thumbnail image bytes fetched from link metadata, if any.
    var imageData: Data?
    /// Display price ("$29.99") when the clip is a product; "" otherwise.
    var price: String
    /// Site name of the source page ("The Verge"); "" when unknown.
    var site: String
    /// Publication date as YYYY-MM-DD; "" when unknown.
    var published: String
    var tags: [String]
    var syncStatus: SyncStatus
    var createdAt: Date
    /// The collection this card belongs to.
    var collectionID: UUID?
    /// The card's id on the backend (nil until synced).
    var serverID: String?
    /// Every collection of the card on the backend, primary first (empty when
    /// unknown, e.g. an older API or a card that has not synced).
    var folderServerIDs: [String]
    /// The private lock: hides the card from other people even inside a public
    /// collection. New cards start locked.
    var isPrivate: Bool
    /// What the content is (Book, Podcast, ...); nil when not set.
    var contentKind: ContentKind?
    /// When a temporary clip is deleted (`clip_expires_at`); nil for a regular card.
    var clipExpiresAt: Date?

    /// A temporary clip: in no collection, listed only in My clips.
    var isClip: Bool { clipExpiresAt != nil }

    init(
        id: UUID = UUID(),
        title: String,
        description: String = "",
        content: String = "",
        cardType: CardType = .text,
        sourceApp: SourceApp = .safari,
        imageURL: String? = nil,
        imageData: Data? = nil,
        price: String = "",
        site: String = "",
        published: String = "",
        tags: [String] = [],
        syncStatus: SyncStatus = .synced,
        createdAt: Date = Date(),
        collectionID: UUID? = nil,
        serverID: String? = nil,
        folderServerIDs: [String] = [],
        isPrivate: Bool = true,
        contentKind: ContentKind? = nil,
        clipExpiresAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.content = content
        self.cardType = cardType
        self.sourceApp = sourceApp
        self.imageURL = imageURL
        self.imageData = imageData
        self.price = price
        self.site = site
        self.published = published
        self.tags = tags
        self.syncStatus = syncStatus
        self.createdAt = createdAt
        self.collectionID = collectionID
        self.serverID = serverID
        self.folderServerIDs = folderServerIDs
        self.isPrivate = isPrivate
        self.contentKind = contentKind
        self.clipExpiresAt = clipExpiresAt
    }

    /// True when the card is filed in the collection: as its primary (local id)
    /// or as one of its extra collections (server id, or local id while the server
    /// does not have the collection), matching web parity.
    func isIn(collectionID id: UUID, serverID folderID: String?) -> Bool {
        if collectionID == id || folderServerIDs.contains(id.uuidString) { return true }
        guard let folderID, !folderID.isEmpty else { return false }
        return folderServerIDs.contains(folderID)
    }
}

extension SourceApp {
    var label: String {
        switch self {
        // Raw value stays "safari" for stored cards; links can come from any
        // browser or app, so the label is neutral.
        case .safari:     return String(localized: "Web")
        case .mail:       return String(localized: "Mail")
        case .messages:   return String(localized: "Messages")
        case .photos:     return String(localized: "Photos")
        case .screenshot: return String(localized: "Screenshot")
        case .own:        return String(localized: "Written by you")
        }
    }

    /// SF Symbol representing the source app.
    var iconName: String {
        switch self {
        case .safari:     return "globe"
        case .mail:       return "envelope"
        case .messages:   return "message"
        case .photos:     return "photo"
        case .screenshot: return "camera.viewfinder"
        case .own:        return "square.and.pencil"
        }
    }
}

extension SyncStatus {
    /// `.offline` means "not on the server yet": the upload can also fail with internet.
    var label: String {
        switch self {
        case .synced:  return String(localized: "Synced")
        case .syncing: return String(localized: "Syncing")
        case .offline: return String(localized: "Pending upload")
        }
    }

    /// SF Symbol representing the sync state.
    var iconName: String {
        switch self {
        case .synced:  return "checkmark.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .offline: return "icloud.and.arrow.up"
        }
    }
}

extension Card {
    /// Four deterministic template cards used as seed content for a collection.
    static func samples(for collection: Collection) -> [Card] {
        let id = collection.id
        return [
            Card(
                title: "\(collection.name): Getting Started",
                description: "An overview to kick things off.",
                content: "A longer body of text that would normally hold the captured article contents, notes, or transcript for this card.",
                cardType: .text,
                sourceApp: .safari,
                tags: ["guide", "intro"],
                syncStatus: .synced,
                createdAt: Date(timeIntervalSince1970: 1_710_000_000),
                collectionID: id
            ),
            Card(
                title: "Highlights Reel",
                description: "A saved media clip worth revisiting.",
                content: "Media card content placeholder.",
                cardType: .media,
                sourceApp: .photos,
                tags: ["video", "inspo"],
                syncStatus: .syncing,
                createdAt: Date(timeIntervalSince1970: 1_712_500_000),
                collectionID: id
            ),
            Card(
                title: "Key Contact",
                description: "An important person to remember.",
                content: "Contact details and notes.",
                cardType: .business,
                sourceApp: .messages,
                tags: ["people"],
                syncStatus: .synced,
                createdAt: Date(timeIntervalSince1970: 1_714_000_000),
                collectionID: id
            ),
            Card(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000099")!,
                title: "The Sprouter",
                description: "Automatic indoor garden for growing fresh microgreens and sprouts at home.",
                content: "https://thesproutingcompany.com",
                cardType: .product,
                sourceApp: .safari,
                imageURL: "https://thesproutingcompany.com/sprouter.jpg",
                price: "$99.99",
                tags: ["shopping", "home"],
                syncStatus: .synced,
                createdAt: Date(timeIntervalSince1970: 1_715_200_000),
                collectionID: id
            )
        ]
    }

    /// Seed `count` cards for a collection by cycling the sample templates,
    /// so the collection's stored count matches its real card membership.
    static func seededCards(for collection: Collection) -> [Card] {
        guard collection.cardCount > 0 else { return [] }
        let templates = samples(for: collection)
        return (0..<collection.cardCount).map { index in
            var card = templates[index % templates.count]
            // Give repeated templates distinct identities and titles.
            if index >= templates.count {
                card = Card(
                    title: "\(card.title) #\(index + 1)",
                    description: card.description,
                    content: card.content,
                    cardType: card.cardType,
                    sourceApp: card.sourceApp,
                    imageURL: card.imageURL,
                    imageData: card.imageData,
                    price: card.price,
                    site: card.site,
                    published: card.published,
                    tags: card.tags,
                    syncStatus: card.syncStatus,
                    createdAt: card.createdAt,
                    collectionID: collection.id
                )
            }
            return card
        }
    }
}
