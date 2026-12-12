import Foundation

public enum GroundlogError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint, invalidCatalogue, invalidCredentials, credentialsRequired, mismatchedEndpoint
    case invalidField(String)
    case invalidPhoto, responseTooLarge, invalidResponse
    case http(Int)
    case server(String)
    case unsupportedModel, unreadableLabel

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "Enter an HTTPS base URL without a username, password, query, or fragment."
        case .invalidCatalogue: return "Use an HTTPS catalogue URL on port 443, up to 240 characters long."
        case .invalidCredentials: return "Check the username and API token in Settings."
        case .credentialsRequired: return "Add your username and device token in Settings."
        case .mismatchedEndpoint: return "Enter a new key for the selected server."
        case .invalidField(let field): return "Check the \(field) field."
        case .invalidPhoto: return "Choose a JPEG photograph under 4 MiB."
        case .responseTooLarge: return "The server response is too large."
        case .invalidResponse: return "The server returned an unexpected response."
        case .http(401), .http(403): return "Access denied. Check the credentials configured for this service."
        case .http(404): return "The requested endpoint or item was not found (HTTP 404)."
        case .http(429): return "Too many requests. Try again shortly."
        case .http(let code): return "The server returned HTTP \(code)."
        case .server(let message): return message
        case .unsupportedModel: return "Enter a vision model supported by this provider."
        case .unreadableLabel: return "No legible label was found. You can enter the details yourself."
        }
    }
}

/// A normalized base URL. Credentials are bound to this exact base, including its path.
public struct Endpoint: Hashable, Codable, Sendable {
    public let url: URL
    public var absoluteString: String { url.absoluteString }

    public init(_ raw: String) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 1024, !text.contains("\\"),
            var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
            parts.query == nil, parts.fragment == nil
        else { throw GroundlogError.invalidEndpoint }
        if let port = parts.port, !(1...65535).contains(port) { throw GroundlogError.invalidEndpoint }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        let allowed = CharacterSet(
            charactersIn: "/abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        guard parts.percentEncodedPath.unicodeScalars.allSatisfy(allowed.contains),
            !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw GroundlogError.invalidEndpoint }
        var path = parts.path
        while path.last == "/" { path.removeLast() }
        parts.path = path
        guard let url = parts.url else { throw GroundlogError.invalidEndpoint }
        self.url = url
    }

    public init(anodyneSource raw: String) throws {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= 240 else { throw GroundlogError.invalidCatalogue }
        try self.init(text)
        guard url.port == nil, absoluteString.unicodeScalars.count <= 240 else {
            throw GroundlogError.invalidCatalogue
        }
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(absoluteString)
    }

    func appending(_ components: [String], query: [URLQueryItem] = []) throws -> URL {
        let target = components.reduce(url) { $0.appendingPathComponent($1) }
        guard !query.isEmpty else { return target }
        guard var urlParts = URLComponents(url: target, resolvingAgainstBaseURL: false) else {
            throw GroundlogError.invalidEndpoint
        }
        urlParts.queryItems = query
        // Go decodes query items as form data, where an unescaped plus means a space.
        urlParts.percentEncodedQuery = urlParts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let result = urlParts.url else { throw GroundlogError.invalidEndpoint }
        return result
    }
}

public struct DeviceCredentials: Sendable {
    public let server: Endpoint
    public let username: String
    public let token: String

    public init(server: Endpoint, username: String, token: String) {
        self.server = server
        self.username = username
        self.token = token
    }

    public static func isValidUsername(_ value: String) -> Bool {
        value.range(of: #"^[a-z0-9_]{3,30}$"#, options: .regularExpression) != nil
    }

    public static func isValidToken(_ value: String) -> Bool {
        value.utf8.count == 43 && value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }
}

public struct Find: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let username: String
    public let substance: String
    public let dose: String
    public let brand: String
    public let location: String
    public let source: String
    public let hasPhoto: Bool
    public let createdAt: Date
    public var latitude: Double?
    public var longitude: Double?
}

/// Missing photo preserves an existing photo. removePhoto explicitly clears it during an edit.
public struct FindDraft: Codable, Equatable, Sendable {
    public var requestId = UUID().uuidString
    public var substance = ""
    public var dose = ""
    public var brand = ""
    public var location = ""
    public var source = ""
    public var photo: Data?
    public var removePhoto = false
    public var latitude: Double?
    public var longitude: Double?

    public init() {}
}

func validateJPEG(_ data: Data) throws {
    guard data.count <= 4 * 1024 * 1024, data.starts(with: [0xff, 0xd8, 0xff]),
        data.suffix(2).elementsEqual([0xff, 0xd9])
    else { throw GroundlogError.invalidPhoto }
}
