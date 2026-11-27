//
//  CardType.swift
//  Sphir
//
//  Card kinds + display metadata. Pure Foundation; compiled into the app and
//  SphirShare.
//

import Foundation

/// The kind of content a card holds.
enum CardType: String, CaseIterable, Codable {
    case text
    case media
    case business
    case product
    case originalScribe
    case article
    case video
    case recipe
    case social
}

extension CardType {
    /// Emoji shown at the leading edge of the option row.
    var emoji: String {
        switch self {
        case .text:           return "📝"
        case .media:          return "🎬"
        case .business:       return "💼"
        case .product:        return "📦"
        case .originalScribe: return "✍️"
        case .article:        return "📰"
        case .video:          return "▶️"
        case .recipe:         return "🍳"
        case .social:         return "💬"
        }
    }

    var title: String {
        switch self {
        case .text:           return String(localized: "Text")
        case .media:          return String(localized: "Media")
        case .business:       return String(localized: "Business")
        case .product:        return String(localized: "Product")
        case .originalScribe: return String(localized: "Original Scribe")
        case .article:        return String(localized: "Article")
        case .video:          return String(localized: "Video")
        case .recipe:         return String(localized: "Recipe")
        case .social:         return String(localized: "Social")
        }
    }

    var subtitle: String {
        switch self {
        case .text:           return String(localized: "Articles, blogs, documents")
        case .media:          return String(localized: "Videos, audio, images")
        case .business:       return String(localized: "Contacts, companies")
        case .product:        return String(localized: "Items, services")
        case .originalScribe: return String(localized: "Your own content")
        case .article:        return String(localized: "News, blog posts")
        case .video:          return String(localized: "YouTube, Vimeo, TikTok")
        case .recipe:         return String(localized: "Recipes and cooking")
        case .social:         return String(localized: "Instagram, X, Facebook")
        }
    }

    /// SF Symbol representing the card type.
    var iconName: String {
        switch self {
        case .text:           return "doc.text"
        case .media:          return "play.rectangle"
        case .business:       return "briefcase"
        case .product:        return "shippingbox"
        case .originalScribe: return "pencil.and.outline"
        case .article:        return "newspaper"
        case .video:          return "play.rectangle.fill"
        case .recipe:         return "fork.knife"
        case .social:         return "bubble.left.and.bubble.right"
        }
    }

    /// Maps an S8 preview `type` to a CardType. "link" (and unknown values)
    /// map to `.text`, the existing generic web-link type.
    init(previewType: String) {
        switch previewType.lowercased() {
        case "article": self = .article
        case "product": self = .product
        case "video":   self = .video
        case "recipe":  self = .recipe
        case "social":  self = .social
        default:        self = .text
        }
    }

    /// Uppercase label for the preview / saved cards. One rule for every screen:
    /// a social card whose URL is an instagram.com /reel/ or /reels/ link reads
    /// "INSTAGRAM REEL" (S9).
    static func label(for type: CardType, url: String?) -> String {
        switch type {
        case .article: return String(localized: "ARTICLE")
        case .product: return String(localized: "PRODUCT")
        case .video:   return String(localized: "VIDEO")
        case .recipe:  return String(localized: "RECIPE")
        case .social:  return isInstagramReel(url) ? String(localized: "INSTAGRAM REEL") : String(localized: "SOCIAL")
        default:       return String(localized: "LINK")
        }
    }

    static func isInstagramReel(_ url: String?) -> Bool {
        guard let url, let u = URL(string: url), var host = u.host?.lowercased() else { return false }
        if host.hasPrefix("www.") { host.removeFirst(4) } else if host.hasPrefix("m.") { host.removeFirst(2) }
        guard host == "instagram.com" else { return false }
        let path = u.path.lowercased()
        return path.hasPrefix("/reel/") || path.hasPrefix("/reels/")
    }

    /// Hidden tag used to persist the card type on the API (web convention).
    var typeTag: String { "_\(rawValue)" }
}

// MARK: - Content kind

/// The second label on a card (S2): what the content is (Book, Podcast, ...),
/// beside the card type. Raw values are the API's `content_kind` keys; the case
/// order is the display order. A card without a kind (nil) shows no label.
enum ContentKind: String, CaseIterable, Codable {
    case book
    case podcast
    case academicPaper = "academic_paper"
    case article
    case video
    case course
    case tool
    case news
    case recipe
    case event
    case place
    case other

    /// Localized label (en / es from the String Catalog, keyed by the English text).
    var title: String {
        switch self {
        case .book:          return String(localized: "Book")
        case .podcast:       return String(localized: "Podcast")
        case .academicPaper: return String(localized: "Academic paper")
        case .article:       return String(localized: "Article")
        case .video:         return String(localized: "Video")
        case .course:        return String(localized: "Course")
        case .tool:          return String(localized: "Tool/App")
        case .news:          return String(localized: "News")
        case .recipe:        return String(localized: "Recipe")
        case .event:         return String(localized: "Event")
        case .place:         return String(localized: "Place")
        case .other:         return String(localized: "Other")
        }
    }

    /// An API value or nil: a missing, null or unknown key is "not set".
    init?(apiValue: String?) {
        guard let apiValue, let kind = ContentKind(rawValue: apiValue) else { return nil }
        self = kind
    }
}

/// The kind filter on the dashboard search and the collection detail.
enum ContentKindFilter {
    /// The kinds present in `cards`, in S2 order, each once.
    static func kinds(in cards: [Card]) -> [ContentKind] {
        let present = Set(cards.compactMap(\.contentKind))
        return ContentKind.allCases.filter(present.contains)
    }

    /// `kind` nil is "All": every card, unchanged.
    static func apply(_ cards: [Card], kind: ContentKind?) -> [Card] {
        guard let kind else { return cards }
        return cards.filter { $0.contentKind == kind }
    }
}
