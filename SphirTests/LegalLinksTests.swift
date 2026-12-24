//
//  LegalLinksTests.swift
//  SphirTests
//
//  Verifies S6: public legal and support URLs point to sphir-web.onrender.com.
//

import Foundation
import Testing
@testable import Sphir

struct LegalLinksTests {
    @Test func legalURLsMatchExpectedWebPages() {
        #expect(LegalLinks.baseURL.absoluteString == "https://sphir-web.onrender.com")
        #expect(LegalLinks.privacy.absoluteString == "https://sphir-web.onrender.com/privacy")
        #expect(LegalLinks.terms.absoluteString == "https://sphir-web.onrender.com/terms")
        #expect(LegalLinks.support.absoluteString == "https://sphir-web.onrender.com/support")
    }
}
