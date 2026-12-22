//
//  PhotoAITests.swift
//  SphirTests
//
//  What leaves the phone for the AI, and what a photo card keeps without it
//  (odd/tasks/photo-ai.md S3-S5).
//

import Foundation
import Testing
import UIKit
@testable import Sphir

@MainActor
struct PhotoAITests {
    private struct Offline: Error {}

    private final class Calls {
        var images = 0
        var texts: [String] = []
    }

    private let photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).jpegData(withCompressionQuality: 0.8) { ctx in
        UIColor.brown.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    }

    private func ask(
        ocr: String, allowed: Bool, calls: Calls,
        image: Result<ScreenshotAIResponse, Error> = .success(.init(ai: true, title: "MacBook")),
        text: Result<ScreenshotAIResponse, Error> = .success(.init(ai: true, title: "From text"))
    ) async -> ScreenshotAIResponse? {
        await PhotoAI.answer(
            imageData: photo, ocrText: ocr, photosAllowed: allowed,
            fromImage: { _ in calls.images += 1; return try image.get() },
            fromText: { calls.texts.append($0); return try text.get() }
        )
    }

    @Test func withPermissionOnlyThePhotoIsSent() async {
        let calls = Calls()
        #expect(await ask(ocr: "some text", allowed: true, calls: calls)?.title == "MacBook")
        #expect(calls.images == 1)
        #expect(calls.texts.isEmpty)
    }

    @Test func withoutPermissionThePhotoNeverLeaves() async {
        let calls = Calls()
        #expect(await ask(ocr: "some text", allowed: false, calls: calls)?.title == "From text")
        #expect(await ask(ocr: " \n", allowed: false, calls: calls) == nil)
        #expect(calls.images == 0)
        #expect(calls.texts == ["some text"])
    }

    @Test func aPhotoTheAICannotReadFallsBackToItsText() async {
        let calls = Calls()
        #expect(await ask(ocr: "label", allowed: true, calls: calls, image: .failure(Offline()))?.title == "From text")
        #expect(await ask(ocr: "label", allowed: true, calls: calls, image: .success(.init(ai: false)))?.title == "From text")
        #expect(calls.texts == ["label", "label"])
    }

    @Test func offlineThereIsNoAnswer() async {
        let answer = await ask(ocr: "label", allowed: true, calls: Calls(), image: .failure(Offline()), text: .failure(Offline()))
        #expect(answer == nil)
    }

    @Test func photoDraftUsesTheTextFoundAndKeepsThePhotoData() {
        let withText = PhotoAI.photoDraft(ocrText: "Meta Quest 3S\n$7,679\n", defaultTitle: "Photo", metadata: "Camera: Apple iPhone 13")
        #expect(withText.title == "Meta Quest 3S")
        #expect(withText.content == "Meta Quest 3S\n$7,679\n\nCamera: Apple iPhone 13")

        let withoutText = PhotoAI.photoDraft(ocrText: " \n", defaultTitle: "Photo", metadata: "Camera: Apple iPhone 13")
        #expect(withoutText.title == "Photo")
        #expect(withoutText.content == "Camera: Apple iPhone 13")
    }

    @Test func endingTheSessionForgetsThePermission() async throws {
        let name = "PhotoAITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: PhotoAI.allowedKey)
        let session = AuthSession(
            isLoggedIn: true, userEmail: "a@example.com", isMock: false,
            wipeLocalData: {}, clearKeychain: {}, signOutRequest: {}, defaults: defaults
        )
        await session.signOut()
        #expect(defaults.object(forKey: PhotoAI.allowedKey) == nil)
    }

    /// The share extension can clear the credentials on a 401 without `clearSession` running.
    @Test(arguments: [("b@example.com", false), ("a@example.com", true)])
    func onlyTheSameAccountKeepsThePermission(email: String, kept: Bool) async throws {
        let name = "PhotoAITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("a@example.com", forKey: "auth.dataOwner")
        defaults.set(true, forKey: PhotoAI.allowedKey)
        let session = AuthSession(
            isLoggedIn: false, isMock: false,
            wipeLocalData: {}, clearKeychain: {},
            signInRequest: { email, _ in SignInResponse(token: "t", uid: email, client: nil, firstName: nil, lastName: nil) },
            saveCredentials: { _ in },
            meRequest: { throw Offline() },
            defaults: defaults
        )
        try await session.signIn(email: email, password: "x")
        #expect((defaults.object(forKey: PhotoAI.allowedKey) != nil) == kept)
    }

    @Test(arguments: [true, false])
    func theAIOnlyChoosesTheCollectionWhenTheUserDidNot(userPicked: Bool) {
        let mine = Collection(name: "Mine", cardCount: 0, serverID: "1")
        let suggested = Collection(name: "Suggested", cardCount: 0, serverID: "2")
        let merged = ScreenshotAI.merge(
            currentTitle: "", currentContent: "", ocrTitle: "", ocrContent: "",
            currentCollectionID: mine.id, userPickedCollection: userPicked,
            response: .init(ai: true, suggestedCollectionID: "2"), collections: [mine, suggested]
        )
        #expect(merged.selectedCollectionID == (userPicked ? mine.id : suggested.id))
    }
}
