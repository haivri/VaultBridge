import AppIntents
import SwiftUI
import UserNotifications

@MainActor
@main
struct VaultBridgeApp: App {
    @State private var appState: AppState
    @State private var syncCoordinator: VaultBridgeSyncCoordinator
    @Environment(\.scenePhase) private var scenePhase

    init() {
        var state: AppState?
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-SyncSafetyUITest") {
            let persistence = FileManager.default.temporaryDirectory.appendingPathComponent("ui-fixture-\(UUID()).json")
            state = AppState(reposFileURL: persistence, loadPersistedState: false)
        }
        #endif
        let appState = state ?? AppState()
        let coordinator = VaultBridgeSyncCoordinator()
        _appState = State(initialValue: appState)
        _syncCoordinator = State(initialValue: coordinator)
        // iOS may launch the app in the background only to sync; the
        // handler has to be in place before launch finishes.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            VaultBridgeBackgroundRefresh.shared.register(state: appState, coordinator: coordinator)
        }
        UNUserNotificationCenter.current().delegate = VaultBridgeNotificationRouter.shared
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            SyncMDAppShortcutsProvider.updateAppShortcutParameters()
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(appState)
                .environment(syncCoordinator)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-SyncSafetyUITest") && appState.repos.isEmpty {
                        do {
                            try await SyncSafetyUIFixture.prepare(appState)
                            if ProcessInfo.processInfo.arguments.contains("-SyncStartupUITest") {
                                await syncCoordinator.syncAll(using: appState, automatic: true)
                            }
                        }
                        catch { appState.showError(message: "Synthetic review setup failed: " + error.localizedDescription) }
                    }
                    #endif
                }
                .task(id: scenePhase) {
                    // While the app is on screen it keeps itself in sync.
                    guard scenePhase == .active else { return }
                    await syncCoordinator.runWhileOpen(using: appState)
                }
                .onOpenURL { url in
                    let handler = CallbackURLHandler(appState: appState)
                    if handler.canHandle(url) {
                        handler.handle(url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background { VaultBridgeBackgroundRefresh.shared.schedule() }
            guard newPhase == .active else { return }
            appState.validateClonedRepos()
            Task { await syncCoordinator.syncOnForeground(using: appState) }
        }
    }
}
