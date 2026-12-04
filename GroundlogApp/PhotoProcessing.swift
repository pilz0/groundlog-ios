import CoreTransferable
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PhotoError: LocalizedError {
    case unreadable, tooLarge
    var errorDescription: String? {
        switch self {
        case .unreadable: "This photograph could not be opened."
        case .tooLarge: "Choose a photograph smaller than 40 MiB and 100 megapixels."
        }
    }
}

/// A file transfer avoids loading an entire original photo into the app's memory.
struct PreparedPhoto: Transferable {
    let jpeg: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { received in
            try PreparedPhoto(url: received.file)
        }
    }

    init(url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, size <= 40 * 1024 * 1024 else { throw PhotoError.tooLarge }
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, readOptions),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else { throw PhotoError.unreadable }
        guard width <= 100_000_000 / height else { throw PhotoError.tooLarge }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw PhotoError.unreadable
        }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw PhotoError.unreadable }
        // Rebuild from pixels so source GPS, camera and user metadata do not travel with the image.
        let propertiesOut = [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary
        CGImageDestinationAddImage(destination, bitmap, propertiesOut)
        guard CGImageDestinationFinalize(destination), output.length <= 4 * 1024 * 1024 else {
            throw PhotoError.unreadable
        }
        self.jpeg = output as Data
    }
}

/// Runs image decompression outside the main actor during gallery scrolling.
enum PhotoThumbnail {
    static func decode(_ data: Data, maximum: Int) async throws -> CGImage {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width <= 12_000_000 / height
        else { throw PhotoError.unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximum,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PhotoError.unreadable
        }
        return image
    }
}
