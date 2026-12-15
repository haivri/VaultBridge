import Foundation

/// Counts the expensive things a sync does to one repository: walks of the
/// working tree and conversations with the server. Counts only, never paths
/// or addresses, so a run can say what it cost in the debug log and a test
/// can hold that cost to a number.
nonisolated struct SyncWork: Sendable, Equatable {
    /// Full walks of the vault's files.
    var scans = 0
    var fetches = 0
    var pushes = 0
    /// Requests to the attachment (Git LFS) server.
    var attachmentRequests = 0

    static func - (after: SyncWork, before: SyncWork) -> SyncWork {
        SyncWork(
            scans: after.scans - before.scans,
            fetches: after.fetches - before.fetches,
            pushes: after.pushes - before.pushes,
            attachmentRequests: after.attachmentRequests - before.attachmentRequests
        )
    }

    var summary: String {
        "scans=\(scans) fetches=\(fetches) pushes=\(pushes) attachment-requests=\(attachmentRequests)"
    }
}

nonisolated final class SyncWorkCounters: @unchecked Sendable {
    static let shared = SyncWorkCounters()

    nonisolated enum Kind: Sendable { case scan, fetch, push, attachmentRequest }

    private let lock = NSLock()
    private var totals: [String: SyncWork] = [:]

    func record(_ kind: Kind, repositoryPath: String) {
        let key = Self.key(repositoryPath)
        lock.lock()
        defer { lock.unlock() }
        var work = totals[key] ?? SyncWork()
        switch kind {
        case .scan: work.scans += 1
        case .fetch: work.fetches += 1
        case .push: work.pushes += 1
        case .attachmentRequest: work.attachmentRequests += 1
        }
        totals[key] = work
    }

    /// Running totals since launch. Subtract two readings to cost one run.
    func total(repositoryPath: String) -> SyncWork {
        let key = Self.key(repositoryPath)
        lock.lock()
        defer { lock.unlock() }
        return totals[key] ?? SyncWork()
    }

    /// libgit2 reports a working folder with a trailing slash and with
    /// symlinks resolved; callers hold the folder as the app stored it.
    private static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}
