#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    import CoreGraphics
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers
    import XCTest

    @testable import GroundlogCore

    final class PhotoTests: XCTestCase {
        private func makeJPEG(width: Int, height: Int, metadata: [CFString: Any] = [:]) throws -> Data {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw PhotoError.unreadable }
            context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cgImage = try XCTUnwrap(context.makeImage())
            let data = NSMutableData()
            let destination = try XCTUnwrap(
                CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
            var props = metadata
            props[kCGImageDestinationLossyCompressionQuality] = 0.7
            CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return data as Data
        }

        func testPrepareStripsGPSAndEXIFMetadataAndResizes() throws {
            let metadata: [CFString: Any] = [
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 52.52,
                    kCGImagePropertyGPSLongitude: 13.405,
                ],
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifUserComment: "private note",
                    kCGImagePropertyExifDateTimeOriginal: "2026:12:07 09:00:00",
                ],
            ]
            let sourceJPEG = try makeJPEG(width: 2400, height: 1200, metadata: metadata)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("groundlog-photo-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: url) }
            try sourceJPEG.write(to: url)

            let output = try PhotoCodec.prepare(url: url)
            try validateJPEG(output)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(output as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1600)
            XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 800)
            XCTAssertNil(props[kCGImagePropertyGPSDictionary])
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            XCTAssertNil(exif?[kCGImagePropertyExifUserComment])
            XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal])
        }

        func testThumbnailAcceptsStandard12MPPhonePhotoAndRejectsCorruptData() throws {
            let twelveMP = try makeJPEG(width: 4032, height: 3024)
            let thumb = try PhotoCodec.thumbnail(data: twelveMP, maximum: 500)
            XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 500)
            XCTAssertGreaterThan(thumb.width, 0)

            XCTAssertThrowsError(try PhotoCodec.thumbnail(data: Data("bad".utf8), maximum: 500)) { error in
                XCTAssertEqual(error as? PhotoError, .unreadable)
            }
            let emptyURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("groundlog-empty-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: emptyURL) }
            try Data().write(to: emptyURL)
            XCTAssertThrowsError(try PhotoCodec.prepare(url: emptyURL)) { error in
                XCTAssertEqual(error as? PhotoError, .unreadable)
            }
        }

        func testPrepareWithMetadataExtractsGPSAndIPTCCityWhileStrippingOutput() throws {
            let metadata: [CFString: Any] = [
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 33.8688,
                    kCGImagePropertyGPSLatitudeRef: "S",
                    kCGImagePropertyGPSLongitude: 151.2093,
                    kCGImagePropertyGPSLongitudeRef: "E",
                ],
                kCGImagePropertyIPTCDictionary: [
                    kCGImagePropertyIPTCCity: "  Karlsruhe  ",
                    kCGImagePropertyIPTCCountryPrimaryLocationName: "Germany",
                    kCGImagePropertyIPTCSubLocation: "Innenstadt",
                ],
            ]
            let sourceJPEG = try makeJPEG(width: 400, height: 300, metadata: metadata)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("groundlog-loc-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: url) }
            try sourceJPEG.write(to: url)

            let prepared = try PhotoCodec.prepareWithMetadata(url: url)
            XCTAssertEqual(prepared.location, "Karlsruhe, Germany")
            XCTAssertEqual(PhotoCodec.formatCityCountry(city: "Singapore", country: "Singapore"), "Singapore")
            XCTAssertEqual(PhotoCodec.formatCityCountry(city: "Karlsruhe", country: nil), "Karlsruhe")
            let coordinate = try XCTUnwrap(prepared.coordinate)
            XCTAssertEqual(coordinate.latitude, -33.8688, accuracy: 0.0001)
            XCTAssertEqual(coordinate.longitude, 151.2093, accuracy: 0.0001)

            let outputSource = try XCTUnwrap(CGImageSourceCreateWithData(prepared.jpeg as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(outputSource, 0, nil) as? [CFString: Any])
            XCTAssertNil(props[kCGImagePropertyGPSDictionary])
            XCTAssertNil(props[kCGImagePropertyIPTCDictionary])

            let westMetadata: [CFString: Any] = [
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 37.7749,
                    kCGImagePropertyGPSLatitudeRef: "N",
                    kCGImagePropertyGPSLongitude: 122.4194,
                    kCGImagePropertyGPSLongitudeRef: "W",
                ]
            ]
            let westURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("groundlog-west-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: westURL) }
            try makeJPEG(width: 200, height: 200, metadata: westMetadata).write(to: westURL)
            let westPrepared = try PhotoCodec.prepareWithMetadata(url: westURL)
            XCTAssertNil(westPrepared.location)
            let westCoord = try XCTUnwrap(westPrepared.coordinate)
            XCTAssertEqual(westCoord.latitude, 37.7749, accuracy: 0.0001)
            XCTAssertEqual(westCoord.longitude, -122.4194, accuracy: 0.0001)
        }
    }
#endif
