import Combine
import CryptoKit
import Foundation
import GroundlogCore
import Security

enum DeviceStoreError: LocalizedError {
    case keychain(OSStatus)
    case missingConnection
    case missingToken
    case missingKey
    case invalidUsername
    case invalidToken
    case invalidKey
    case invalidModel

    var errorDescription: String? {
        switch self {
        case .keychain: "The device could not access its Keychain. Unlock the device and try again."
        case .missingConnection: "Set a finds server in Settings."
        case .missingToken: "Enter the username and device token from your finds server in Settings."
        case .missingKey: "Add an API key for this provider in Settings."
        case .invalidUsername: "Use the lowercase username from your finds server."
        case .invalidToken: "Enter the 43-character device token issued by your finds server."
        case .invalidKey: "Enter a valid provider API key."
        case .invalidModel: "Enter a model name."
        }
    }
}

enum DeviceSecrets {
    private static let service = "org.groundlog.ios.credentials"

    static func account(_ parts: String...) -> String {
        let bytes = Data(parts.joined(separator: "\u{0000}").utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func read(_ account: String) throws -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw DeviceStoreError.keychain(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw DeviceStoreError.keychain(errSecDecode)
        }
        return value
    }

    static func save(_ value: String, account: String) throws {
        let match = query(account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updated = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw DeviceStoreError.keychain(updated) }
        let status = SecItemAdd(match.merging(attributes) { _, rhs in rhs } as CFDictionary, nil)
        guard status == errSecSuccess else { throw DeviceStoreError.keychain(status) }
    }

    static func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeviceStoreError.keychain(status)
        }
    }
}

struct ConnectionSettings: Codable, Equatable {
    var server = ""
    var source = "https://anodyne.wiki"
    var username = ""

    var tokenSlot: String { DeviceSecrets.account("device", server, username) }

    func normalized() throws -> Self {
        var result = self
        result.server = try Endpoint(server.trimmingCharacters(in: .whitespacesAndNewlines)).absoluteString
        result.source = try Endpoint(anodyneSource: source).absoluteString
        result.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.username.isEmpty,
            result.username.range(of: "^[a-z0-9_]{3,30}$", options: .regularExpression) == nil
        {
            throw DeviceStoreError.invalidUsername
        }
        return result
    }
}

struct ProviderSettings: Codable, Equatable {
    var provider = VisionProvider.gemini
    var endpoint = VisionProvider.gemini.defaultBaseURL
    var model = VisionProvider.gemini.defaultModel

    var keySlot: String { DeviceSecrets.account("vision", provider.displayName, endpoint) }

    func normalized() throws -> Self {
        var result = self
        result.endpoint = try Endpoint(endpoint.trimmingCharacters(in: .whitespacesAndNewlines)).absoluteString
        result.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.model.isEmpty, result.model.utf8.count <= 150 else { throw DeviceStoreError.invalidModel }
        return result
    }
}

@MainActor final class AppState: ObservableObject {
    @Published private(set) var connection: ConnectionSettings
    @Published private(set) var provider: ProviderSettings
    @Published private(set) var profiles: [ProviderSettings]
    @Published private(set) var revision = 0
    @Published private(set) var hasToken = false
    @Published private(set) var credentialsReady = false
    @Published private(set) var credentialProblem: String?

    private var device: DeviceCredentials?
    private var credentialGeneration = 0
    private var credentialLoadInProgress = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.connection =
            (defaults.data(forKey: "connection").flatMap {
                try? JSONDecoder().decode(ConnectionSettings.self, from: $0)
            }) ?? ConnectionSettings()
        self.provider =
            (defaults.data(forKey: "provider").flatMap {
                try? JSONDecoder().decode(ProviderSettings.self, from: $0)
            }) ?? ProviderSettings()
        self.profiles =
            (defaults.data(forKey: "profiles").flatMap {
                try? JSONDecoder().decode([ProviderSettings].self, from: $0)
            }) ?? []
    }

    private let defaults: UserDefaults

    /// Loading the Keychain is a lifecycle operation. Every HTTP client in an active
    /// session reuses the same credential, including clients serving photo tiles.
    func loadCredentialsIfNeeded() async {
        guard !credentialsReady, !credentialLoadInProgress else { return }
        let current = connection
        let generation = credentialGeneration
        credentialLoadInProgress = true
        credentialProblem = nil
        do {
            let token: String?
            if current.username.isEmpty {
                token = nil
            } else {
                let slot = current.tokenSlot
                token = try await Task.detached(priority: .userInitiated) { try DeviceSecrets.read(slot) }.value
            }
            guard credentialGeneration == generation else { return }
            installDevice(token, for: current)
            refresh()
        } catch {
            guard credentialGeneration == generation else { return }
            credentialLoadInProgress = false
            credentialProblem = error.localizedDescription
        }
    }

    /// Discard unlocked secrets before protected data becomes inaccessible.
    func lockCredentials() {
        credentialGeneration += 1
        credentialLoadInProgress = false
        device = nil
        hasToken = false
        credentialProblem = nil
        credentialsReady = false
    }

    private func installDevice(_ token: String?, for settings: ConnectionSettings) {
        credentialGeneration += 1
        credentialLoadInProgress = false
        if let token, !token.isEmpty, !settings.username.isEmpty, let server = try? Endpoint(settings.server) {
            device = DeviceCredentials(server: server, username: settings.username, token: token)
        } else {
            device = nil
        }
        hasToken = device != nil
        credentialProblem = nil
        credentialsReady = true
    }

    func forgetDeviceToken() throws {
        try DeviceSecrets.remove(connection.tokenSlot)
        installDevice(nil, for: connection)
        refresh()
    }

    func save(connection settings: ConnectionSettings, newToken: String) throws {
        let value = try settings.normalized()
        let token: String?
        if !newToken.isEmpty {
            guard !value.username.isEmpty else { throw DeviceStoreError.invalidUsername }
            guard newToken.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
                throw DeviceStoreError.invalidToken
            }
            try DeviceSecrets.save(newToken, account: value.tokenSlot)
            token = newToken
        } else if value.username.isEmpty {
            token = nil
        } else if credentialsReady, connection.tokenSlot == value.tokenSlot {
            token = device?.token
        } else {
            token = try DeviceSecrets.read(value.tokenSlot)
        }
        defaults.set(try JSONEncoder().encode(value), forKey: "connection")
        connection = value
        installDevice(token, for: value)
        refresh()
    }

    func save(provider settings: ProviderSettings, newKey: String) throws {
        let value = try settings.normalized()
        if !newKey.isEmpty {
            guard newKey.utf8.count <= 4096, newKey.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else {
                throw DeviceStoreError.invalidKey
            }
            try DeviceSecrets.save(newKey, account: value.keySlot)
        }
        defaults.set(try JSONEncoder().encode(value), forKey: "provider")
        provider = value
        var recent = profiles.filter { $0 != value }
        recent.insert(value, at: 0)
        profiles = Array(recent.prefix(24))
        defaults.set(try JSONEncoder().encode(profiles), forKey: "profiles")
    }

    func client(requireAccount: Bool = false) throws -> FindsClient {
        guard !connection.server.isEmpty else { throw DeviceStoreError.missingConnection }
        let server = try Endpoint(connection.server)
        if let device { return FindsClient(server: server, credentials: device) }
        if requireAccount { throw DeviceStoreError.missingToken }
        return FindsClient(server: server)
    }

    func visionClient() throws -> VisionClient {
        let value = try provider.normalized()
        let endpoint = try Endpoint(value.endpoint)
        guard let key = try DeviceSecrets.read(value.keySlot), !key.isEmpty else {
            throw DeviceStoreError.missingKey
        }
        let profile = VisionProfile(provider: value.provider, baseURL: endpoint, model: value.model)
        return VisionClient(profile: profile, credentials: VisionCredentials(endpoint: endpoint, key: key))
    }

    func refresh() { revision += 1 }
}

struct DraftStore {
    private let file: URL

    init(connection: ConnectionSettings, editing id: Int?) throws {
        let manager = FileManager.default
        var folder = try manager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("Drafts", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let name = DeviceSecrets.account(connection.server, connection.username, id.map { String($0) } ?? "new")
        file = folder.appendingPathComponent(name).appendingPathExtension("json")
    }

    func load() throws -> FindDraft? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        return try JSONDecoder().decode(FindDraft.self, from: data)
    }

    func save(_ draft: FindDraft) throws {
        let data = try JSONEncoder().encode(draft)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    func clear() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try FileManager.default.removeItem(at: file)
    }
}
