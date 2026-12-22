//
//  SyncStatusLabelTests.swift
//  SphirTests
//
//  A card that has not reached the server says so. The upload can also fail with
//  internet, so the badge must not claim the device is offline.
//

import Foundation
import Testing
@testable import Sphir

struct SyncStatusLabelTests {
    @Test func aCardNotUploadedYetIsPendingNotOffline() throws {
        let path = try #require(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try #require(Bundle(path: path))
        #expect(spanish.localizedString(forKey: "Pending upload", value: nil, table: nil) == "Pendiente de subir")
        #expect(SyncStatus.offline.label == String(localized: "Pending upload"))
        #expect(SyncStatus.offline.iconName == "icloud.and.arrow.up")
    }

    /// Card.swift is also compiled into the share extension, which has its own catalog.
    @Test func bothCatalogsTranslateTheBadge() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Sphir/Localizable.xcstrings", "SphirShare/Localizable.xcstrings"] {
            let catalog = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            #expect(catalog.contains("\"Pending upload\": {"), "\(path)")
            #expect(catalog.contains("\"Pendiente de subir\""), "\(path)")
        }
    }

    /// Stored cards keep their raw value, so nothing needs migrating.
    @Test func otherStatesAndStoredValuesStayTheSame() {
        #expect(SyncStatus.offline.rawValue == "offline")
        #expect(SyncStatus.synced.label == String(localized: "Synced"))
        #expect(SyncStatus.syncing.label == String(localized: "Syncing"))
    }
}
