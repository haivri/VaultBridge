import Foundation

struct PullExecutionResult: Sendable {
    let plan: PullPlan
    let pullResult: LocalPullResult?
}

protocol GitRepositoryProtocol: Sendable {
    var hasGitDirectory: Bool { get }

    func clone(remoteURL: String, pat: String) async throws -> LocalCloneResult
    func setRemoteURL(name: String, url: String) async throws
    func pullPlan(pat: String) async throws -> PullPlan
    func pull(pat: String) async throws -> LocalPullResult
    /// Fetch, classify, and conditionally fast-forward under one repository operation.
    func executePullOnly(pat: String, expectedBranch: String?) async throws -> PullExecutionResult
    /// Apply a fast-forward after `pullPlan` has already fetched origin.
    func pullFastForward(branch: String, pat: String) async throws -> LocalPullResult
    /// Rebase local commits onto origin/<branch> after `pullPlan` has already fetched origin.
    func pullRebase(branch: String, pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult
    func unifiedDiff(path: String?) async throws -> UnifiedDiffResult
    func listBranches() async throws -> BranchInventory
    func createBranch(name: String) async throws
    func switchBranch(name: String) async throws
    func deleteBranch(name: String) async throws
    func mergeBranch(name: String, authorName: String, authorEmail: String) async throws -> MergeResult
    /// A branch merged by hand: a true clash stops for a choice instead of
    /// keeping both versions.
    func mergeBranchAsking(name: String, authorName: String, authorEmail: String) async throws -> MergeResult
    func pushCurrentBranch(pat: String) async throws
    /// Verifies every LFS pointer in the current index and uploads any backing
    /// objects the server is missing. Does not create or push a Git commit.
    func backfillLFSObjects(pat: String) async throws -> GitLFSBackfillResult
    func repairUnpushedLargeBlobs(pat: String) async throws -> GitLFSRepairResult
    func revertCommit(oid: String, message: String, authorName: String, authorEmail: String) async throws -> RevertResult
    func completeMerge(message: String, authorName: String, authorEmail: String) async throws -> MergeFinalizeResult
    func abortMerge() async throws
    func continueRebase(pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult
    func abortRebase() async throws
    func conflictSession() async throws -> ConflictSession
    func conflictDetail(path: String) async throws -> ConflictFileDetail
    func resolveConflict(path: String, strategy: ConflictResolutionStrategy) async throws
    func resolveConflictWithContent(
        path: String,
        content: Data,
        additionalPathsToRemove: [String]
    ) async throws
    func commitLocal(message: String, authorName: String, authorEmail: String) async throws -> String
    func lfsAutoTrackingCandidates(paths: [String]?) async throws -> [GitLFSAutoTrackingCandidate]
    func stage(path: String, oldPath: String?) async throws
    func stage(path: String, oldPath: String?, lfsAutoTrack: Bool) async throws
    func stageAll() async throws
    func stageAll(lfsAutoTrack: Bool) async throws
    /// Stages one captured status snapshot in a single index transaction.
    /// Callers should prefer this over `stageAll` so large vaults do not need
    /// another full working-tree traversal just to create a checkpoint.
    func stageChanges(_ entries: [GitStatusEntry], lfsAutoTrack: Bool) async throws
    /// Rebuilds the index from HEAD and the working tree: stale index entries
    /// disappear, missing files become deletions, new files are added, and the
    /// LFS policy is applied. The expert "Force Save" path.
    func rebuildIndexFromWorkingTree(lfsAutoTrack: Bool) async throws
    func unstage(path: String, oldPath: String?) async throws
    func discardChanges(path: String) async throws
    func discardAllChanges() async throws
    func commitAndPush(
        message: String,
        authorName: String,
        authorEmail: String,
        pat: String
    ) async throws -> LocalPushResult
    func listStashes() async throws -> [GitStashEntry]
    func saveStash(message: String, authorName: String, authorEmail: String, includeUntracked: Bool) async throws -> GitStashEntry
    func applyStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult
    func popStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult
    func dropStash(index: Int) async throws
    func listTags() async throws -> [GitTag]
    func createTag(name: String, targetOID: String?, message: String?, authorName: String, authorEmail: String) async throws -> GitTag
    func deleteTag(name: String) async throws
    func pushTag(name: String, pat: String) async throws
    func fetchRemote(pat: String) async throws
    func commitHistory(limit: Int, skip: Int) async throws -> [GitCommitSummary]
    func commitDetail(oid: String) async throws -> GitCommitDetail
    func recoveryNotes() async throws -> [String]
    func noteHistory(path: String, limit: Int, skip: Int) async throws -> [GitCommitSummary]
    func recoveryPreview(path: String, commit: String) async throws -> NoteRecoveryPreview
    func restoreSelection(preview: NoteRecoveryPreview, selected: Set<Int>) async throws
    func restoreFile(path: String, from commit: String) async throws
    func keptBothRecords() async throws -> [KeptBothRecord]
    func settleKeptBoth(id: UUID, choice: KeptBothChoice) async throws
    func reviewSafetyChanges(approve: Bool, review: SyncSafetyReview) async throws
    func verifySync(pat: String) async throws -> LocalRepoInfo
    /// Like `verifySync`, for a run that has just fetched or pushed: checks
    /// attachments and state without another server connection. A run that
    /// changed nothing since its own inspection passes that inspection in,
    /// and it is returned instead of walking the files again.
    func confirmSync(pat: String, reusing known: LocalRepoInfo?) async throws -> LocalRepoInfo
    func repoInfo() async throws -> LocalRepoInfo
    func createRecoveryReference() async throws -> GitRecoverySnapshot
    func hardReset(referenceName: String) async throws -> String
}

extension GitRepositoryProtocol {
    func recoveryNotes() async throws -> [String] { [] }
    func noteHistory(path: String, limit: Int, skip: Int) async throws -> [GitCommitSummary] { [] }
    func recoveryPreview(path: String, commit: String) async throws -> NoteRecoveryPreview { throw LocalGitError.repositoryCorrupted("Note preview unavailable") }
    func restoreSelection(preview: NoteRecoveryPreview, selected: Set<Int>) async throws { throw LocalGitError.repositoryCorrupted("Selective recovery unavailable") }
    func restoreFile(path: String, from commit: String) async throws { throw LocalGitError.repositoryCorrupted("File recovery is unavailable for this repository.") }
    func mergeBranchAsking(name: String, authorName: String, authorEmail: String) async throws -> MergeResult {
        try await mergeBranch(name: name, authorName: authorName, authorEmail: authorEmail)
    }
    func keptBothRecords() async throws -> [KeptBothRecord] { [] }
    func settleKeptBoth(id: UUID, choice: KeptBothChoice) async throws {}
    func reviewSafetyChanges(approve: Bool, review: SyncSafetyReview) async throws { throw LocalGitError.repositoryCorrupted("Recovery is unavailable for this repository.") }
    func verifySync(pat: String) async throws -> LocalRepoInfo { try await repoInfo() }
    func confirmSync(pat: String, reusing known: LocalRepoInfo?) async throws -> LocalRepoInfo {
        if let known { return known }
        return try await repoInfo()
    }
    func backfillLFSObjects(pat: String) async throws -> GitLFSBackfillResult {
        .empty
    }

    func stageChanges(_ entries: [GitStatusEntry], lfsAutoTrack: Bool) async throws {
        for entry in entries {
            try await stage(path: entry.path, oldPath: entry.oldPath, lfsAutoTrack: lfsAutoTrack)
        }
    }

    func rebuildIndexFromWorkingTree(lfsAutoTrack: Bool) async throws {
        try await stageAll(lfsAutoTrack: lfsAutoTrack)
    }

    func createRecoveryReference() async throws -> GitRecoverySnapshot {
        throw LocalGitError.repositoryCorrupted("Recovery references are unavailable for this repository implementation.")
    }

    func hardReset(referenceName: String) async throws -> String {
        throw LocalGitError.repositoryCorrupted("Protected server replacement is unavailable for this repository implementation.")
    }
}
