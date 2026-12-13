import CoreLocation
import GroundlogCore
import MapKit
import PhotosUI
import SwiftUI

@MainActor private final class DraftModel: ObservableObject {
    @Published var draft = FindDraft() {
        didSet {
            if ready && oldValue != draft {
                changes += 1
                revision += 1
            }
        }
    }
    @Published private(set) var changes = 0
    @Published private(set) var ready = false
    @Published private(set) var restored = false
    private var store: DraftStore?
    private var finished = false
    private var revision = 0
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
            value.latitude = existing.latitude
            value.longitude = existing.longitude
        }
        return value
    }

    func discardRestoredEdit(_ existing: Find) throws {
        revision += 1
        try store?.clear(through: revision, closing: false)
        ready = false
        draft = Self.startingDraft(existing)
        changes = 0
        written = revision
        restored = false
        ready = true
    }

    func save() throws {
        guard ready, !finished, revision != written else { return }
        try store?.save(draft, version: revision)
        written = revision
    }

    func saveInBackground() async throws {
        guard ready, !finished, revision != written, let store else { return }
        let snapshot = draft
        let target = revision
        try await Task.detached(priority: .utility) { try store.save(snapshot, version: target) }.value
        guard !finished else { return }
        if target > written { written = target }
    }

    func finish() throws {
        finished = true
        revision += 1
        do { try store?.clear(through: revision, closing: true) } catch {
            finished = false
            throw error
        }
    }
}

private struct LabelReading: Identifiable {
    let id = UUID()
    let imageVersion: Int
    let suggestions: LabelSuggestions
}

private enum EditorField: Hashable {
    case substance, dose, brand, location
}

struct EditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let existing: Find?
    @StateObject private var model = DraftModel()
    @FocusState private var focused: EditorField?
    @State private var selection: PhotosPickerItem?
    @State private var previewImage: UIImage?
    @State private var importing = false
    @State private var photoVersion = 0
    @State private var searching = false
    @State private var matches: [String] = []
    @State private var catalogueStatus: String?
    @State private var selectionText: String?
    @State private var reading = false
    @State private var readingTask: Task<Void, Never>?
    @State private var photoLocation: String?
    @State private var photoCoordinate: PhotoCoordinate?
    @State private var locatingPhoto = false
    @State private var locationTask: Task<Void, Never>?
    private enum EditorAlert {
        case discardRestored, closeOptions
        case notice(String)
        var title: String {
            switch self {
            case .discardRestored: return "Discard Restored Edit?"
            case .closeOptions: return "Close This Find?"
            case .notice: return "Groundlog"
            }
        }
    }

    @State private var publishTask: Task<Void, Never>?
    @State private var publishing = false
    @State private var review: LabelReading?
    @State private var zoomingPhoto = false
    @State private var activeAlert: EditorAlert?
    @State private var locating = false
    @State private var camera: MapCameraPosition = .automatic

    private var hasDisplayedPhoto: Bool {
        model.draft.photo != nil || (existing?.hasPhoto == true && !model.draft.removePhoto)
    }

    var body: some View {
        Form {
            if model.restored && existing != nil {
                Section {
                    Button("Discard Restored Edit", role: .destructive) { activeAlert = .discardRestored }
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
                    Text(
                        "Metadata is stripped before upload. Read Label extracts text on this device first and sends the photo only if the text is unreadable."
                    )
                }
            }

            Section("Label Details") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Reported Substance").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if model.draft.substance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Use Unknown") {
                                selectionText = "Unknown"
                                model.draft.substance = "Unknown"
                                model.draft.source = ""
                                matches = []
                            }
                            .font(.caption.weight(.medium))
                            .buttonStyle(.borderless)
                        }
                    }
                    TextField(
                        "e.g. Ibuprofen or Unknown",
                        text: Binding(
                            get: { model.draft.substance },
                            set: { input in
                                selectionText = nil
                                model.draft.substance = input
                                model.draft.source = ""
                            }
                        )
                    )
                    .focused($focused, equals: .substance)
                    .submitLabel(.next)
                    .onSubmit { focused = .dose }
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("editor.substance")
                }
                if searching { ProgressView("Searching Anodyne…") }
                ForEach(matches, id: \.self) { name in
                    Button {
                        selectionText = name
                        model.draft.substance = name
                        model.draft.source = state.connection.source
                        matches = []
                    } label: {
                        Label(name, systemImage: "magnifyingglass")
                    }
                }
                if let catalogueStatus { Text(catalogueStatus).font(.footnote).foregroundStyle(.secondary) }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Dose on Label").font(.caption).foregroundStyle(.secondary)
                    TextField("Optional (e.g. 400 mg)", text: $model.draft.dose)
                        .focused($focused, equals: .dose)
                        .submitLabel(.next)
                        .onSubmit { focused = .brand }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Brand").font(.caption).foregroundStyle(.secondary)
                    TextField("Optional", text: $model.draft.brand)
                        .focused($focused, equals: .brand)
                        .submitLabel(.next)
                        .onSubmit { focused = .location }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("City or Area").font(.caption).foregroundStyle(.secondary)
                    TextField("e.g. Karlsruhe, Germany", text: $model.draft.location)
                        .focused($focused, equals: .location)
                        .submitLabel(.done)
                        .onSubmit { focused = nil }
                }
                if locatingPhoto { ProgressView("Reading photo location…") }
                if let photoLocation,
                    model.draft.location.trimmingCharacters(in: .whitespacesAndNewlines) != photoLocation
                {
                    Button {
                        model.draft.location = photoLocation
                    } label: {
                        Label("Use \(photoLocation) from Photo", systemImage: "location")
                    }
                } else if photoLocation == nil, let photoCoordinate, !locatingPhoto {
                    Button {
                        lookupPhotoLocation(photoCoordinate, version: photoVersion, force: true)
                    } label: {
                        Label("Look Up Photo City", systemImage: "location")
                    }
                }
            } header: {
                Text("Approximate Location")
            } footer: {
                Text(
                    pin == nil
                        ? "Tap the map to place the find. Without a pin, the server places it from the text."
                        : String(format: "Pinned at %.5f, %.5f", pin!.latitude, pin!.longitude))
            }

            Section {
                if let photoCoordinate,
                    pin?.latitude != photoCoordinate.latitude || pin?.longitude != photoCoordinate.longitude
                {
                    Button {
                        setPin(
                            CLLocationCoordinate2D(
                                latitude: photoCoordinate.latitude, longitude: photoCoordinate.longitude))
                    } label: {
                        Label("Pin Photo Location", systemImage: "mappin.and.ellipse")
                    }
                }
                Button {
                    findPlace()
                } label: {
                    Label("Find Place on Map", systemImage: "magnifyingglass")
                }
                .disabled(locating || model.draft.location.trimmingCharacters(in: .whitespaces).isEmpty)
                Button {
                    useCurrentLocation()
                } label: {
                    Label("Use Current Location", systemImage: "location.fill")
                }
                .disabled(locating)
                if locating { ProgressView("Locating…") }
                MapReader { proxy in
                    Map(position: $camera) {
                        if let pin { Marker("Find", coordinate: pin) }
                    }
                    .onTapGesture { point in
                        if let tapped = proxy.convert(point, from: .local) { setPin(tapped, move: false) }
                    }
                }
                .frame(height: 220)
                .listRowInsets(EdgeInsets())
                .accessibilityLabel("Map. Tap to place the find.")
                if pin != nil {
                    Button("Clear Pin", role: .destructive) {
                        model.draft.latitude = nil
                        model.draft.longitude = nil
                    }
                }
            } header: {
                Text("Map Pin")
            }

            Section {
                LabeledContent("Logged By", value: "@\(state.connection.username)")
            } footer: {
                Text("Published entries and attached photographs are visible to everyone on this server.")
            }
        }
        .disabled(!model.ready || publishing)
        .navigationTitle(existing == nil ? "New Find" : "Edit Find")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if model.changes > 0 || model.restored || !model.ready || reading || importing {
                        activeAlert = .closeOptions
                    } else {
                        dismiss()
                    }
                }
                .disabled(publishing)
                .accessibilityIdentifier("editor.cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(publishing ? "Saving…" : existing == nil ? "Publish" : "Save") { publish() }
                    .fontWeight(.semibold)
                    .disabled(
                        publishing || importing || reading || !model.ready
                            || model.draft.substance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = nil }
            }
        }
        .interactiveDismissDisabled(publishing)
        .onAppear {
            do {
                try model.open(connection: state.connection, existing: existing)
                previewImage = model.draft.photo.flatMap(UIImage.init(data:))
                if !model.draft.source.isEmpty { selectionText = model.draft.substance }
            } catch {
                activeAlert = .notice("Couldn’t open the local draft. " + error.localizedDescription)
            }
        }
        .onChange(of: model.draft.photo) { _, data in
            previewImage = data.flatMap(UIImage.init(data:))
        }
        .onDisappear {
            cancelReading()
            cancelLocationLookup()
            publishTask?.cancel()
            try? model.save()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveDraft() } }
        .task(id: model.changes) {
            do {
                try await Task.sleep(for: .milliseconds(500))
                try await model.saveInBackground()
            } catch is CancellationError {} catch { activeAlert = .notice(error.localizedDescription) }
        }
        .task(id: selection) { await prepareSelection() }
        .task(id: model.draft.substance) { await lookup() }
        .sheet(item: $review) { reading in
            LabelReview(reading: reading) { chosen in
                apply(chosen, reading: reading)
                review = nil
            }
        }
        .fullScreenCover(isPresented: $zoomingPhoto) {
            if let previewImage {
                ZoomablePhotoSheet(image: previewImage)
            }
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .discardRestored:
                Button("Use Published Version", role: .destructive) {
                    guard let existing else { return }
                    do {
                        try model.discardRestoredEdit(existing)
                        cancelReading()
                        cancelLocationLookup()
                        photoLocation = nil
                        photoCoordinate = nil
                        photoVersion += 1
                        importing = false
                        selection = nil
                        review = nil
                        selectionText = existing.substance
                    } catch { activeAlert = .notice(error.localizedDescription) }
                }
                Button("Cancel", role: .cancel) {}
            case .closeOptions:
                Button("Keep Draft") {
                    do {
                        try model.save()
                        cancelReading()
                        dismiss()
                    } catch { activeAlert = .notice(error.localizedDescription) }
                }
                Button("Discard Draft", role: .destructive) {
                    do {
                        try model.finish()
                        cancelReading()
                        dismiss()
                    } catch { activeAlert = .notice(error.localizedDescription) }
                }
                Button("Cancel", role: .cancel) {}
            case .notice:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .discardRestored:
                Text("Your unsaved edits will be replaced by the published version.")
            case .closeOptions:
                Text("You can keep your draft on this device or discard your changes.")
            case .notice(let message):
                Text(message)
            }
        }
    }

    @ViewBuilder private var photoControls: some View {
        if let previewImage {
            Button {
                zoomingPhoto = true
            } label: {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(8)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Selected photograph")
            .accessibilityHint("Tap to zoom in and read the label")
        } else if let existing, existing.hasPhoto && !model.draft.removePhoto {
            ServerPhoto(id: existing.id, large: true)
                .frame(maxWidth: .infinity, maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        if importing { ProgressView("Preparing photograph…") }
        if model.draft.photo != nil {
            Button {
                readLabel()
            } label: {
                HStack {
                    Label(
                        reading ? "Reading Label…" : "Read Label with \(state.provider.provider.displayName)",
                        systemImage: "text.viewfinder")
                    if reading {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(reading || importing)
        }
        PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .compatible) {
            Label(
                hasDisplayedPhoto ? "Change Photograph" : "Add Photograph",
                systemImage: hasDisplayedPhoto ? "photo" : "photo.badge.plus")
        }
        if hasDisplayedPhoto {
            Button("Remove Photograph", role: .destructive) {
                cancelReading()
                cancelLocationLookup()
                photoLocation = nil
                photoCoordinate = nil
                selection = nil
                importing = false
                photoVersion += 1
                model.draft.photo = nil
                model.draft.removePhoto = true
                review = nil
            }
        }
    }

    @MainActor private func prepareSelection() async {
        guard let item = selection else {
            importing = false
            return
        }
        cancelReading()
        cancelLocationLookup()
        let previousPhotoLocation = photoLocation
        photoLocation = nil
        photoCoordinate = nil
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
            // GPS metadata places the pin directly; the readable "City, Country" summary
            // comes from IPTC fields or, failing that, a reverse geocode of the same point.
            if let coordinate = prepared.coordinate {
                photoCoordinate = coordinate
                setPin(CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude))
            }
            if let location = prepared.location {
                applyPhotoLocation(location, replacing: previousPhotoLocation)
            } else if let coordinate = prepared.coordinate {
                lookupPhotoLocation(coordinate, version: version, replacing: previousPhotoLocation)
            }
        } catch { if !Task.isCancelled { activeAlert = .notice(error.localizedDescription) } }
    }

    /// Fills the text field unless the person typed something other than an earlier photo's summary.
    private func applyPhotoLocation(_ location: String, replacing previous: String?, force: Bool = false) {
        photoLocation = location
        let current = model.draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if force || current.isEmpty || current == previous {
            model.draft.location = location
        }
    }

    private func lookupPhotoLocation(
        _ coordinate: PhotoCoordinate, version: Int, replacing previous: String? = nil, force: Bool = false
    ) {
        locatingPhoto = true
        locationTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    locatingPhoto = false
                    locationTask = nil
                }
            }
            guard let location = await PhotoLocation.lookup(for: coordinate),
                !Task.isCancelled, version == photoVersion
            else { return }
            applyPhotoLocation(location, replacing: previous, force: force)
        }
    }

    private func cancelLocationLookup() {
        locationTask?.cancel()
        locationTask = nil
        locatingPhoto = false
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

    private var pin: CLLocationCoordinate2D? {
        guard let latitude = model.draft.latitude, let longitude = model.draft.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    private func setPin(_ coordinate: CLLocationCoordinate2D, move: Bool = true) {
        model.draft.latitude = coordinate.latitude
        model.draft.longitude = coordinate.longitude
        if move {
            camera = .region(
                MKCoordinateRegion(center: coordinate, latitudinalMeters: 800, longitudinalMeters: 800))
        }
    }

    private func findPlace() {
        let query = model.draft.location
        locating = true
        Task { @MainActor in
            defer { locating = false }
            do {
                let places = try await CLGeocoder().geocodeAddressString(query)
                guard let coordinate = places.first?.location?.coordinate else {
                    throw CLError(.geocodeFoundNoResult)
                }
                setPin(coordinate)
            } catch {
                activeAlert = .notice("No place found for “\(query)”.")
            }
        }
    }

    private func useCurrentLocation() {
        locating = true
        Task { @MainActor in
            defer { locating = false }
            do { setPin(try await OneShotLocation().fetch()) } catch {
                activeAlert = .notice(error.localizedDescription)
            }
        }
    }

    private func readLabel() {
        guard !reading, let jpeg = model.draft.photo else { return }
        let version = photoVersion
        reading = true
        readingTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    readingTask = nil
                    reading = false
                }
            }
            do {
                let client = try state.visionClient()
                let ocrText = await PhotoText.recognize(jpeg: jpeg)
                guard !Task.isCancelled, version == photoVersion else { return }
                let suggestions = try await client.readLabel(jpeg: jpeg, ocrText: ocrText)
                guard !Task.isCancelled, version == photoVersion else { return }
                review = LabelReading(imageVersion: version, suggestions: suggestions)
            } catch {
                guard !Task.isCancelled, version == photoVersion else { return }
                activeAlert = .notice(error.localizedDescription)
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
        if chosen.contains("substance"), let field = reading.suggestions.substance {
            selectionText = nil
            model.draft.substance = field.value
            model.draft.source = ""
        }
        if chosen.contains("dose"), let field = reading.suggestions.dose {
            model.draft.dose = field.value
        }
        if chosen.contains("brand"), let field = reading.suggestions.brand {
            model.draft.brand = field.value
        }
    }

    private func saveDraft() {
        do { try model.save() } catch { activeAlert = .notice(error.localizedDescription) }
    }

    private func publish() {
        guard !publishing else { return }
        focused = nil
        publishing = true
        publishTask = Task { @MainActor in
            defer { publishing = false }
            do {
                try model.save()
                let client = try state.client(requireAccount: true)
                _ = try await client.publish(model.draft, editing: existing?.id)
                try Task.checkCancellation()
                let photoChanged = model.draft.photo != nil || model.draft.removePhoto
                try model.finish()
                if let id = existing?.id, photoChanged {
                    let previous = state.refreshPhoto(id: id)
                    PhotoCache.evict(tokenSlot: state.connection.tokenSlot, id: id, revision: previous)
                }
                state.refresh()
                dismiss()
            } catch {
                if !Task.isCancelled { activeAlert = .notice(error.localizedDescription) }
            }
        }
    }
}

private struct ZoomablePhotoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage

    var body: some View {
        NavigationStack {
            ZoomableImageView(image: image)
                .ignoresSafeArea()
                .background(.black)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
                .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        ])
        context.coordinator.imageView = imageView

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
            scroll.setZoomScale(1, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func toggleZoom(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = recognizer.view as? UIScrollView, let target = imageView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = recognizer.location(in: target)
                let scale: CGFloat = 3
                let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
                let rect = CGRect(
                    x: point.x - size.width / 2, y: point.y - size.height / 2,
                    width: size.width, height: size.height)
                scroll.zoom(to: rect, animated: true)
            }
        }
    }
}

/// Requests when-in-use permission if needed and returns a single position fix.
@MainActor private final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocationCoordinate2D, Error>?
    private var keepAlive: OneShotLocation?

    func fetch() async throws -> CLLocationCoordinate2D {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            keepAlive = self
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                locationManagerDidChangeAuthorization(manager)
            }
        }
    }

    private func finish(_ result: Result<CLLocationCoordinate2D, Error>) {
        continuation?.resume(with: result)
        continuation = nil
        keepAlive = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            case .denied, .restricted: finish(.failure(LocationDenied()))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if let last = locations.last { finish(.success(last.coordinate)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { finish(.failure(error)) }
    }
}

private struct LocationDenied: LocalizedError {
    var errorDescription: String? {
        "Allow location access for Groundlog in Settings to use your current position."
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
                    field("Reported Substance", "substance", reading.suggestions.substance)
                    field("Dose on Label", "dose", reading.suggestions.dose)
                    field("Brand", "brand", reading.suggestions.brand)
                } footer: {
                    Text("Compare the quoted text with the photograph. Only selected fields will be applied.")
                }
            }
            .navigationTitle("Review Label")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply(selected) }.fontWeight(.semibold)
                }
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
                    Text("“\(value.evidence)”").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
