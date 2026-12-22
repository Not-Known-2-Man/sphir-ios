//
//  PhotoCardUploadTests.swift
//  SphirTests
//
//  Photo and screenshot cards upload their image before the card is created, so
//  the image also shows on the website. All network access is an injected fake.
//

import Testing
import Foundation
import CoreData
import UIKit
@testable import Sphir

@MainActor
private final class FakeBackend {
    static let url = "https://img.test/photo.jpg"
    var uploadError: Error?
    var createError: Error?
    var uploads = 0
    /// The og_image each created card was sent with.
    var created: [(title: String, imageURL: String?)] = []
    /// Runs while an upload is in flight.
    var duringUpload: (() -> Void)?

    func upload(_ jpeg: Data) async throws -> String {
        uploads += 1
        #expect(UIImage(data: jpeg) != nil)
        duringUpload?()
        if let uploadError { throw uploadError }
        return Self.url
    }

    func create(_ card: Card) async throws -> Card {
        if let createError { throw createError }
        created.append((card.title, BusinessRequest(card: card).ogImage))
        var remote = card
        remote.serverID = "C\(created.count)"
        return remote
    }
}

@MainActor
@Suite(.serialized)
struct PhotoCardUploadTests {
    private let backend = FakeBackend()
    private let store: AppStore
    private let photo: Data

    init() {
        let backend = backend
        store = AppStore(
            context: PersistenceController(inMemory: true).container.viewContext,
            seedIfEmpty: false,
            createCard: { card, _ in try await backend.create(card) },
            hasCredentials: { true },
            fetchCards: { throw URLError(.notConnectedToInternet) },   // keep the local cache
            uploadImage: { try await backend.upload($0) }
        )
        photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.jpegData(compressionQuality: 0.8)!
    }

    private func status(_ id: UUID) -> SyncStatus? { store.cards.first { $0.id == id }?.syncStatus }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func screenshotAndPhotoCardsAreCreatedWithTheirUploadedImage() async {
        let shot = store.addScreenshotCard(title: "shot", content: "", imageData: photo)
        #expect(await waitUntil { status(shot.id) == .synced })
        let taken = store.addPhotoCard(title: "taken", content: "", imageData: photo)
        #expect(await waitUntil { status(taken.id) == .synced })

        #expect(backend.uploads == 2)
        #expect(backend.created.map(\.imageURL) == [FakeBackend.url, FakeBackend.url])
        #expect(store.cards.allSatisfy { $0.imageURL == FakeBackend.url && $0.imageData != nil })
    }

    @Test(arguments: [NetworkError.transport(URLError(.notConnectedToInternet)),
                      NetworkError.server(status: 500, body: nil)])
    func aFailedUploadKeepsTheCardOfflineAndTheNextSyncSendsBoth(error: NetworkError) async {
        backend.uploadError = error
        let card = store.addPhotoCard(title: "taken", content: "", imageData: photo)
        #expect(await waitUntil { status(card.id) == .offline })
        #expect(backend.created.isEmpty)

        backend.uploadError = nil
        await store.syncCards()

        #expect(status(card.id) == .synced)
        #expect(backend.created.map(\.imageURL) == [FakeBackend.url])
    }

    @Test func anImageAlreadyUploadedIsNotUploadedAgainWhenTheCardIsRetried() async {
        backend.createError = NetworkError.server(status: 500, body: nil)
        let card = store.addPhotoCard(title: "taken", content: "", imageData: photo)
        #expect(await waitUntil { status(card.id) == .offline })

        backend.createError = nil
        await store.syncCards()

        #expect(backend.uploads == 1)
        #expect(backend.created.map(\.imageURL) == [FakeBackend.url])
    }

    @Test func aRejectedImageStillCreatesTheCardWithoutIt() async {
        backend.uploadError = NetworkError.server(status: 422, body: "Image limit reached (100 per account)")
        let card = store.addPhotoCard(title: "taken", content: "", imageData: photo)
        #expect(await waitUntil { status(card.id) == .synced })

        #expect(backend.created.map(\.imageURL) == [nil])
        #expect(store.cards.first { $0.id == card.id }?.imageData != nil)   // still on the phone
    }

    @Test func editsAndDeletesMadeDuringTheUploadAreRespected() async {
        let edited = store.addPhotoCard(title: "before", content: "", imageData: photo)
        backend.duringUpload = { [store] in
            guard var card = store.cards.first(where: { $0.id == edited.id }) else { return }
            card.title = "after"
            store.updateCard(card)
        }
        #expect(await waitUntil { status(edited.id) == .synced })
        #expect(backend.created.map(\.title) == ["after"])

        let deleted = store.addPhotoCard(title: "gone", content: "", imageData: photo)
        backend.duringUpload = { [store] in store.deleteCard(id: deleted.id) }
        #expect(await waitUntil { backend.uploads == 2 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(backend.created.map(\.title) == ["after"])
    }

    @Test func otherCardsNeverUploadTheirThumbnail() async {
        let link = store.addCard(title: "link", description: "", urlText: "https://a.test", tagsText: "",
                                 type: .text, source: .url, imageData: photo)
        #expect(await waitUntil { status(link.id) == .synced })
        #expect(backend.uploads == 0)
        #expect(backend.created.map(\.imageURL) == [nil])
    }

    @Test func anUploadedPictureIsNeverShownAsTheCardsSource() {
        let upload = "https://sphir-api.onrender.com/api/v1/images/7b247ffa-bf93-4b16-bdae-c4dff73110ac"
        let photoCard = Card(title: "taken", content: "", sourceApp: .photos, imageURL: upload)
        #expect(CardDetailView.sourceURL(for: photoCard) == nil)
        #expect(CardDetailView.sourceRowText(for: photoCard) == nil)

        let link = Card(title: "link", content: "https://a.test/post", imageURL: upload)
        #expect(CardDetailView.sourceRowText(for: link) == "a.test")
        let cover = Card(title: "cover", content: "", imageURL: "https://b.test/c.jpg")   // as before
        #expect(CardDetailView.sourceRowText(for: cover) == "b.test")
    }
}
