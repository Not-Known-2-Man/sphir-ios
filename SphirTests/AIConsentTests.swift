//
//  AIConsentTests.swift
//  SphirTests
//
//  S8: nothing goes to the AI before the user allows it.
//

import Foundation
import Testing
import UIKit
@testable import Sphir

private final class PreviewStubProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded {
        let method: String
        let queryItems: [URLQueryItem]
        let body: [String: Any]?
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var recorded: [Recorded] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = Self.bodyData(from: request)
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let queryItems = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        Self.recorded.append(Recorded(method: request.httpMethod ?? "?", queryItems: queryItems, body: json))

        let (status, responseBody) = Self.handler?(request) ?? (200, #"{"url":"https://a.test","title":"T"}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func bodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

@MainActor
@Suite(.serialized)
struct AIConsentTests {
    private struct Offline: Error {}

    private func stubbedService() -> NetworkService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PreviewStubProtocol.self]
        PreviewStubProtocol.recorded = []
        return NetworkService(session: URLSession(configuration: config))
    }

    private func makeDefaults() throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let name = "AIConsentTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    private func decodePreview(_ json: String) throws -> LinkPreview {
        try JSONDecoder().decode(LinkPreview.self, from: Data(json.utf8))
    }

    private func decodeBusiness(_ json: String = #"{"id":7,"title":"T"}"#) throws -> BusinessDTO {
        try JSONDecoder().decode(BusinessDTO.self, from: Data(json.utf8))
    }

    // MARK: - NetworkService preview ai query & body

    @Test func previewQueryAndBodyWithAndWithoutAI() async throws {
        let service = stubbedService()
        PreviewStubProtocol.handler = { _ in (200, #"{"url":"https://a.test","title":"T"}"#) }

        _ = try await service.preview(url: "https://a.test", html: nil, ai: true)
        _ = try await service.preview(url: "https://a.test", html: "<head></head>", ai: true)
        _ = try await service.preview(url: "https://a.test", html: nil, ai: false)
        _ = try await service.preview(url: "https://a.test", html: "<head></head>", ai: false)

        #expect(PreviewStubProtocol.recorded.count == 4)
        #expect(PreviewStubProtocol.recorded[0].queryItems.contains { $0.name == "ai" } == false)
        #expect(PreviewStubProtocol.recorded[1].body?["ai"] == nil)
        #expect(PreviewStubProtocol.recorded[2].queryItems.contains { $0.name == "ai" && $0.value == "false" })
        #expect(PreviewStubProtocol.recorded[3].body?["ai"] as? Bool == false)
    }

    @Test func previewGetRetryAfterRejectedPostPreservesAIFalse() async throws {
        let service = stubbedService()
        PreviewStubProtocol.handler = { request in
            request.httpMethod == "POST"
                ? (404, #"{"error":"Not found"}"#)
                : (200, #"{"url":"https://a.test","title":"T"}"#)
        }

        _ = try await service.preview(url: "https://a.test", html: "<head></head>", ai: false)

        #expect(PreviewStubProtocol.recorded.map(\.method) == ["POST", "GET"])
        #expect(PreviewStubProtocol.recorded[0].body?["ai"] as? Bool == false)
        #expect(PreviewStubProtocol.recorded[1].queryItems.contains { $0.name == "ai" && $0.value == "false" })
    }

    // MARK: - ClipFlowModel consent states

    @Test(arguments: [
        (AIConsent?.none, false, true),
        (AIConsent?.some(.off), false, false),
        (AIConsent?.some(.textOnly), true, false),
        (AIConsent?.some(.all), true, false)
    ])
    func clipFlowStartRespectsConsent(consent: AIConsent?, expectedAI: Bool, expectedAsks: Bool) async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        if let consent { defaults.set(consent.rawValue, forKey: AIConsent.key) }

        var requestedAI: [Bool] = []
        let preview = try decodePreview(#"{"url":"https://a.test","title":"Page"}"#)
        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://a.test"),
            sharedCollections: [],
            signedIn: true,
            queue: { _ in UUID() },
            consentStore: defaults,
            previewRequest: { _, _, ai in
                requestedAI.append(ai)
                return preview
            }
        )

        await model.start()

        #expect(requestedAI == [expectedAI])
        #expect(model.asksAIConsent == expectedAsks)
    }

    @Test func answeringAllCompletesOnlyUntouchedFieldsAndStoresAnswer() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let pagePreview = try decodePreview(#"{"url":"https://a.test","title":"Page Title","description":"","image":"https://a.test/page.jpg"}"#)
        let aiPreview = try decodePreview(#"{"url":"https://a.test","title":"AI Title","description":"AI Description","image":"https://a.test/ai.jpg","price":"$19","ai":true}"#)
        var requestedAI: [Bool] = []
        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://a.test"),
            sharedCollections: [],
            signedIn: true,
            queue: { _ in UUID() },
            consentStore: defaults,
            previewRequest: { _, _, ai in
                requestedAI.append(ai)
                return ai ? aiPreview : pagePreview
            }
        )

        await model.start()
        #expect(model.asksAIConsent)

        let pickedJPEG = try #require(UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        })
        model.draft.title = "My Title"
        model.pickImage(pickedJPEG)

        await model.answerAIConsent(.all)

        #expect(requestedAI == [false, true])
        #expect(model.asksAIConsent == false)
        #expect(AIConsent.current(in: defaults) == .all)
        #expect(model.draft.title == "My Title")
        #expect(model.draft.description == "AI Description")
        #expect(model.draft.price == "$19")
        #expect(model.draft.imageURL == "https://a.test/page.jpg")
        #expect(model.aiFilled)
        #expect(model.showsPrice)
    }

    @Test func answeringOffSendsNothingMoreAndStoresAnswer() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let pagePreview = try decodePreview(#"{"url":"https://a.test","title":"Page Title"}"#)
        var calls = 0
        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://a.test"),
            sharedCollections: [],
            signedIn: true,
            queue: { _ in UUID() },
            consentStore: defaults,
            previewRequest: { _, _, _ in
                calls += 1
                return pagePreview
            }
        )

        await model.start()
        await model.answerAIConsent(.off)

        #expect(calls == 1)
        #expect(model.asksAIConsent == false)
        #expect(AIConsent.current(in: defaults) == .off)
    }

    @Test func lateAIAnswerAfterSavingChangesNothing() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let pagePreview = try decodePreview(#"{"url":"https://a.test","title":"Page Title"}"#)
        let aiPreview = try decodePreview(#"{"url":"https://a.test","title":"AI Title","description":"AI Desc","ai":true}"#)
        let savedDTO = try decodeBusiness()
        var gateOpen = false
        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://a.test"),
            sharedCollections: [],
            signedIn: true,
            queue: { _ in UUID() },
            createCardRequest: { _ in savedDTO },
            consentStore: defaults,
            previewRequest: { _, _, ai in
                if !ai { return pagePreview }
                while !gateOpen { try await Task.sleep(for: .milliseconds(5)) }
                return aiPreview
            }
        )

        await model.start()
        let answerTask = Task { await model.answerAIConsent(.all) }
        await Task.yield()
        await model.save()
        #expect(model.phase == .saved)

        gateOpen = true
        await answerTask.value

        #expect(model.draft.title == "Page Title")
        #expect(model.draft.description == "")
        #expect(model.aiFilled == false)
    }

    @Test func offlinePreviewDoesNotAskForAIConsent() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let model = ClipFlowModel(
            content: SharedContent(urlString: "https://a.test"),
            sharedCollections: [],
            signedIn: true,
            queue: { _ in UUID() },
            consentStore: defaults,
            previewRequest: { _, _, _ in throw Offline() }
        )

        await model.start()

        #expect(model.phase == .preview)
        #expect(model.asksAIConsent == false)
    }

    // MARK: - PhotoAI consent

    @Test func photoAIAnswerOffMakesNoCallAndTextOnlyNeverSendsPhoto() async throws {
        let photo = try #require(UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        })

        var imageCalls = 0
        var textCalls = 0
        let offResult = await PhotoAI.answer(
            imageData: photo, ocrText: "receipt", consent: .off,
            fromImage: { _ in imageCalls += 1; return ScreenshotAIResponse(ai: true, title: "Img") },
            fromText: { _ in textCalls += 1; return ScreenshotAIResponse(ai: true, title: "Txt") }
        )
        #expect(offResult == nil)
        #expect(imageCalls == 0)
        #expect(textCalls == 0)

        let textOnlyResult = await PhotoAI.answer(
            imageData: photo, ocrText: "receipt", consent: .textOnly,
            fromImage: { _ in imageCalls += 1; return ScreenshotAIResponse(ai: true, title: "Img") },
            fromText: { _ in textCalls += 1; return ScreenshotAIResponse(ai: true, title: "Txt") }
        )
        #expect(textOnlyResult?.title == "Txt")
        #expect(imageCalls == 0)
        #expect(textCalls == 1)
    }

    // MARK: - AuthSession shared store clearing

    /// A rejected session is not a sign-out: the same account signs in again and is not asked twice.
    @Test func expiredSessionKeepsTheAnswerForTheSameAccountOnly() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let (shared, sharedCleanup) = try makeDefaults()
        defer { sharedCleanup() }
        shared.set(AIConsent.textOnly.rawValue, forKey: AIConsent.key)
        let session = AuthSession(
            isLoggedIn: true, userEmail: "a@example.com", isMock: false,
            wipeLocalData: {}, clearKeychain: {},
            signInRequest: { email, _ in SignInResponse(token: "t", uid: email, client: nil, firstName: nil, lastName: nil) },
            saveCredentials: { _ in },
            meRequest: { throw Offline() },
            defaults: defaults, sharedDefaults: shared
        )

        session.handleUnauthorized()
        #expect(!session.isLoggedIn)
        try await session.signIn(email: "a@example.com", password: "x")
        #expect(AIConsent.current(in: shared) == .textOnly)

        session.handleUnauthorized()
        try await session.signIn(email: "b@example.com", password: "x")
        #expect(AIConsent.current(in: shared) == nil)
    }

    @Test func authSessionClearsSharedConsentOnSignOutAndAccountSwitch() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let (shared, sharedCleanup) = try makeDefaults()
        defer { sharedCleanup() }

        shared.set(AIConsent.all.rawValue, forKey: AIConsent.key)
        let signOutSession = AuthSession(
            isLoggedIn: true, userEmail: "a@example.com", isMock: false,
            wipeLocalData: {}, clearKeychain: {}, signOutRequest: {},
            defaults: defaults, sharedDefaults: shared
        )
        await signOutSession.signOut()
        #expect(AIConsent.current(in: shared) == nil)

        defaults.set("a@example.com", forKey: "auth.dataOwner")
        shared.set(AIConsent.textOnly.rawValue, forKey: AIConsent.key)
        let switchSession = AuthSession(
            isLoggedIn: false, isMock: false,
            wipeLocalData: {}, clearKeychain: {},
            signInRequest: { email, _ in SignInResponse(token: "t", uid: email, client: nil, firstName: nil, lastName: nil) },
            saveCredentials: { _ in },
            meRequest: { throw Offline() },
            defaults: defaults, sharedDefaults: shared
        )
        try await switchSession.signIn(email: "b@example.com", password: "x")
        #expect(AIConsent.current(in: shared) == nil)
    }
}
