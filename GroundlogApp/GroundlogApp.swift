import Combine
import SwiftUI
import UIKit

@main
struct GroundlogApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ZStack {
                if state.initialized {
                    HomeView()
                        .allowsHitTesting(state.credentialsReady)
                        .accessibilityHidden(!state.credentialsReady)
                }
                if !state.credentialsReady {
                    ZStack {
                        Color(.systemBackground).ignoresSafeArea()
                        if let problem = state.credentialProblem {
                            ContentUnavailableView {
                                Label("Couldn’t open credentials", systemImage: "lock")
                            } description: {
                                Text(problem)
                            } actions: {
                                Button("Try again") { Task { await state.loadCredentialsIfNeeded() } }
                            }
                        } else {
                            ProgressView("Opening journal…")
                        }
                    }
                }
            }
            .environmentObject(state)
            .task {
                if UIApplication.shared.isProtectedDataAvailable {
                    await state.loadCredentialsIfNeeded()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.protectedDataWillBecomeUnavailableNotification)
            ) { _ in
                state.lockCredentials()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            ) { _ in
                Task { await state.loadCredentialsIfNeeded() }
            }
        }
    }
}

enum AppTab { case explore, map, mine, settings }

struct HomeView: View {
    @EnvironmentObject private var state: AppState
    @State private var tab = AppTab.explore
    @State private var creating = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                FeedView(mine: false, connect: { tab = .settings })
                    .toolbar { newFindButton }
            }
            .id("explore.\(state.connection.tokenSlot).\(state.hasToken)")
            .tabItem { Label("Explore", systemImage: "square.grid.2x2") }
            .tag(AppTab.explore)
            NavigationStack {
                FindsMapView(connect: { tab = .settings })
            }
            .id("map.\(state.connection.tokenSlot).\(state.hasToken)")
            .tabItem { Label("Map", systemImage: "map") }
            .tag(AppTab.map)
            NavigationStack {
                FeedView(mine: true, connect: { tab = .settings })
                    .toolbar { newFindButton }
            }
            .id("mine.\(state.connection.tokenSlot).\(state.hasToken)")
            .tabItem { Label("My Finds", systemImage: "tray.full") }
            .tag(AppTab.mine)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .sheet(isPresented: $creating) {
            NavigationStack { EditorView(existing: nil) }
                .environmentObject(state)
        }
    }

    private var newFindButton: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                if !state.hasToken {
                    tab = .settings
                } else {
                    creating = true
                }
            } label: {
                Label("Log a find", systemImage: "plus")
            }
        }
    }
}
