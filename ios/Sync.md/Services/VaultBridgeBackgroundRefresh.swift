import BackgroundTasks
import UIKit

/// What the refresh needs from a system background task; lets the handling
/// be tested without one.
@MainActor
protocol BackgroundRefreshTask: AnyObject {
    var expirationHandler: (() -> Void)? { get set }
    func setTaskCompleted(success: Bool)
}

extension BGAppRefreshTask: BackgroundRefreshTask {}

/// Lets iOS wake VaultBridge now and then to sync while it is closed.
///
/// iOS chooses when (typically a few times a day, more for an app that is
/// opened often) and never runs it for an app that was force-quit. A run is
/// an ordinary automatic sync: same rules, same safety checks, and it stops
/// at once when iOS says time is up, leaving saved work for the next run.
@MainActor
final class VaultBridgeBackgroundRefresh {
    static let shared = VaultBridgeBackgroundRefresh()

    nonisolated static var identifier: String { (Bundle.main.bundleIdentifier ?? "org.vaultbridge") + ".vaultbridge.refresh" }
    /// The soonest iOS may wake the app again.
    static let earliestInterval: TimeInterval = 15 * 60

    private weak var state: AppState?
    private weak var coordinator: VaultBridgeSyncCoordinator?
    private var registered = false

    /// Must run before the app finishes launching.
    func register(state: AppState, coordinator: VaultBridgeSyncCoordinator) {
        self.state = state
        self.coordinator = coordinator
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in VaultBridgeBackgroundRefresh.shared.handle(refresh) }
        }
    }

    /// Asks iOS for the next wake-up. Called whenever the app leaves the
    /// screen and at the start of each background run.
    func schedule() {
        guard registered, state?.repos.contains(where: { $0.isCloned && $0.autoSyncEnabled }) == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = Date().addingTimeInterval(Self.earliestInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Background App Refresh is off, or this is a simulator. Syncing
            // when the app opens still works.
            DebugLogger.shared.info("vaultbridge", "Background refresh not scheduled", detail: "\((error as NSError).code)")
        }
    }

    private func handle(_ task: BGAppRefreshTask) {
        schedule()
        Self.run(task) { [weak self] in await self?.syncOnce() ?? false }
    }

    /// Runs `work` for a background task and reports its result exactly
    /// once. When iOS calls time, the work is cancelled and still awaited,
    /// so nothing is left half-written when the app is suspended.
    static func run(_ task: any BackgroundRefreshTask, work: @escaping @MainActor () async -> Bool) {
        let worker = Task { @MainActor in await work() }
        task.expirationHandler = { worker.cancel() }
        Task { @MainActor in
            let finished = await worker.value
            task.expirationHandler = nil
            task.setTaskCompleted(success: finished && !worker.isCancelled)
        }
    }

    private func syncOnce() async -> Bool {
        guard let state, let coordinator else { return false }
        // Automatic sync already pauses itself in Low Power Mode.
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return true }
        // Before the first unlock after a restart the vault cannot be read.
        let readable = state.repos.contains { repo in
            repo.isCloned && repo.autoSyncEnabled
                && FileManager.default.isReadableFile(atPath: state.vaultURL(for: repo.id).appendingPathComponent(".git/HEAD").path)
        }
        guard readable else { return false }
        DebugLogger.shared.info("vaultbridge", "Background refresh started")
        let ran = await coordinator.syncAll(using: state, automatic: true)
        DebugLogger.shared.flush()
        return ran
    }
}
