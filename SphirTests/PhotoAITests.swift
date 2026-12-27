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
        ocr: String, consent: AIConsent, calls: Calls,
        image: Result<ScreenshotAIResponse, Error> = .success(.init(ai: true, title: "MacBook")),
        text: Result<ScreenshotAIResponse, Error> = .success(.init(ai: true, title: "From text"))
    ) async -> ScreenshotAIResponse? {
        await PhotoAI.answer(
            imageData: photo, ocrText: ocr, consent: consent,
            fromImage: { _ in calls.images += 1; return try image.get() },
            fromText: { calls.texts.append($0); return try text.get() }
        )
    }

    @Test func withPermissionOnlyThePhotoIsSent() async {
        let calls = Calls()
        #expect(await ask(ocr: "some text", consent: .all, calls: calls)?.title == "MacBook")
        #expect(calls.images == 1)
        #expect(calls.texts.isEmpty)
    }

    @Test func withoutPermissionThePhotoNeverLeaves() async {
        let calls = Calls()
        #expect(await ask(ocr: "some text", consent: .textOnly, calls: calls)?.title == "From text")
        #expect(await ask(ocr: " \n", consent: .textOnly, calls: calls) == nil)
        #expect(calls.images == 0)
        #expect(calls.texts == ["some text"])
    }

    @Test func aPhotoTheAICannotReadFallsBackToItsText() async {
        let calls = Calls()
        #expect(await ask(ocr: "label", consent: .all, calls: calls, image: .failure(Offline()))?.title == "From text")
        #expect(await ask(ocr: "label", consent: .all, calls: calls, image: .success(.init(ai: false)))?.title == "From text")
        #expect(calls.texts == ["label", "label"])
    }

    @Test func offlineThereIsNoAnswer() async {
        let answer = await ask(ocr: "label", consent: .all, calls: Calls(), image: .failure(Offline()), text: .failure(Offline()))
        #expect(answer == nil)
    }

    /// Without an answer the form says so, but only when there was something to ask.
    @Test func aMissingAnswerIsOnlyReportedWhenTheAIWasAsked() {
        func asked(_ consent: AIConsent, ocr: String = "", image: Data? = nil) -> Bool {
            PhotoAI.hasSomethingToSend(imageData: image, ocrText: ocr, consent: consent)
        }
        #expect(asked(.all, image: photo))
        #expect(asked(.all, ocr: "label"))
        #expect(asked(.textOnly, ocr: "label", image: photo))
        #expect(!asked(.textOnly, ocr: " \n", image: photo))
        #expect(!asked(.off, ocr: "label", image: photo))
    }

    /// A stalled connection must not leave the form "reading" for minutes.
    @Test func aSlowAnswerIsReportedAndStillUsed() async {
        var slow = 0
        let late = await PhotoAI.answer(patience: .milliseconds(20), onSlow: { slow += 1 }) {
            // Waits for the report itself, not a fixed time: the main actor may be busy.
            for _ in 0..<1000 where slow == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            return ScreenshotAIResponse(ai: true, title: "Late")
        }
        #expect(slow == 1)
        #expect(late?.title == "Late")
    }

    @Test func aQuickAnswerIsNotReportedAsSlow() async {
        var slow = 0
        _ = await PhotoAI.answer(patience: .milliseconds(200), onSlow: { slow += 1 }) { nil }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(slow == 0)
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
        defaults.set(AIConsent.all.rawValue, forKey: AIConsent.key)
        let session = AuthSession(
            isLoggedIn: true, userEmail: "a@example.com", isMock: false,
            wipeLocalData: {}, clearKeychain: {}, signOutRequest: {},
            defaults: defaults, sharedDefaults: defaults
        )
        await session.signOut()
        #expect(defaults.object(forKey: AIConsent.key) == nil)
    }

    /// The share extension can clear the credentials on a 401 without `clearSession` running.
    @Test(arguments: [("b@example.com", false), ("a@example.com", true)])
    func onlyTheSameAccountKeepsThePermission(email: String, kept: Bool) async throws {
        let name = "PhotoAITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("a@example.com", forKey: "auth.dataOwner")
        defaults.set(AIConsent.all.rawValue, forKey: AIConsent.key)
        let session = AuthSession(
            isLoggedIn: false, isMock: false,
            wipeLocalData: {}, clearKeychain: {},
            signInRequest: { email, _ in SignInResponse(token: "t", uid: email, client: nil, firstName: nil, lastName: nil) },
            saveCredentials: { _ in },
            meRequest: { throw Offline() },
            defaults: defaults, sharedDefaults: defaults
        )
        try await session.signIn(email: email, password: "x")
        #expect((defaults.object(forKey: AIConsent.key) != nil) == kept)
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

    // MARK: - One request per photo

    @MainActor private final class Sender {
        var sent = 0
        var open = false
        var answers: [Result<ScreenshotAIResponse, Error>] = []
        func send() async throws -> ScreenshotAIResponse {
            sent += 1
            while !open { try await Task.sleep(for: .milliseconds(5)) }
            return try answers.removeFirst().get()
        }
    }

    /// The form asks, the user saves (the form stops waiting) and the saved card asks again.
    @Test @MainActor func savingWhileTheAIReadsThePhotoDoesNotSendItTwice() async throws {
        let sender = Sender()
        sender.answers = [.success(.init(ai: true, title: "Console"))]
        let recognizer = PhotoRecognizer { _ in try await sender.send() }
        let photo = Data([1, 2, 3])
        let form = Task { try? await recognizer.answer(photo) }
        while sender.sent == 0 { await Task.yield() }
        form.cancel()
        let card = Task { try await recognizer.answer(photo) }
        try await Task.sleep(for: .milliseconds(20))
        sender.open = true
        #expect(try await card.value.title == "Console")
        #expect(try await recognizer.answer(photo).title == "Console", "answered before the card asked")
        #expect(sender.sent == 1)
    }

    @Test @MainActor func aPhotoWithoutAUsefulAnswerCanBeSentAgain() async throws {
        let sender = Sender()
        sender.open = true
        sender.answers = [.failure(URLError(.timedOut)), .success(.init(ai: false)), .success(.init(ai: true, title: "Third"))]
        let recognizer = PhotoRecognizer { _ in try await sender.send() }
        let photo = Data([1])
        await #expect(throws: URLError.self) { try await recognizer.answer(photo) }
        #expect(try await recognizer.answer(photo).ai == false)
        #expect(try await recognizer.answer(photo).title == "Third")
    }

    @Test @MainActor func anotherPhotoOrASignOutNeedsANewRequest() async throws {
        let sender = Sender()
        sender.open = true
        sender.answers = Array(repeating: .success(.init(ai: true)), count: 3)
        let recognizer = PhotoRecognizer { _ in try await sender.send() }
        _ = try await recognizer.answer(Data([1]))
        _ = try await recognizer.answer(Data([2]))
        recognizer.forget()
        _ = try await recognizer.answer(Data([2]))
        #expect(sender.sent == 3)
    }

    /// The form and the saved card compress the same picture on their own.
    @Test func thePhotoSentIsTheSameEachTime() throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).jpegData(withCompressionQuality: 0.8) { ctx in
            for x in 0..<30 { UIColor(hue: CGFloat(x) / 30, saturation: 1, brightness: 1, alpha: 1).setFill(); ctx.fill(CGRect(x: x * 10, y: 0, width: 10, height: 200)) }
        }
        #expect(ImageCompression.jpegForUpload(picture) == ImageCompression.jpegForUpload(picture))
    }

    @Test @MainActor func anOldFailureAfterForgetDoesNotClearTheNewerRequest() async throws {
        var sent = 0
        var continuations: [CheckedContinuation<ScreenshotAIResponse, Error>] = []
        let recognizer = PhotoRecognizer { _ in
            sent += 1
            return try await withCheckedThrowingContinuation { continuations.append($0) }
        }
        let photo = Data([9, 8, 7])

        let requestA = Task { try? await recognizer.answer(photo) }
        while continuations.count < 1 { await Task.yield() }

        recognizer.forget()

        let requestB = Task { try await recognizer.answer(photo) }
        while continuations.count < 2 { await Task.yield() }

        continuations[0].resume(throwing: Offline())
        _ = await requestA.value

        let thirdCaller = Task { try await recognizer.answer(photo) }
        try await Task.sleep(for: .milliseconds(20))

        #expect(sent == 2)
        // A wrong extra request must fail the test, not leave it waiting.
        continuations.dropFirst(2).forEach { $0.resume(throwing: Offline()) }
        continuations[1].resume(returning: .init(ai: true, title: "From B"))
        #expect(try await requestB.value.title == "From B")
        #expect((try? await thirdCaller.value.title) == "From B")
    }
}
