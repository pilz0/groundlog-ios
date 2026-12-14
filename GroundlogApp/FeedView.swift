import GroundlogCore
import MapKit
import SwiftUI

private struct FeedScope: Hashable {
    let server: String
    let username: String
    let hasToken: Bool
    let photos: Bool
    let mine: Bool

    var cacheURL: URL {
        let name = DeviceSecrets.account(server, username, String(hasToken), String(photos), String(mine))
        return FindCache.directory.appending(path: name)
    }
}

enum FindCache {
    static let directory = URL.cachesDirectory.appending(path: "FindPages", directoryHint: .isDirectory)

    static func read(_ url: URL) async -> [Find]? {
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified.timeIntervalSinceNow > -86400,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Find].self, from: data)
    }

    static func save(_ rows: [Find], to url: URL) {
        guard let data = try? JSONEncoder().encode(rows) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func invalidate() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct FeedQuery: Hashable {
    let scope: FeedScope
    let revision: Int
}

struct FeedView: View {
    @EnvironmentObject private var state: AppState
    let mine: Bool
    let connect: () -> Void
    @State private var photos = true
    @State private var entries: [Find] = []
    @State private var hasMore = false
    @State private var loading = false
    @State private var error: String?
    @State private var failedReset = false
    @State private var generation = UUID()
    @State private var displayedScope: FeedScope?

    private var query: FeedQuery {
        FeedQuery(
            scope: FeedScope(
                server: state.connection.server, username: state.connection.username,
                hasToken: state.hasToken, photos: !mine && photos, mine: mine),
            revision: state.revision)
    }

    var body: some View {
        Group {
            if state.connection.server.isEmpty || (mine && !state.hasToken) {
                ContentUnavailableView {
                    Label(mine ? "Sign In to View Your Finds" : "Connect to a Journal", systemImage: "network")
                } description: {
                    Text(
                        state.connection.server.isEmpty
                            ? "Add a Groundlog server address in Settings to browse its community journal."
                            : "Add your username and device token in Settings to view and log your finds.")
                } actions: {
                    Button("Open Settings", action: connect).buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if entries.isEmpty || displayedScope != query.scope {
                            if loading || displayedScope != query.scope {
                                ProgressView("Loading finds…")
                                    .frame(maxWidth: .infinity, minHeight: 240)
                            } else if let error {
                                ContentUnavailableView {
                                    Label("Couldn’t Load Finds", systemImage: "wifi.exclamationmark")
                                } description: {
                                    Text(error)
                                } actions: {
                                    Button("Try Again") { Task { await load(reset: true) } }
                                        .buttonStyle(.borderedProminent)
                                }
                            } else {
                                ContentUnavailableView(
                                    "No Finds Yet",
                                    systemImage: mine ? "tray" : "photo.on.rectangle",
                                    description: Text(
                                        mine
                                            ? "Entries you log will appear here."
                                            : "New observations will appear here.")
                                )
                            }
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 155), spacing: 12)], alignment: .leading,
                                spacing: 18
                            ) {
                                ForEach(entries, id: \.id) { find in
                                    NavigationLink(value: find) {
                                        FindTile(find: find)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if let error {
                                HStack {
                                    Text(error).font(.footnote).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Retry") { Task { await load(reset: failedReset) } }.font(.footnote)
                                }
                            } else if hasMore {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .onAppear { Task { await load(reset: false) } }
                            }
                        }
                    }
                    .padding()
                }
                .refreshable { await load(reset: true) }
                .task(id: query) { await load(reset: true) }
            }
        }
        .toolbar {
            if !mine && !state.connection.server.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Entries", selection: $photos) {
                            Label("Photos Only", systemImage: "photo").tag(true)
                            Label("All Entries", systemImage: "square.grid.2x2").tag(false)
                        }
                    } label: {
                        Label(
                            photos ? "Photos" : "All",
                            systemImage: photos
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Filter entries")
                }
            }
        }
        .navigationDestination(for: Find.self) { find in
            FindDetail(initial: find, entries: $entries) {
                await load(reset: false)
            }
        }
        .navigationTitle(mine ? "My Finds" : "Explore")
    }

    @MainActor private func load(reset: Bool) async {
        if !reset && (loading || !hasMore) { return }
        let ticket = UUID()
        generation = ticket
        error = nil
        loading = true
        let request = query
        let scope = request.scope
        if displayedScope != scope {
            entries = []
            hasMore = false
            displayedScope = scope
        }
        defer { if generation == ticket { loading = false } }
        do {
            let client = try state.client(requireAccount: mine)
            if reset && entries.isEmpty {
                let cached = await FindCache.read(scope.cacheURL)
                guard !Task.isCancelled, generation == ticket, query == request else { return }
                if let cached { entries = cached }
            }
            let rows = try await client.list(
                photosOnly: !mine && photos, mine: mine,
                before: reset ? nil : entries.last?.id)
            guard !Task.isCancelled, generation == ticket, query == request else { return }
            if reset {
                entries = rows
                FindCache.save(rows, to: scope.cacheURL)
            } else {
                entries.append(contentsOf: rows)
            }
            hasMore = rows.count == 25
        } catch {
            if !Task.isCancelled && generation == ticket && query.scope == scope {
                self.failedReset = reset
                self.error = error.localizedDescription
            }
        }
    }
}

extension Find {
    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Every visible find with coordinates. Tapping a pin opens the find.
struct FindsMapView: View {
    @EnvironmentObject private var state: AppState
    let connect: () -> Void
    @State private var finds: [Find] = []
    @State private var error: String?

    var body: some View {
        Group {
            if state.connection.server.isEmpty {
                ContentUnavailableView {
                    Label("Choose a finds server", systemImage: "network")
                } actions: {
                    Button("Open Settings", action: connect).buttonStyle(.borderedProminent)
                }
            } else {
                Map {
                    ForEach(finds.filter { $0.coordinate != nil }) { find in
                        Annotation(find.substance, coordinate: find.coordinate!) {
                            NavigationLink(value: find) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title)
                                    .foregroundStyle(.white, .red)
                            }
                            .accessibilityLabel("\(find.substance) by @\(find.username)")
                        }
                    }
                }
                .overlay(alignment: .top) {
                    if let error {
                        Text(error).font(.footnote).padding(8).background(.regularMaterial, in: Capsule()).padding()
                    }
                }
                .task(id: "\(state.connection.server)-\(state.revision)") {
                    do {
                        finds = try await state.client().map()
                        error = nil
                    } catch {
                        if !Task.isCancelled { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .navigationDestination(for: Find.self) { find in
            FindDetail(initial: find, entries: $finds)
        }
        .navigationTitle("Map")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FindTile: View {
    let find: Find

    private var subtitle: String {
        find.dose.isEmpty ? "@\(find.username)" : "\(find.dose) · @\(find.username)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(.secondarySystemFill)
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    if find.hasPhoto {
                        ServerPhoto(id: find.id, large: false)
                    } else {
                        Image(systemName: "pills")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(find.substance)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(find.createdAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private enum PhotoDisk {
    private static let cache = URLCache(memoryCapacity: 0, diskCapacity: 200 * 1024 * 1024,
                                        directory: URL.cachesDirectory.appending(path: "GroundlogPhotos"))

    // Local cache identifiers only; these requests are never sent.
    static func request(_ key: String) -> URLRequest {
        URLRequest(url: URL(string: "https://photos.invalid/\(key)")!)
    }

    static func read(_ request: URLRequest) async -> Data? {
        guard let entry = cache.cachedResponse(for: request),
              let saved = entry.userInfo?["saved"] as? Date,
              saved.timeIntervalSinceNow > -86400 else { return nil }
        return entry.data
    }

    static func save(_ data: Data, for request: URLRequest) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        cache.storeCachedResponse(CachedURLResponse(response: response, data: data,
            userInfo: ["saved": Date()], storagePolicy: .allowed), for: request)
    }

    static func remove(_ request: URLRequest) {
        cache.removeCachedResponse(for: request)
    }
}

@MainActor enum PhotoCache {
    private static let previews: NSCache<NSString, UIImage> = cache(megabytes: 22)
    private static let details: NSCache<NSString, UIImage> = cache(megabytes: 32)
    private static let originals: NSCache<NSString, NSData> = cache(megabytes: 24)

    private static func cache<Value: AnyObject>(megabytes: Int) -> NSCache<NSString, Value> {
        let cache = NSCache<NSString, Value>()
        cache.totalCostLimit = megabytes * 1024 * 1024
        return cache
    }

    static func key(tokenSlot: String, id: Int, revision: Int) -> String {
        "\(tokenSlot)-\(id)-\(revision)"
    }

    static func cached(_ key: String, large: Bool) -> UIImage? {
        (large ? details : previews).object(forKey: key as NSString)
    }

    static func evict(tokenSlot: String, id: Int, revision: Int) {
        PhotoDisk.remove(PhotoDisk.request("\(tokenSlot)-\(id)"))
        PhotoDisk.remove(PhotoDisk.request("\(tokenSlot)-\(id)/thumbnail"))
        let scope = key(tokenSlot: tokenSlot, id: id, revision: revision) as NSString
        previews.removeObject(forKey: scope)
        details.removeObject(forKey: scope)
        originals.removeObject(forKey: scope)
    }

    private static var legacyUntil: [Endpoint: Date] = [:]

    static func image(key: String, diskKey: String, large: Bool, id: Int, client: () throws -> FindsClient) async throws -> UIImage {
        let scope = key as NSString
        let store = large ? details : previews
        if let cached = store.object(forKey: scope) { return cached }

        // An original can supply both sizes, but a thumbnail must never supply the detail view.
        // Revisions are session-local; edits explicitly evict the stable disk entry.
        let request = PhotoDisk.request(diskKey)
        let thumbnailRequest = PhotoDisk.request(diskKey + "/thumbnail")
        let original = originals.object(forKey: scope)
        let maximum = large ? 1600 : 500
        var bytes = original as Data?
        if bytes == nil { bytes = await PhotoDisk.read(request) }
        var isThumbnail = false
        if bytes == nil && !large {
            bytes = await PhotoDisk.read(thumbnailRequest)
            isThumbnail = bytes != nil
        }
        try Task.checkCancellation()
        let data: Data
        let image: CGImage
        var cachedImage: CGImage?
        if let bytes {
            cachedImage = try? await PhotoThumbnail.decode(bytes, maximum: maximum)
        }
        if let bytes, let decoded = cachedImage {
            data = bytes
            image = decoded
        } else {
            try Task.checkCancellation()
            let api = try client()
            if large || (legacyUntil[api.server] ?? .distantPast) > Date() {
                data = try await api.photo(id: id)
                isThumbnail = false
            } else {
                let result = try await api.preview(id: id)
                data = result.data
                isThumbnail = result.isThumbnail
                if !isThumbnail { legacyUntil[api.server] = Date().addingTimeInterval(600) }
            }
            try Task.checkCancellation()
            image = try await PhotoThumbnail.decode(data, maximum: maximum)
            try Task.checkCancellation()
            PhotoDisk.save(data, for: isThumbnail ? thumbnailRequest : request)
        }
        try Task.checkCancellation()
        if !isThumbnail && original == nil {
            originals.setObject(data as NSData, forKey: scope, cost: data.count)
        }
        let bitmap = UIImage(cgImage: image)
        store.setObject(bitmap, forKey: scope, cost: image.bytesPerRow * image.height)
        return bitmap
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> PhotoView { PhotoView() }

    func updateUIView(_ view: PhotoView, context: Context) {
        view.photo.image = image
    }

    final class PhotoView: UIView {
        let photo = UIImageView()
        private var centerOffset = CGPoint.zero
        private var returnAnimator: UIViewPropertyAnimator?

        override init(frame: CGRect) {
            super.init(frame: frame)
            photo.contentMode = .scaleAspectFit
            addSubview(photo)
            addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoom(_:))))
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if photo.superview === self { photo.frame = bounds }
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window { reset() }
            super.willMove(toWindow: newWindow)
        }

        @objc private func zoom(_ pinch: UIPinchGestureRecognizer) {
            guard let window, pinch.state == .began || pinch.state == .changed else {
                animateReturn()
                return
            }
            let midpoint = pinch.location(in: window)
            if pinch.state == .began {
                returnAnimator?.stopAnimation(true)
                returnAnimator = nil
                photo.transform = .identity
                // Keep the gesture on the stationary view, outside the moving image.
                let frame = convert(bounds, to: window)
                centerOffset = CGPoint(x: frame.midX - midpoint.x, y: frame.midY - midpoint.y)
                window.addSubview(photo)
                photo.frame = frame
            }
            let scale = max(1, pinch.scale)
            photo.transform = CGAffineTransform(scaleX: scale, y: scale)
            photo.center = CGPoint(
                x: midpoint.x + centerOffset.x * scale,
                y: midpoint.y + centerOffset.y * scale)
        }

        private func animateReturn() {
            guard let window, photo.superview === window, !UIAccessibility.isReduceMotionEnabled else {
                reset()
                return
            }
            let target = convert(bounds, to: window)
            let animator = UIViewPropertyAnimator(duration: 0.28, dampingRatio: 1) { [photo] in
                photo.transform = .identity
                photo.center = CGPoint(x: target.midX, y: target.midY)
            }
            animator.addCompletion { [weak self] _ in
                self?.returnAnimator = nil
                self?.reset()
            }
            returnAnimator = animator
            animator.startAnimation()
        }

        private func reset() {
            returnAnimator?.stopAnimation(true)
            returnAnimator = nil
            guard photo.superview !== self else { return }
            photo.transform = .identity
            addSubview(photo)
            photo.frame = bounds
        }
    }
}

struct ServerPhoto: View {
    @EnvironmentObject private var state: AppState
    let id: Int
    let large: Bool
    @State private var rendered: UIImage?
    @State private var downloading = false
    @State private var failed = false

    private var key: String {
        PhotoCache.key(tokenSlot: state.connection.tokenSlot, id: id, revision: state.photoRevisions[id, default: 0])
    }

    var body: some View {
        Group {
            if let rendered = PhotoCache.cached(key, large: large) ?? rendered {
                if large {
                    ZoomablePhoto(image: rendered)
                        .aspectRatio(rendered.size, contentMode: .fit)
                } else {
                    Image(uiImage: rendered).resizable().scaledToFill()
                }
            } else if failed {
                Label("Photo unavailable", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
            } else if downloading {
                ProgressView()
            } else {
                Color.clear
            }
        }
        .task(id: "\(key)-\(large)") {
            downloading = false
            rendered = nil
            failed = false
            do {
                let diskKey = "\(state.connection.tokenSlot)-\(id)"
                rendered = try await PhotoCache.image(key: key, diskKey: diskKey, large: large, id: id) {
                    downloading = true
                    return try state.client()
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct FindDetail: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    private enum DetailAlert {
        case block
        case notice(String)
        var title: String {
            switch self {
            case .block: return "Block Author?"
            case .notice: return "Groundlog"
            }
        }
    }

    @State private var find: Find
    @State private var activeAlert: DetailAlert?
    @State private var confirmingDelete = false
    @State private var editing = false
    @State private var busy = false
    @State private var dismissed = false
    @State private var actionTask: Task<Void, Never>?
    @Binding private var entries: [Find]
    private let loadMore: () async -> Void

    init(initial: Find, entries: Binding<[Find]>, loadMore: @escaping () async -> Void = {}) {
        _find = State(initialValue: initial)
        _entries = entries
        self.loadMore = loadMore
    }

    private var selection: Binding<Int> {
        Binding(get: { find.id }, set: { id in
            if !busy, let next = entries.first(where: { $0.id == id }) { find = next }
        })
    }

    private var isOwner: Bool { state.connection.username == find.username }

    private func page(_ find: Find) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if find.hasPhoto {
                    ServerPhoto(id: find.id, large: true)
                        .frame(maxWidth: .infinity, minHeight: 200)
                        .background(Color(.secondarySystemBackground))
                        .accessibilityLabel("Find photograph")
                }

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(find.substance)
                                .font(.title2.bold())
                            if !find.dose.isEmpty {
                                Text(find.dose)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 6) {
                            Text("@\(find.username)")
                            Text("·")
                            Text(find.createdAt, style: .date)
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 0) {
                        detailRow("Reported Substance", value: find.substance)
                        if !find.dose.isEmpty {
                            Divider().padding(.leading, 16)
                            detailRow("Dose on Label", value: find.dose)
                        }
                        if !find.brand.isEmpty {
                            Divider().padding(.leading, 16)
                            detailRow("Brand", value: find.brand)
                        }
                        if !find.location.isEmpty {
                            Divider().padding(.leading, 16)
                            detailRow("Location", value: find.location)
                        }
                        Divider().padding(.leading, 16)
                        detailRow("Logged By", value: "@\(find.username)")
                        Divider().padding(.leading, 16)
                        HStack {
                            Text("Logged On").foregroundStyle(.secondary)
                            Spacer()
                            Text(find.createdAt, style: .date)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if let coordinate = find.coordinate {
                        Map(
                            initialPosition: .region(
                                MKCoordinateRegion(
                                    center: coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000))
                        ) {
                            Marker(find.substance, coordinate: coordinate)
                        }
                        .frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Map of the find location")
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
        }
        .background(Color(.systemGroupedBackground))
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(entries.contains(where: { $0.id == find.id }) ? entries : [find]) { entry in
                page(entry.id == find.id ? find : entry).tag(entry.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .allowsHitTesting(!busy)
        .onChange(of: find.id, initial: true) { _, id in
            if entries.suffix(3).contains(where: { $0.id == id }) {
                Task { await loadMore() }
            }
        }
        .navigationTitle("Find")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.hasToken {
                if isOwner {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Edit") { editing = true }.disabled(busy)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isOwner {
                        // Like Photos: a plain trash button opens a sheet with one destructive choice.
                        Button {
                            confirmingDelete = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .disabled(busy)
                        .accessibilityLabel("Delete Find")
                        .confirmationDialog(
                            "This find and its photograph will be deleted from the server.",
                            isPresented: $confirmingDelete, titleVisibility: .visible
                        ) {
                            Button("Delete Find", role: .destructive) {
                                perform {
                                    try await state.client(requireAccount: true).delete(id: find.id)
                                    leaveUnavailableFind()
                                }
                            }
                        }
                    } else {
                        Menu {
                            Button("Report Find", systemImage: "flag") {
                                perform {
                                    try await state.client(requireAccount: true).report(id: find.id)
                                    activeAlert = .notice("Your report was sent.")
                                }
                            }
                            Button("Block @\(find.username)", systemImage: "hand.raised", role: .destructive) {
                                activeAlert = .block
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .disabled(busy)
                        .accessibilityLabel("More actions")
                    }
                }
            }
        }
        .task(id: [state.revision, find.id]) {
            guard !dismissed else { return }
            let id = find.id
            do {
                let fresh = try await state.client().find(id: id)
                guard !Task.isCancelled, !dismissed, find.id == id else { return }
                find = fresh
                if let index = entries.firstIndex(where: { $0.id == id }), entries[index] != fresh {
                    entries[index] = fresh
                }
            } catch {
                guard !Task.isCancelled, !dismissed, find.id == id else { return }
                if let failure = error as? GroundlogError, failure == .http(404) {
                    leaveUnavailableFind()
                } else {
                    activeAlert = .notice(error.localizedDescription)
                }
            }
        }
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
        }
        .sheet(isPresented: $editing) {
            NavigationStack { EditorView(existing: find) }.environmentObject(state)
        }
        .alert(
            activeAlert?.title ?? "",
            isPresented: Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } }),
            presenting: activeAlert
        ) { alert in
            switch alert {
            case .block:
                Button("Block Author", role: .destructive) {
                    perform {
                        try await state.client(requireAccount: true).block(username: find.username)
                        leaveUnavailableFind()
                    }
                }
                Button("Cancel", role: .cancel) {}
            case .notice:
                Button("OK", role: .cancel) {}
            }
        } message: { alert in
            switch alert {
            case .block:
                Text("Posts by @\(find.username) will be hidden.")
            case .notice(let message):
                Text(message)
            }
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func leaveUnavailableFind() {
        guard !dismissed else { return }
        dismissed = true
        dismiss()
        state.refresh()
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !dismissed else { return }
        busy = true
        actionTask = Task { @MainActor in
            defer { busy = false }
            do { try await action() } catch {
                guard !Task.isCancelled, !dismissed else { return }
                activeAlert = .notice(error.localizedDescription)
            }
        }
    }
}
