//
//  InfoPlistDriftTests.swift
//  SphirTests
//
//  Ensures Sphir/Info.plist and Sphir/Info-Debug.plist stay in sync apart from
//  NSAppTransportSecurity.NSAllowsLocalNetworking.
//

import XCTest

final class InfoPlistDriftTests: XCTestCase {

    private func loadPlist(named filename: String) throws -> [String: Any] {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot.appendingPathComponent("Sphir/\(filename)")
        let data = try Data(contentsOf: url)
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = raw as? [String: Any] else {
            XCTFail("Expected root dictionary in \(filename)")
            return [:]
        }
        return dict
    }

    private func strippingLocalNetworking(from plist: [String: Any]) -> [String: Any] {
        var copy = plist
        if var ats = copy["NSAppTransportSecurity"] as? [String: Any] {
            ats.removeValue(forKey: "NSAllowsLocalNetworking")
            if ats.isEmpty {
                copy.removeValue(forKey: "NSAppTransportSecurity")
            } else {
                copy["NSAppTransportSecurity"] = ats
            }
        }
        return copy
    }

    func testInfoAndInfoDebugPlistsOnlyDifferInNSAllowsLocalNetworking() throws {
        let releasePlist = try loadPlist(named: "Info.plist")
        let debugPlist = try loadPlist(named: "Info-Debug.plist")

        let debugATS = try XCTUnwrap(
            debugPlist["NSAppTransportSecurity"] as? [String: Any],
            "Info-Debug.plist must contain NSAppTransportSecurity."
        )
        XCTAssertEqual(
            debugATS["NSAllowsLocalNetworking"] as? Bool,
            true,
            "Info-Debug.plist must set NSAllowsLocalNetworking to true."
        )

        if let releaseATS = releasePlist["NSAppTransportSecurity"] as? [String: Any],
           let releaseValue = releaseATS["NSAllowsLocalNetworking"] {
            XCTAssertEqual(
                releaseValue as? Bool,
                false,
                "Info.plist must have NSAllowsLocalNetworking set to false or absent."
            )
        }

        let normalizedRelease = strippingLocalNetworking(from: releasePlist)
        let normalizedDebug = strippingLocalNetworking(from: debugPlist)

        let allKeys = Set(normalizedRelease.keys).union(normalizedDebug.keys)
        let differingKeys = allKeys.filter { key in
            let lhs = normalizedRelease[key].map { $0 as AnyObject }
            let rhs = normalizedDebug[key].map { $0 as AnyObject }
            switch (lhs, rhs) {
            case (nil, nil):
                return false
            case let (l?, r?):
                return !l.isEqual(r)
            default:
                return true
            }
        }.sorted()

        XCTAssertTrue(
            differingKeys.isEmpty,
            "Info.plist and Info-Debug.plist drifted on top-level keys: \(differingKeys.joined(separator: ", "))"
        )
    }
}
