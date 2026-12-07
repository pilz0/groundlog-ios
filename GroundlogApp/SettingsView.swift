import GroundlogCore
import SwiftUI
import UIKit

private struct SettingsRowIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct SettingsField<Content: View>: View {
    let title: String
    var badge: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            content()
        }
        .padding(.vertical, 2)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    private var serverSubtitle: String {
        if state.hasToken {
            return "@\(state.connection.username)"
        }
        if let host = (try? Endpoint(state.connection.server))?.url.host {
            return "Public · \(host)"
        }
        return "Not Connected"
    }

    private var aiSubtitle: String {
        _ = state.keyRevision
        guard !state.profiles.isEmpty || state.hasSavedKey(for: state.provider) else {
            return "Not Set Up"
        }
        return "\(state.provider.provider.displayName) · \(state.provider.model)"
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    ServerSettingsView()
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowIcon(
                            systemName: state.hasToken ? "person.crop.circle.fill" : "network",
                            color: state.hasToken ? .green : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Finds Server")
                            Text(serverSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("settings.serverRow")

                if let server = try? Endpoint(state.connection.server) {
                    Link(destination: server.url.appendingPathComponent("settings")) {
                        HStack(spacing: 12) {
                            SettingsRowIcon(systemName: "key.fill", color: .orange)
                            Text("Account & Device Tokens")
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            } header: {
                Text("Journal")
            }

            Section {
                NavigationLink {
                    AIProfilesView()
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "text.viewfinder", color: .indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Photo Label Reading")
                            Text(aiSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("settings.aiRow")
            } header: {
                Text("Intelligence")
            } footer: {
                Text(
                    "Tokens and API keys stay in this device’s Keychain. Uploaded photos have GPS and EXIF metadata stripped."
                )
            }
        }
        .accessibilityIdentifier("settings.screen")
        .navigationTitle("Settings")
    }
}

private struct ServerSettingsView: View {
    @EnvironmentObject private var state: AppState
    private enum ServerAlert {
        case forgetToken
        case notice(String)
        var title: String {
            switch self {
            case .forgetToken: return "Forget Saved Device Token?"
            case .notice: return "Groundlog"
            }
        }
    }

    @State private var connection = ConnectionSettings()
    @State private var loaded = false
    @State private var newToken = ""
    @State private var showCatalogue = false
    @State private var checking = false
    @State private var testTask: Task<Void, Never>?
    @State private var activeAlert: ServerAlert?

    private var connectionMatchesSaved: Bool {
        let trimmedServer = connection.server.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedServer = (try? Endpoint(trimmedServer).absoluteString) ?? trimmedServer
        let trimmedUser = connection.username.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedServer == state.connection.server && trimmedUser == state.connection.username
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    if state.hasToken {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Signed in as @\(state.connection.username)")
                                .font(.subheadline.weight(.medium))
                            Text(state.connection.server)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else if !state.connection.server.isEmpty {
                        Image(systemName: "globe").foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Public browsing").font(.subheadline.weight(.medium))
                            Text(state.connection.server)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                        Text("Not connected").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }

            Section("Server") {
                SettingsField(title: "Finds API URL") {
                    TextField("https://finds.example.org", text: $connection.server)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .accessibilityLabel("Finds API URL")
                        .accessibilityIdentifier("settings.server")
                }
                DisclosureGroup("Substance Catalogue", isExpanded: $showCatalogue) {
                    SettingsField(title: "Anodyne URL") {
                        TextField("https://anodyne.wiki", text: $connection.source)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .accessibilityLabel("Anodyne URL")
                    }
                }
            }

            Section {
                SettingsField(title: "Username") {
                    TextField("Optional for public browsing", text: $connection.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                        .accessibilityLabel("Username")
                        .accessibilityIdentifier("settings.username")
                }
                SettingsField(
                    title: "Device API Token",
                    badge: state.hasToken && connectionMatchesSaved ? "Saved" : nil
                ) {
                    SecureField(
                        state.hasToken && connectionMatchesSaved
                            ? "Saved — enter to replace" : "43-character device token",
                        text: $newToken
                    )
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("Device API Token")
                    .accessibilityIdentifier("settings.token")
                }
            } header: {
                Text("Account")
            } footer: {
                Text("Leave the token empty to keep the saved credential for this server and username.")
            }

            Section {
                Button {
                    testServer()
                } label: {
                    HStack {
                        Text(checking ? "Testing Connection…" : "Test Saved Connection")
                        if checking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(checking || state.connection.server.isEmpty)

                if let server = try? Endpoint(state.connection.server) {
                    Link(destination: server.url.appendingPathComponent("settings")) {
                        Label("Register or Manage Tokens", systemImage: "safari")
                    }
                }

                if state.hasToken {
                    Button("Forget saved device token", role: .destructive) { activeAlert = .forgetToken }
                }
            }
        }
        .navigationTitle("Finds Server")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveConnection() }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("settings.saveConnection")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            connection = state.connection
            showCatalogue = connection.source != "https://anodyne.wiki"
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
        }
        .onChange(of: connection.server) { _, _ in newToken = "" }
        .onChange(of: connection.username) { _, _ in newToken = "" }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .forgetToken:
                Button("Forget Token", role: .destructive) {
                    do {
                        try state.forgetDeviceToken()
                        newToken = ""
                        activeAlert = .notice("Credential removed from this device.")
                    } catch { activeAlert = .notice(error.localizedDescription) }
                }
                Button("Cancel", role: .cancel) {}
            case .notice:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .forgetToken:
                Text("Revoke the token on the server to disable its use everywhere.")
            case .notice(let message):
                Text(message)
            }
        }
    }

    private func saveConnection() {
        do {
            try state.save(
                connection: connection, newToken: newToken.trimmingCharacters(in: .whitespacesAndNewlines))
            newToken = ""
            connection = state.connection
            activeAlert = .notice("Connection saved.")
        } catch { activeAlert = .notice(error.localizedDescription) }
    }

    private func testServer() {
        guard !checking else { return }
        checking = true
        testTask?.cancel()
        testTask = Task { @MainActor in
            defer { checking = false }
            do {
                let signedIn = state.hasToken
                let client = try state.client(requireAccount: signedIn)
                if signedIn {
                    let username = try await client.me()
                    guard !Task.isCancelled else { return }
                    activeAlert = .notice("Connected as @\(username).")
                } else {
                    _ = try await client.list(photosOnly: true, mine: false)
                    guard !Task.isCancelled else { return }
                    activeAlert = .notice("Public feed is available.")
                }
            } catch {
                if !Task.isCancelled { activeAlert = .notice(error.localizedDescription) }
            }
        }
    }
}

private struct AIProfilesView: View {
    private enum AIAlert {
        case testSample, forgetKey
        case notice(String)
        var title: String {
            switch self {
            case .testSample: return "Test Saved Profile?"
            case .forgetKey: return "Forget Saved API Key?"
            case .notice: return "Groundlog"
            }
        }
    }

    @EnvironmentObject private var state: AppState
    @State private var provider = ProviderSettings()
    @State private var loaded = false
    @State private var newKey = ""
    @State private var showEndpoint = false
    @State private var availableModels: [String] = []
    @State private var loadingModels = false
    @State private var modelsTask: Task<Void, Never>?
    @State private var showingModelPicker = false
    @State private var pendingNotice: String?
    @State private var checkingAI = false
    @State private var testTask: Task<Void, Never>?
    @State private var activeAlert: AIAlert?
    @State private var hasKeyForDraftProvider = false
    @State private var hasKeyForSavedProvider = false

    var body: some View {
        Form {
            if !state.profiles.isEmpty {
                Section {
                    ForEach(state.profiles, id: \.self) { item in
                        Button {
                            activateProfile(item)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.provider.displayName + " · " + item.model)
                                        .foregroundStyle(.primary)
                                    Text(item.endpoint)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if item == state.provider {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Active")
                                }
                            }
                        }
                        .accessibilityIdentifier("settings.profile.\(item.model)")
                        .contextMenu {
                            Button("Remove Profile", role: .destructive) { removeProfile(item) }
                        }
                    }
                    .onDelete(perform: deleteProfiles)
                } header: {
                    Text("Saved Profiles")
                } footer: {
                    Text("Tap a profile to make it active. Swipe left to remove it.")
                }
            }

            Section {
                Picker("Provider", selection: Binding(get: { provider.provider }, set: chooseProvider)) {
                    ForEach(VisionProvider.allCases, id: \.self) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                SettingsField(title: "API Key", badge: hasKeyForDraftProvider ? "Saved" : nil) {
                    SecureField(
                        hasKeyForDraftProvider ? "Saved — enter to replace" : "Enter API key",
                        text: $newKey
                    )
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("API Key")
                }
                if availableModels.isEmpty {
                    SettingsField(title: "Vision Model") {
                        TextField(provider.provider.defaultModel, text: $provider.model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel("Vision Model")
                            .accessibilityIdentifier("settings.visionModel")
                    }
                    Button {
                        fetchModels()
                    } label: {
                        HStack {
                            Label(
                                loadingModels ? "Loading Models…" : "Choose From Provider Models",
                                systemImage: "list.bullet")
                            if loadingModels {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(loadingModels)
                    .accessibilityIdentifier("settings.fetchModels")
                } else {
                    Button {
                        showingModelPicker = true
                    } label: {
                        HStack {
                            Text("Vision Model").foregroundStyle(.primary)
                            Spacer()
                            Text(provider.model.isEmpty ? "Select" : provider.model)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("settings.modelPicker")
                }
                DisclosureGroup("Custom Endpoint", isExpanded: $showEndpoint) {
                    SettingsField(title: "Base URL") {
                        TextField(provider.provider.defaultBaseURL, text: $provider.endpoint)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .accessibilityLabel("Provider Base URL")
                            .accessibilityIdentifier("settings.providerURL")
                    }
                }
            } header: {
                Text("Configure Profile")
            } footer: {
                Text(
                    "Photos are scanned with on-device OCR first and sent to your provider only if the text is unreadable. API keys are scoped to their endpoint in Keychain."
                )
            }

            Section {
                Button {
                    do {
                        _ = try state.visionClient()
                        activeAlert = .testSample
                    } catch { activeAlert = .notice(error.localizedDescription) }
                } label: {
                    HStack {
                        Text(checkingAI ? "Reading Sample…" : "Test Saved Profile")
                        if checkingAI {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(checkingAI)

                if hasKeyForSavedProvider {
                    Button("Forget Saved API Key", role: .destructive) { activeAlert = .forgetKey }
                }
            }
        }
        .navigationTitle("Photo Label Reading")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveProvider() }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("settings.saveProvider")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { dismissKeyboard() }
            }
        }
        .onAppear {
            if !loaded {
                loaded = true
                provider = state.provider
                showEndpoint = provider.endpoint != provider.provider.defaultBaseURL
            }
            refreshKeyStatus()
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
            modelsTask?.cancel()
            modelsTask = nil
            loadingModels = false
        }
        .onChange(of: provider.provider) { _, _ in refreshKeyStatus() }
        .onChange(of: provider.endpoint) { _, _ in
            newKey = ""
            resetFetchedModels()
            refreshKeyStatus()
        }
        .onChange(of: state.provider) { _, _ in refreshKeyStatus() }
        .onChange(of: state.keyRevision) { _, _ in refreshKeyStatus() }
        .onChange(of: state.credentialsReady) { _, ready in if ready { refreshKeyStatus() } }
        .sheet(
            isPresented: $showingModelPicker,
            onDismiss: {
                if let notice = pendingNotice {
                    pendingNotice = nil
                    activeAlert = .notice(notice)
                }
            }
        ) {
            ModelPickerSheet(
                models: availableModels,
                selected: $provider.model,
                loading: loadingModels,
                onRefresh: { fetchModels(openSheet: false) },
                onEnterManually: {
                    showingModelPicker = false
                    resetFetchedModels()
                }
            )
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .testSample:
                Button("Test with Sample") { testVision() }
                Button("Cancel", role: .cancel) {}
            case .forgetKey:
                Button("Forget API Key", role: .destructive) {
                    do {
                        try state.forgetProviderKey(for: state.provider)
                        newKey = ""
                        activeAlert = .notice("Credential removed from this device.")
                    } catch { activeAlert = .notice(error.localizedDescription) }
                }
                Button("Cancel", role: .cancel) {}
            case .notice:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .testSample:
                Text(
                    "Reads the built-in sample label with on-device OCR first and sends it to \(state.provider.endpoint)."
                )
            case .forgetKey:
                Text("Removes the saved API key for \(state.provider.endpoint).")
            case .notice(let message):
                Text(message)
            }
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
        showEndpoint = provider.endpoint != choice.defaultBaseURL
        newKey = ""
        resetFetchedModels()
    }

    private func resetFetchedModels() {
        modelsTask?.cancel()
        modelsTask = nil
        loadingModels = false
        availableModels = []
    }

    private func refreshKeyStatus() {
        hasKeyForDraftProvider = state.hasSavedKey(for: provider)
        hasKeyForSavedProvider = state.hasSavedKey(for: state.provider)
    }

    private func presentNotice(_ message: String) {
        if showingModelPicker {
            pendingNotice = message
            showingModelPicker = false
        } else {
            activeAlert = .notice(message)
        }
    }

    private func fetchModels(openSheet: Bool = true) {
        guard !loadingModels else { return }
        let draft = provider
        let keyInput = newKey
        loadingModels = true
        modelsTask?.cancel()
        modelsTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    loadingModels = false
                    modelsTask = nil
                }
            }
            do {
                let fetched = try await state.fetchModels(for: draft, newKey: keyInput)
                guard !Task.isCancelled else { return }
                if fetched.isEmpty {
                    presentNotice("No models were returned by this provider.")
                    return
                }
                availableModels = fetched
                if openSheet { showingModelPicker = true }
            } catch {
                if !Task.isCancelled {
                    presentNotice(error.localizedDescription)
                }
            }
        }
    }

    private func activateProfile(_ item: ProviderSettings) {
        do {
            let changedSource = item.provider != provider.provider || item.endpoint != provider.endpoint
            try state.save(provider: item, newKey: "")
            provider = item
            showEndpoint = item.endpoint != item.provider.defaultBaseURL
            newKey = ""
            if changedSource { resetFetchedModels() }
        } catch { activeAlert = .notice(error.localizedDescription) }
    }

    private func deleteProfiles(at offsets: IndexSet) {
        let targets = offsets.map { state.profiles[$0] }
        for item in targets { removeProfile(item) }
    }

    private func removeProfile(_ item: ProviderSettings) {
        do {
            let wasShown = item == provider
            try state.removeProfile(item)
            if wasShown {
                provider = state.provider
                showEndpoint = provider.endpoint != provider.provider.defaultBaseURL
                newKey = ""
                resetFetchedModels()
            }
        } catch { activeAlert = .notice(error.localizedDescription) }
    }

    private func saveProvider() {
        do {
            try state.save(provider: provider, newKey: newKey.trimmingCharacters(in: .whitespacesAndNewlines))
            provider = state.provider
            newKey = ""
            activeAlert = .notice("AI profile saved.")
        } catch { activeAlert = .notice(error.localizedDescription) }
    }

    private func testVision() {
        guard !checkingAI else { return }
        checkingAI = true
        testTask?.cancel()
        testTask = Task { @MainActor in
            defer { checkingAI = false }
            do {
                let client = try state.visionClient()
                let sample = sampleLabel()
                let ocrText = await PhotoText.recognize(jpeg: sample)
                guard !Task.isCancelled else { return }
                let result = try await client.readLabel(jpeg: sample, ocrText: ocrText)
                guard !Task.isCancelled else { return }
                let printedDose = result.dose?.value.trimmingCharacters(in: .whitespacesAndNewlines)
                let printedBrand = result.brand?.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if printedDose?.caseInsensitiveCompare("20 mg") == .orderedSame,
                    printedBrand?.caseInsensitiveCompare("ACME") == .orderedSame
                {
                    activeAlert = .notice("Sample verified: ACME, 20 mg.")
                } else {
                    activeAlert = .notice(
                        "The model responded but did not read both expected fields: brand ACME and dose 20 mg.")
                }
            } catch {
                if !Task.isCancelled { activeAlert = .notice(error.localizedDescription) }
            }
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

private struct ModelPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let models: [String]
    @Binding var selected: String
    let loading: Bool
    let onRefresh: () -> Void
    let onEnterManually: () -> Void
    @State private var query = ""

    private var filtered: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return models }
        return models.filter { $0.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ForEach(filtered, id: \.self) { model in
                        Button {
                            selected = model
                            dismiss()
                        } label: {
                            HStack {
                                Text(model).foregroundStyle(.primary)
                                Spacer()
                                if model == selected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .accessibilityLabel("Selected")
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Filter models")
            .navigationTitle("Choose Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Manual") { onEnterManually() }
                    Button {
                        onRefresh()
                    } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(loading)
                    .accessibilityLabel("Refresh models")
                }
            }
        }
    }
}

private func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
