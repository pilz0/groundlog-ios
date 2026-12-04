import GroundlogCore
import PhotosUI
import SwiftUI

@MainActor private final class DraftModel: ObservableObject {
    @Published var draft = FindDraft() {
        didSet { if ready && oldValue != draft { changes += 1 } }
    }
    @Published private(set) var changes = 0
    @Published private(set) var ready = false
    @Published private(set) var restored = false
    private var store: DraftStore?
    private var finished = false
    private var written = 0

    func open(connection: ConnectionSettings, existing: Find?) throws {
        guard !ready else { return }
        let storage = try DraftStore(connection: connection, editing: existing?.id)
        store = storage
        if let saved = try storage.load() {
            draft = saved
            restored = true
        } else {
            draft = Self.startingDraft(existing)
        }
        ready = true
    }

    private static func startingDraft(_ existing: Find?) -> FindDraft {
        var value = FindDraft()
        if let existing {
            value.substance = existing.substance
            value.brand = existing.brand
            value.dose = existing.dose
            value.location = existing.location
            value.source = existing.source
        }
        return value
    }

    func discardRestoredEdit(_ existing: Find) throws {
        try store?.clear()
        ready = false
        draft = Self.startingDraft(existing)
        changes = 0
        written = 0
        restored = false
        ready = true
    }

    func save() throws {
        guard ready, !finished, changes != written else { return }
        try store?.save(draft)
        written = changes
    }

    func finish() throws {
        finished = true
        do { try store?.clear() } catch {
            finished = false
            throw error
        }
    }
}

private struct LabelReading: Identifiable {
    let id = UUID()
    let imageVersion: Int
    let fieldsBefore: [String: String]
    let suggestions: LabelSuggestions
}

struct EditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let existing: Find?
    @StateObject private var model = DraftModel()
    @State private var selection: PhotosPickerItem?
    @State private var importing = false
    @State private var photoVersion = 0
    @State private var searching = false
    @State private var matches: [String] = []
    @State private var catalogueStatus: String?
    @State private var selectionText: String?
    @State private var reading = false
    @State private var readingTask: Task<Void, Never>?
    @State private var publishTask: Task<Void, Never>?
    @State private var discardRestored = false
    @State private var publishing = false
    @State private var review: LabelReading?
    @State private var notice: Notice?
    @State private var closeOptions = false
    @State private var confirmingAI = false

    private var snapshot: [String: String] {
        ["substance": model.draft.substance, "dose": model.draft.dose, "brand": model.draft.brand]
    }

    var body: some View {
        Form {
            if model.restored && existing != nil {
                Section {
                    Button("Discard restored edit", role: .destructive) { discardRestored = true }
                } footer: {
                    Text("Return to the published version of this find.")
                }
            }

            Section {
                photoControls
            } header: {
                Text("Photograph")
            } footer: {
                if model.draft.photo != nil {
                    Text("Label reading sends this photograph to the provider you choose.")
                }
            }

            Section {
                TextField(
                    "Reported substance",
                    text: Binding(
                        get: { model.draft.substance },
                        set: { input in
                            selectionText = nil
                            model.draft.substance = input
                            model.draft.source = ""
                        }
                    )
                )
                .textInputAutocapitalization(.words)
                if searching { ProgressView("Searching Anodyne…") }
                ForEach(matches, id: \.self) { name in
                    Button(name) {
                        selectionText = name
                        model.draft.substance = name
                        model.draft.source = state.connection.source
                        matches = []
                    }
                }
                if let catalogueStatus { Text(catalogueStatus).font(.footnote).foregroundStyle(.secondary) }
                Button("Use Unknown") {
                    selectionText = "Unknown"
                    model.draft.substance = "Unknown"
                    model.draft.source = ""
                    matches = []
                }
                TextField("Dose on label", text: $model.draft.dose)
                TextField("Brand", text: $model.draft.brand)
            } header: {
                Text("Label")
            }

            Section {
                TextField("Neighborhood or area", text: $model.draft.location)
            } header: {
                Text("Approximate location")
            }

            Section {
                LabeledContent("Logged by", value: "@\(state.connection.username)")
            } footer: {
                Text("Published entries and attached photographs are visible to everyone on this server.")
            }
        }
        .disabled(!model.ready || publishing)
        .navigationTitle(existing == nil ? "New Find" : "Edit Find")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    if model.changes > 0 || model.restored || !model.ready || reading || importing {
                        closeOptions = true
                    } else {
                        dismiss()
                    }
                }.disabled(publishing)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(publishing ? "Saving…" : existing == nil ? "Publish" : "Save") { publish() }
                    .disabled(
                        publishing || importing || reading || !model.ready
                            || model.draft.substance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .interactiveDismissDisabled(publishing || model.changes > 0 || model.restored || importing || reading)
        .onAppear {
            do {
                try model.open(connection: state.connection, existing: existing)
                if !model.draft.source.isEmpty { selectionText = model.draft.substance }
            } catch { notice = Notice(message: "Couldn’t open the local draft. " + error.localizedDescription) }
        }
        .onDisappear {
            cancelReading()
            publishTask?.cancel()
            try? model.save()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveDraft() } }
        .task(id: model.changes) {
            do {
                try await Task.sleep(for: .milliseconds(500))
                try model.save()
            } catch is CancellationError {} catch { notice = Notice(message: error.localizedDescription) }
        }
        .task(id: selection) { await prepareSelection() }
        .task(id: model.draft.substance) { await lookup() }
        .confirmationDialog("Discard the restored edit?", isPresented: $discardRestored, titleVisibility: .visible)
        {
            Button("Use published version", role: .destructive) {
                guard let existing else { return }
                do {
                    try model.discardRestoredEdit(existing)
                    cancelReading()
                    photoVersion += 1
                    importing = false
                    selection = nil
                    review = nil
                    selectionText = existing.substance
                } catch { notice = Notice(message: error.localizedDescription) }
            }
        }
        .confirmationDialog("Close this find?", isPresented: $closeOptions, titleVisibility: .visible) {
            Button("Keep draft") {
                do {
                    try model.save()
                    cancelReading()
                    dismiss()
                } catch { notice = Notice(message: error.localizedDescription) }
            }
            Button("Discard draft", role: .destructive) {
                do {
                    try model.finish()
                    cancelReading()
                    dismiss()
                } catch { notice = Notice(message: error.localizedDescription) }
            }
        }
        .confirmationDialog(
            "Send this photograph to \(state.provider.provider.displayName)?",
            isPresented: $confirmingAI, titleVisibility: .visible
        ) {
            Button("Read label") { readLabel() }
        } message: {
            Text("Destination: \(state.provider.endpoint). Review each suggestion before applying it.")
        }
        .sheet(item: $review) { reading in
            LabelReview(reading: reading) { chosen in
                apply(chosen, reading: reading)
                review = nil
            }
        }
        .notice($notice)
    }

    @ViewBuilder private var photoControls: some View {
        if let data = model.draft.photo, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 200)
                .accessibilityLabel("Selected photograph")
        } else if let existing, existing.hasPhoto && !model.draft.removePhoto {
            ServerPhoto(id: existing.id, large: true).frame(maxHeight: 200)
        }
        if importing { ProgressView("Preparing photograph…") }
        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .compatible) {
            Label("Choose photograph", systemImage: "photo")
        }
        if model.draft.photo != nil || (existing?.hasPhoto == true && !model.draft.removePhoto) {
            Button("Remove photograph", role: .destructive) {
                cancelReading()
                selection = nil
                importing = false
                photoVersion += 1
                model.draft.photo = nil
                model.draft.removePhoto = true
                review = nil
            }
        }
        if model.draft.photo != nil {
            if reading { ProgressView("Reading label…") }
            Button {
                do {
                    _ = try state.visionClient()
                    confirmingAI = true
                } catch { notice = Notice(message: error.localizedDescription) }
            } label: {
                Label("Read label with \(state.provider.provider.displayName)", systemImage: "text.viewfinder")
            }
            .disabled(reading || importing)
        }
    }

    @MainActor private func prepareSelection() async {
        guard let item = selection else {
            importing = false
            return
        }
        cancelReading()
        review = nil
        importing = true
        photoVersion += 1
        let version = photoVersion
        defer { if version == photoVersion { importing = false } }
        do {
            guard let prepared = try await item.loadTransferable(type: PreparedPhoto.self) else {
                throw PhotoError.unreadable
            }
            try Task.checkCancellation()
            guard version == photoVersion else { return }
            model.draft.photo = prepared.jpeg
            model.draft.removePhoto = false
            review = nil
        } catch { if !Task.isCancelled { notice = Notice(message: error.localizedDescription) } }
    }

    @MainActor private func lookup() async {
        let term = model.draft.substance.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = []
        searching = false
        catalogueStatus = nil
        guard FindsClient.acceptsSubstanceQuery(term), term != selectionText,
            term.caseInsensitiveCompare("unknown") != .orderedSame
        else {
            return
        }
        defer { if !Task.isCancelled { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            searching = true
            let source = try Endpoint(anodyneSource: state.connection.source)
            let options = try await state.client().suggestions(query: term, source: source)
            try Task.checkCancellation()
            var seen = Set<String>()
            matches = Array(options.filter { seen.insert($0).inserted }.prefix(8))
        } catch {
            if !Task.isCancelled {
                catalogueStatus = "Catalogue unavailable. You can enter the printed label manually."
            }
        }
    }

    private func readLabel() {
        guard !reading, let jpeg = model.draft.photo else { return }
        let version = photoVersion
        let fields = snapshot
        reading = true
        readingTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    readingTask = nil
                    reading = false
                }
            }
            do {
                let suggestions = try await state.visionClient().readLabel(jpeg: jpeg)
                guard !Task.isCancelled, version == photoVersion else { return }
                review = LabelReading(imageVersion: version, fieldsBefore: fields, suggestions: suggestions)
            } catch {
                guard !Task.isCancelled, version == photoVersion else { return }
                notice = Notice(message: error.localizedDescription)
            }
        }
    }

    private func cancelReading() {
        readingTask?.cancel()
        readingTask = nil
        reading = false
    }

    private func apply(_ chosen: Set<String>, reading: LabelReading) {
        guard reading.imageVersion == photoVersion else { return }
        let current = snapshot
        if chosen.contains("substance"), let field = reading.suggestions.substance,
            current["substance"] == reading.fieldsBefore["substance"]
        {
            selectionText = nil
            model.draft.substance = field.value
            model.draft.source = ""
        }
        if chosen.contains("dose"), let field = reading.suggestions.dose,
            current["dose"] == reading.fieldsBefore["dose"]
        {
            model.draft.dose = field.value
        }
        if chosen.contains("brand"), let field = reading.suggestions.brand,
            current["brand"] == reading.fieldsBefore["brand"]
        {
            model.draft.brand = field.value
        }
    }

    private func saveDraft() {
        do { try model.save() } catch { notice = Notice(message: error.localizedDescription) }
    }

    private func publish() {
        guard !publishing else { return }
        publishing = true
        publishTask = Task { @MainActor in
            defer { publishing = false }
            do {
                try model.save()
                let client = try state.client(requireAccount: true)
                _ = try await client.publish(model.draft, editing: existing?.id)
                try Task.checkCancellation()
                try model.finish()
                state.refresh()
                dismiss()
            } catch {
                if !Task.isCancelled { notice = Notice(message: error.localizedDescription) }
            }
        }
    }
}

private struct LabelReview: View {
    @Environment(\.dismiss) private var dismiss
    let reading: LabelReading
    let apply: (Set<String>) -> Void
    @State private var selected = Set(["substance", "dose", "brand"])

    var body: some View {
        NavigationStack {
            List {
                Section {
                    field("Reported substance", "substance", reading.suggestions.substance)
                    field("Dose on label", "dose", reading.suggestions.dose)
                    field("Brand", "brand", reading.suggestions.brand)
                } footer: {
                    Text("Compare the quoted text with the photograph. Only selected fields will be applied.")
                }
            }
            .navigationTitle("Review label")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Apply") { apply(selected) } }
            }
        }
    }

    @ViewBuilder private func field(_ label: String, _ key: String, _ value: LabelSuggestion?) -> some View {
        if let value {
            Toggle(
                isOn: Binding(
                    get: { selected.contains(key) },
                    set: { enabled in
                        if enabled { selected.insert(key) } else { selected.remove(key) }
                    })
            ) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(value.value).font(.headline)
                    Text("“\(value.evidence)”").font(.footnote)
                }
            }
        }
    }
}
