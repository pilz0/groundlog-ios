#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers

    public enum PhotoError: LocalizedError, Equatable, Sendable {
        case unreadable, tooLarge

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "This photograph could not be opened."
            case .tooLarge: return "Choose a photograph smaller than 40 MiB and 100 megapixels."
            }
        }
    }

    public struct PhotoCoordinate: Equatable, Sendable {
        public let latitude: Double
        public let longitude: Double

        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    public struct PreparedImage: Sendable {
        public let jpeg: Data
        public let location: String?
        public let coordinate: PhotoCoordinate?
    }

    public enum PhotoCodec {
        public static func prepare(url: URL) throws -> Data {
            try prepareWithMetadata(url: url).jpeg
        }

        public static func prepareWithMetadata(url: URL) throws -> PreparedImage {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0 else { throw PhotoError.unreadable }
            guard size <= 40 * 1024 * 1024 else { throw PhotoError.tooLarge }
            let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, readOptions),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { throw PhotoError.unreadable }
            let location = iptcLocation(from: properties)
            let coordinate = gpsCoordinate(from: properties)
            let bitmap = try decodeThumbnail(
                from: source, properties: properties, maxPixels: 100_000_000, maxSide: 1600,
                oversizeError: .tooLarge)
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
            return PreparedImage(jpeg: output as Data, location: location, coordinate: coordinate)
        }

        public static func thumbnail(data: Data, maximum: Int) throws -> CGImage {
            let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, readOptions),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { throw PhotoError.unreadable }
            return try decodeThumbnail(
                from: source, properties: properties, maxPixels: 25_000_000, maxSide: maximum,
                oversizeError: .unreadable)
        }

        public static func formatCityCountry(city rawCity: String?, country rawCountry: String?) -> String? {
            let city = cleanLocation(rawCity)
            let country = cleanLocation(rawCountry)
            switch (city, country) {
            case (let city?, let country?) where city.caseInsensitiveCompare(country) != .orderedSame:
                let combined = "\(city), \(country)"
                return combined.unicodeScalars.count <= 240 ? combined : city
            case (let city?, _):
                return city
            case (nil, let country?):
                return country
            case (nil, nil):
                return nil
            }
        }

        private static func cleanLocation(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let cleaned = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !cleaned.isEmpty, cleaned.unicodeScalars.count <= 240,
                !cleaned.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else { return nil }
            return cleaned
        }

        private static func gpsCoordinate(from properties: [CFString: Any]) -> PhotoCoordinate? {
            guard let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
                let rawLat = doubleValue(gps[kCGImagePropertyGPSLatitude]),
                let rawLon = doubleValue(gps[kCGImagePropertyGPSLongitude])
            else { return nil }
            let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).uppercased()
            let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).uppercased()
            let lat = latRef == "S" ? -abs(rawLat) : rawLat
            let lon = lonRef == "W" ? -abs(rawLon) : rawLon
            guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
                !(lat == 0 && lon == 0)
            else { return nil }
            return PhotoCoordinate(latitude: lat, longitude: lon)
        }

        private static func doubleValue(_ raw: Any?) -> Double? {
            if let number = raw as? NSNumber { return number.doubleValue }
            if let text = raw as? String { return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }

        private static func iptcLocation(from properties: [CFString: Any]) -> String? {
            guard let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] else { return nil }
            return formatCityCountry(
                city: iptc[kCGImagePropertyIPTCCity] as? String,
                country: iptc[kCGImagePropertyIPTCCountryPrimaryLocationName] as? String)
        }

        private static func decodeThumbnail(
            from source: CGImageSource, properties: [CFString: Any], maxPixels: Int, maxSide: Int,
            oversizeError: PhotoError
        ) throws -> CGImage {
            guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
                let height = properties[kCGImagePropertyPixelHeight] as? Int,
                width > 0, height > 0
            else { throw PhotoError.unreadable }
            guard width <= maxPixels / height else { throw oversizeError }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxSide,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw PhotoError.unreadable
            }
            return image
        }
    }
#endif
