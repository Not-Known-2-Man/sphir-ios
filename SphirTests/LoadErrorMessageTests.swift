//
//  LoadErrorMessageTests.swift
//  SphirTests
//
//  Load-failure message mapping shared by the view loads.
//

import XCTest
import Foundation
@testable import Sphir

final class LoadErrorMessageTests: XCTestCase {
    private struct PlainError: Error {}

    func testCancellationYieldsNoMessage() {
        XCTAssertNil(LoadErrorMessage.forLoad(CancellationError()))
    }

    func testTransportErrorUsesFriendlyMessage() {
        let error = NetworkError.transport(URLError(.notConnectedToInternet))
        XCTAssertEqual(LoadErrorMessage.forLoad(error), "Couldn't reach Sphir. Check your connection.")
    }

    func testServerErrorUsesItsErrorDescription() {
        let error = NetworkError.server(status: 500, body: nil)
        XCTAssertNotNil(error.errorDescription)
        XCTAssertEqual(LoadErrorMessage.forLoad(error), error.errorDescription)
    }

    func testPlainErrorUsesLocalizedDescription() {
        let error = PlainError()
        XCTAssertEqual(LoadErrorMessage.forLoad(error), error.localizedDescription)
    }
}
