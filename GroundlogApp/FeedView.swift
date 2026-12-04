import GroundlogCore
import ImageIO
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
                    Label(mine ? "Connect your account" : "Choose a finds server", systemImage: "network")
                } description: {
                    Text(
                        state.connection.server.isEmpty
                            ? "Set the server address in Settings to open its community journal."
                            : "Save your username and device token in Settings to view your finds.")
                } actions: {
                    Button("Open Settings", action: connect).buttonStyle(.borderedProminent)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !mine {
                            Picker("Entries", selection: $photos) {
                                Text("Photographs").tag(true)
                                Text("All entries").tag(false)
                            }
                            .pickerStyle(.segmented)
                        }
                        if entries.isEmpty || displayedScope != query.scope {
                            if loading {
                                ProgressView("Loading finds…").frame(maxWidth: .infinity)
                            } else if let error {
                                ContentUnavailableView {
                                    Label("Couldn’t load finds", systemImage: "wifi.exclamationmark")
                                } description: {
                                    Text(error)
                                } actions: {
                                    Button("Retry") { Task { await load(reset: true) } }
                                }
                            } else {
                                ContentUnavailableView(
                                    "No finds yet",
                                    systemImage: mine ? "tray" : "photo.on.rectangle",
                                    description: Text(
                                        mine
                                            ? "Your recorded finds will appear here."
                                            : "New entries will appear here.")
                                )
                            }
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], alignment: .leading,
                                spacing: 18
                            ) {
                                ForEach(entries, id: \.id) { find in
                                    NavigationLink(value: find) {
                                        FindTile(find: find)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                            if hasMore {
                                Button(loading ? "Loading…" : "Load more") { Task { await load(reset: false) } }
                                    .disabled(loading).frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .padding()
                }
                .refreshable { await load(reset: true) }
                .task(id: query) { await load(reset: true) }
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
                self.error = error.localizedDescription
            }
        }
    }
}

private struct FindTile: View {
    let find: Find
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if find.hasPhoto {
                Color.secondary.opacity(0.1)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay { ServerPhoto(id: find.id, large: false) }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            Text(find.substance).font(.headline)
            Text("@\(find.username)").font(.subheadline).foregroundStyle(.secondary)
            Text(find.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

@MainActor private enum PhotoCache {
    static let store: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 22 * 1024 * 1024
        return cache
    }()
}

struct ServerPhoto: View {
    @EnvironmentObject private var state: AppState
    let id: Int
    let large: Bool
    @State private var rendered: UIImage?
    @State private var failed = false

    private var key: String {
        "\(state.connection.tokenSlot)-\(id)-\(large)-\(state.revision)"
    }

    var body: some View {
        Group {
            if let rendered {
                Image(uiImage: rendered).resizable().aspectRatio(contentMode: large ? .fit : .fill)
            } else if failed {
                Label("Photo unavailable", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: key) {
            rendered = nil
            failed = false
            let scope = key as NSString
            if let cached = PhotoCache.store.object(forKey: scope) {
                rendered = cached
                return
            }
            do {
                let data = try await state.client().photo(id: id)
                try Task.checkCancellation()
                let image = try await PhotoThumbnail.decode(data, maximum: large ? 1600 : 500)
                try Task.checkCancellation()
                let bitmap = UIImage(cgImage: image)
                PhotoCache.store.setObject(bitmap, forKey: scope, cost: image.bytesPerRow * image.height)
                rendered = bitmap
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

struct FindDetail: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var find: Find
    @State private var notice: Notice?
    @State private var editing = false
    @State private var deleting = false
    @State private var blocking = false
    @State private var busy = false
    @State private var dismissed = false
    @State private var actionTask: Task<Void, Never>?
    private let originID: Int

    init(initial: Find) {
        _find = State(initialValue: initial)
        originID = initial.id
    }

    var body: some View {
        List {
            if find.hasPhoto {
                ServerPhoto(id: find.id, large: true)
                    .frame(maxWidth: .infinity, minHeight: 140)
                    .accessibilityLabel("Find photograph")
            }
            Section("Find") {
                LabeledContent("Reported substance", value: find.substance)
                if !find.dose.isEmpty { LabeledContent("Dose on label", value: find.dose) }
                if !find.brand.isEmpty { LabeledContent("Brand", value: find.brand) }
                if !find.location.isEmpty { LabeledContent("Location", value: find.location) }
                LabeledContent("Logged by", value: "@\(find.username)")
                LabeledContent("Logged on") { Text(find.createdAt, style: .date) }
            }
            if state.hasToken {
                Section {
                    if state.connection.username == find.username {
                        Button("Edit find") { editing = true }
                        Button("Delete find", role: .destructive) { deleting = true }
                    } else {
                        Button("Report this find") {
                            perform {
                                try await state.client(requireAccount: true).report(id: find.id)
                                notice = Notice(message: "Your report was sent.")
                            }
                        }
                        Button("Block this author", role: .destructive) { blocking = true }
                    }
                }
                .disabled(busy)
            }
        }
        .navigationTitle("Find details").navigationBarTitleDisplayMode(.inline)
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
                    notice = Notice(message: error.localizedDescription)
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
        .confirmationDialog(
            "Delete this find and its photograph?", isPresented: $deleting, titleVisibility: .visible
        ) {
            Button("Delete find", role: .destructive) {
                perform {
                    try await state.client(requireAccount: true).delete(id: find.id)
                    leaveUnavailableFind()
                }
            }
        }
        .confirmationDialog("Hide posts by @\(find.username)?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block author", role: .destructive) {
                perform {
                    try await state.client(requireAccount: true).block(username: find.username)
                    leaveUnavailableFind()
                }
            }
        }
        .notice($notice)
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
                notice = Notice(message: error.localizedDescription)
            }
        }
    }
}
