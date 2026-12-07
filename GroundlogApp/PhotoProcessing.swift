import CoreLocation
import CoreTransferable
import Foundation
import GroundlogCore
import ImageIO
import Vision

/// A file transfer avoids loading an entire original photo into the app's memory.
struct PreparedPhoto: Transferable {
    let jpeg: Data
    let location: String?
    let coordinate: PhotoCoordinate?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { received in
            let prepared = try PhotoCodec.prepareWithMetadata(url: received.file)
            return PreparedPhoto(
                jpeg: prepared.jpeg, location: prepared.location, coordinate: prepared.coordinate)
        }
    }
}

enum PhotoLocation {
    static func lookup(for coordinate: PhotoCoordinate) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location) else { return nil }
        return placemarks.compactMap {
            PhotoCodec.formatCityCountry(city: $0.locality, country: $0.country)
        }.first
    }
}

/// Runs image decompression outside the main actor during gallery scrolling.
enum PhotoThumbnail {
    static func decode(_ data: Data, maximum: Int) async throws -> CGImage {
        try PhotoCodec.thumbnail(data: data, maximum: maximum)
    }
}

/// Extracts printed label text on device using Apple's Vision framework.
enum PhotoText {
    static func recognize(jpeg: Data) async -> String {
        await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return "" }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.automaticallyDetectsLanguage = true
            // Drug names and doses are frequently mangled by dictionary autocorrection.
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(data: jpeg, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return ""
            }
            guard !Task.isCancelled else { return "" }
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }
}
