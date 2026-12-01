//
//  NetworkServiceCancellationTests.swift
//  SphirTests
//

import Testing
import Foundation
@testable import Sphir

/// Never answers: the request stays in flight until the task is cancelled.
private final class HangingStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var onStart: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.onStart?() }
    override func stopLoading() {}
}

/// Fails at once like an offline device.
private final class OfflineStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

/// Fails with URLError(.cancelled) although no Task was cancelled (e.g. session invalidation).
private final class NonTaskCancelStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }
    override func stopLoading() {}
}

private func makeService(_ protocolClass: AnyClass) -> NetworkService {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [protocolClass]
    return NetworkService(session: URLSession(configuration: config), allowsNetwork: true)
}

@Suite("NetworkService cancellation", .serialized)
struct NetworkServiceCancellationTests {

    @Test("A cancelled in-flight request throws CancellationError, not a transport error")
    func cancelledRequestThrowsCancellationError() async throws {
        let service = makeService(HangingStubProtocol.self)
        let started = AsyncStream<Void>.makeStream()
        HangingStubProtocol.onStart = { started.continuation.yield() }
        defer { HangingStubProtocol.onStart = nil }

        let task = Task {
            let _: EmptyResponse = try await service.request("/api/v1/users/search", authorized: false)
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()

        let result = await task.result
        switch result {
        case .success:
            Issue.record("Expected the cancelled request to throw")
        case .failure(let error):
            #expect(error is CancellationError, "Expected CancellationError, got \(error)")
        }
    }

    @Test("A URLError.cancelled while the Task is not cancelled still throws NetworkError.transport")
    func nonTaskCancelledStillThrowsTransport() async throws {
        let service = makeService(NonTaskCancelStubProtocol.self)
        do {
            let _: EmptyResponse = try await service.request("/api/v1/users/search", authorized: false)
            Issue.record("Expected the request to throw")
        } catch NetworkError.transport(let underlying) {
            #expect((underlying as? URLError)?.code == .cancelled)
            #expect(NetworkError.transport(underlying).errorDescription
                    == String(localized: "Couldn't reach Sphir. Check your connection."))
        } catch {
            Issue.record("Expected NetworkError.transport, got \(error)")
        }
    }

    @Test("An offline request still throws NetworkError.transport with its message")
    func offlineRequestStillThrowsTransport() async throws {
        let service = makeService(OfflineStubProtocol.self)
        do {
            let _: EmptyResponse = try await service.request("/api/v1/users/search", authorized: false)
            Issue.record("Expected the offline request to throw")
        } catch NetworkError.transport(let underlying) {
            #expect((underlying as? URLError)?.code == .notConnectedToInternet)
            #expect(NetworkError.transport(underlying).errorDescription
                    == String(localized: "Couldn't reach Sphir. Check your connection."))
        } catch {
            Issue.record("Expected NetworkError.transport, got \(error)")
        }
    }
}
