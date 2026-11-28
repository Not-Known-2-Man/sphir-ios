//
//  ContentKindTests.swift
//  SphirTests
//
//  content-kind T2 (S5): the content kind (Book, Podcast, ...) is a second,
//  optional label on a card. It flows from the API (`content_kind`) into Card,
//  is stored locally, is sent on create and update, is prefilled by the AI
//  when the user has not picked one, and can be filtered.
//

import Testing
import Foundation
import CoreData
@testable import Sphir

struct ContentKindTests {

    private func dto(_ json: String) throws -> BusinessDTO {
        try JSONDecoder().decode(BusinessDTO.self, from: Data(json.utf8))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Enum (S2)

    @Test func twelveKeysInTheSpecOrder() {
        #expect(ContentKind.allCases.map(\.rawValue) == [
            "book", "podcast", "academic_paper", "article", "video", "course",
            "tool", "news", "recipe", "event", "place", "other"
        ])
    }

    @Test func englishLabelsMatchTheSpec() {
        #expect(ContentKind.allCases.map(\.title) == [
            "Book", "Podcast", "Academic paper", "Article", "Video", "Course",
            "Tool/App", "News", "Recipe", "Event", "Place", "Other"
        ])
    }

    /// The catalog carries every label in English and Spanish exactly as S2 lists them.
    @Test func catalogsHaveEnglishAndSpanishLabels() throws {
        let es = [
            "Book": "Libro", "Podcast": "Podcast", "Academic paper": "Artículo académico",
            "Article": "Artículo", "Video": "Video", "Course": "Curso",
            "Tool/App": "Herramienta/App", "News": "Noticia", "Recipe": "Receta",
            "Event": "Evento", "Place": "Lugar", "Other": "Otro"
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Sphir/Localizable.xcstrings", "SphirShare/Localizable.xcstrings"] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let strings = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["strings"] as? [String: Any])
            func value(_ key: String, _ lang: String) -> String? {
                let entry = strings[key] as? [String: Any]
                let loc = (entry?["localizations"] as? [String: Any])?[lang] as? [String: Any]
                return (loc?["stringUnit"] as? [String: Any])?["value"] as? String
            }
            for kind in ContentKind.allCases {
                #expect(value(kind.title, "en") == kind.title, "\(path) en \(kind.title)")
                #expect(value(kind.title, "es") == es[kind.title], "\(path) es \(kind.title)")
            }
            for key in ["All", "None", "Content kind"] {
                #expect(value(key, "es")?.isEmpty == false, "\(path) es \(key)")
            }
        }
    }

    // MARK: - Card

    @Test func newCardHasNoKind() {
        #expect(Card(title: "T").contentKind == nil)
        #expect(Card(title: "T", contentKind: .book).contentKind == .book)
    }

    // MARK: - BusinessDTO

    @Test func dtoDecodesEveryKey() throws {
        for kind in ContentKind.allCases {
            let d = try dto(#"{"id":1,"title":"T","content_kind":"\#(kind.rawValue)"}"#)
            #expect(d.contentKind == kind)
            #expect(d.toCard().contentKind == kind)
        }
    }

    @Test func dtoMissingNullOrUnknownKindIsNil() throws {
        #expect(try dto(#"{"id":1,"title":"T"}"#).contentKind == nil)
        #expect(try dto(#"{"id":1,"title":"T","content_kind":null}"#).contentKind == nil)
        #expect(try dto(#"{"id":1,"title":"T","content_kind":"spaceship"}"#).contentKind == nil)
        #expect(try dto(#"{"id":1,"title":"T","content_kind":7}"#).toCard().contentKind == nil)
    }

    @Test func dtoKeepsKindOutOfTags() throws {
        let card = try dto(#"{"id":1,"title":"T","tags":["a","_article"],"content_kind":"book"}"#).toCard()
        #expect(card.tags == ["a"])
        #expect(card.cardType == .article)
        #expect(card.contentKind == .book)
    }

    // MARK: - BusinessRequest

    @Test func requestEncodesKindOrNull() throws {
        let set = try object(JSONEncoder().encode(BusinessRequest(card: Card(title: "T", contentKind: .academicPaper))))
        #expect(set["content_kind"] as? String == "academic_paper")
        let none = try object(JSONEncoder().encode(BusinessRequest(card: Card(title: "T"))))
        #expect(none.keys.contains("content_kind"))
        #expect(none["content_kind"] is NSNull)
    }

    @Test func requestKeepsTypeTagWithoutKindTag() throws {
        let req = try object(JSONEncoder().encode(BusinessRequest(card: Card(title: "T", cardType: .video, tags: ["x"], contentKind: .video))))
        #expect(req["tags"] as? [String] == ["x", "_video"])
        #expect(req["is_private"] as? Bool == true)
    }

    // MARK: - AI merge (S5)

    @Test func screenshotResponseDecodesKind() throws {
        func decode(_ json: String) throws -> ScreenshotAIResponse {
            try JSONDecoder().decode(ScreenshotAIResponse.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"ai":true,"content_kind":"podcast"}"#).contentKind == .podcast)
        #expect(try decode(#"{"ai":true,"content_kind":null}"#).contentKind == nil)
        #expect(try decode(#"{"ai":true,"content_kind":"nope"}"#).contentKind == nil)
        #expect(try decode(#"{"ai":true}"#).contentKind == nil)
    }

    private func merge(current: ContentKind?, picked: Bool = false, response: ScreenshotAIResponse) -> ScreenshotAI.MergeResult {
        ScreenshotAI.merge(currentTitle: "t", currentContent: "c", ocrTitle: "t", ocrContent: "c",
                           currentCollectionID: nil, currentContentKind: current, userPickedKind: picked,
                           response: response, collections: [])
    }

    @Test func mergeKeepsNoneWhenTheUserPickedNone() {
        let r = ScreenshotAIResponse(ai: true, contentKind: .recipe)
        #expect(merge(current: nil, picked: true, response: r).contentKind == nil)
        #expect(merge(current: .book, picked: true, response: r).contentKind == .book)
    }

    @Test func mergeSetsKindWhenNoneIsPicked() {
        let r = ScreenshotAIResponse(ai: true, contentKind: .recipe)
        #expect(merge(current: nil, response: r).contentKind == .recipe)
    }

    @Test func mergeKeepsTheUsersKind() {
        let r = ScreenshotAIResponse(ai: true, contentKind: .recipe)
        #expect(merge(current: .book, response: r).contentKind == .book)
    }

    @Test func mergeWithoutAIOrKindLeavesKind() {
        #expect(merge(current: nil, response: ScreenshotAIResponse(ai: false, contentKind: .news)).contentKind == nil)
        #expect(merge(current: .event, response: ScreenshotAIResponse(ai: false, contentKind: .news)).contentKind == .event)
        #expect(merge(current: .event, response: ScreenshotAIResponse(ai: true)).contentKind == .event)
        #expect(merge(current: nil, response: ScreenshotAIResponse(ai: true)).contentKind == nil)
    }

    // MARK: - Link preview and clip draft

    @Test func previewDecodesKindAndDraftCarriesIt() throws {
        let p = try JSONDecoder().decode(LinkPreview.self, from: Data(#"{"url":"https://a.test","title":"T","content_kind":"course"}"#.utf8))
        #expect(p.contentKind == .course)
        let draft = ClipDraft(preview: p, fallbackURL: "https://a.test")
        #expect(draft.contentKind == .course)
        #expect(draft.card().contentKind == .course)
        #expect(draft.payload(collectionID: nil, imageData: nil).contentKindRaw == "course")
        let req = try object(JSONEncoder().encode(draft.request(folderServerID: "1")))
        #expect(req["content_kind"] as? String == "course")
    }

    @Test func previewWithoutOrUnknownKindIsNil() throws {
        let none = try JSONDecoder().decode(LinkPreview.self, from: Data(#"{"url":"https://a.test"}"#.utf8))
        #expect(none.contentKind == nil)
        let bad = try JSONDecoder().decode(LinkPreview.self, from: Data(#"{"url":"https://a.test","content_kind":"x"}"#.utf8))
        #expect(bad.contentKind == nil)
        #expect(ClipDraft(preview: none, fallbackURL: "https://a.test").contentKind == nil)
        #expect(ClipDraft(fallbackURL: "https://a.test").contentKind == nil)
    }

    @Test func queuedClipKeepsKindAndOldQueueStillDecodes() throws {
        let dto = SharedCardDTO(id: UUID(), title: "T", urlString: "https://a.test", collectionID: nil,
                                createdAt: Date(), contentKindRaw: "tool")
        let round = try JSONDecoder().decode(SharedCardDTO.self, from: JSONEncoder().encode(dto))
        #expect(AppStore.card(fromShared: round, collectionID: nil).contentKind == .tool)
        let old = try JSONDecoder().decode(SharedCardDTO.self, from: Data(
            #"{"id":"00000000-0000-0000-0000-000000000001","title":"T","description":"","urlString":"","bodyText":"","sourceAppRaw":"safari","createdAt":0}"#.utf8))
        #expect(old.contentKindRaw == nil)
        #expect(AppStore.card(fromShared: old, collectionID: nil).contentKind == nil)
    }

    // MARK: - Filter

    private func cards() -> [Card] {
        [Card(title: "a", contentKind: .video), Card(title: "b"), Card(title: "c", contentKind: .book),
         Card(title: "d", contentKind: .video), Card(title: "e", contentKind: .other)]
    }

    @Test func kindsPresentComeInSpecOrderWithoutDuplicates() {
        #expect(ContentKindFilter.kinds(in: cards()) == [.book, .video, .other])
        #expect(ContentKindFilter.kinds(in: []) == [])
        #expect(ContentKindFilter.kinds(in: [Card(title: "x")]) == [])
    }

    @Test func filterByKindAndAll() {
        let all = cards()
        #expect(ContentKindFilter.apply(all, kind: nil).map(\.title) == ["a", "b", "c", "d", "e"])
        #expect(ContentKindFilter.apply(all, kind: .video).map(\.title) == ["a", "d"])
        #expect(ContentKindFilter.apply(all, kind: .podcast).isEmpty)
    }

    // MARK: - Store

    @MainActor
    @Test func storedCardKeepsUpdatesAndClearsTheKind() throws {
        let store = AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false)
        let card = store.addOwnCard(title: "Mine", description: "", content: "x", tagsText: "", contentKind: .book)
        #expect(store.cards.first { $0.id == card.id }?.contentKind == .book)
        var edited = card
        edited.contentKind = .podcast
        store.updateCard(edited)
        #expect(store.cards.first { $0.id == card.id }?.contentKind == .podcast)
        edited.contentKind = nil
        store.updateCard(edited)
        #expect(store.cards.first { $0.id == card.id }?.contentKind == nil)
    }

    @MainActor
    @Test func ownCardWithoutKindHasNone() {
        let store = AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false)
        let card = store.addOwnCard(title: "Mine", description: "", content: "x", tagsText: "")
        #expect(store.cards.first { $0.id == card.id }?.contentKind == nil)
    }

    @MainActor
    @Test func screenshotCardKeepsTheKind() {
        let store = AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false)
        let card = store.addScreenshotCard(title: "S", content: "c", imageData: nil, contentKind: .recipe)
        #expect(store.cards.first { $0.id == card.id }?.contentKind == .recipe)
    }

    @MainActor
    @Test func reconcileTakesTheKindFromTheServer() throws {
        let store = AppStore(context: PersistenceController(inMemory: true).container.viewContext, seedIfEmpty: false)
        store.reconcileCards([try dto(#"{"id":7,"title":"A","content_kind":"news"}"#),
                              try dto(#"{"id":8,"title":"B"}"#)])
        let byServer = Dictionary(uniqueKeysWithValues: store.cards.compactMap { c in c.serverID.map { ($0, c) } })
        #expect(byServer["7"]?.contentKind == .news)
        #expect(byServer["8"]?.contentKind == nil)
        store.reconcileCards([try dto(#"{"id":7,"title":"A","content_kind":"place"}"#)])
        #expect(store.cards.first { $0.serverID == "7" }?.contentKind == .place)
        store.reconcileCards([try dto(#"{"id":7,"title":"A","content_kind":null}"#)])
        #expect(store.cards.first { $0.serverID == "7" }?.contentKind == nil)
    }
}
