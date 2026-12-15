import Foundation

/// The one place a sync run decides what to do about something that stopped
/// it. Three answers: try again quietly, repair it and carry on, or ask a
/// person. Nothing here reads a vault, so the whole table is unit-tested.
nonisolated enum SyncFailure: Hashable, Sendable {
    /// The run was abandoned on purpose. Not a failure.
    case cancelled
    /// The server cannot be reached right now. Work is saved on this iPhone
    /// and uploads when the connection returns.
    case waitForConnection
    /// Notes were still being written while the run looked at them. Saving
    /// again picks them up.
    case saveAgain
    /// The server received something new while this run was uploading.
    /// Fetching and combining again makes the upload fit.
    case combineAgain
    /// An earlier Git operation was cut off and left its lock behind.
    case clearStaleLock
    /// Only a person can decide: a real choice, a sign-in, a safety check.
    case needsPerson
    /// Not understood. Said plainly, and tried again later.
    case failed

    enum Handling: Sendable { case retryQuietly, fixAndContinue, needsPerson }

    var handling: Handling {
        switch self {
        case .cancelled, .waitForConnection, .failed: .retryQuietly
        case .saveAgain, .combineAgain, .clearStaleLock: .fixAndContinue
        case .needsPerson: .needsPerson
        }
    }

    /// How many times one run repairs this itself before leaving it for the
    /// next run.
    var repairsPerRun: Int {
        switch self {
        case .saveAgain, .combineAgain: 2
        case .clearStaleLock: 1
        case .cancelled, .waitForConnection, .needsPerson, .failed: 0
        }
    }

    /// Only a real choice may send a notification. A run that is merely
    /// waiting, or repairing itself, never does.
    var mayNotify: Bool { self == .needsPerson }

    // MARK: - Classification

    /// What a thrown error means for the run. `isOnline` is the system's own
    /// view of the connection, so "offline" does not depend on the wording
    /// of a Git message.
    static func classify(_ error: any Error, isOnline: Bool = true) -> SyncFailure {
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            return offlineCodes.contains(urlError.code) || !isOnline ? .waitForConnection : .failed
        }
        guard let gitError = error as? LocalGitError else {
            return isOnline ? .failed : .waitForConnection
        }
        switch gitError {
        case .pullBlockedByLocalChanges, .mergeBlockedByLocalChanges, .checkoutBlockedByLocalChanges:
            return .saveAgain
        case .pullDiverged:
            return .combineAgain
        case .pushFailed(let detail):
            if mentions(detail, serverMovedPhrases) { return .combineAgain }
            return !isOnline || mentions(detail, offlinePhrases) ? .waitForConnection : .failed
        case .fetchFailed(let detail), .cloneFailed(let detail), .lfsFailed(let detail):
            return !isOnline || mentions(detail, offlinePhrases) ? .waitForConnection : .failed
        case .libgit2(let detail), .commitFailed(let detail):
            if mentions(detail, lockPhrases) { return .clearStaleLock }
            return mentions(detail, offlinePhrases) ? .waitForConnection : .failed
        case .suspiciousChanges, .authenticationFailed, .sshHostKeyTrustRequired, .invalidAuthorIdentity,
             .mergeConflictsDetected, .rebaseConflictsDetected, .conflictSessionInProgress,
             .lfsLargeBlobsNotTracked, .lfsRepairBlocked, .wrongBranch, .notCloned, .invalidRemoteURL,
             .repositoryCorrupted, .pullRemoteBranchMissing:
            return .needsPerson
        default:
            return gitError.requiresUserAction ? .needsPerson : .failed
        }
    }

    /// What a pull or upload that reported "did not finish" means. The
    /// outcome kind wins where it is specific; the error decides the rest.
    static func classify(
        outcome: PullOutcomeKind?,
        error: (any Error)?,
        needsUserAction: Bool,
        isOnline: Bool = true
    ) -> SyncFailure {
        switch outcome {
        case .cancelled: return .cancelled
        case .mergeConflicts, .rebaseConflicts: return .needsPerson
        case .blockedByLocalChanges: return .saveAgain
        case .diverged: return .combineAgain
        default: break
        }
        if let error {
            let failure = classify(error, isOnline: isOnline)
            if failure != .failed { return failure }
        }
        if needsUserAction { return .needsPerson }
        return isOnline ? .failed : .waitForConnection
    }

    static func isServerMoved(_ detail: String) -> Bool { mentions(detail, serverMovedPhrases) }

    private static func mentions(_ detail: String, _ phrases: [String]) -> Bool {
        let lowered = detail.lowercased()
        return phrases.contains { lowered.contains($0) }
    }

    private static let serverMovedPhrases = [
        "not present locally", "fast-forward", "fast forward", "fetch first", "non-fast",
    ]

    private static let lockPhrases = ["index.lock", "failed to lock", "locked file", "is locked"]

    private static let offlinePhrases = [
        "failed to resolve", "could not resolve", "couldn't resolve", "nodename nor servname",
        "network is unreachable", "network is down", "no route to host", "host is down",
        "timed out", "timeout", "failed to connect", "could not connect", "couldn't connect",
        "not connected", "offline", "internet connection", "connection reset", "connection was lost",
        "connection lost", "unexpected disconnection", "socket is not connected",
    ]

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
        .callIsActive, .secureConnectionFailed,
    ]
}
