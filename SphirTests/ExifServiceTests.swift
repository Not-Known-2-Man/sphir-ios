//
//  ExifServiceTests.swift
//  SphirTests
//
//  Verifies S1: GPS coordinates are never read or formatted in photo metadata.
//

import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Sphir

struct ExifServiceTests {
    @Test func metadataIgnoresGPSAndKeepsDateAndCamera() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
        let image = renderer.image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
        let cgImage = try #require(image.cgImage)

        let data = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        )

        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:07:09 14:30:00"
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 15"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 19.4326,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 99.1332,
                kCGImagePropertyGPSLongitudeRef: "W"
            ]
        ]

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let metadata = ExifService.metadata(from: data as Data)
        let lines = metadata.summaryLines

        #expect(metadata.dateTaken != nil)
        #expect(metadata.cameraMake == "Apple")
        #expect(metadata.cameraModel == "iPhone 15")
        #expect(lines.contains { $0.hasPrefix("Taken: ") })
        #expect(lines.contains("Camera: Apple iPhone 15"))
        #expect(!lines.contains { $0.contains("Location") })
        #expect(!lines.contains { $0.contains("19.4326") || $0.contains("99.1332") })
    }

    @Test func pickerMetadataIgnoresGPSAndKeepsDateAndCamera() {
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:07:09 14:30:00"
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 15"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 19.4326,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 99.1332,
                kCGImagePropertyGPSLongitudeRef: "W"
            ]
        ]

        let metadata = ExifService.metadata(fromPickerInfo: [.mediaMetadata: props])
        let lines = metadata.summaryLines

        #expect(metadata.dateTaken != nil)
        #expect(lines.contains { $0.hasPrefix("Taken: ") })
        #expect(lines.contains("Camera: Apple iPhone 15"))
        #expect(!lines.contains { $0.contains("Location") })
        #expect(!lines.contains { $0.contains("19.4326") || $0.contains("99.1332") })
    }
}
