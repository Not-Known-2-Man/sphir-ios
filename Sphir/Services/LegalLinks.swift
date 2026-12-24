//
//  LegalLinks.swift
//  Sphir
//
//  Public legal and support pages opened in the system browser.
//

import Foundation

enum LegalLinks {
    static let baseURL = URL(string: "https://sphir-web.onrender.com")!
    static let privacy = baseURL.appendingPathComponent("privacy")
    static let terms = baseURL.appendingPathComponent("terms")
    static let support = baseURL.appendingPathComponent("support")
}
