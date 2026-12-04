import GroundlogCore
import SwiftUI
import UIKit

private struct URLField: View {
    let title: String
    let placeholder: String
    @Binding var value: String
    var identifier = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: $value)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var connection = ConnectionSettings()
    @State private var provider = ProviderSettings()
    @State private var newToken = ""
    @State private var newKey = ""
    @State private var notice: Notice?
    @State private var checking = false
    @State private var checkingAI = false
    @State private var providerTestConfirmation = false
    @State private var removeSecret: SecretRemoval?

    private enum SecretRemoval: String, Identifiable {
        case token, key
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section {
                URLField(
                    title: "Finds API URL", placeholder: "https://finds.example.org",
                    value: $connection.server, identifier: "settings.server")
                URLField(title: "Anodyne URL", placeholder: "https://anodyne.wiki", value: $connection.source)
                TextField("Username", text: $connection.username)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                    .accessibilityIdentifier("settings.username")
                SecureField("New device API token", text: $newToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save connection") { saveConnection() }
                    .accessibilityIdentifier("settings.saveConnection")
                Button(checking ? "Checking…" : "Test saved connection") { testServer() }
                    .disabled(checking || state.connection.server.isEmpty)
                if state.hasToken {
                    Button("Forget saved device token", role: .destructive) { removeSecret = .token }
                }
            } header: {
                Text("Finds server")
            } footer: {
                Text(
                    "Create a named device token on your server. Leave the token field empty to keep the credential saved for this server and username."
                )
            }

            if let server = try? Endpoint(state.connection.server) {
                Section("Account") {
                    Link(destination: server.url.appendingPathComponent("settings")) {
                        Label("Register, manage account or issue tokens", systemImage: "safari")
                    }
                }
            }

            Section {
                Picker("Provider", selection: Binding(get: { provider.provider }, set: chooseProvider)) {
                    ForEach(VisionProvider.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                URLField(
                    title: "Provider base URL", placeholder: provider.provider.defaultBaseURL,
                    value: $provider.endpoint)
                TextField("Vision model", text: $provider.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("New provider API key", text: $newKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save AI profile") { saveProvider() }
                Button(checkingAI ? "Reading sample…" : "Test saved profile with sample label") {
                    providerTestConfirmation = true
                }
                .disabled(checkingAI)
                Button("Forget saved provider key", role: .destructive) { removeSecret = .key }
            } header: {
                Text("Photo label reading")
            } footer: {
                Text(
                    "The app sends a photograph to the selected provider only when you request label reading. Keys stay in this device’s Keychain and are scoped to their provider endpoint."
                )
            }

            if !state.profiles.isEmpty {
                Section("Saved AI profiles") {
                    ForEach(state.profiles.indices, id: \.self) { index in
                        let item = state.profiles[index]
                        Button {
                            do {
                                try state.save(provider: item, newKey: "")
                                provider = item
                                newKey = ""
                            } catch { notice = Notice(message: error.localizedDescription) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.provider.displayName + " · " + item.model)
                                    Text(item.endpoint).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if item == state.provider {
                                    Image(systemName: "checkmark").accessibilityLabel("Active")
                                }
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("settings.screen")
        .navigationTitle("Settings")
        .onAppear {
            connection = state.connection
            provider = state.provider
        }
        .onChange(of: connection.server) { _, _ in newToken = "" }
        .onChange(of: connection.username) { _, _ in newToken = "" }
        .onChange(of: provider.endpoint) { _, _ in newKey = "" }
        .notice($notice)
        .confirmationDialog(
            "Send the built-in sample to \(state.provider.endpoint)?",
            isPresented: $providerTestConfirmation, titleVisibility: .visible
        ) {
            Button("Test with sample") { testVision() }
        }
        .confirmationDialog(
            "Forget the selected credential on this device?",
            isPresented: Binding(get: { removeSecret != nil }, set: { if !$0 { removeSecret = nil } }),
            titleVisibility: .visible, presenting: removeSecret
        ) { value in
            Button("Forget credential", role: .destructive) {
                do {
                    if value == .token {
                        try state.forgetDeviceToken()
                        newToken = ""
                    } else {
                        try DeviceSecrets.remove(state.provider.keySlot)
                        newKey = ""
                    }
                    notice = Notice(message: "Credential removed from this device.")
                } catch { notice = Notice(message: error.localizedDescription) }
            }
        } message: { value in
            Text(
                value == .token
                    ? "Revoke the token on the server to disable its use everywhere."
                    : "You can enter a new provider key in Settings.")
        }
    }

    private func chooseProvider(_ choice: VisionProvider) {
        if let latest = state.profiles.first(where: { $0.provider == choice }) {
            provider = latest
        } else {
            provider.provider = choice
            provider.endpoint = choice.defaultBaseURL
            provider.model = choice.defaultModel
        }
        newKey = ""
    }

    private func saveConnection() {
        do {
            try state.save(
                connection: connection, newToken: newToken.trimmingCharacters(in: .whitespacesAndNewlines))
            newToken = ""
            connection = state.connection
            notice = Notice(message: "Connection saved.")
        } catch { notice = Notice(message: error.localizedDescription) }
    }

    private func saveProvider() {
        do {
            try state.save(provider: provider, newKey: newKey.trimmingCharacters(in: .whitespacesAndNewlines))
            provider = state.provider
            newKey = ""
            notice = Notice(message: "AI profile saved.")
        } catch { notice = Notice(message: error.localizedDescription) }
    }

    private func testServer() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            do {
                let signedIn = state.hasToken
                let client = try state.client(requireAccount: signedIn)
                if signedIn {
                    let username = try await client.me()
                    notice = Notice(message: "Connected as @\(username).")
                } else {
                    _ = try await client.list(photosOnly: true, mine: false)
                    notice = Notice(message: "Public feed is available.")
                }
            } catch { notice = Notice(message: error.localizedDescription) }
        }
    }

    private func testVision() {
        guard !checkingAI else { return }
        checkingAI = true
        Task { @MainActor in
            defer { checkingAI = false }
            do {
                let client = try state.visionClient()
                let result = try await client.readLabel(jpeg: sampleLabel())
                let printedDose = result.dose?.value.trimmingCharacters(in: .whitespacesAndNewlines)
                let printedBrand = result.brand?.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if printedDose?.caseInsensitiveCompare("20 mg") == .orderedSame,
                    printedBrand?.caseInsensitiveCompare("ACME") == .orderedSame
                {
                    notice = Notice(message: "Sample verified: ACME, 20 mg.")
                } else {
                    notice = Notice(
                        message:
                            "The model responded but did not read both expected fields: brand ACME and dose 20 mg.")
                }
            } catch { notice = Notice(message: error.localizedDescription) }
        }
    }

    private func sampleLabel() -> Data {
        let size = CGSize(width: 720, height: 320)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) {
            context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            let text = "SAMPLE\nBrand: ACME\nStrength: 20 mg" as NSString
            text.draw(
                in: CGRect(x: 28, y: 22, width: 665, height: 260),
                withAttributes: [
                    .font: UIFont.systemFont(ofSize: 44, weight: .semibold),
                    .foregroundColor: UIColor.black,
                ])
        }
    }
}
