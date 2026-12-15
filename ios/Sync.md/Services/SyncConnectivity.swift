import Foundation
import Network

/// The system's view of the connection, and a nudge when it comes back.
/// Unknown counts as online: a sync is never called "offline" on a guess.
nonisolated final class SyncConnectivity: @unchecked Sendable {
    static let shared = SyncConnectivity()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "org.vaultbridge.sync-connectivity")
    private let lock = NSLock()
    private var satisfied: Bool?
    private var reconnectHandlers: [@Sendable () -> Void] = []

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = path.status == .satisfied
            let handlers: [@Sendable () -> Void] = self.lock.withLock {
                let cameBack = self.satisfied == false && now
                self.satisfied = now
                return cameBack ? self.reconnectHandlers : []
            }
            handlers.forEach { $0() }
        }
        monitor.start(queue: queue)
    }

    var isOnline: Bool { lock.withLock { satisfied ?? true } }

    /// Called each time the connection returns after having been away.
    func onReconnect(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { reconnectHandlers.append(handler) }
    }
}
