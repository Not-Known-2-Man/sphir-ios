//
//  Follow.swift
//  Sphir
//
//  Models and username validation rules for P6a Followers (S1-S6).
//

import Foundation

enum UsernameRule {
    /// Normalizes a candidate username: strips at most one leading `@`,
    /// lowercases, and returns nil unless it is 3-30 ASCII chars of `a-z`, `0-9`, `_`, `.`.
    static func normalize(_ raw: String) -> String? {
        var candidate = raw
        if candidate.hasPrefix("@") {
            candidate.removeFirst()
        }
        candidate = candidate.lowercased()
        guard candidate.count >= 3, candidate.count <= 30 else { return nil }
        for scalar in candidate.unicodeScalars {
            let v = scalar.value
            let isLowerAlpha = v >= 97 && v <= 122 // a-z
            let isDigit = v >= 48 && v <= 57       // 0-9
            let isAllowedPunct = v == 95 || v == 46 // _ or .
            guard isLowerAlpha || isDigit || isAllowedPunct else {
                return nil
            }
        }
        return candidate
    }
}

struct CurrentUser: Codable, Hashable {
    let username: String?
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
    }
}

struct UserSummary: Codable, Hashable, Identifiable {
    let username: String
    let displayName: String

    var id: String { username }

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
    }
}

enum FollowStatus: String, Codable, Hashable {
    case selfProfile = "self"
    case approved
    case pending
    case none
}

struct FollowEdge: Codable, Hashable, Identifiable {
    let username: String
    let displayName: String
    let status: FollowStatus
    let createdAt: String?

    var id: String { username }

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
        case status
        case createdAt = "created_at"
    }
}

struct FollowRequest: Codable, Hashable, Identifiable {
    let username: String
    let displayName: String
    let createdAt: String

    var id: String { username }

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
        case createdAt = "created_at"
    }
}

struct ProfileCollection: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let privacy: CollectionPrivacy
    let cardCount: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case privacy
        case cardCount = "card_count"
    }
}

struct UserProfile: Codable, Hashable {
    let username: String
    let displayName: String
    let followStatus: FollowStatus
    let followersCount: Int
    let followingCount: Int
    let collections: [ProfileCollection]

    enum CodingKeys: String, CodingKey {
        case username
        case displayName = "display_name"
        case followStatus = "follow_status"
        case followersCount = "followers_count"
        case followingCount = "following_count"
        case collections
    }
}

struct PublicCard: Codable, Hashable {
    let title: String
    let url: String?
    let image: String?
    let description: String?
    let site: String?
    let tags: [String]?
    let type: String?
    let contentKind: String?
    let price: String?
    let published: String?

    enum CodingKeys: String, CodingKey {
        case title
        case url
        case image
        case description
        case site
        case tags
        case type
        case contentKind = "content_kind"
        case price
        case published
    }
}

struct ProfileCollectionDetail: Codable, Hashable {
    let collection: ProfileCollection
    let cards: [PublicCard]
}
