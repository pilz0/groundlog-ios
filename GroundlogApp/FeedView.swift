import GroundlogCore
import MapKit
import SwiftUI

private struct FeedScope: Hashable {
    let server: String
    let username: String
    let hasToken: Bool
    let photos: Bool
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
                hasToken: state.hasToken, photos: !mine && photos),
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
            FindDetail(initial: find)
        }
        .navigationTitle(mine ? "My Finds" : "Explore")
    }

    @MainActor private func load(reset: Bool) async {
        if !reset && (loading || !hasMore) { return }
        let ticket = UUID()
        generation = ticket
        error = nil
        loading = true
        let scope = query.scope
        if displayedScope != scope {
            entries = []
            hasMore = false
            displayedScope = scope
        }
        defer { if generation == ticket { loading = false } }
        do {
            let client = try state.client(requireAccount: mine)
            let rows = try await client.list(
                photosOnly: !mine && photos, mine: mine,
                before: reset ? nil : entries.last?.id)
            guard !Task.isCancelled, generation == ticket, query.scope == scope else { return }
            if reset {
                entries = rows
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
        .navigationDestination(for: Find.self) { find in FindDetail(initial: find) }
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

    static func evict(tokenSlot: String, id: Int, revision: Int) {
        let scope = key(tokenSlot: tokenSlot, id: id, revision: revision) as NSString
        previews.removeObject(forKey: scope)
        details.removeObject(forKey: scope)
        originals.removeObject(forKey: scope)
    }

    static func image(key: String, large: Bool, download: () async throws -> Data) async throws -> UIImage {
        let scope = key as NSString
        let store = large ? details : previews
        if let cached = store.object(forKey: scope) { return cached }

        // Both sizes use the same download. Only retain bytes that decoded successfully.
        let original = originals.object(forKey: scope)
        let data: Data
        if let original {
            data = original as Data
        } else {
            data = try await download()
            try Task.checkCancellation()
        }
        let image = try await PhotoThumbnail.decode(data, maximum: large ? 1600 : 500)
        try Task.checkCancellation()
        if original == nil {
            originals.setObject(data as NSData, forKey: scope, cost: data.count)
        }
        let bitmap = UIImage(cgImage: image)
        store.setObject(bitmap, forKey: scope, cost: image.bytesPerRow * image.height)
        return bitmap
    }
}

struct ServerPhoto: View {
    @EnvironmentObject private var state: AppState
    let id: Int
    let large: Bool
    @GestureState private var pinch: MagnifyGesture.Value? = nil
    @State private var rendered: UIImage?
    @State private var failed = false

    private var key: String {
        PhotoCache.key(tokenSlot: state.connection.tokenSlot, id: id, revision: state.photoRevisions[id, default: 0])
    }

    var body: some View {
        Group {
            if let rendered {
                let image = Image(uiImage: rendered).resizable()
                if large {
                    image.scaledToFit()
                        .scaleEffect(max(1, pinch?.magnification ?? 1), anchor: pinch?.startAnchor ?? .center)
                        .clipped()
                        .gesture(MagnifyGesture().updating($pinch) { value, state, _ in
                            state = value
                        })
                } else {
                    image.scaledToFill()
                }
            } else if failed {
                Label("Photo unavailable", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: "\(key)-\(large)") {
            rendered = nil
            failed = false
            do {
                rendered = try await PhotoCache.image(key: key, large: large) {
                    try await state.client().photo(id: id)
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
    private let originID: Int

    init(initial: Find) {
        _find = State(initialValue: initial)
        originID = initial.id
    }

    private var isOwner: Bool { state.connection.username == find.username }

    var body: some View {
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
        .task(id: state.revision) {
            guard !dismissed else { return }
            do {
                let fresh = try await state.client().find(id: originID)
                guard !Task.isCancelled, !dismissed else { return }
                find = fresh
            } catch {
                guard !Task.isCancelled, !dismissed else { return }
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
