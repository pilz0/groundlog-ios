import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public struct FindsClient: Sendable {
    public let server: Endpoint
    private let credentials: DeviceCredentials?
    private let transport: any HTTPTransport

    public init(server: Endpoint, credentials: DeviceCredentials? = nil) {
        self.init(server: server, credentials: credentials, transport: PrivateTransport())
    }

    init(server: Endpoint, credentials: DeviceCredentials?, transport: any HTTPTransport) {
        self.server = server
        self.credentials = credentials
        self.transport = transport
    }

    private func request(
        _ components: [String], method: String = "GET", query: [URLQueryItem] = [],
        authRequired: Bool = false, body: Data? = nil,
        limit: Int = 512 * 1024
    ) async throws -> Data {
        var request = URLRequest(url: try server.appending(["v1"] + components, query: query))
        request.timeoutInterval = 30
        request.httpMethod = method
        request.httpBody = body
        let jpeg = components.last == "photo" || components.last == "thumbnail"
        request.setValue(jpeg ? "image/jpeg" : "application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let credentials {
            guard credentials.server == server else { throw GroundlogError.mismatchedEndpoint }
            guard DeviceCredentials.isValidUsername(credentials.username),
                DeviceCredentials.isValidToken(credentials.token)
            else { throw GroundlogError.invalidCredentials }
            let auth = Data("\(credentials.username):\(credentials.token)".utf8).base64EncodedString()
            request.setValue("Basic " + auth, forHTTPHeaderField: "Authorization")
        } else if authRequired {
            throw GroundlogError.credentialsRequired
        }
        let result = try await transport.send(request, limit: limit)
        guard (200...299).contains(result.status) else {
            if (components.last == "thumbnail" && [405, 501].contains(result.status)) || [401, 403, 404, 429].contains(result.status) { throw GroundlogError.http(result.status) }
            // Error text is defined by the site operator. Never display provider response bodies.
            if let message = try? JSONDecoder().decode(SiteError.self, from: result.body),
                !message.error.isEmpty, message.error.count <= 200
            {
                throw GroundlogError.server(message.error)
            }
            throw GroundlogError.http(result.status)
        }
        return result.body
    }

    public func me() async throws -> String {
        struct Me: Decodable { let username: String }
        return try await decode(Me.self, data: request(["me"], authRequired: true)).username
    }

    public func list(photosOnly: Bool, mine: Bool, before: Int? = nil) async throws -> [Find] {
        var query: [URLQueryItem] = []
        if photosOnly { query.append(.init(name: "photos", value: "1")) }
        if mine { query.append(.init(name: "mine", value: "1")) }
        if let before { query.append(.init(name: "before", value: try recordID(before))) }
        return try await decode([Find].self, data: request(["finds"], query: query, authRequired: mine))
    }

    /// Every visible find that has coordinates, newest first.
    public func map() async throws -> [Find] {
        try await decode([Find].self, data: request(["map"], limit: 8 * 1024 * 1024))
    }

    public func find(id: Int) async throws -> Find {
        try await decode(Find.self, data: request(["finds", try recordID(id)]))
    }

    /// A legacy server may return a not-found response or its HTML landing page.
    public func preview(id: Int) async throws -> (data: Data, isThumbnail: Bool) {
        do {
            let data = try await request(["finds", try recordID(id), "thumbnail"], limit: 4 * 1024 * 1024)
            try validateJPEG(data)
            return (data, true)
        } catch GroundlogError.http(let status) where [404, 405, 501].contains(status) {
            // Only treat a missing route as unsupported if the original succeeds.
        } catch GroundlogError.invalidPhoto {
            // Some servers serve HTML for unrecognized routes.
        }
        try Task.checkCancellation()
        return (try await photo(id: id), false)
    }

    public func photo(id: Int) async throws -> Data {
        let data = try await request(["finds", try recordID(id), "photo"], limit: 4 * 1024 * 1024)
        try validateJPEG(data)
        return data
    }

    /// The API measures a trimmed query in Unicode scalars, matching Go's rune count.
    public static func acceptsSubstanceQuery(_ text: String) -> Bool {
        (2...120).contains(text.unicodeScalars.count)
    }

    public func suggestions(query: String, source: Endpoint) async throws -> [String] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.acceptsSubstanceQuery(text) else { return [] }
        let catalogue = try Endpoint(anodyneSource: source.absoluteString)
        let items = [
            URLQueryItem(name: "q", value: text), URLQueryItem(name: "source", value: catalogue.absoluteString),
        ]
        let result = try await decode([String].self, data: request(["substances"], query: items))
        return Array(result.filter { !$0.isEmpty && $0.unicodeScalars.count <= 240 }.prefix(20))
    }

    public func publish(_ draft: FindDraft, editing id: Int? = nil) async throws -> Int {
        let fields = [
            "substance": draft.substance, "dose": draft.dose, "brand": draft.brand,
            "location": draft.location, "source": draft.source,
        ]
        var payload: [String: String] = [:]
        for (field, value) in fields {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.unicodeScalars.count <= 240,
                !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else {
                throw GroundlogError.invalidField(field)
            }
            payload[field] = text
        }
        if let source = payload["source"], !source.isEmpty {
            payload["source"] = try Endpoint(anodyneSource: source).absoluteString
        }
        guard payload["substance"] != "" else { throw GroundlogError.invalidField("substance") }
        guard UUID(uuidString: draft.requestId) != nil else { throw GroundlogError.invalidField("request ID") }
        payload["requestId"] = draft.requestId
        if let photo = draft.photo {
            try validateJPEG(photo)
            payload["photo"] = photo.base64EncodedString()
        } else if draft.removePhoto, id != nil {
            payload["photo"] = ""
        }
        var body: [String: Any] = payload
        if let latitude = draft.latitude, let longitude = draft.longitude {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                throw GroundlogError.invalidField("location")
            }
            body["latitude"] = latitude
            body["longitude"] = longitude
        }
        var path = ["finds"]
        if let id { path.append(try recordID(id)) }
        let data = try JSONSerialization.data(withJSONObject: body)
        struct Created: Decodable { let id: Int }
        let result = try await decode(
            Created.self,
            data: request(
                path, method: id == nil ? "POST" : "PATCH",
                authRequired: true, body: data))
        _ = try recordID(result.id)
        return result.id
    }

    public func delete(id: Int) async throws {
        _ = try await request(["finds", try recordID(id)], method: "DELETE", authRequired: true)
    }

    public func report(id: Int) async throws {
        _ = try await request(["finds", try recordID(id), "report"], method: "POST", authRequired: true)
    }

    public func block(username: String) async throws {
        let body = try JSONEncoder().encode(["username": username])
        _ = try await request(["blocks"], method: "POST", authRequired: true, body: body)
    }

    private struct SiteError: Decodable { let error: String }

    private func recordID(_ id: Int) throws -> String {
        guard id > 0 else { throw GroundlogError.invalidField("record ID") }
        return String(id)
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { input in
            let text = try input.singleValueContainer().decode(String.self)
            if let date = fractional.date(from: text) ?? whole.date(from: text) { return date }
            throw GroundlogError.invalidResponse
        }
        do { return try decoder.decode(type, from: data) } catch { throw GroundlogError.invalidResponse }
    }
}
