//
//  PrivacyManifestTests.swift
//  SphirTests
//
//  Verifies S7: PrivacyInfo.xcprivacy declares the six expected data types
//  and does not declare any location data type.
//

import Foundation
import Testing
@testable import Sphir

struct PrivacyManifestTests {
    @Test func manifestDeclaresExpectedDataTypesWithoutLocation() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let collected = try #require(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])

        let declaredTypes = collected.compactMap { $0["NSPrivacyCollectedDataType"] as? String }
        let expectedTypes: Set<String> = [
            "NSPrivacyCollectedDataTypeEmailAddress",
            "NSPrivacyCollectedDataTypeName",
            "NSPrivacyCollectedDataTypeOtherUserContent",
            "NSPrivacyCollectedDataTypePhotosorVideos",
            "NSPrivacyCollectedDataTypeUserID",
            "NSPrivacyCollectedDataTypeContacts"
        ]

        #expect(collected.count == 6)
        #expect(Set(declaredTypes) == expectedTypes)
        #expect(!declaredTypes.contains { $0.localizedCaseInsensitiveContains("Location") })

        for entry in collected {
            #expect(entry["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
            #expect(entry["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
            let purposes = entry["NSPrivacyCollectedDataTypePurposes"] as? [String] ?? []
            #expect(purposes.contains("NSPrivacyCollectedDataTypePurposeAppFunctionality"))
        }
    }
}
