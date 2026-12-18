import Foundation
import XCTest
import CryptoKit
import Clibgit2
import libgit2
@testable import Sync_md

final class SyncMDTests: XCTestCase {
    override func setUp() {
        super.setUp()
        _ = git_libgit2_init()
    }

    func testConflictComparisonShowsLongFileChangesWithLineNumbers() {
        let lines = (1...5000).map { "Unchanged line \($0)" }
        var phone = lines, server = lines
        phone[2500] = "Phone journal continuation"
        server[100] = "Server completed checkbox"
        let diff = ConflictComparison(phone: phone.joined(separator: "\n"), server: server.joined(separator: "\n"))
        XCTAssertEqual(diff.phoneOnlyCount, 2)
        XCTAssertEqual(diff.serverOnlyCount, 2)
        XCTAssertLessThan(diff.rows.count, 25)
        XCTAssertTrue(diff.rows.contains { $0.kind == .phone && $0.phoneLine == 2501 && $0.text == "Phone journal continuation" })
        XCTAssertTrue(diff.rows.contains { $0.kind == .server && $0.serverLine == 101 })
    }

    func testConflictComparisonPreservesBlankRepeatedAndFinalLines() {
        for pair in [("a\na\n\nend\n", "a\n\nnew\na\nend"), ("", "new"), ("deleted", ""), ("same", "same")] {
            let diff = ConflictComparison(phone: pair.0, server: pair.1, context: 100)
            if pair.0 == pair.1 { XCTAssertEqual(diff.phoneOnlyCount + diff.serverOnlyCount, 0); continue }
            let phone = diff.rows.filter { $0.kind == .phone || $0.kind == .context }.map(\.text).joined(separator: "\n")
            let server = diff.rows.filter { $0.kind == .server || $0.kind == .context }.map(\.text).joined(separator: "\n")
            XCTAssertEqual(phone, pair.0)
            XCTAssertEqual(server, pair.1)
        }
    }

    func testGuidedMergeRequiresEveryChoiceAndPreservesSharedLines() {
        let phone = "header\nphone journal\ncontext1\ncontext2\ncontext3\nunchecked\nfooter\n"
        let server = "header\nold journal\ncontext1\ncontext2\ncontext3\nchecked\nfooter\n"
        let draft = ConflictMergeDraft(phone: phone, server: server)
        XCTAssertEqual(draft.changes.count, 2)
        XCTAssertNil(draft.result(choices: [:]))
        let ids = draft.changes.map(\.id)
        XCTAssertNil(draft.result(choices: [ids[0]: .phone]))
        XCTAssertEqual(draft.result(choices: [ids[0]: .phone, ids[1]: .server]), "header\nphone journal\ncontext1\ncontext2\ncontext3\nchecked\nfooter\n")
        XCTAssertEqual(ConflictMergeDraft(phone: phone, server: phone).result(choices: [:]), phone)
    }

    func testGuidedMergeCanReproduceEitherOriginalAndKeepBoth() {
        for pair in [("a\na\n\nend\n", "a\n\nnew\na\nend"), ("", "new"), ("deleted", ""), ("🙏 café\n", "🙏 tea\n")] {
            let draft = ConflictMergeDraft(phone: pair.0, server: pair.1)
            XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.id, .phone) })), pair.0)
            XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.id, .server) })), pair.1)
        }
        let draft = ConflictMergeDraft(phone: "header\nphone\nfooter", server: "header\nserver\nfooter")
        XCTAssertEqual(draft.result(choices: [draft.changes[0].id: .both]), "header\nphone\nserver\nfooter")
    }

    // Synthetic daily-note fixture: no personal vault contents belong in tests.
    private var dailyMergeFixture: (base: String, phone: String, server: String, merged: String) {
        let base = "## Tasks\n- [ ] \n\n## Routine\n- [ ] Stretch\n- [ ] Walk\n\n## Journal\nMorning entry."
        let phone = base.replacingOccurrences(of: "- [ ] \n", with: "- [ ] Buy supplies\n- [ ] \n")
        let server = base.replacingOccurrences(of: "- [ ] \n", with: "- [x] Evening ritual\n")
            .replacingOccurrences(of: "- [ ] Stretch", with: "- [x] Stretch")
            .replacingOccurrences(of: "- [ ] Walk", with: "- [x] Walk") + "\n\nEvening entry."
        let merged = server.replacingOccurrences(of: "- [x] Evening ritual", with: "- [ ] Buy supplies\n- [x] Evening ritual")
        return (base, phone, server, merged)
    }

    func testThreeWayDailyNoteKeepsIndependentEditsWithoutDuplicateTasks() {
        let f = dailyMergeFixture
        let draft = ConflictMergeDraft(phone: f.phone, server: f.server, ancestor: f.base)
        XCTAssertTrue(draft.changes.isEmpty)
        XCTAssertEqual(draft.result(choices: [:]), f.merged)
        XCTAssertEqual(ConflictMergeDraft(phone: f.server, server: f.phone, ancestor: f.base).result(choices: [:]), f.merged)
    }

    func testThreeWayOverlappingEditsStillRequireChoice() {
        let draft = ConflictMergeDraft(phone: "heading\nphone edit\nfooter\n", server: "heading\nserver edit\nfooter\n", ancestor: "heading\nold text\nfooter\n")
        XCTAssertEqual(draft.changes.count, 1)
        XCTAssertNil(draft.result(choices: [:]))
        let id = draft.changes[0].id
        XCTAssertEqual(draft.result(choices: [id: .both]), "heading\nphone edit\nserver edit\nfooter\n")
        XCTAssertEqual(draft.result(choices: [id: .server]), "heading\nserver edit\nfooter\n")
        let deletion = ConflictMergeDraft(phone: "heading\nfooter", server: "heading\nnew text\nfooter", ancestor: "heading\nold text\nfooter")
        XCTAssertNil(deletion.result(choices: [:]), "Delete/modify must not silently discard either intent")
    }

    func testThreeWayRespectsDeletionsReopenedTasksAndIdenticalEdits() {
        for pair in [("a\na\n\nend\n", "a\n\nnew\na\nend"), ("", "new"), ("deleted", ""), ("🙏 café\r\n", "🙏 tea\r\n"), ("- [x] Task", "- [ ] Task")] {
            XCTAssertEqual(ConflictMergeDraft(phone: pair.0, server: pair.1, ancestor: pair.0).result(choices: [:]), pair.1)
            XCTAssertEqual(ConflictMergeDraft(phone: pair.1, server: pair.0, ancestor: pair.0).result(choices: [:]), pair.1)
            XCTAssertEqual(ConflictMergeDraft(phone: pair.1, server: pair.1, ancestor: pair.0).result(choices: [:]), pair.1)
        }
    }

    func testThreeWayInsertionBoundariesAndOverlappingRanges() {
        XCTAssertEqual(ConflictMergeDraft(phone: "a\ninsert\nb\nc", server: "a\nB\nc", ancestor: "a\nb\nc").result(choices: [:]), "a\ninsert\nB\nc")
        XCTAssertEqual(ConflictMergeDraft(phone: "a\nb\ninsert\nc", server: "a\nB\nc", ancestor: "a\nb\nc").result(choices: [:]), "a\nB\ninsert\nc")
        let insertions = ConflictMergeDraft(phone: "a\nphone\nb", server: "a\nserver\nb", ancestor: "a\nb")
        XCTAssertEqual(insertions.changes.count, 1)
        XCTAssertNil(insertions.result(choices: [:]))
        let overlap = ConflictMergeDraft(phone: "a\nphone\ne", server: "a\nb\nserver\ne", ancestor: "a\nb\nc\nd\ne")
        XCTAssertEqual(overlap.changes.count, 1)
        XCTAssertEqual(overlap.result(choices: [overlap.changes[0].id: .server]), "a\nb\nserver\ne")
    }

    func testThreeWayMergedNoteRoundTripsThroughDisposableRemote() async throws {
        let fm = FileManager.default
        let seed = try makeTemporaryGitRepository(prefix: "MergeOneFile")
        let remote = fm.temporaryDirectory.appendingPathComponent("MergeOrigin-\(UUID())")
        let phoneURL = fm.temporaryDirectory.appendingPathComponent("MergePhone-\(UUID())")
        let serverURL = fm.temporaryDirectory.appendingPathComponent("MergeServer-\(UUID())")
        let verifyURL = fm.temporaryDirectory.appendingPathComponent("MergeVerify-\(UUID())")
        defer { for url in [seed, remote, phoneURL, serverURL, verifyURL] { try? fm.removeItem(at: url) } }
        let f = dailyMergeFixture
        let initial = LocalGitService(localURL: seed)
        try f.base.write(to: seed.appendingPathComponent("Daily.md"), atomically: true, encoding: .utf8)
        try "Song notes".write(to: seed.appendingPathComponent("Song.md"), atomically: true, encoding: .utf8)
        try await initial.stageAll()
        let base = try await commitLocalFixtureChanges(using: initial, message: "Base")
        try makeBareOrigin(at: remote, copyingObjectsFrom: seed, headSHA: base)
        let phone = LocalGitService(localURL: phoneURL), server = LocalGitService(localURL: serverURL)
        _ = try await phone.clone(remoteURL: remote.path, pat: "")
        _ = try await server.clone(remoteURL: remote.path, pat: "")
        try f.server.write(to: serverURL.appendingPathComponent("Daily.md"), atomically: true, encoding: .utf8)
        try "Dream entry".write(to: serverURL.appendingPathComponent("Dream.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: serverURL.appendingPathComponent("Songs"), withIntermediateDirectories: true)
        try fm.moveItem(at: serverURL.appendingPathComponent("Song.md"), to: serverURL.appendingPathComponent("Songs/Song.md"))
        try await server.stageAll()
        _ = try await commitLocalFixtureChanges(using: server, message: "Server updates")
        try await server.pushCurrentBranch(pat: "")
        try f.phone.write(to: phoneURL.appendingPathComponent("Daily.md"), atomically: true, encoding: .utf8)
        try await phone.stageAll()
        _ = try await commitLocalFixtureChanges(using: phone, message: "Phone updates")
        try await phone.fetchRemote(pat: "")
        // Adjacent edits fit together, so the combine finishes with no review.
        let combined = try await phone.mergeBranch(name: "origin/main", authorName: "Test", authorEmail: "test@example.invalid")
        XCTAssertEqual(combined.kind, .mergeCommitted)
        let session = try await phone.conflictSession()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(try String(contentsOf: phoneURL.appendingPathComponent("Daily.md"), encoding: .utf8), f.merged)
        try await phone.pushCurrentBranch(pat: "")
        let verify = LocalGitService(localURL: verifyURL)
        _ = try await verify.clone(remoteURL: remote.path, pat: "")
        XCTAssertEqual(try String(contentsOf: verifyURL.appendingPathComponent("Daily.md"), encoding: .utf8), f.merged)
        XCTAssertEqual(try String(contentsOf: verifyURL.appendingPathComponent("Dream.md"), encoding: .utf8), "Dream entry")
        XCTAssertEqual(try String(contentsOf: verifyURL.appendingPathComponent("Songs/Song.md"), encoding: .utf8), "Song notes")
        XCTAssertFalse(fm.fileExists(atPath: verifyURL.appendingPathComponent("Song.md").path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: verifyURL.path).filter { $0.hasPrefix("Daily") }, ["Daily.md"])
        let info = try await verify.repoInfo()
        XCTAssertEqual(info.changeCount, 0)
        let commit = try await verify.commitDetail(oid: info.commitSHA)
        XCTAssertEqual(commit.parentOIDs.count, 2)
    }

    func testTaskCheckboxesAreIndependentAndKeepExactFormatting() {
        let phone = "# Tasks\n  - [x] Stretch\r\n  - [ ] Walk\r\n1. [/] Plan\n"
        let server = "# Tasks\n  - [ ] Stretch\r\n  - [X] Walk\r\n1. [-] Plan\n"
        let draft = ConflictMergeDraft(phone: phone, server: server)
        XCTAssertEqual(draft.changes.count, 3)
        let ids = draft.changes.map(\.id)
        XCTAssertEqual(draft.result(choices: [ids[0]: .phone, ids[1]: .server, ids[2]: .phone]),
                       "# Tasks\n  - [x] Stretch\r\n  - [X] Walk\r\n1. [/] Plan\n")
        XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: ids.map { ($0, .phone) })), phone)
        XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: ids.map { ($0, .server) })), server)
    }

    func testAdjacentCheckboxEditsMergeByTaskAndConflictingStatesStayExplicit() {
        let base = "- [ ] Stretch\n- [ ] Walk\n- [ ] Plan"
        let draft = ConflictMergeDraft(phone: "- [x] Stretch\n- [x] Walk\n- [ ] Plan",
                                       server: "- [ ] Stretch\n- [X] Walk\n- [x] Plan", ancestor: base)
        // x and X are preserved exactly; different originals require review.
        XCTAssertEqual(draft.changes.count, 1)
        XCTAssertEqual(draft.changes[0].phone, ["- [x] Walk"])
        XCTAssertEqual(draft.result(choices: [draft.changes[0].id: .phone]), "- [x] Stretch\n- [x] Walk\n- [x] Plan")
        let reopened = ConflictMergeDraft(phone: "- [ ] Walk", server: "- [-] Walk", ancestor: "- [x] Walk")
        XCTAssertNil(reopened.result(choices: [:]))
    }

    func testTaskAlignmentPreservesRepeatedDeletedAndRenamedTasks() {
        for pair in [("- [ ] A\n- [ ] A", "- [x] A"),
                     ("- [ ] A\n- [x] B", "- [x] B\n- [ ] A"),
                     ("- [ ] A", "- [x] Renamed"),
                     ("- [ ] A\nold prose", "- [x] A\nnew prose")] {
            let draft = ConflictMergeDraft(phone: pair.0, server: pair.1)
            XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.id, .phone) })), pair.0)
            XCTAssertEqual(draft.result(choices: Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.id, .server) })), pair.1)
        }
    }

    func testProtectedTaskCompletionAllowsCheckButReviewsLostTextOrReopening() {
        XCTAssertTrue(ProtectedNoteText.missing(expected: "- [ ] A\n  1. [ ] B", current: "- [x] A\n  1. [X] B").isEmpty)
        XCTAssertTrue(ProtectedNoteText.missing(expected: "- [x] A", current: "- [X] A").isEmpty)
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [x] A", current: "- [ ] A"), ["- [x] A"])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [ ] A at 12:00", current: "- [x] A"), ["- [ ] A at 12:00"])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [ ] A\n- [x] A", current: "- [x] A"), ["- [ ] A"])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [ ] A\n- [ ] A", current: "- [x] A"), ["- [ ] A"])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [/] A", current: "- [-] A"), ["- [/] A"])
    }

    func testTapSelectionSupportsEitherBothAndDeselecting() {
        typealias Choice = ConflictMergeDraft.Choice
        var choice = Choice.toggling(.phone, in: nil)
        XCTAssertEqual(choice, .phone)
        choice = Choice.toggling(.server, in: choice)
        XCTAssertEqual(choice, .both)
        choice = Choice.toggling(.phone, in: choice)
        XCTAssertEqual(choice, .server)
        choice = Choice.toggling(.server, in: choice)
        XCTAssertNil(choice)
    }

    func testSyncStagesDoNotClaimCompletionForVerificationOrErrors() {
        XCTAssertEqual(VaultBridgeSyncPhase.fetching.stage?.number, 3)
        XCTAssertEqual(VaultBridgeSyncPhase.pulling.stage?.number, 3)
        XCTAssertEqual(VaultBridgeSyncPhase.pushing.stage?.number, 4)
        XCTAssertEqual(VaultBridgeSyncPhase.verifying.stage?.number, 5)
        for phase in [VaultBridgeSyncPhase.idle, .attention, .failed, .complete] {
            XCTAssertNil(phase.stage)
        }
    }

    func testSmoke() {
        XCTAssertTrue(true)
    }

    func testPrimaryActionIsSyncUnlessAHumanChoiceIsNeeded() {
        // Save, fetch, combine, and upload are one workflow the app runs
        // itself. The only state that needs a person is a conflict.
        XCTAssertEqual(VaultBridgePrimaryAction.choose(conflictCount: 0), .syncNow)
        XCTAssertEqual(VaultBridgePrimaryAction.choose(conflictCount: 1), .resolveConflicts)
        XCTAssertEqual(VaultBridgePrimaryAction.choose(conflictCount: 4), .resolveConflicts)
    }

    func testOutcomeKindsCarryPresentationToneWithoutViewSwitches() {
        XCTAssertEqual(PullOutcomeKind.saved.tone, .success)
        XCTAssertEqual(PullOutcomeKind.merged.tone, .success)
        XCTAssertEqual(PullOutcomeKind.restored.tone, .info)
        XCTAssertEqual(PullOutcomeKind.mergeConflicts.tone, .attention)
        XCTAssertEqual(PullOutcomeKind.failed.tone, .failure)
        XCTAssertEqual(PullOutcomeKind.cancelled.tone, .neutral)
    }

    func testPlainPushFailureMessageExplainsRejectedUpload() {
        let rejected = LocalGitError.pushFailed("cannot push because a reference that you are trying to update on the remote contains commits that are not present locally.")
        XCTAssertTrue(AppState.plainPushFailureMessage(for: rejected).contains("Sync Now combines"))
        let other = LocalGitError.pushFailed("No remote 'origin' configured.")
        XCTAssertEqual(AppState.plainPushFailureMessage(for: other), other.localizedDescription)
    }

    func testCapturedStatusSnapshotStagesOnlyThosePaths() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let entries = [
            GitStatusEntry(path: "notes/new.md", indexStatus: nil, workTreeStatus: .modified),
            GitStatusEntry(path: "notes/renamed.md", indexStatus: nil, workTreeStatus: .renamed, oldPath: "notes/old.md")
        ]

        try await fixture.repository.stageChanges(entries, lfsAutoTrack: true)

        XCTAssertEqual(fixture.repository.stagedPaths, ["notes/new.md", "notes/renamed.md", "notes/old.md"])
        XCTAssertEqual(fixture.repository.lfsAutoTrackStageFlags, [true, true])
    }

    @discardableResult
    private func commitLocalFixtureChanges(
        using service: LocalGitService,
        message: String,
        authorName: String = "SyncMD Tests",
        authorEmail: String = "tests@example.com"
    ) async throws -> String {
        // Fixture setup should never depend on an expected push failure from a
        // repository without an origin remote. Keep local-git tests deterministic
        // by committing only the staged index when the test is not exercising push.
        try await service.commitLocal(
            message: message,
            authorName: authorName,
            authorEmail: authorEmail
        )
    }

    func testFixtureFactoryBuildsDeterministicCleanDirtyDivergedAndConflictedStates() throws {
        for state in GitFixtureState.allCases {
            let fixtureA = try GitFixtureFactory.make(state: state)
            defer { fixtureA.cleanup() }

            let fixtureB = try GitFixtureFactory.make(state: state)
            defer { fixtureB.cleanup() }

            XCTAssertEqual(fixtureA.snapshot(), fixtureB.snapshot(), "Fixture state \(state.rawValue) should be deterministic")
            XCTAssertEqual(fixtureA.repoInfo.changeCount, state.expectedChangeCount)
            XCTAssertEqual(fixtureB.repoInfo.changeCount, state.expectedChangeCount)
        }
    }

    @MainActor
    func testAppStateDetectChangesUsesInjectedGitRepositoryFactory() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        appState.detectChanges(repoID: fixture.repoConfig.id)

        for _ in 0..<20 {
            if appState.changeCounts[fixture.repoConfig.id] == fixture.repoInfo.changeCount {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(appState.changeCounts[fixture.repoConfig.id], fixture.repoInfo.changeCount)
    }

    @MainActor
    func testAppStatePromptsBeforeStagingAutoLFSCandidate() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.lfsAutoTrackingCandidatesResult = [
            GitLFSAutoTrackingCandidate(
                path: "Video.mov",
                sizeBytes: 12_000_000,
                patterns: ["*.mov", "*.MOV"],
                reason: .knownBinaryExtension("mov")
            )
        ]

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.stageFile(repoID: fixture.repoConfig.id, path: "Video.mov")

        XCTAssertNotNil(appState.pendingLFSAutoTrackingConfirmation)
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.lfsAutoTrackingCandidatePathRequests, [["Video.mov"]])

        await appState.confirmPendingLFSAutoTracking(useLFS: true)

        XCTAssertNil(appState.pendingLFSAutoTrackingConfirmation)
        XCTAssertEqual(fixture.repository.stagedPaths, ["Video.mov"])
        XCTAssertEqual(fixture.repository.lfsAutoTrackStageFlags, [true])
    }

    @MainActor
    func testRepairMissingLFSObjectsBackfillsWithoutPushingGitHistory() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.backfillLFSResult = GitLFSBackfillResult(
            referencedCount: 12,
            uploadedCount: 3
        )
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        let repaired = await state.repairMissingLFSObjects(repoID: fixture.repoConfig.id)

        XCTAssertTrue(repaired)
        XCTAssertEqual(fixture.repository.backfillLFSCallCount, 1)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertTrue(state.pullOutcomeByRepo[fixture.repoConfig.id]?.message.contains("3 missing attachment backups") == true)
    }

    func testOAuthCallbackParserValidatesURLStateBeforeToken() throws {
        XCTAssertEqual(
            try OAuthService.parseCallbackURL(URL(string: "syncmd://auth?state=expected&token=secret"), expectedState: "expected"),
            "secret"
        )

        for url in [
            "syncmd://auth?token=secret",
            "syncmd://auth?state=&token=secret",
            "syncmd://auth?state=wrong&token=secret"
        ] {
            XCTAssertThrowsError(try OAuthService.parseCallbackURL(URL(string: url), expectedState: "expected")) { error in
                guard case OAuthError.stateMismatch = error else { return XCTFail("Expected stateMismatch, got \(error)") }
            }
        }
        XCTAssertThrowsError(try OAuthService.parseCallbackURL(URL(string: "syncmd://auth?state=expected"), expectedState: "expected")) { error in
            guard case OAuthError.noToken = error else { return XCTFail("Expected noToken, got \(error)") }
        }
        XCTAssertThrowsError(try OAuthService.parseCallbackURL(URL(string: "syncmd://auth?state=expected&token="), expectedState: "expected")) { error in
            guard case OAuthError.noToken = error else { return XCTFail("Expected noToken, got \(error)") }
        }
        for url in [
            "syncmd://other?state=expected&token=secret",
            "https://auth?state=expected&token=secret",
            "syncmd://auth/path?state=expected&token=secret",
            "syncmd://auth?state=expected&state=expected&token=secret",
            "syncmd://auth?state=expected&token=secret&token=other"
        ] {
            XCTAssertThrowsError(try OAuthService.parseCallbackURL(URL(string: url), expectedState: "expected"))
        }
    }

    func testRepositoryPullRunnerReturnsTypedOutcomesWithoutMutatingBlockedRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanResult = PullPlan(
            action: .blockedByLocalChanges,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "9999999999999999999999999999999999999999",
            hasLocalChanges: true,
            aheadBy: 0,
            behindBy: 1
        )

        let result = await RepositoryPullRunner().run(repository: fixture.repository, credentials: "")
        XCTAssertEqual(result, .blockedByLocalChanges(branch: "main"))
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 1)
        XCTAssertEqual(fixture.repository.pullFastForwardCallCount, 0)
    }

    func testRepositoryPullRunnerReturnsUpdatedAndUpToDate() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let newCommit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        fixture.repository.pullPlanResult = PullPlan(
            action: .fastForward,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: newCommit,
            hasLocalChanges: false,
            aheadBy: 0,
            behindBy: 1
        )
        fixture.repository.pullResult = .success(LocalPullResult(updated: true, newCommitSHA: newCommit))

        let updated = await RepositoryPullRunner().run(repository: fixture.repository, credentials: "")
        XCTAssertEqual(updated, .updated(branch: "main", commitSHA: newCommit))

        fixture.repository.pullPlanResult = PullPlan(
            action: .upToDate,
            branch: "main",
            localCommitSHA: newCommit,
            remoteCommitSHA: newCommit,
            hasLocalChanges: false,
            aheadBy: 0,
            behindBy: 0
        )
        fixture.repository.pullResult = .success(LocalPullResult(updated: false, newCommitSHA: newCommit))
        let current = await RepositoryPullRunner().run(repository: fixture.repository, credentials: "")
        XCTAssertEqual(current, .upToDate(branch: "main", commitSHA: newCommit))
    }

    func testRepositoryPullRunnerTreatsSwiftCancellationAsCancellationNotFailure() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.executePullOnlyResult = .failure(CancellationError())

        let result = await RepositoryPullRunner().run(repository: fixture.repository, credentials: "")

        XCTAssertEqual(result, .cancelled)
    }

    @MainActor
    func testAppStateSkipsPullStateWriteWhenRepositoryRemovedDuringAwait() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let gate = AsyncGate()
        let newCommit = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        fixture.repository.pullPlanResult = PullPlan(action: .fastForward, branch: "main", localCommitSHA: fixture.repoConfig.gitState.commitSHA, remoteCommitSHA: newCommit, hasLocalChanges: false, aheadBy: 0, behindBy: 1)
        fixture.repository.pullResult = .success(LocalPullResult(updated: true, newCommitSHA: newCommit))
        fixture.repository.executePullOnlyGate = gate
        let other = RepoConfig(repoURL: "other/repo", branch: "main", authorName: "Other", authorEmail: "other@example.com", vaultFolderName: "other")
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig, other]

        let pull = Task { await state.pullOnly(repoID: fixture.repoConfig.id, showsProgressDelay: false) }
        try await Task.sleep(for: .milliseconds(20))
        state.repos.removeAll { $0.id == fixture.repoConfig.id }
        await gate.open()
        _ = await pull.value

        XCTAssertEqual(state.repos.map(\.id), [other.id])
        XCTAssertEqual(state.repos.first?.gitState.commitSHA, other.gitState.commitSHA)
    }

    @MainActor
    func testAppStateSkipsConfigurationWriteWhenRepositoryRemovedDuringRemoteUpdate() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let gate = AsyncGate()
        fixture.repository.setRemoteURLGate = gate
        let other = RepoConfig(
            repoURL: "other/repo",
            branch: "main",
            authorName: "Other",
            authorEmail: "other@example.com",
            vaultFolderName: "other"
        )
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig, other]

        let save = Task {
            await state.saveRepoConfiguration(
                id: fixture.repoConfig.id,
                repoURL: "changed/repo",
                branch: "notes",
                authorName: "Changed",
                authorEmail: "changed@example.com",
                authMethod: .none,
                credentials: .none
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        state.repos.removeAll { $0.id == fixture.repoConfig.id }
        await gate.open()

        let saved = await save.value
        XCTAssertFalse(saved)
        XCTAssertEqual(state.repos, [other])
    }

    func testSerializedGitRepositorySerializesIndependentWrappersForSamePath() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("serialization-\(UUID())")
        let probe = SerializationProbeRepository()
        let first = SerializedGitRepository(base: probe, localURL: root)
        let second = SerializedGitRepository(base: probe, localURL: root)

        async let a: Void = first.stageAll()
        async let b: Void = second.stageAll()
        _ = try await (a, b)

        XCTAssertEqual(probe.maximumConcurrentOperations, 1)
        XCTAssertEqual(probe.completedOperations, 2)
    }

    func testRepositoryCoordinatorEscapingChildCannotInheritReleasedLease() async throws {
        let coordinator = RepositoryOperationCoordinator()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lease-\(UUID())")
        let childGate = AsyncGate()
        let secondGate = AsyncGate()
        let events = EventRecorder()
        var child: Task<Void, Error>?

        try await coordinator.withRepository(at: root) {
            child = Task {
                await childGate.wait()
                try await coordinator.withRepository(at: root) {
                    await events.append("child")
                }
            }
        }
        let second = Task {
            try await coordinator.withRepository(at: root) {
                await events.append("second-start")
                await secondGate.wait()
                await events.append("second-end")
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        await childGate.open()
        try await Task.sleep(for: .milliseconds(20))
        let whileSecondHeld = await events.values()
        XCTAssertEqual(whileSecondHeld, ["second-start"])
        await secondGate.open()
        try await second.value
        try await child?.value
        let completed = await events.values()
        XCTAssertEqual(completed, ["second-start", "second-end", "child"])
    }

    func testRepositoryCoordinatorCanceledQueuedWaiterNeverExecutes() async throws {
        let coordinator = RepositoryOperationCoordinator()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cancel-lease-\(UUID())")
        let gate = AsyncGate()
        let events = EventRecorder()
        let holder = Task {
            try await coordinator.withRepository(at: root) {
                await events.append("holder")
                await gate.wait()
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        let canceled = Task {
            try await coordinator.withRepository(at: root) {
                await events.append("canceled-ran")
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        canceled.cancel()
        do {
            try await canceled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        await gate.open()
        try await holder.value
        let recordedEvents = await events.values()
        XCTAssertFalse(recordedEvents.contains("canceled-ran"))
    }

    func testRepoPersistenceStoreMergesIndependentRepositoryChanges() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("repos-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let first = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        let second = RepoConfig(repoURL: "two/repo", branch: "main", authorName: "Two", authorEmail: "two@example.com", vaultFolderName: "two")
        try store.replaceAll([first, second], at: fileURL)

        var updatedFirst = first
        updatedFirst.authorName = "Updated One"
        var updatedSecond = second
        updatedSecond.branch = "notes"
        _ = try store.apply([.update(original: first, modified: updatedFirst)], to: fileURL)
        _ = try store.apply([.update(original: second, modified: updatedSecond)], to: fileURL)

        let persisted = store.load(from: fileURL)
        XCTAssertEqual(persisted.first(where: { $0.id == first.id })?.authorName, "Updated One")
        XCTAssertEqual(persisted.first(where: { $0.id == second.id })?.branch, "notes")
    }

    func testRepoPersistenceStoreMergesSeparateFieldsOnSameRepository() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("same-repo-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        try store.replaceAll([original], at: fileURL)

        var authorChange = original
        authorChange.authorName = "Updated"
        var branchChange = original
        branchChange.branch = "notes"
        var automationChange = original
        automationChange.autoSyncEnabled = false
        automationChange.syncNotificationsEnabled = true
        _ = try store.apply([.update(original: original, modified: authorChange)], to: fileURL)
        _ = try store.apply([.update(original: original, modified: branchChange)], to: fileURL)
        _ = try store.apply([.update(original: original, modified: automationChange)], to: fileURL)

        let persisted = try store.loadStrict(from: fileURL)
        XCTAssertEqual(persisted.first?.authorName, "Updated")
        XCTAssertEqual(persisted.first?.branch, "notes")
        XCTAssertEqual(persisted.first?.autoSyncEnabled, false)
        XCTAssertEqual(persisted.first?.syncNotificationsEnabled, true)
    }

    func testSyncProofSurvivesConcurrentSettingsUpdatesAndReload() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("sync-proof-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "https://example.invalid/notes.git", branch: "main", authorName: "Test", authorEmail: "test@example.invalid", vaultFolderName: "notes")
        try store.replaceAll([original], at: fileURL)
        var saved = original
        saved.gitState.commitSHA = String(repeating: "a", count: 40)
        saved.gitState.remoteCommitSHA = saved.gitState.commitSHA
        saved.gitState.verifiedCommitSHA = saved.gitState.commitSHA
        saved.gitState.localCheckpointDate = Date(timeIntervalSince1970: 100)
        saved.gitState.lastRemoteCheckDate = Date(timeIntervalSince1970: 200)
        saved.gitState.lastVerifiedDate = Date(timeIntervalSince1970: 201)
        _ = try store.apply([.update(original: original, modified: saved)], to: fileURL)
        var settings = original
        settings.autoSyncEnabled = !original.autoSyncEnabled
        _ = try store.apply([.update(original: original, modified: settings)], to: fileURL)
        let reloaded = try XCTUnwrap(store.loadStrict(from: fileURL).first)
        XCTAssertEqual(reloaded.gitState, saved.gitState)
        XCTAssertEqual(reloaded.autoSyncEnabled, settings.autoSyncEnabled)
        var offlineSave = reloaded
        offlineSave.gitState.commitSHA = String(repeating: "b", count: 40)
        offlineSave.gitState.localCheckpointDate = Date(timeIntervalSince1970: 300)
        _ = try store.apply([.update(original: reloaded, modified: offlineSave)], to: fileURL)
        let later = try XCTUnwrap(store.loadStrict(from: fileURL).first)
        XCTAssertEqual(later.gitState, offlineSave.gitState)
        XCTAssertEqual(later.gitState.lastVerifiedDate, saved.gitState.lastVerifiedDate)
        XCTAssertNotEqual(later.gitState.commitSHA, later.gitState.verifiedCommitSHA)
    }

    func testRepoPersistenceStoreMergesSeparateGitStateFields() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("git-state-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        try store.replaceAll([original], at: fileURL)
        var commitChange = original
        commitChange.gitState.commitSHA = "abc"
        var branchChange = original
        branchChange.gitState.branch = "notes"
        _ = try store.apply([.update(original: original, modified: commitChange)], to: fileURL)
        _ = try store.apply([.update(original: original, modified: branchChange)], to: fileURL)
        let persisted = try XCTUnwrap(store.loadStrict(from: fileURL).first)
        XCTAssertEqual(persisted.gitState.commitSHA, "abc")
        XCTAssertEqual(persisted.gitState.branch, "notes")
    }

    func testRepoPersistenceStoreRejectsStaleUpdateAfterDelete() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("deleted-repo-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        try store.replaceAll([original], at: fileURL)
        _ = try store.apply([.remove(original: original)], to: fileURL)
        var stale = original
        stale.authorName = "Restored"
        XCTAssertThrowsError(try store.apply([.update(original: original, modified: stale)], to: fileURL)) { error in
            guard case RepoPersistenceStore.StoreError.staleUpdateAfterDeletion(original.id) = error else {
                return XCTFail("Expected stale update error, got \(error)")
            }
        }
    }

    func testRepoPersistenceStorePreservesMalformedExistingFile() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("malformed-repos-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let malformed = Data("{not-json".utf8)
        try malformed.write(to: fileURL)
        let store = RepoPersistenceStore()
        let repo = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")

        XCTAssertThrowsError(try store.apply([.add(repo)], to: fileURL))
        XCTAssertEqual(try Data(contentsOf: fileURL), malformed)
    }

    @MainActor
    func testIndependentAppStatesMergeRepositoryChangesWithoutDeletingConcurrentRecords() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("app-state-repos-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let firstRepo = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        let secondRepo = RepoConfig(repoURL: "two/repo", branch: "main", authorName: "Two", authorEmail: "two@example.com", vaultFolderName: "two")
        let store = RepoPersistenceStore()
        try store.replaceAll([firstRepo], at: fileURL)

        let firstState = AppState(repoPersistenceStore: store, reposFileURL: fileURL, loadPersistedState: true)
        let secondState = AppState(repoPersistenceStore: store, reposFileURL: fileURL, loadPersistedState: true)
        firstState.addRepo(secondRepo)
        secondState.updateRepo(id: firstRepo.id) { $0.authorName = "Updated One" }

        let persisted = store.load(from: fileURL)
        XCTAssertEqual(persisted.count, 2)
        XCTAssertEqual(persisted.first(where: { $0.id == firstRepo.id })?.authorName, "Updated One")
        XCTAssertEqual(persisted.first(where: { $0.id == secondRepo.id })?.vaultFolderName, "two")
    }

    func testKeychainCredentialsUseAfterFirstUnlockDeviceOnlyAccessibility() throws {
        XCTAssertEqual(KeychainService.credentialAccessibility as String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        let first = "test-keychain-\(UUID().uuidString)"
        let second = "test-keychain-\(UUID().uuidString)"
        defer { KeychainService.delete(key: first); KeychainService.delete(key: second) }

        func addLockedKey(_ key: String) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: KeychainService.service,
                kSecAttrAccount as String: key,
                kSecValueData as String: Data("secret".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)
        }
        addLockedKey(first)
        let defaults = UserDefaults(suiteName: "keychain-test-\(UUID().uuidString)")!
        defaults.set(true, forKey: KeychainService.accessibilityMigrationDefaultsKey)
        KeychainService.migrateKnownGitCredentialsIfNeeded(keys: [first], defaults: defaults)
        KeychainService.migrateKnownGitCredentialsIfNeeded(keys: [first], defaults: defaults)
        XCTAssertEqual(KeychainService.attributes(key: first)?[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)

        addLockedKey(second)
        KeychainService.migrateKnownGitCredentialsIfNeeded(keys: [second], defaults: defaults)
        XCTAssertEqual(KeychainService.attributes(key: second)?[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    func testPremiumStoreKitConfigurationMatchesRuntimeProducts() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sync.md/GitSyncAssist.storekit")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: sourceURL)) as? [String: Any])
        let groups = try XCTUnwrap(root["subscriptionGroups"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group["id"] as? String, PremiumProductIdentifiers.default.subscriptionGroup)
        let subscriptions = try XCTUnwrap(group["subscriptions"] as? [[String: Any]])
        let products = Dictionary(uniqueKeysWithValues: try subscriptions.map { subscription -> (String, String) in
            let id = try XCTUnwrap(subscription["productID"] as? String)
            let period = try XCTUnwrap(subscription["recurringSubscriptionPeriod"] as? String)
            XCTAssertEqual(subscription["subscriptionGroupID"] as? String, PremiumProductIdentifiers.default.subscriptionGroup)
            XCTAssertEqual(subscription["type"] as? String, "RecurringSubscription")
            return (id, period)
        })
        XCTAssertEqual(Set(products.keys), Set(PremiumProductIdentifiers.default.all))
        XCTAssertEqual(products[PremiumProductIdentifiers.default.monthly], "P1M")
        XCTAssertEqual(products[PremiumProductIdentifiers.default.annual], "P1Y")
    }

    func testVaultBridgePrivacyManifestDeclaresNoCollectionOrTracking() throws {
        let manifestURL = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: manifestURL),
            options: [],
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual(manifest["NSPrivacyTrackingDomains"] as? [String], [])

        let collected = try XCTUnwrap(manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        XCTAssertTrue(collected.isEmpty)

        let accessed = try XCTUnwrap(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let reasons = Dictionary(uniqueKeysWithValues: try accessed.map { entry -> (String, Set<String>) in
            let type = try XCTUnwrap(entry["NSPrivacyAccessedAPIType"] as? String)
            return (type, Set(try XCTUnwrap(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])))
        })
        XCTAssertEqual(reasons, [
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1", "3B52.1"]
        ])
    }

    func testPrivacyRequestDraftUsesPrivateAddressAndOpaqueInstallationIDs() throws {
        let suiteName = "privacy-request-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let onboardingID = "11111111-1111-4111-8111-111111111111"
        let assistID = "22222222-2222-4222-8222-222222222222"
        defaults.set(onboardingID, forKey: "onboarding.analytics.install_id.v1")
        defaults.set(assistID, forKey: PremiumInstallationIdentity.defaultsKey)

        var identityKeychain: [String: String] = [:]
        let url = try XCTUnwrap(FeedbackHelper.privacyRequestMailtoURL(
            defaults: defaults,
            bundle: .main,
            identityKeychainLoad: { identityKeychain[$0] },
            identityKeychainSave: { identityKeychain[$0] = $1 }
        ))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "mailto")
        XCTAssertEqual(components.path, FeedbackHelper.supportEmail)
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "subject" })?.value,
                       "GitSync.md Privacy & Data Request")
        let body = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "body" })?.value)
        XCTAssertTrue(body.contains(onboardingID))
        XCTAssertTrue(body.contains(assistID))
        XCTAssertTrue(body.localizedCaseInsensitiveContains("keep these opaque installation identifiers private"))
        XCTAssertFalse(body.contains("test-bearer"))
        XCTAssertFalse(body.contains("test-delete"))
    }

    func testPremiumInstallationIdentitySurvivesUserDefaultsLossAndUsesKeychainAuthority() throws {
        let firstSuite = "premium-identity-first-\(UUID().uuidString)"
        let secondSuite = "premium-identity-second-\(UUID().uuidString)"
        let firstDefaults = try XCTUnwrap(UserDefaults(suiteName: firstSuite))
        let secondDefaults = try XCTUnwrap(UserDefaults(suiteName: secondSuite))
        defer {
            firstDefaults.removePersistentDomain(forName: firstSuite)
            secondDefaults.removePersistentDomain(forName: secondSuite)
        }
        var keychain: [String: String] = [:]
        let load: (String) -> String? = { keychain[$0] }
        let save: (String, String) -> Void = { keychain[$0] = $1 }
        let expected = UUID()
        firstDefaults.set(expected.uuidString, forKey: PremiumInstallationIdentity.defaultsKey)

        let first = PremiumInstallationIdentity.current(
            defaults: firstDefaults, bundle: .main, keychainLoad: load, keychainSave: save
        )
        XCTAssertEqual(first.installationID, expected)
        XCTAssertEqual(keychain[PremiumInstallationIdentity.keychainKey], expected.uuidString)

        // Simulate reinstall: UserDefaults is absent while the Keychain item
        // remains. The same installation ID must be restored and re-persisted.
        let reinstalled = PremiumInstallationIdentity.current(
            defaults: secondDefaults, bundle: .main, keychainLoad: load, keychainSave: save
        )
        XCTAssertEqual(reinstalled.installationID, expected)
        XCTAssertEqual(secondDefaults.string(forKey: PremiumInstallationIdentity.defaultsKey), expected.uuidString)

        // A stale/defaults-only UUID cannot strand credentials namespaced by
        // the reinstall-durable Keychain identity.
        secondDefaults.set(UUID().uuidString, forKey: PremiumInstallationIdentity.defaultsKey)
        XCTAssertEqual(PremiumInstallationIdentity.current(
            defaults: secondDefaults, bundle: .main, keychainLoad: load, keychainSave: save
        ).installationID, expected)
    }

    func testVaultBridgeNativeDisablesPremiumRelayAndPushCapabilities() throws {
        let info = Bundle.main.infoDictionary ?? [:]
        // Background refresh is allowed; push notifications stay off.
        let modes = info["UIBackgroundModes"] as? [String] ?? []
        XCTAssertEqual(modes, ["fetch"])
        XCTAssertFalse(modes.contains("remote-notification"))
        let permitted = info["BGTaskSchedulerPermittedIdentifiers"] as? [String] ?? []
        XCTAssertTrue(permitted.contains(VaultBridgeBackgroundRefresh.identifier))
        XCTAssertNil(info["PREMIUM_RELAY_BASE_URL"])
        XCTAssertNil(PremiumAPIConfiguration(bundle: .main).baseURL)

        let projectURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sync.md.xcodeproj/project.pbxproj")
        let project = try String(contentsOf: projectURL, encoding: .utf8)
        XCTAssertFalse(project.contains("APS_ENVIRONMENT = development;"))
        XCTAssertFalse(project.contains("APS_ENVIRONMENT = production;"))
        XCTAssertEqual(project.components(separatedBy: "CODE_SIGN_ENTITLEMENTS = Sync.md/Sync_md.entitlements;").count - 1, 2)

        let entitlementsURL = projectURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sync.md/Sync_md.entitlements")
        let entitlements = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: entitlementsURL),
            options: [],
            format: nil
        ) as? [String: Any])
        XCTAssertTrue(entitlements.isEmpty)
    }

    func testPremiumSilentPushParserAcceptsOnlyOpaqueBackgroundPayload() throws {
        let payload: [AnyHashable: Any] = [
            "aps": ["content-available": 1],
            "channel": "channel_12345678",
            "hint": "event-12345678"
        ]
        let parsed = try PremiumSilentPush.parse(payload)
        XCTAssertEqual(parsed.channel, "channel_12345678")
        XCTAssertEqual(parsed.hintID, "event-12345678")
        for invalid: [AnyHashable: Any] in [
            ["aps": ["content-available": 1, "alert": "secret"], "channel": "channel_12345678", "hint": "event-12345678"],
            ["aps": ["content-available": 1], "channel": "../private/path", "hint": "event-12345678"],
            ["aps": ["content-available": 1], "channel": "channel_12345678", "hint": String(repeating: "a", count: 129)],
            ["aps": ["content-available": 0], "channel": "channel_12345678", "hint": "event-12345678"],
            ["aps": ["content-available": 1], "channel": "channel_12345678", "hint": "event-12345678", "repo": "private"]
        ] {
            XCTAssertThrowsError(try PremiumSilentPush.parse(invalid))
        }
    }

    func testPremiumAPIRequestContainsOnlyAllowedMetadataAndFailsClosed() async throws {
        let transport = RecordingPremiumTransport()
        let installation = PremiumInstallation(installationID: UUID(), bundleID: "bontecou.Sync-md", appVersion: "3.0")
        let request = PremiumDeviceRegistrationRequest(
            installation: installation,
            token: "0011aaff",
            environment: .sandbox,
            channels: ["opaque_channel"],
            registrationGeneration: 7
        )
        let credential = PremiumInstallationCredential(
            installationID: installation.installationID,
            token: "installation-bearer",
            deletionToken: "installation-delete",
            expiresAt: .distantFuture
        )
        let disabled = PremiumAPIClient(configuration: PremiumAPIConfiguration(baseURL: nil), transport: transport)
        await XCTAssertThrowsErrorAsync(try await disabled.registerDevice(request, credential: credential))
        let emptyRequests = await transport.requests()
        XCTAssertEqual(emptyRequests.count, 0)

        let enabled = PremiumAPIClient(configuration: PremiumAPIConfiguration(baseURL: URL(string: "https://relay.example")!), transport: transport)
        try await enabled.registerDevice(request, credential: credential)
        let requests = await transport.requests()
        let recorded = try XCTUnwrap(requests.first)
        XCTAssertEqual(recorded.value(forHTTPHeaderField: "Authorization"), "Bearer installation-bearer")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(recorded.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["installation", "token", "environment", "channels", "registrationGeneration"])
        XCTAssertEqual(json["registrationGeneration"] as? Int, 7)
        let string = String(data: recorded.httpBody!, encoding: .utf8)!
        XCTAssertFalse(string.contains("repoURL"))
        XCTAssertFalse(string.contains("credentials"))
        XCTAssertFalse(string.contains("path"))

        try await enabled.deleteInstallation(credential: credential)
        let deletionRequests = await transport.requests()
        let deletionRequest = try XCTUnwrap(deletionRequests.last)
        XCTAssertNil(deletionRequest.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(deletionRequest.value(forHTTPHeaderField: "X-Installation-Deletion-Token"), "installation-delete")
    }

    func testAPNsTokenHexAndEnvironment() {
        XCTAssertEqual(APNsDeviceToken.hex(Data([0, 1, 15, 16, 255])), "00010f10ff")
        #if DEBUG
        XCTAssertEqual(APNsDeviceToken.buildEnvironment, .sandbox)
        #else
        XCTAssertEqual(APNsDeviceToken.buildEnvironment, .production)
        #endif
    }

    func testConflictFilePreferenceDefaultsToOneFileForNewLegacyAndUnknownRecords() throws {
        let repo = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        XCTAssertEqual(repo.conflictFilePreference, .mergeIntoOriginal)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(repo)) as? [String: Any])
        for value: String? in [nil, "futurePreference"] {
            json["conflictFilePreference"] = value
            let decoded = try JSONDecoder().decode(RepoConfig.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(decoded.conflictFilePreference, .mergeIntoOriginal)
        }
    }

    func testConflictFilePreferenceSurvivesPersistenceAndConcurrentSyncUpdate() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("merge-preference-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        try store.apply([.add(original)], to: file)
        var settings = original
        settings.conflictFilePreference = .keepSeparateFiles
        try store.apply([.update(original: original, modified: settings)], to: file)
        var sync = original
        sync.gitState.commitSHA = "new-commit"
        try store.apply([.update(original: original, modified: sync)], to: file)
        let loaded = try XCTUnwrap(store.loadStrict(from: file).first)
        XCTAssertEqual(loaded.conflictFilePreference, .keepSeparateFiles)
        XCTAssertEqual(loaded.gitState.commitSHA, "new-commit")
        var restored = loaded
        restored.conflictFilePreference = .mergeIntoOriginal
        try store.apply([.update(original: loaded, modified: restored)], to: file)
        XCTAssertEqual(try store.loadStrict(from: file).first?.conflictFilePreference, .mergeIntoOriginal)
    }

    func testRepoConfigLegacyDecodeDefaultsAssistDisabled() throws {
        let repo = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(repo)) as? [String: Any])
        json.removeValue(forKey: "assist")
        let decoded = try JSONDecoder().decode(RepoConfig.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.assist, .disabled)
        XCTAssertFalse(decoded.assist.enabled)
    }

    func testRepoConfigLegacyDecodeEnablesVaultBridgeForegroundSync() throws {
        let repo = RepoConfig(
            repoURL: "https://git.example.com/owner/vault.git",
            branch: "main",
            authorName: "Vault Owner",
            authorEmail: "owner@example.com",
            vaultFolderName: "vault"
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(repo)) as? [String: Any])
        json.removeValue(forKey: "autoSyncEnabled")
        let decoded = try JSONDecoder().decode(
            RepoConfig.self,
            from: JSONSerialization.data(withJSONObject: json)
        )
        XCTAssertTrue(decoded.autoSyncEnabled)
    }

    func testRepoConfigRoundTripPreservesManualOnlyPolicy() throws {
        let repo = RepoConfig(
            repoURL: "https://git.example.com/owner/vault.git",
            branch: "main",
            authorName: "Vault Owner",
            authorEmail: "owner@example.com",
            vaultFolderName: "vault",
            autoSyncEnabled: false
        )
        let decoded = try JSONDecoder().decode(RepoConfig.self, from: JSONEncoder().encode(repo))
        XCTAssertFalse(decoded.autoSyncEnabled)
    }

    func testRepoConfigLegacyDecodeKeepsSyncNotificationsOptIn() throws {
        let repo = RepoConfig(
            repoURL: "https://git.example.com/owner/vault.git",
            branch: "main",
            authorName: "Vault Owner",
            authorEmail: "owner@example.com",
            vaultFolderName: "vault",
            syncNotificationsEnabled: true
        )
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(repo)) as? [String: Any])
        json.removeValue(forKey: "syncNotificationsEnabled")
        let decoded = try JSONDecoder().decode(
            RepoConfig.self,
            from: JSONSerialization.data(withJSONObject: json)
        )
        XCTAssertFalse(decoded.syncNotificationsEnabled)
    }

    @MainActor
    func testVaultBridgeLocalCommitStagesEveryChangeWithoutPushing() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-repos-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        let committed = try await state.commitAllLocallyForVaultBridge(
            repoID: fixture.repoConfig.id,
            message: "Local checkpoint"
        )

        XCTAssertTrue(committed)
        XCTAssertEqual(fixture.repository.stagedPaths, ["Fixture-1.md", "Fixture-2.md"])
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 1)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertTrue(state.saveRepos())
    }

    @MainActor
    func testSafeServerMergeSavesPhoneFirstAndNeverPushes() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-safe-merge-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        fixture.repository.mergeResult = MergeResult(
            kind: .mergeCommitted,
            sourceBranch: "origin/main",
            newCommitSHA: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        await state.mergeWithRemote(repoID: fixture.repoConfig.id)

        XCTAssertEqual(fixture.repository.commitLocalCallCount, 1)
        XCTAssertEqual(fixture.repository.mergeBranchCallCount, 1)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertTrue(state.pullOutcomeByRepo[fixture.repoConfig.id]?.message.contains("Nothing was uploaded") == true)
        // The server is contacted before any phone file is touched.
        XCTAssertEqual(fixture.repository.operationLog.first, "pullPlan")
    }

    @MainActor
    func testSafeServerMergeRefusesOfflineBeforeTouchingPhoneFiles() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanError = LocalGitError.fetchFailed("network down")
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        await state.mergeWithRemote(repoID: fixture.repoConfig.id)

        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertTrue(fixture.repository.savedStashes.isEmpty, "Offline must never strand edits in a stash")
        XCTAssertEqual(fixture.repository.mergeBranchCallCount, 0)
        XCTAssertTrue(state.showError)
        XCTAssertNil(state.shelteredEditsByRepo[fixture.repoConfig.id])
    }

    @MainActor
    func testSafeServerMergeRecordsShelterWhenMergeStopsForConflicts() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        // The checkpoint commits nothing and files stay dirty, so the merge
        // must shelter them; the merge then stops for conflicts.
        fixture.repository.commitLocalError = LocalGitError.noChanges
        fixture.repository.mergeBranchError = LocalGitError.mergeConflictsDetected
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        // The stash empties the working tree.
        fixture.repository.onSaveStash = { repository in
            repository.repoInfoResult = LocalRepoInfo(
                branch: "main",
                commitSHA: repository.repoInfoResult.commitSHA,
                changeCount: 0,
                statusEntries: []
            )
        }
        await state.mergeWithRemote(repoID: fixture.repoConfig.id)

        XCTAssertEqual(fixture.repository.savedStashes.count, 1)
        XCTAssertTrue(fixture.repository.appliedStashIndices.isEmpty, "A conflicted merge must not re-apply the shelf on top of conflict markers")
        let sheltered = try XCTUnwrap(state.shelteredEditsByRepo[fixture.repoConfig.id])
        XCTAssertEqual(sheltered.stashMessage, fixture.repository.savedStashes[0].message)
        XCTAssertEqual(state.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .mergeConflicts)
        state.shelteredEditsByRepo.removeAll()
    }

    @MainActor
    func testCompletingMergePutsShelteredEditsBack() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.stashEntriesResult = [GitStashEntry(index: 0, oid: "abc", message: "VaultBridge temporary shelf X")]
        fixture.repository.mergeFinalizeResult = MergeFinalizeResult(newCommitSHA: "cccccccccccccccccccccccccccccccccccccccc")
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        state.shelteredEditsByRepo[fixture.repoConfig.id] = VaultBridgeShelteredEdits(stashMessage: "VaultBridge temporary shelf X", reason: "test")

        await state.completeMerge(repoID: fixture.repoConfig.id)

        XCTAssertEqual(fixture.repository.completeMergeCallCount, 1)
        XCTAssertEqual(fixture.repository.appliedStashIndices, [0])
        XCTAssertNil(state.shelteredEditsByRepo[fixture.repoConfig.id])
        XCTAssertEqual(state.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .restored)
    }

    @MainActor
    func testUploadChecksServerFirstAndReclassifiesInsteadOfLooping() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 2
        )
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        state.syncStateByRepo[fixture.repoConfig.id] = .ahead

        let uploaded = await state.pushCurrentBranch(repoID: fixture.repoConfig.id)

        XCTAssertFalse(uploaded)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0, "Never push blind onto a server that moved")
        XCTAssertEqual(state.syncStateByRepo[fixture.repoConfig.id], .diverged)
        XCTAssertEqual(state.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .diverged)
        XCTAssertFalse(state.showError, "A moved server is a normal state, not an error")
        XCTAssertEqual(state.repos.first?.gitState.remoteCommitSHA, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    }

    @MainActor
    func testCoordinatorCombinesDivergedHistoriesWithMergeThenUploads() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 1
        )
        fixture.repository.mergeResult = MergeResult(
            kind: .mergeCommitted,
            sourceBranch: "origin/main",
            newCommitSHA: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        fixture.repository.onMergeBranch = { repository in
            // A real repository reports the merge commit as HEAD afterwards.
            repository.repoInfoResult = LocalRepoInfo(
                branch: "main",
                commitSHA: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                changeCount: 0,
                syncState: .ahead
            )
        }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete)
        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).message, "All saved — you’re all set. This iPhone and the server match.")
        XCTAssertEqual(fixture.repository.mergeBranchCallCount, 1)
        XCTAssertEqual(fixture.repository.pullRebaseCallCount, 0, "The automatic workflow never rewrites phone commits")
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 1)
        XCTAssertEqual(state.repos.first?.gitState.commitSHA, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testCoordinatorStopsWithChoiceMessageWhenMergeConflicts() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 1
        )
        fixture.repository.mergeBranchError = LocalGitError.mergeConflictsDetected
        fixture.repository.onMergeBranch = { repository in
            repository.conflictSessionResult = ConflictSession(kind: .merge, unmergedPaths: ["Inbox.md", "Daily.md"])
        }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        let status = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertEqual(status.phase, .attention)
        XCTAssertEqual(status.message, "2 files need your choice. Nothing is lost.")
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testCoordinatorFinishesResolvedMergeInsteadOfAskingUserToCompleteIt() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.conflictSessionResult = ConflictSession(kind: .merge, unmergedPaths: [])
        fixture.repository.mergeFinalizeResult = MergeFinalizeResult(newCommitSHA: "cccccccccccccccccccccccccccccccccccccccc")
        fixture.repository.onCompleteMerge = { repository in
            repository.conflictSessionResult = .none
            repository.pullPlanResult = PullPlan(
                action: .upToDate, branch: "main",
                localCommitSHA: "cccccccccccccccccccccccccccccccccccccccc",
                remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                hasLocalChanges: false, aheadBy: 2, behindBy: 0
            )
        }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(fixture.repository.completeMergeCallCount, 1)
        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 1)
    }

    @MainActor
    func testCheckpointEscalatesToWholeTreeStagingWhenPerPathStagingChangesNothing() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        // Per-path staging leaves the index equal to HEAD (an index entry the
        // path API cannot address); libgit2's add-all/update-all pass succeeds.
        fixture.repository.commitLocalErrorQueue = [LocalGitError.noChanges, nil]
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(fixture.repository.rebuildIndexCallCount, 1)
        XCTAssertEqual(fixture.repository.lfsAutoTrackStageFlags.last, true, "The escalation must keep the LFS policy")
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 2)
        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 1)
    }

    @MainActor
    func testForceSaveRebuildsIndexAndCommitsWithoutUploading() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        let ok = await state.forceSaveOnPhone(repoID: fixture.repoConfig.id)

        XCTAssertTrue(ok)
        XCTAssertEqual(fixture.repository.rebuildIndexCallCount, 1)
        XCTAssertEqual(fixture.repository.lfsAutoTrackStageFlags.last, true)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 1)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertEqual(state.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .saved)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testForceSaveRefusesDuringConflictSession() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.conflictSessionResult = ConflictSession(kind: .merge, unmergedPaths: ["Inbox.md"])
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        let ok = await state.forceSaveOnPhone(repoID: fixture.repoConfig.id)

        XCTAssertFalse(ok)
        XCTAssertEqual(fixture.repository.rebuildIndexCallCount, 0)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertTrue(state.showError)
    }

    @MainActor
    func testCoordinatorReportsUncommittableFilesInsteadOfClaimingTheyAreChanging() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.commitLocalError = LocalGitError.noChanges
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        let status = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertEqual(status.phase, .attention)
        XCTAssertTrue(status.message.contains("could not be saved"), status.message)
        XCTAssertEqual(fixture.repository.rebuildIndexCallCount, 1, "One index rebuild, then stop")
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 2, "Re-staging the same uncommittable snapshot a third time is pointless")
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 0)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testRestoreProtectedBackupProtectsCurrentWorkFirst() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        state.recoveryByRepo[fixture.repoConfig.id] = GitRecoverySnapshot(
            referenceName: "refs/vaultbridge/recovery/old",
            commitSHA: "dddddddddddddddddddddddddddddddddddddddd",
            stashMessage: "VaultBridge protected recovery OLD"
        )
        fixture.repository.stashEntriesResult = [GitStashEntry(index: 0, oid: "old", message: "VaultBridge protected recovery OLD")]

        await state.restoreProtectedRecovery(repoID: fixture.repoConfig.id)

        let log = fixture.repository.operationLog
        let stashIndex = try XCTUnwrap(log.firstIndex(of: "saveStash"))
        let snapshotIndex = try XCTUnwrap(log.firstIndex(of: "createRecoveryReference"))
        let resetIndex = try XCTUnwrap(log.firstIndex(of: "hardReset"))
        XCTAssertLessThan(stashIndex, resetIndex, "Dirty files must be stashed before the reset")
        XCTAssertLessThan(snapshotIndex, resetIndex, "The current commit must be referenced before the reset")
        XCTAssertEqual(fixture.repository.hardResetReferences, ["refs/vaultbridge/recovery/old"])
        // Restore is reversible: the state just left is now the protected backup.
        let newRecovery = try XCTUnwrap(state.recoveryByRepo[fixture.repoConfig.id])
        XCTAssertNotEqual(newRecovery.referenceName, "refs/vaultbridge/recovery/old")
        XCTAssertNotNil(newRecovery.stashMessage)
        XCTAssertEqual(state.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .restored)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testEmergencyReplaceChecksServerFirstAndUsesCheckedOutBranch() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        // Configured branch is main, but "notes" is what is checked out.
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "notes",
            commitSHA: fixture.repoInfo.commitSHA,
            changeCount: fixture.repoInfo.changeCount,
            statusEntries: fixture.repoInfo.statusEntries
        )
        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged, branch: "notes",
            localCommitSHA: fixture.repoInfo.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: true, aheadBy: 1, behindBy: 1
        )
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        await state.replacePhoneCopyWithServer(repoID: fixture.repoConfig.id)

        let log = fixture.repository.operationLog
        XCTAssertEqual(log.first, "pullPlan", "Reach the server before touching any phone file")
        XCTAssertEqual(fixture.repository.hardResetReferences, ["refs/remotes/origin/notes"])
        XCTAssertEqual(fixture.repository.savedStashes.count, 1)
        XCTAssertNotNil(state.recoveryByRepo[fixture.repoConfig.id])
        XCTAssertFalse(state.showError)
        state.recoveryByRepo.removeAll()
    }

    @MainActor
    func testEmergencyReplaceOfflineLeavesPhoneUntouched() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanError = LocalGitError.fetchFailed("network down")
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        await state.replacePhoneCopyWithServer(repoID: fixture.repoConfig.id)

        XCTAssertTrue(fixture.repository.savedStashes.isEmpty)
        XCTAssertTrue(fixture.repository.hardResetReferences.isEmpty)
        XCTAssertNil(state.recoveryByRepo[fixture.repoConfig.id])
        XCTAssertTrue(state.showError)
    }

    @MainActor
    func testVaultBridgeLocalCommitRefusesDuringActiveConflictSession() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.conflictSessionResult = ConflictSession(
            kind: .rebase,
            unmergedPaths: ["Inbox.md"]
        )
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-conflict-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        do {
            _ = try await state.commitAllLocallyForVaultBridge(
                repoID: fixture.repoConfig.id,
                message: "Should never land"
            )
            XCTFail("Expected conflictSessionInProgress(.rebase) to be thrown")
        } catch LocalGitError.conflictSessionInProgress(.rebase) {
            // Expected: automation must stop while a conflict session is active.
        } catch {
            XCTFail("Expected conflictSessionInProgress(.rebase), got \(error)")
        }
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
    }

    @MainActor
    func testSaveRepoConfigurationPreservesExistingGitHubAccountBinding() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-binding-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        var repo = fixture.repoConfig
        repo.repoURL = "https://github.com/owner-b/vault.git"
        repo.authMethod = .gitHubPAT
        repo.gitHubAccountLogin = "account-b"
        state.repos = [repo]
        state.activeGitHubAccountLogin = "account-a"

        // Editing unrelated settings must not re-point the repo at the active account.
        let saved = await state.saveRepoConfiguration(
            id: repo.id,
            repoURL: repo.repoURL,
            branch: "main",
            authorName: "New Author",
            authorEmail: "new@example.com",
            authMethod: .gitHubPAT,
            credentials: .gitHubPAT("")
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(state.repo(id: repo.id)?.gitHubAccountLogin, "account-b")

        // Newly establishing GitHub auth binds to the active account.
        state.updateRepo(id: repo.id) {
            $0.authMethod = .none
            $0.gitHubAccountLogin = nil
        }
        let rebound = await state.saveRepoConfiguration(
            id: repo.id,
            repoURL: repo.repoURL,
            branch: "main",
            authorName: "New Author",
            authorEmail: "new@example.com",
            authMethod: .gitHubPAT,
            credentials: .gitHubPAT("")
        )
        XCTAssertTrue(rebound)
        XCTAssertEqual(state.repo(id: repo.id)?.gitHubAccountLogin, "account-a")
    }

    // MARK: - Inspection profiling

    /// Profiling harness: builds a synthetic vault shaped like a real Obsidian
    /// vault (nested notes, hydrated LFS media, modified + untracked files)
    /// and reports per-phase inspection timings. Assertions cover correctness;
    /// the INSPECT-PROFILE lines carry the measurements.
    func testInspectionProfileOnSyntheticVault() async throws {
        let previousThreshold = GitInspectionProfiler.debugLogThresholdSeconds
        GitInspectionProfiler.debugLogThresholdSeconds = 0
        defer { GitInspectionProfiler.debugLogThresholdSeconds = previousThreshold }

        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-InspectProfile")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let service = LocalGitService(localURL: repoURL)
        let fm = FileManager.default

        // ~2,500 notes across nested folders.
        for folder in 0..<125 {
            let dir = repoURL.appendingPathComponent("Area \(folder / 25)/Project \(folder)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for note in 0..<20 {
                try "# Note \(folder)-\(note)\n\nBody text for the note.\n"
                    .write(to: dir.appendingPathComponent("note-\(note).md"), atomically: true, encoding: .utf8)
            }
        }
        // Hydrated LFS media: pointers in the index, real bytes on disk.
        let mediaDir = repoURL.appendingPathComponent("Media", isDirectory: true)
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        for clip in 0..<6 {
            try Data(repeating: UInt8(clip + 1), count: 1_500_000)
                .write(to: mediaDir.appendingPathComponent("clip-\(clip).mp4"))
        }
        try await service.stageAll(lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Vault baseline")

        // Dirty state for the scan: 25 modified tracked notes + 40 nested
        // untracked captures.
        for folder in 0..<25 {
            try "# changed\n".write(
                to: repoURL.appendingPathComponent("Area \(folder / 25)/Project \(folder)/note-0.md"),
                atomically: true,
                encoding: .utf8
            )
        }
        let untrackedDir = repoURL.appendingPathComponent("Inbox/New/Deep", isDirectory: true)
        try fm.createDirectory(at: untrackedDir, withIntermediateDirectories: true)
        for capture in 0..<40 {
            try "captured\n".write(to: untrackedDir.appendingPathComponent("capture-\(capture).md"), atomically: true, encoding: .utf8)
        }

        func mtime(_ url: URL) -> Date {
            (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
        }
        let configURL = repoURL.appendingPathComponent(".git/config")
        let indexURL = repoURL.appendingPathComponent(".git/index")

        var wallTimes: [TimeInterval] = []
        var configMTimes: [Date] = []
        var indexMTimes: [Date] = []
        for _ in 0..<3 {
            let start = DispatchTime.now().uptimeNanoseconds
            let info = try await service.repoInfo()
            wallTimes.append(TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000)
            XCTAssertEqual(info.changeCount, 65, "25 modified + 40 untracked must always be detected")
            configMTimes.append(mtime(configURL))
            indexMTimes.append(mtime(indexURL))
        }

        print("INSPECT-PROFILE wall: " + wallTimes.map { String(format: "%.1f ms", $0 * 1000) }.joined(separator: ", "))
        print("INSPECT-PROFILE config rewritten on run2: \(configMTimes[1] != configMTimes[0]), run3: \(configMTimes[2] != configMTimes[1])")
        print("INSPECT-PROFILE index written on run2: \(indexMTimes[1] != indexMTimes[0]), run3: \(indexMTimes[2] != indexMTimes[1])")

        // conflictSession runs before every automatic commit; time it on the
        // same vault.
        let conflictStart = DispatchTime.now().uptimeNanoseconds
        let session = try await service.conflictSession()
        let conflictSeconds = TimeInterval(DispatchTime.now().uptimeNanoseconds - conflictStart) / 1_000_000_000
        XCTAssertEqual(session, .none)
        print(String(format: "INSPECT-PROFILE conflictSession: %.1f ms", conflictSeconds * 1000))

        // UPDATE_INDEX demonstration: invalidate every tracked file's stat
        // cache (same bytes, fresh mtimes). The next scan must re-verify
        // contents; the one after runs against the refreshed, persisted cache.
        for folder in 0..<125 {
            let dir = repoURL.appendingPathComponent("Area \(folder / 25)/Project \(folder)", isDirectory: true)
            for note in 0..<20 where !(note == 0 && folder < 25) {
                let noteURL = dir.appendingPathComponent("note-\(note).md")
                let bytes = try Data(contentsOf: noteURL)
                try bytes.write(to: noteURL)
            }
        }
        var touchedWall: [TimeInterval] = []
        for _ in 0..<2 {
            let start = DispatchTime.now().uptimeNanoseconds
            let info = try await service.repoInfo()
            touchedWall.append(TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000)
            XCTAssertEqual(info.changeCount, 65)
        }
        print("INSPECT-PROFILE after touch-all: " + touchedWall.map { String(format: "%.1f ms", $0 * 1000) }.joined(separator: ", "))
        let phaseLines = await MainActor.run {
            DebugLogger.shared.entries.filter { $0.category == "inspect" }.compactMap(\.detail)
        }
        for line in phaseLines.suffix(3) {
            print("INSPECT-PROFILE phase: \(line)")
        }
    }

    func testRepeatedInspectionsStillDetectNestedUntrackedAndModifiedChanges() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-InspectCorrectness")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let service = LocalGitService(localURL: repoURL)
        let fm = FileManager.default

        let nestedDir = repoURL.appendingPathComponent("Notes/Deep/Deeper", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        for note in 0..<20 {
            try "note \(note)\n".write(to: nestedDir.appendingPathComponent("note-\(note).md"), atomically: true, encoding: .utf8)
        }
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Base")

        // Two clean scans so the second runs against the refreshed stat cache
        // persisted by GIT_STATUS_OPT_UPDATE_INDEX.
        for _ in 0..<2 {
            let info = try await service.repoInfo()
            XCTAssertEqual(info.changeCount, 0)
        }

        // A warmed cache must never hide new work: modify a tracked nested
        // file and drop an untracked file into a brand-new nested directory.
        try "changed\n".write(to: nestedDir.appendingPathComponent("note-3.md"), atomically: true, encoding: .utf8)
        let freshDir = repoURL.appendingPathComponent("Inbox/Captured/Today", isDirectory: true)
        try fm.createDirectory(at: freshDir, withIntermediateDirectories: true)
        try "new\n".write(to: freshDir.appendingPathComponent("idea.md"), atomically: true, encoding: .utf8)

        let dirty = try await service.repoInfo()
        let paths = Set(dirty.statusEntries.map(\.path))
        XCTAssertEqual(dirty.changeCount, 2)
        XCTAssertTrue(paths.contains("Notes/Deep/Deeper/note-3.md"))
        XCTAssertTrue(paths.contains("Inbox/Captured/Today/idea.md"))
    }

    func testInspectionTimingLogsNeverContainVaultPathsOrFilenames() async throws {
        let previousThreshold = GitInspectionProfiler.debugLogThresholdSeconds
        GitInspectionProfiler.debugLogThresholdSeconds = 0
        defer { GitInspectionProfiler.debugLogThresholdSeconds = previousThreshold }

        let secretFolder = "SECRETVAULT-\(UUID().uuidString.prefix(8))"
        let repoURL = FileManager.default.temporaryDirectory.appendingPathComponent(secretFolder, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repoURL) }
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        try "secret body\n".write(to: repoURL.appendingPathComponent("VerySecretNote-42.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Base")

        let entriesBefore = await MainActor.run { DebugLogger.shared.entries.count }
        _ = try await service.repoInfo()
        let newEntries = await MainActor.run { Array(DebugLogger.shared.entries.dropFirst(entriesBefore)) }

        for entry in newEntries {
            let text = entry.message + " " + (entry.detail ?? "")
            XCTAssertFalse(text.contains(secretFolder), "Timing logs must not contain the vault directory name")
            XCTAssertFalse(text.contains("VerySecretNote"), "Timing logs must not contain file names")
        }
    }

    // MARK: - Git LFS automatic staging and history repair

    @MainActor
    func testVaultBridgeAutomaticCommitAppliesLFSAutoTrackingPolicy() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-autolfs-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        let committed = try await state.commitAllLocallyForVaultBridge(
            repoID: fixture.repoConfig.id,
            message: "Automatic checkpoint"
        )

        XCTAssertTrue(committed)
        XCTAssertEqual(fixture.repository.stagedPaths, ["Fixture-1.md", "Fixture-2.md"])
        // The automatic path must go through the LFS auto-tracking staging,
        // never raw stageAll(): that is exactly how large media once landed in
        // history as ordinary blobs.
        XCTAssertEqual(fixture.repository.lfsAutoTrackStageFlags, [true, true])
    }

    func testLFSRepairRewritesUnpushedLargeBlobCommitsEndToEnd() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSRepair")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSRepair-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let lfsTransport = RecordingFileUploadLFSTransport()
        let service = LocalGitService(
            localURL: repoURL,
            gitLFSServiceFactory: { localURL, credentials in
                GitLFSService(
                    localURL: localURL,
                    credentials: credentials,
                    transport: lfsTransport,
                    sshAuthenticator: nil
                )
            }
        )

        try "# Vault\n".write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        let baseSHA = try await commitLocalFixtureChanges(using: service, message: "Base")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        try await service.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")
        let configURL = repoURL.appendingPathComponent(".git/config")
        var config = try String(contentsOf: configURL, encoding: .utf8)
        config += "\n[lfs]\n\turl = https://lfs.example.test/repository/info/lfs\n"
        try config.write(to: configURL, atomically: true, encoding: .utf8)

        // Reproduce the incident: a large binary staged raw (no LFS policy),
        // committed, then a normal commit on top of it.
        let mediaDir = repoURL.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let largeData = Data(repeating: 0xA7, count: 11 * 1024 * 1024)
        let transientData = Data(repeating: 0xB8, count: 11 * 1024 * 1024)
        try largeData.write(to: mediaDir.appendingPathComponent("big.mp4"))
        try transientData.write(to: mediaDir.appendingPathComponent("transient.mov"))
        try await service.stageAll()
        _ = try await service.commitLocal(message: "Add training video", authorName: "Alice Author", authorEmail: "alice@example.com")
        try FileManager.default.removeItem(at: mediaDir.appendingPathComponent("transient.mov"))
        try "note\n".write(to: repoURL.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        let tipSHA = try await service.commitLocal(message: "Add note", authorName: "Bob Author", authorEmail: "bob@example.com")

        let result = try await service.repairUnpushedLargeBlobs(pat: "")

        XCTAssertEqual(result.outcome, .repaired)
        XCTAssertEqual(result.rewrittenCommitCount, 2)
        XCTAssertEqual(result.convertedPaths, ["Media/big.mp4", "Media/transient.mov"])
        XCTAssertEqual(result.convertedByteCount, Int64(largeData.count + transientData.count))
        XCTAssertNotEqual(result.newHeadSHA, tipSHA)

        // The backup ref durably preserves the original tip and the remote is
        // untouched.
        let backupRef = try XCTUnwrap(result.backupRefName)
        XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: backupRef), tipSHA)
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), baseSHA)

        // The rewritten tip stores a pointer blob plus tracking rules.
        let pointerData = try XCTUnwrap(headTreeBlobData(repoURL: repoURL, path: "Media/big.mp4"))
        let pointer = try XCTUnwrap(GitLFSPointer(data: pointerData))
        XCTAssertEqual(pointer.size, Int64(largeData.count))
        XCTAssertEqual(pointer.oid, GitLFSPointer.sha256Hex(for: largeData))
        XCTAssertNil(headTreeBlobData(repoURL: repoURL, path: "Media/transient.mov"))
        let attributesData = try XCTUnwrap(headTreeBlobData(repoURL: repoURL, path: ".gitattributes"))
        let attributesText = try XCTUnwrap(String(data: attributesData, encoding: .utf8))
        XCTAssertTrue(attributesText.contains("/Media/big.mp4 filter=lfs diff=lfs merge=lfs -text"))
        XCTAssertTrue(attributesText.contains("/Media/transient.mov filter=lfs diff=lfs merge=lfs -text"))

        // Every pointer introduced anywhere in the rewritten range is uploaded
        // from its file URL. The transient MOV is absent from the final tree,
        // so a tip-only upload would miss it and leave the first rewritten
        // commit referencing an unavailable LFS object.
        XCTAssertEqual(
            Set(lfsTransport.uploadedOIDs),
            Set([
                GitLFSPointer.sha256Hex(for: largeData),
                GitLFSPointer.sha256Hex(for: transientData)
            ])
        )
        XCTAssertEqual(lfsTransport.dataUploadAttemptCount, 0)

        // Authors, messages, and order are preserved commit-for-commit.
        let history = try await service.commitHistory(limit: 5, skip: 0)
        XCTAssertEqual(history.map(\.message), ["Add note", "Add training video", "Base"])
        XCTAssertEqual(history.map(\.authorName), ["Bob Author", "Alice Author", "SyncMD Tests"])

        // The content is cached in LFS object storage for the upcoming upload,
        // the working tree is preserved byte-for-byte, and status is clean.
        let objectURL = GitLFSService.objectStorageURL(oid: pointer.oid, repositoryURL: repoURL)
        let objectAttrs = try FileManager.default.attributesOfItem(atPath: objectURL.path)
        XCTAssertEqual((objectAttrs[.size] as? NSNumber)?.int64Value, Int64(largeData.count))
        XCTAssertEqual(try Data(contentsOf: mediaDir.appendingPathComponent("big.mp4")), largeData)
        let info = try await service.repoInfo()
        XCTAssertEqual(info.changeCount, 0)
        XCTAssertEqual(info.commitSHA, result.newHeadSHA)
        XCTAssertTrue(
            try String(contentsOf: repoURL.appendingPathComponent(".gitattributes"), encoding: .utf8)
                .contains("/Media/big.mp4 filter=lfs diff=lfs merge=lfs -text")
        )

        // Idempotent: a second run finds nothing, changes nothing, and adds no
        // further backup refs.
        let second = try await service.repairUnpushedLargeBlobs(pat: "")
        XCTAssertEqual(second.outcome, .nothingToRepair)
        XCTAssertEqual(second.newHeadSHA, result.newHeadSHA)
        XCTAssertEqual(vaultbridgeLFSBackupRefs(repoURL: repoURL).count, 1)
    }

    func testLFSRepairRefUpdateIsCompareAndSwap() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSRepairCAS")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSRepairCAS-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }

        let setupService = LocalGitService(localURL: repoURL)
        try "base\n".write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await setupService.stageAll()
        let baseSHA = try await commitLocalFixtureChanges(using: setupService, message: "Base")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        try await setupService.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")
        let configURL = repoURL.appendingPathComponent(".git/config")
        var config = try String(contentsOf: configURL, encoding: .utf8)
        config += "\n[lfs]\n\turl = https://lfs.example.test/repository/info/lfs\n"
        try config.write(to: configURL, atomically: true, encoding: .utf8)

        let largeData = Data(repeating: 0xC9, count: 11 * 1024 * 1024)
        try largeData.write(to: repoURL.appendingPathComponent("concurrent.bin"))
        try await setupService.stageAll()
        let originalTip = try await setupService.commitLocal(
            message: "Large local commit",
            authorName: "Tests",
            authorEmail: "tests@example.com"
        )

        // Simulate another Git operation moving the branch after repair's
        // preflight but before its final update. An unconditional set-target
        // would overwrite that move; compare-and-swap must refuse instead.
        let transport = RecordingFileUploadLFSTransport {
            try setLocalBranchRef(repoURL: repoURL, branch: "main", sha: baseSHA)
        }
        let service = LocalGitService(
            localURL: repoURL,
            gitLFSServiceFactory: { localURL, credentials in
                GitLFSService(
                    localURL: localURL,
                    credentials: credentials,
                    transport: transport,
                    sshAuthenticator: nil
                )
            }
        )

        do {
            _ = try await service.repairUnpushedLargeBlobs(pat: "")
            XCTFail("Expected a concurrent branch update to block repair")
        } catch LocalGitError.lfsRepairBlocked(let reason) {
            XCTAssertEqual(reason, .branchChangedDuringRepair)
        }

        XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: "refs/heads/main"), baseSHA)
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), baseSHA)
        let backupRef = try XCTUnwrap(vaultbridgeLFSBackupRefs(repoURL: repoURL).first)
        XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: backupRef), originalTip)
    }

    func testLFSRepairRefusesConflictDirtyDivergedAndMissingUpstreamStates() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSRepairRefuse")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSRepairRefuse-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let service = LocalGitService(localURL: repoURL)

        try "base\n".write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        let baseSHA = try await commitLocalFixtureChanges(using: service, message: "Base")
        // A commit that will exist only on the "remote" side for the diverged case.
        let divergentSHA = try makeChildCommit(repoURL: repoURL, parentSHA: baseSHA, message: "Remote-only commit")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        try await service.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")

        let largeData = Data(repeating: 0x5C, count: 11 * 1024 * 1024)
        try largeData.write(to: repoURL.appendingPathComponent("big.bin"))
        try await service.stageAll()
        let tipSHA = try await service.commitLocal(message: "Large ahead commit", authorName: "Tests", authorEmail: "tests@example.com")

        func assertBlocked(_ expected: LFSRepairBlockReason, file: StaticString = #filePath, line: UInt = #line) async {
            do {
                _ = try await service.repairUnpushedLargeBlobs(pat: "")
                XCTFail("Expected lfsRepairBlocked(\(expected))", file: file, line: line)
            } catch LocalGitError.lfsRepairBlocked(let reason) {
                XCTAssertEqual(reason, expected, file: file, line: line)
            } catch {
                XCTFail("Expected lfsRepairBlocked(\(expected)), got \(error)", file: file, line: line)
            }
        }

        // Conflict session in progress.
        let mergeHeadURL = repoURL.appendingPathComponent(".git/MERGE_HEAD")
        try "\(baseSHA)\n".write(to: mergeHeadURL, atomically: true, encoding: .utf8)
        await assertBlocked(.conflictSessionActive)
        try FileManager.default.removeItem(at: mergeHeadURL)

        // Dirty working tree.
        let scratchURL = repoURL.appendingPathComponent("scratch.txt")
        try "dirty\n".write(to: scratchURL, atomically: true, encoding: .utf8)
        await assertBlocked(.dirtyWorkingTree)
        try FileManager.default.removeItem(at: scratchURL)

        // Upstream branch missing: HEAD moves to a branch origin doesn't have.
        try setLocalBranchRef(repoURL: repoURL, branch: "feature", sha: tipSHA)
        try setRepositoryHead(repoURL: repoURL, refName: "refs/heads/feature")
        await assertBlocked(.remoteBranchMissing("feature"))
        try setRepositoryHead(repoURL: repoURL, refName: "refs/heads/main")

        // Diverged: the remote gained a commit this device does not have.
        try forceBareBranch(originURL: originURL, refName: "refs/heads/main", sha: divergentSHA)
        await assertBlocked(.diverged(behindBy: 1))

        // Every refusal left the repository and the remote untouched.
        XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: "refs/heads/main"), tipSHA)
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), divergentSHA)
        XCTAssertTrue(vaultbridgeLFSBackupRefs(repoURL: repoURL).isEmpty)
        let rawBlob = try XCTUnwrap(headTreeBlobData(repoURL: repoURL, path: "big.bin"))
        XCTAssertEqual(rawBlob.count, largeData.count)
    }

    func testLFSRepairNeverRewritesRemoteReachableLargeBlobs() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSRepairRemote")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSRepairRemote-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let service = LocalGitService(localURL: repoURL)

        // The large blob is already reachable from the remote: only the small
        // follow-up commit is unpushed.
        let largeData = Data(repeating: 0x11, count: 11 * 1024 * 1024)
        try largeData.write(to: repoURL.appendingPathComponent("pushed.bin"))
        try await service.stageAll()
        let baseSHA = try await commitLocalFixtureChanges(using: service, message: "Already pushed large blob")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        try await service.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")

        try "ahead\n".write(to: repoURL.appendingPathComponent("Ahead.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        let tipSHA = try await service.commitLocal(message: "Small ahead commit", authorName: "Tests", authorEmail: "tests@example.com")

        let result = try await service.repairUnpushedLargeBlobs(pat: "")

        XCTAssertEqual(result.outcome, .nothingToRepair)
        XCTAssertEqual(result.newHeadSHA, tipSHA)
        XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: "refs/heads/main"), tipSHA)
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), baseSHA)
        XCTAssertTrue(vaultbridgeLFSBackupRefs(repoURL: repoURL).isEmpty)
        // The remote-reachable blob stays an ordinary blob, byte-for-byte.
        let rawBlob = try XCTUnwrap(headTreeBlobData(repoURL: repoURL, path: "pushed.bin"))
        XCTAssertEqual(rawBlob, largeData)
    }

    func testLFSRepairCancellationLeavesOriginalBranchAndRemoteRecoverable() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSRepairCancel")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSRepairCancel-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let service = LocalGitService(localURL: repoURL)

        try "base\n".write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await service.stageAll()
        let baseSHA = try await commitLocalFixtureChanges(using: service, message: "Base")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        try await service.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")
        let largeData = Data(repeating: 0x3D, count: 11 * 1024 * 1024)
        try largeData.write(to: repoURL.appendingPathComponent("big.bin"))
        try await service.stageAll()
        let tipSHA = try await service.commitLocal(message: "Large", authorName: "Tests", authorEmail: "tests@example.com")

        let task = Task { try await service.repairUnpushedLargeBlobs(pat: "") }
        task.cancel()

        // The atomicity guarantee: the branch is either the untouched original
        // or a fully repaired chain — never a partial state — and the original
        // tip stays recoverable (directly, or through the backup ref).
        do {
            let result = try await task.value
            XCTAssertEqual(result.outcome, .repaired)
            XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: "refs/heads/main"), result.newHeadSHA)
            let backupRef = try XCTUnwrap(result.backupRefName)
            XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: backupRef), tipSHA)
        } catch is CancellationError {
            XCTAssertEqual(refTargetSHA(repoURL: repoURL, refName: "refs/heads/main"), tipSHA)
        }
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), baseSHA)
    }

    func testGitLFSBatchUsesForgejoStyleEndpointAndBasicAuth() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-ForgejoLFS-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: repoURL) }
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        // Forgejo remotes are commonly configured without the ".git" suffix;
        // Forgejo serves the LFS batch API at <remote>/info/lfs either way.
        try """
        [remote "origin"]
            url = https://forgejo.example/robert/vault
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let pointer = GitLFSPointer(oid: String(repeating: "a", count: 64), size: 5)
        let transport = MockGitLFSTransport { request, _ in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://forgejo.example/robert/vault/info/lfs/objects/batch"
            )
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Authorization"),
                "Basic " + Data("robert:secret-token".utf8).base64EncodedString()
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.git-lfs+json")
            // Server already has the object: no upload action required.
            return (Data("""
            {"objects":[{"oid":"\(pointer.oid)","size":\(pointer.size)}]}
            """.utf8), 200)
        }

        let uploaded = try await GitLFSService(
            localURL: repoURL,
            credentials: .httpsToken(username: "robert", password: "secret-token"),
            transport: transport
        ).uploadObjects([pointer])
        XCTAssertEqual(uploaded, 0)
    }

    @MainActor
    func testCoordinatorSurfacesTypedPerRepoPushErrorAndRepairEligibility() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-pusherror-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        fixture.repository.pushCurrentBranchResult = .failure(
            LocalGitError.lfsLargeBlobsNotTracked(
                "Large files not tracked by Git LFS are staged as regular Git blobs: Media/big.mp4 (11 MB). Track them with Git LFS before pushing."
            )
        )
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.syncAll(using: state, automatic: true)

        let status = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertEqual(status.phase, .attention)
        XCTAssertTrue(status.message.contains("Media/big.mp4"), "Expected the typed LFS error, got: \(status.message)")
        XCTAssertFalse(state.showError, "Automatic sync must not raise a modal alert")
        let pushError = try XCTUnwrap(state.pushErrorByRepo[fixture.repoConfig.id])
        XCTAssertTrue(pushError.isLFSRepairEligible)
        XCTAssertEqual(state.pushErrorByRepo.count, 1, "Push errors must stay per-repository")
    }

    @MainActor
    func testAutomaticSyncOfRecentlyCheckedCleanVaultAvoidsStageAndNetwork() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-fastpath-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        var repo = fixture.repoConfig
        repo.gitState.lastSyncDate = Date()
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "main",
            commitSHA: repo.gitState.commitSHA,
            changeCount: 0,
            syncState: .upToDate
        )
        state.repos = [repo]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.syncAll(using: state, automatic: true)

        XCTAssertEqual(coordinator.status(for: repo.id).phase, .idle)
        XCTAssertEqual(fixture.repository.repoInfoCallCount, 1)
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 0)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
    }

    @MainActor
    func testLocalRefreshUpdatesPhoneCommitAndCountsWithoutClaimingServerVerification() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistence = FileManager.default.temporaryDirectory.appendingPathComponent("refresh-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistence) }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, reposFileURL: persistence, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let sha = String(repeating: "a", count: 40)
        fixture.repository.repoInfoResult = LocalRepoInfo(branch: "notes", commitSHA: sha, changeCount: 2, syncState: .ahead)
        state.detectChanges(repoID: fixture.repoConfig.id)
        for _ in 0..<100 where state.lastRepositoryInspectionDate(repoID: fixture.repoConfig.id) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.repo(id: fixture.repoConfig.id)?.gitState.commitSHA, sha)
        XCTAssertEqual(state.repo(id: fixture.repoConfig.id)?.gitState.branch, "notes")
        XCTAssertEqual(state.changeCounts[fixture.repoConfig.id], 2)
        XCTAssertNotNil(state.lastRepositoryInspectionDate(repoID: fixture.repoConfig.id))
        XCTAssertNil(state.repo(id: fixture.repoConfig.id)?.gitState.lastRemoteCheckDate)
        XCTAssertNil(state.repo(id: fixture.repoConfig.id)?.gitState.lastVerifiedDate)
        XCTAssertNil(state.repo(id: fixture.repoConfig.id)?.gitState.localCheckpointDate)
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 0)
    }

    @MainActor
    func testPullReportsActualNetworkAndComparePhases() async throws {
        actor Recorder {
            var phases: [VaultBridgeSyncPhase] = []
            func add(_ phase: VaultBridgeSyncPhase) { phases.append(phase) }
        }
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let persistence = FileManager.default.temporaryDirectory.appendingPathComponent("phases-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistence) }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, reposFileURL: persistence, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let recorder = Recorder()
        let success = await state.pullWithMerge(repoID: fixture.repoConfig.id, refreshStatus: false, onPhase: { await recorder.add($0) })
        XCTAssertTrue(success)
        let phases = await recorder.phases
        XCTAssertEqual(phases, [.fetching, .comparing])
    }

    @MainActor
    func testDashboardInspectionPreventsDuplicateDetailStatusScan() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-inspection-handoff-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]

        _ = try await state.inspectRepositoryForVaultBridge(repoID: fixture.repoConfig.id)
        XCTAssertTrue(state.repositoryInspectionIsFresh(repoID: fixture.repoConfig.id, within: 60))

        // This mirrors VaultView.onAppear after the dashboard inspection.
        state.detectChanges(repoID: fixture.repoConfig.id, skipIfRecentlyStartedWithin: 60)
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(fixture.repository.repoInfoCallCount, 1)
    }

    @MainActor
    func testVaultBridgeCoordinatorStopsWithAttentionDuringConflictSession() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.conflictSessionResult = ConflictSession(
            kind: .merge,
            unmergedPaths: ["Inbox.md"]
        )
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-coordinator-conflict-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .attention)
        XCTAssertFalse(state.showError)
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
    }

    @MainActor
    func testVaultBridgeCoordinatorDemoModePerformsNoGitWork() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-demo-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )
        state.repos = [fixture.repoConfig]
        state.isDemoMode = true
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete)
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertEqual(fixture.repository.pullRebaseCallCount, 0)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
    }

    @MainActor
    func testValidateClonedReposSkipsUnresolvableCustomBookmark() throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.hasGitDirectoryValue = false
        let persistenceURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vaultbridge-validate-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let state = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            reposFileURL: persistenceURL,
            loadPersistedState: false
        )

        // An external vault whose bookmark cannot be resolved must keep its
        // clone state: the fallback path's missing .git proves nothing.
        var externalRepo = fixture.repoConfig
        externalRepo.customVaultBookmarkData = Data("not-a-bookmark".utf8)
        state.repos = [externalRepo]
        state.validateClonedRepos()
        XCTAssertEqual(state.repo(id: externalRepo.id)?.isCloned, true)

        // Device protection can also temporarily hide managed storage. Preserve it.
        let managedFixture = try GitFixtureFactory.make(state: .clean)
        defer { managedFixture.cleanup() }
        managedFixture.repository.hasGitDirectoryValue = false
        state.repos = [managedFixture.repoConfig]
        state.validateClonedRepos()
        XCTAssertEqual(state.repo(id: managedFixture.repoConfig.id)?.isCloned, true)
    }

    @MainActor
    func testReconnectClearedCloneStatePreservesLocalChangesWithoutNetwork() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let persistence = FileManager.default.temporaryDirectory.appendingPathComponent("reconnect-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: persistence) }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, reposFileURL: persistence, loadPersistedState: false)
        var config = fixture.repoConfig
        config.gitState = .empty
        state.repos = [config]
        await state.clone(repoID: config.id)
        XCTAssertTrue(state.repo(id: config.id)?.isCloned == true)
        XCTAssertEqual(state.repo(id: config.id)?.gitState.commitSHA, fixture.repository.repoInfoResult.commitSHA)
        XCTAssertEqual(state.statusEntriesByRepo[config.id], fixture.repository.repoInfoResult.statusEntries)
        XCTAssertTrue(fixture.repository.cloneRemoteURLs.isEmpty)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
    }

    @MainActor
    func testReconnectDisposableCloneKeepsUnsavedFilesAndRemoteHead() async throws {
        let fm = FileManager.default
        let source = try makeTemporaryGitRepository(prefix: "ReconnectRemote")
        let clone = fm.temporaryDirectory.appendingPathComponent("ReconnectCopy-\(UUID())")
        let persistence = fm.temporaryDirectory.appendingPathComponent("ReconnectSettings-\(UUID()).json")
        defer {
            try? fm.removeItem(at: source)
            try? fm.removeItem(at: clone)
            try? fm.removeItem(at: persistence)
        }
        let service = LocalGitService(localURL: source)
        try "saved".write(to: source.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        try await service.stage(path: "note.txt")
        let head = try await service.commitLocal(message: "Fixture", authorName: "Test", authorEmail: "test@example.test")
        let copy = LocalGitService(localURL: clone)
        _ = try await copy.clone(remoteURL: source.path, pat: "")
        let note = clone.appendingPathComponent("note.txt")
        try "unsaved phone changes".write(to: note, atomically: true, encoding: .utf8)
        let config = RepoConfig(repoURL: "https://example.test/notes.git", branch: "main", authorName: "Test", authorEmail: "test@example.test", vaultFolderName: "fixture")
        let state = AppState(gitRepositoryFactory: { _ in copy }, reposFileURL: persistence, loadPersistedState: false)
        state.repos = [config]
        let recovered = try await state.reconnectExistingVault(repoID: config.id)
        XCTAssertTrue(recovered)
        XCTAssertEqual(state.repo(id: config.id)?.gitState.commitSHA, head)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "unsaved phone changes")
        let remoteInfo = try await service.repoInfo()
        XCTAssertEqual(remoteInfo.commitSHA, head)
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent("note.txt"), encoding: .utf8), "saved")
    }

    @MainActor
    func testUnavailableBookmarkNeverClearsStateOrClonesFallback() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        var config = fixture.repoConfig
        config.customVaultBookmarkData = Data("unresolvable".utf8)
        state.repos = [config]
        state.detectChanges(repoID: config.id)
        XCTAssertEqual(state.repo(id: config.id)?.gitState, config.gitState)
        state.repos[0].gitState = .empty
        await state.clone(repoID: config.id)
        XCTAssertTrue(state.showError)
        XCTAssertTrue(fixture.repository.cloneRemoteURLs.isEmpty)
        XCTAssertEqual(fixture.repository.repoInfoCallCount, 0)
    }

    @MainActor
    func testCloneRefusesExistingFilesWithoutMovingThem() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.hasGitDirectoryValue = false
        var config = fixture.repoConfig
        config.gitState = .empty
        config.vaultFolderName = "preserve-\(UUID())"
        let directory = config.defaultVaultURL
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let note = directory.appendingPathComponent("note.txt")
        try "unsent work".write(to: note, atomically: true, encoding: .utf8)
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [config]
        await state.clone(repoID: config.id)
        XCTAssertTrue(state.showError)
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "unsent work")
        XCTAssertTrue(fixture.repository.cloneRemoteURLs.isEmpty)
    }

    @MainActor
    func testMoveAsideExistingVaultPreservesContents() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("move-aside-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try "unpushed note".write(to: vault.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)

        let backup = try AppState.moveAsideExistingVault(at: vault)

        XCTAssertFalse(fm.fileExists(atPath: vault.path))
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("vault-backup-"))
        XCTAssertEqual(
            try String(contentsOf: backup.appendingPathComponent("Note.md"), encoding: .utf8),
            "unpushed note"
        )

        // A second move-aside in the same second must not collide.
        try fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try "second copy".write(to: vault.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        let secondBackup = try AppState.moveAsideExistingVault(at: vault)
        XCTAssertNotEqual(backup.path, secondBackup.path)
        XCTAssertTrue(fm.fileExists(atPath: secondBackup.appendingPathComponent("Note.md").path))
    }

    func testRepoPersistenceStoreMergesAssistPolicyAndHealthFields() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("assist-merge-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let store = RepoPersistenceStore()
        let original = RepoConfig(repoURL: "one/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        try store.replaceAll([original], at: fileURL)
        var policy = original
        policy.assist.enabled = true
        policy.assist.networkPolicy = .wifiOnly
        var health = original
        health.assist.health = RepoAssistHealth(kind: .attention, attention: .localChanges, message: "dirty")
        _ = try store.apply([.update(original: original, modified: policy)], to: fileURL)
        _ = try store.apply([.update(original: original, modified: health)], to: fileURL)
        let result = try XCTUnwrap(store.loadStrict(from: fileURL).first)
        XCTAssertTrue(result.assist.enabled)
        XCTAssertEqual(result.assist.networkPolicy, .wifiOnly)
        XCTAssertEqual(result.assist.health.attention, .localChanges)
    }

    @MainActor
    func testPremiumEntitlementStorePurchaseRestoreAndVerifiedUpdate() async throws {
        let storefront = FakePremiumStorefront()
        let defaults = UserDefaults(suiteName: "premium-store-\(UUID())")!
        let store = PremiumEntitlementStore(storefront: storefront, identifiers: .default, defaults: defaults)
        await store.start()
        XCTAssertEqual(store.state, .inactive)
        let transaction = premiumTransaction(id: 12)
        let purchase = await storefront.finishable(transaction)
        await storefront.setEntitlements([transaction])
        await storefront.setPurchase(.verified(purchase))
        await store.purchase(productID: PremiumProductIdentifiers.default.monthly)
        XCTAssertEqual(store.state, .active(PremiumEntitlementProof(transaction: transaction)))
        let finished = await storefront.finished()
        XCTAssertEqual(finished, [12])
        await store.restore()
        let syncCount = await storefront.syncCount()
        XCTAssertEqual(syncCount, 1)
        let annual = premiumTransaction(id: 13, productID: PremiumProductIdentifiers.default.annual)
        await storefront.setEntitlements([annual])
        await storefront.emit(annual)
        for _ in 0..<20 where store.state != .active(PremiumEntitlementProof(transaction: annual)) {
            await Task.yield()
        }
        XCTAssertEqual(store.state, .active(PremiumEntitlementProof(transaction: annual)))
        let finishedUpdates = await storefront.finished()
        XCTAssertEqual(finishedUpdates, [12, 13])
    }

    @MainActor
    func testPremiumTransactionEventCannotGrantAccessWithoutCurrentEntitlement() async {
        let storefront = FakePremiumStorefront()
        let defaults = UserDefaults(suiteName: "premium-event-authority-\(UUID())")!
        let store = PremiumEntitlementStore(storefront: storefront, identifiers: .default, defaults: defaults)
        await store.start()
        let transaction = premiumTransaction(id: 99)
        await storefront.emit(transaction)
        for _ in 0..<20 {
            if await storefront.finished().contains(99), store.state == .inactive { break }
            await Task.yield()
        }
        XCTAssertEqual(store.state, .inactive)
        let finished = await storefront.finished()
        XCTAssertEqual(finished, [99])
        XCTAssertNil(store.cachedVerifiedProof())
    }

    func testPremiumPushCompletionGateIsExactlyOnceUnderConcurrentClaims() async {
        let gate = PremiumPushCompletionGate()
        let claims = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for _ in 0..<100 { group.addTask { await gate.claim() } }
            var values: [Bool] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(claims.filter { $0 }.count, 1)
        XCTAssertEqual(claims.filter { !$0 }.count, 99)
    }

    @MainActor
    func testPremiumNotificationBridgeTimesOutCancelsAndCompletesExactlyOnce() async throws {
        let bridge = PremiumNotificationBridge()
        let operationGate = AsyncGate()
        let cancelled = expectation(description: "push cancellation requested")
        let completed = expectation(description: "completion called once")
        completed.expectedFulfillmentCount = 1
        completed.assertForOverFulfill = true
        var results: [UIBackgroundFetchResult] = []
        bridge.connectForTesting(
            timeoutNanoseconds: 1_000_000,
            processPush: { _ in
                await operationGate.wait()
                return .completed(.updated(branch: "main", commitSHA: String(repeating: "a", count: 40)))
            },
            cancelPush: { _ in cancelled.fulfill() }
        )

        bridge.didReceive(userInfo: [:]) { result in
            results.append(result)
            completed.fulfill()
        }
        await fulfillment(of: [cancelled, completed], timeout: 2)
        await operationGate.open()
        for _ in 0..<50 { await Task.yield() }

        XCTAssertEqual(results, [.failed])
    }

    @MainActor
    func testPremiumNotificationBridgeReturnsSuccessfulResultBeforeTimeoutOnce() async throws {
        let bridge = PremiumNotificationBridge()
        let completed = expectation(description: "completion called")
        completed.assertForOverFulfill = true
        var cancellations = 0
        var results: [UIBackgroundFetchResult] = []
        bridge.connectForTesting(
            timeoutNanoseconds: 50_000_000,
            processPush: { _ in .completed(.updated(branch: "main", commitSHA: String(repeating: "a", count: 40))) },
            cancelPush: { _ in cancellations += 1 }
        )

        bridge.didReceive(userInfo: [:]) { result in
            results.append(result)
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 2)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(results, [.newData])
        XCTAssertEqual(cancellations, 0)
    }

    @MainActor
    func testPremiumRuntimeReauthorizesRevokedBearerForGitHubLinkWithoutAPNsToken() async throws {
        let api = ControllablePremiumRelayAPI(rejectFirstGitHubLinkAsUnauthorized: true)
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }

        let linkURL = await harness.runtime.startGitHubLink()

        XCTAssertNotNil(linkURL)
        XCTAssertEqual(api.githubLinkAttempts, 2)
        XCTAssertEqual(api.authorizationCount, 2)
        XCTAssertNil(harness.runtime.latestToken)
        XCTAssertNil(harness.runtime.registrationError)
    }

    @MainActor
    func testPremiumRuntimeGitHubLinkRetryCannotBypassConcurrentDeletionBarrier() async throws {
        let linkStarted = expectation(description: "first GitHub link started")
        let linkGate = AsyncGate()
        let deletionStarted = expectation(description: "deletion started")
        let deletionGate = AsyncGate()
        let api = ControllablePremiumRelayAPI(
            deletionStarted: deletionStarted,
            deletionGate: deletionGate,
            rejectFirstGitHubLinkAsUnauthorized: true,
            firstGitHubLinkStarted: linkStarted,
            firstGitHubLinkGate: linkGate
        )
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }
        let firstLink = Task { @MainActor in await harness.runtime.startGitHubLink() }
        await fulfillment(of: [linkStarted], timeout: 2)
        let deletion = Task { @MainActor in await harness.runtime.deleteRelayData() }
        await fulfillment(of: [deletionStarted], timeout: 2)

        await linkGate.open()
        let firstLinkURL = await firstLink.value
        XCTAssertNil(firstLinkURL)
        XCTAssertEqual(api.githubLinkAttempts, 1)
        XCTAssertEqual(api.authorizationCount, 1)
        await deletionGate.open()
        await deletion.value
    }

    @MainActor
    func testPremiumRuntimeDelayedEnrollmentCannotRestoreConsentAfterDeletion() async throws {
        let enrollmentStarted = expectation(description: "enrollment started")
        let enrollmentGate = AsyncGate()
        let deletionStarted = expectation(description: "deletion started")
        let deletionGate = AsyncGate()
        let api = ControllablePremiumRelayAPI(
            deletionStarted: deletionStarted,
            deletionGate: deletionGate,
            enrollmentStarted: enrollmentStarted,
            enrollmentGate: enrollmentGate
        )
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }
        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)

        let enrollment = Task { @MainActor in
            await harness.runtime.enroll(
                repoID: harness.provider.repo.id,
                githubInstallationID: 101,
                repositoryID: 42,
                branch: "main"
            )
        }
        await fulfillment(of: [enrollmentStarted], timeout: 2)
        let deletion = Task { @MainActor in await harness.runtime.deleteRelayData() }
        await fulfillment(of: [deletionStarted], timeout: 2)
        await deletionGate.open()
        await deletion.value
        await enrollmentGate.open()

        let enrollmentResult = await enrollment.value
        XCTAssertFalse(enrollmentResult)
        XCTAssertFalse(harness.runtime.hasRelayConsent)
        XCTAssertEqual(harness.provider.repo.assist, .disabled)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "premium.relay-consent.\(harness.installationID.uuidString)"))

        let restarted = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: harness.installationID,
            repo: harness.provider.repo
        )
        defer { restarted.cleanup() }
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
    }

    @MainActor
    func testPremiumRuntimeTokenReplacementCannotRestoreStaleRegistration() async throws {
        let firstRegistrationStarted = expectation(description: "first registration started")
        let firstRegistrationGate = AsyncGate()
        let api = ControllablePremiumRelayAPI(
            firstRegistrationStarted: firstRegistrationStarted,
            firstRegistrationGate: firstRegistrationGate
        )
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }

        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)
        let consentKey = "premium.relay-consent.\(harness.installationID.uuidString)"
        XCTAssertTrue(UserDefaults.standard.bool(forKey: consentKey))
        XCTAssertTrue(harness.runtime.entitlementStore.state.isActive)
        XCTAssertTrue(harness.runtime.hasRelayConsent)
        harness.runtime.didRegister(token: Data(repeating: 0x11, count: 32))
        XCTAssertEqual(harness.runtime.latestToken, String(repeating: "11", count: 32))
        await fulfillment(of: [firstRegistrationStarted], timeout: 2)
        harness.runtime.didRegister(token: Data(repeating: 0x22, count: 32))
        await waitUntil { api.registrationRequests.count == 2 && api.deviceDeletionRequests.count == 1 }
        XCTAssertEqual(api.relayToken, String(repeating: "22", count: 32))
        await firstRegistrationGate.open()
        await waitUntil { harness.runtime.isRegistered }
        let refreshedLink = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(refreshedLink)
        await waitUntil { api.registrationRequests.count == 3 }

        XCTAssertEqual(api.registrationRequests.map(\.token), [
            String(repeating: "11", count: 32),
            String(repeating: "22", count: 32),
            String(repeating: "22", count: 32)
        ])
        XCTAssertEqual(api.registrationRequests.map(\.registrationGeneration), [1, 2, 3])
        XCTAssertEqual(api.deviceDeletionRequests.map(\.token), [String(repeating: "11", count: 32)])
        XCTAssertEqual(api.relayToken, String(repeating: "22", count: 32))
        XCTAssertEqual(api.relayRegistrationGeneration, 3)
        XCTAssertEqual(harness.runtime.latestToken, String(repeating: "22", count: 32))
        XCTAssertNil(harness.runtime.registrationError)
    }

    @MainActor
    func testPremiumRuntimeRestoresAPNsGenerationFromKeychainAfterUserDefaultsLoss() async throws {
        let api = ControllablePremiumRelayAPI()
        let installationID = UUID()
        let generationDefaultsKey = "premium.apns-token-generation.sandbox.\(installationID.uuidString)"
        let generationKeychainKey = "premium.apns-token-generation.keychain.sandbox.\(installationID.uuidString)"
        KeychainService.save(key: generationKeychainKey, value: "10")
        UserDefaults.standard.removeObject(forKey: generationDefaultsKey)

        let harness = await PremiumRuntimeTestHarness.make(api: api, installationID: installationID)
        defer { harness.cleanup() }
        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)
        harness.runtime.didRegister(token: Data(repeating: 0x33, count: 32))
        await waitUntil { api.registrationRequests.count == 1 }

        XCTAssertEqual(api.registrationRequests.first?.registrationGeneration, 11)
        XCTAssertEqual(api.relayRegistrationGeneration, 11)
        XCTAssertEqual(UserDefaults.standard.object(forKey: generationDefaultsKey) as? NSNumber, 11)
        XCTAssertEqual(KeychainService.load(key: generationKeychainKey), "11")
    }

    @MainActor
    func testPremiumRuntimePersistsDeletionBarrierAcrossRestart() async throws {
        let deletionStarted = expectation(description: "installation deletion started")
        let deletionGate = AsyncGate()
        let api = ControllablePremiumRelayAPI(
            deletionStarted: deletionStarted,
            deletionGate: deletionGate,
            blockOnlyFirstInstallationDeletion: true
        )
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }
        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)
        let deletion = Task { @MainActor in await harness.runtime.deleteRelayData() }
        await fulfillment(of: [deletionStarted], timeout: 2)

        let restarted = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: harness.installationID,
            repo: harness.provider.repo
        )
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "premium.relay-deletion-barrier.\(harness.installationID.uuidString)"))
        await restarted.runtime.start()
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "premium.relay-deletion-barrier.\(harness.installationID.uuidString)"))
        XCTAssertEqual(api.installationDeletionCount, 2)
        XCTAssertTrue(restarted.runtime.relayDataWasDeleted)
        let restartedLinkURL = await restarted.runtime.startGitHubLink()
        XCTAssertNil(restartedLinkURL)
        XCTAssertTrue(restarted.runtime.registrationError?.localizedCaseInsensitiveContains("permanently deleted") == true)

        let reinstalled = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: harness.installationID,
            repo: restarted.provider.repo
        )
        defer { reinstalled.cleanup() }
        XCTAssertTrue(reinstalled.runtime.relayDataWasDeleted)
        XCTAssertFalse(reinstalled.runtime.hasRelayConsent)
        let reinstalledLinkURL = await reinstalled.runtime.startGitHubLink()
        XCTAssertNil(reinstalledLinkURL)
        XCTAssertEqual(api.authorizationCount, 1, "A completed deletion must fail closed locally before relay reauthorization")

        await deletionGate.open()
        await deletion.value
    }

    @MainActor
    func testPremiumRuntimePendingStateWriteFailureBlocksRelayDeletionUntilDurable() async throws {
        let api = ControllablePremiumRelayAPI()
        let keychain = ControllablePremiumKeychain()
        let installationID = UUID()
        let stateKey = "premium.relay-deletion-state.\(installationID.uuidString)"
        let barrierKey = "premium.relay-deletion-barrier.\(installationID.uuidString)"
        let harness = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            keychain: keychain
        )
        defer { harness.cleanup() }
        let initialLink = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(initialLink)

        keychain.failSave(for: stateKey)
        await harness.runtime.deleteRelayData()
        await harness.runtime.deleteRelayData()
        XCTAssertNil(keychain.value(for: stateKey))
        XCTAssertTrue(UserDefaults.standard.bool(forKey: barrierKey))
        XCTAssertFalse(harness.runtime.hasRelayConsent)
        XCTAssertEqual(api.installationDeletionCount, 0)

        let restarted = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            repo: harness.provider.repo,
            keychain: keychain
        )
        await restarted.runtime.start()
        let blockedLink = await restarted.runtime.startGitHubLink()
        XCTAssertNil(blockedLink)
        XCTAssertEqual(api.installationDeletionCount, 0, "No relay deletion may run without a read-verified pending marker")
        XCTAssertEqual(api.authorizationCount, 1, "A failed pending-state write must not reopen relay authorization")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: barrierKey))

        keychain.allowSave(for: stateKey)
        await restarted.runtime.start()
        XCTAssertEqual(api.installationDeletionCount, 1)
        XCTAssertEqual(keychain.value(for: stateKey), "completed")
        XCTAssertTrue(restarted.runtime.relayDataWasDeleted)
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
    }

    @MainActor
    func testPremiumRuntimeCompletedStateWriteFailurePreservesPendingAcrossReinstall() async throws {
        let api = ControllablePremiumRelayAPI()
        let keychain = ControllablePremiumKeychain()
        let installationID = UUID()
        let stateKey = "premium.relay-deletion-state.\(installationID.uuidString)"
        let barrierKey = "premium.relay-deletion-barrier.\(installationID.uuidString)"
        let harness = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            keychain: keychain
        )
        defer { harness.cleanup() }
        let initialLink = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(initialLink)

        keychain.failSave(for: stateKey, value: "completed")
        await harness.runtime.deleteRelayData()
        XCTAssertEqual(api.installationDeletionCount, 1)
        XCTAssertEqual(keychain.value(for: stateKey), "pending", "A failed completion update must retain the pending marker")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: barrierKey))
        XCTAssertFalse(harness.runtime.relayDataWasDeleted)
        XCTAssertFalse(harness.runtime.hasRelayConsent)

        UserDefaults.standard.removeObject(forKey: barrierKey)
        let reinstalled = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            repo: harness.provider.repo,
            keychain: keychain
        )
        XCTAssertFalse(reinstalled.runtime.hasRelayConsent)
        let blockedLink = await reinstalled.runtime.startGitHubLink()
        XCTAssertNil(blockedLink)
        XCTAssertEqual(api.authorizationCount, 1, "A retained pending marker must block reauthorization after defaults loss")
        XCTAssertEqual(api.installationDeletionCount, 2)
        XCTAssertEqual(keychain.value(for: stateKey), "pending")

        keychain.allowSave(for: stateKey, value: "completed")
        await reinstalled.runtime.start()
        XCTAssertEqual(api.installationDeletionCount, 3)
        XCTAssertEqual(keychain.value(for: stateKey), "completed")
        XCTAssertTrue(reinstalled.runtime.relayDataWasDeleted)
        XCTAssertFalse(reinstalled.runtime.hasRelayConsent)
    }

    @MainActor
    func testPremiumRuntimeDeletionPreflightFailurePreservesPendingBarrierAcrossRestart() async throws {
        let api = ControllablePremiumRelayAPI()
        let keychain = ControllablePremiumKeychain()
        let installationID = UUID()
        let stateKey = "premium.relay-deletion-state.\(installationID.uuidString)"
        let credentialKey = "premium.relay-deletion-credential.\(installationID.uuidString)"
        let barrierKey = "premium.relay-deletion-barrier.\(installationID.uuidString)"
        let harness = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            keychain: keychain
        )
        defer { harness.cleanup() }
        let initialLink = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(initialLink)
        let originalCredential = try XCTUnwrap(keychain.value(for: credentialKey))

        keychain.failSave(for: credentialKey)
        keychain.failLoad(for: credentialKey)
        await harness.runtime.deleteRelayData()

        XCTAssertEqual(keychain.value(for: stateKey), "pending")
        XCTAssertEqual(keychain.value(for: credentialKey), originalCredential, "A failed replacement must not erase the existing credential")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: barrierKey))
        XCTAssertFalse(harness.runtime.hasRelayConsent)
        XCTAssertEqual(api.installationDeletionCount, 0)

        let restarted = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: installationID,
            repo: harness.provider.repo,
            keychain: keychain
        )
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
        XCTAssertFalse(restarted.runtime.relayDataWasDeleted)
        let blockedLink = await restarted.runtime.startGitHubLink()
        XCTAssertNil(blockedLink)
        XCTAssertEqual(api.authorizationCount, 1, "A pending deletion must not reopen relay authorization")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: barrierKey))
        XCTAssertEqual(keychain.value(for: stateKey), "pending")

        keychain.allowSave(for: credentialKey)
        keychain.allowLoad(for: credentialKey)
        await restarted.runtime.start()
        XCTAssertEqual(api.installationDeletionCount, 1)
        XCTAssertEqual(keychain.value(for: stateKey), "completed")
        XCTAssertTrue(restarted.runtime.relayDataWasDeleted)
        XCTAssertFalse(restarted.runtime.hasRelayConsent)
    }

    @MainActor
    func testPremiumRuntimeRestoresDeletionCredentialAfterInactiveRestart() async throws {
        let api = ControllablePremiumRelayAPI()
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }
        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)

        let restarted = await PremiumRuntimeTestHarness.make(
            api: api,
            installationID: harness.installationID,
            repo: harness.provider.repo,
            activeEntitlement: false
        )
        XCTAssertTrue(restarted.runtime.canDeleteRelayData)
        await restarted.runtime.deleteRelayData()
        XCTAssertEqual(api.installationDeletionCount, 1)
        XCTAssertFalse(restarted.runtime.canDeleteRelayData)
    }

    @MainActor
    func testPremiumRuntimeDeletionBarrierRejectsInFlightRegistrationAndNewToken() async throws {
        let firstRegistrationStarted = expectation(description: "registration started")
        let firstRegistrationGate = AsyncGate()
        let deletionStarted = expectation(description: "installation deletion started")
        let deletionGate = AsyncGate()
        let api = ControllablePremiumRelayAPI(
            firstRegistrationStarted: firstRegistrationStarted,
            firstRegistrationGate: firstRegistrationGate,
            deletionStarted: deletionStarted,
            deletionGate: deletionGate
        )
        let harness = await PremiumRuntimeTestHarness.make(api: api)
        defer { harness.cleanup() }

        let linkURL = await harness.runtime.startGitHubLink()
        XCTAssertNotNil(linkURL)
        let consentKey = "premium.relay-consent.\(harness.installationID.uuidString)"
        XCTAssertTrue(UserDefaults.standard.bool(forKey: consentKey))
        XCTAssertTrue(harness.runtime.entitlementStore.state.isActive)
        harness.runtime.didRegister(token: Data(repeating: 0x33, count: 32))
        await fulfillment(of: [firstRegistrationStarted], timeout: 2)
        let deletion = Task { @MainActor in await harness.runtime.deleteRelayData() }
        await fulfillment(of: [deletionStarted], timeout: 2)
        harness.runtime.didRegister(token: Data(repeating: 0x44, count: 32))
        await firstRegistrationGate.open()
        await deletionGate.open()
        await deletion.value
        for _ in 0..<20 { await Task.yield() }

        XCTAssertFalse(harness.runtime.hasRelayConsent)
        XCTAssertFalse(harness.runtime.isRegistered)
        XCTAssertEqual(api.registrationRequests.map(\.token), [String(repeating: "33", count: 32)])
        XCTAssertTrue(api.deviceDeletionRequests.isEmpty)
        XCTAssertEqual(api.installationDeletionCount, 1)
        XCTAssertEqual(harness.registrar.unregisterCount, 1)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @escaping @MainActor () -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() && clock.now < deadline {
            await Task.yield()
        }
        XCTAssertTrue(condition(), "Timed out waiting for asynchronous condition")
    }

    @MainActor
    func testBackgroundCoordinatorGatesAndRecordsTypedResults() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        var repo = fixture.repoConfig
        repo.assist = RepoAssistSettings(enabled: true, channel: "channel_12345678", selectedBranch: "main")
        let provider = FakeAssistRepositoryProvider(repo: repo, repository: fixture.repository)
        let conditions = FakeAssistConditions(BackgroundSyncConditions(isWiFi: true, isExternalPower: true))
        let coordinator = BackgroundSyncCoordinator(entitlementIsActive: { true }, repositoryProvider: provider, conditionsProvider: conditions)

        let result = await coordinator.handlePush([
            "aps": ["content-available": 1], "channel": "channel_12345678", "hint": "event-12345678"
        ])
        XCTAssertEqual(result, .completed(.upToDate(branch: "main", commitSHA: repo.gitState.commitSHA)))
        XCTAssertEqual(provider.repo.assist.health.kind, .upToDate)
        XCTAssertEqual(fixture.repository.executePullOnlyCallCount, 1)
        XCTAssertTrue(fixture.repository.stagedPaths.isEmpty)
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 0)
        XCTAssertTrue(fixture.repository.commitAndPushMessages.isEmpty)
        XCTAssertEqual(fixture.repository.pullRebaseCallCount, 0)
        XCTAssertEqual(fixture.repository.continueRebaseCallCount, 0)
        XCTAssertEqual(fixture.repository.mergeBranchCallCount, 0)
        XCTAssertEqual(fixture.repository.completeMergeCallCount, 0)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0)
        XCTAssertTrue(fixture.repository.pushedTagNames.isEmpty)
        XCTAssertTrue(fixture.repository.resolvedConflicts.isEmpty)
        let duplicate = await coordinator.handlePush([
            "aps": ["content-available": 1], "channel": "channel_12345678", "hint": "event-12345678"
        ])
        XCTAssertEqual(duplicate, .ignored)

        provider.repo.assist.networkPolicy = .wifiOnly
        await conditions.set(BackgroundSyncConditions(isWiFi: false, isExternalPower: true))
        let wifiDeferred = await coordinator.reconcile(repoID: repo.id)
        XCTAssertEqual(wifiDeferred, .deferred("Waiting for Wi-Fi."))
        provider.repo.assist.networkPolicy = .any
        provider.repo.assist.selectedBranch = "notes"
        let branchResult = await coordinator.reconcile(repoID: repo.id)
        XCTAssertEqual(branchResult, .completed(.wrongBranch(expected: "notes", actual: "main")))
        XCTAssertEqual(provider.repo.assist.health.attention, .wrongBranch)

        let inactive = BackgroundSyncCoordinator(entitlementIsActive: { false }, repositoryProvider: provider, conditionsProvider: conditions)
        let inactiveResult = await inactive.reconcile(repoID: repo.id)
        XCTAssertEqual(inactiveResult, .ignored)
    }

    @MainActor
    func testBackgroundCoordinatorMapsAllAttentionOutcomesAndPreservesLastSuccess() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        var repo = fixture.repoConfig
        let successDate = Date(timeIntervalSince1970: 1_700_000_000)
        repo.assist = RepoAssistSettings(
            enabled: true,
            channel: "channel_12345678",
            selectedBranch: "main",
            health: RepoAssistHealth(kind: .upToDate, lastAttemptDate: successDate, lastSuccessDate: successDate, commitSHA: repo.gitState.commitSHA)
        )
        let provider = FakeAssistRepositoryProvider(repo: repo, repository: fixture.repository)
        let conditions = FakeAssistConditions(.init(isWiFi: true, isExternalPower: true))
        let coordinator = BackgroundSyncCoordinator(entitlementIsActive: { true }, repositoryProvider: provider, conditionsProvider: conditions)

        let cases: [(Result<PullExecutionResult, Error>, RepoAssistAttention, RepoAssistHealthKind)] = [
            (.success(.init(plan: .init(action: .blockedByLocalChanges, branch: "main", localCommitSHA: "a", remoteCommitSHA: "b", hasLocalChanges: true, aheadBy: 0, behindBy: 1), pullResult: nil)), .localChanges, .attention),
            (.success(.init(plan: .init(action: .diverged, branch: "main", localCommitSHA: "a", remoteCommitSHA: "b", hasLocalChanges: false, aheadBy: 1, behindBy: 1), pullResult: nil)), .diverged, .attention),
            (.success(.init(plan: .init(action: .remoteBranchMissing, branch: "main", localCommitSHA: "a", remoteCommitSHA: "", hasLocalChanges: false, aheadBy: 0, behindBy: 0), pullResult: nil)), .remoteBranchMissing, .attention),
            (.failure(LocalGitError.authenticationFailed("Authentication required.")), .authenticationOrTrust, .attention),
            (.failure(LocalGitError.wrongBranch(expected: "main", actual: "notes")), .wrongBranch, .attention),
            (.failure(LocalGitError.notCloned), .unavailable, .attention),
            (.failure(LocalGitError.fetchFailed("network down")), .failed, .failed),
        ]

        for (result, attention, kind) in cases {
            fixture.repository.executePullOnlyResult = result
            _ = await coordinator.reconcile(repoID: repo.id)
            XCTAssertEqual(provider.repo.assist.health.kind, kind)
            XCTAssertEqual(provider.repo.assist.health.attention, attention)
            XCTAssertEqual(provider.repo.assist.health.lastSuccessDate, successDate)
            XCTAssertEqual(provider.repo.assist.health.commitSHA, repo.gitState.commitSHA)
        }
    }

    func testLocalGitPullOnlySafeCheckoutPreservesWriteArrivingAfterFinalStatusRead() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-PullOnlyCheckoutRace")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-PullOnlyCheckoutRace-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let fileURL = repoURL.appendingPathComponent("README.md")
        let setup = LocalGitService(localURL: repoURL)
        try "base\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        _ = try await setup.commitLocal(message: "Base", authorName: "Tests", authorEmail: "tests@example.com")
        let baseSHA = try await setup.repoInfo().commitSHA
        try "remote\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        let remoteSHA = try await setup.commitLocal(message: "Remote", authorName: "Tests", authorEmail: "tests@example.com")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: remoteSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: remoteSHA)
        try checkoutHeadTree(repoURL: repoURL)
        try await setup.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")
        let service = LocalGitService(localURL: repoURL, pullOnlyBeforeCheckout: {
            try? "external write\n".write(to: fileURL, atomically: true, encoding: .utf8)
        })

        let execution = try await service.executePullOnly(pat: "", expectedBranch: "main")

        XCTAssertEqual(execution.plan.action, .blockedByLocalChanges)
        XCTAssertNil(execution.pullResult)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "external write\n")
        let finalInfo = try await service.repoInfo()
        XCTAssertEqual(finalInfo.commitSHA, baseSHA)
    }

    func testLocalGitPullOnlyDoesNotOverwriteBranchAdvancedAfterAncestryValidation() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-PullOnlyRefRace")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-PullOnlyRefRace-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let fileURL = repoURL.appendingPathComponent("README.md")
        let setup = LocalGitService(localURL: repoURL)

        try "base\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        _ = try await setup.commitLocal(message: "Base", authorName: "Tests", authorEmail: "tests@example.com")
        let baseSHA = try await setup.repoInfo().commitSHA

        try "remote\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        let remoteSHA = try await setup.commitLocal(message: "Remote", authorName: "Tests", authorEmail: "tests@example.com")

        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: remoteSHA)
        try checkoutHeadTree(repoURL: repoURL)
        try "concurrent\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        let concurrentSHA = try await setup.commitLocal(message: "Concurrent", authorName: "Tests", authorEmail: "tests@example.com")

        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: remoteSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: remoteSHA)
        try checkoutHeadTree(repoURL: repoURL)
        try await setup.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")
        let service = LocalGitService(localURL: repoURL, pullOnlyBeforeCheckout: {
            try? setLocalBranchRef(repoURL: repoURL, branch: "main", sha: concurrentSHA)
        })

        do {
            _ = try await service.executePullOnly(pat: "", expectedBranch: "main")
            XCTFail("Expected a concurrent branch update to abort the fast-forward")
        } catch LocalGitError.pullDiverged {
            // The external commit remains authoritative; automation fails closed.
        }

        let finalInfo = try await service.repoInfo()
        XCTAssertEqual(finalInfo.commitSHA, concurrentSHA)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "base\n")
        XCTAssertNotEqual(finalInfo.commitSHA, remoteSHA)

        // The same transaction path still performs an ordinary clean
        // fast-forward once the fixture is restored to the expected base.
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: remoteSHA)
        try checkoutHeadTree(repoURL: repoURL)
        let successful = try await LocalGitService(localURL: repoURL).executePullOnly(pat: "", expectedBranch: "main")
        XCTAssertEqual(successful.plan.action, .fastForward)
        XCTAssertEqual(successful.pullResult?.updated, true)
        XCTAssertEqual(successful.pullResult?.newCommitSHA, remoteSHA)
        let successfulInfo = try await setup.repoInfo()
        XCTAssertEqual(successfulInfo.commitSHA, remoteSHA)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "remote\n")
    }

    func testLocalGitFastForwardNamesALeftoverRefLockAndLeavesTheVaultAlone() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LeftoverRefLock")
        defer { try? FileManager.default.removeItem(at: repoURL) }
        let originURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-LeftoverRefLock-Origin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: originURL) }
        let fileURL = repoURL.appendingPathComponent("README.md")
        let setup = LocalGitService(localURL: repoURL)

        try "base\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        _ = try await setup.commitLocal(message: "Base", authorName: "Tests", authorEmail: "tests@example.com")
        let baseSHA = try await setup.repoInfo().commitSHA
        try "remote\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try await setup.stage(path: "README.md")
        let remoteSHA = try await setup.commitLocal(message: "Remote", authorName: "Tests", authorEmail: "tests@example.com")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: remoteSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: remoteSHA)
        try checkoutHeadTree(repoURL: repoURL)
        try await setup.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")

        // What a pull cut off while it held its ref locks leaves behind.
        for name in ["HEAD.lock", "refs/heads/main.lock"] {
            let lock = repoURL.appendingPathComponent(".git/\(name)")
            try Data().write(to: lock)
            do {
                _ = try await LocalGitService(localURL: repoURL).executePullOnly(pat: "", expectedBranch: "main")
                XCTFail("Expected the leftover \(name) to stop the fast-forward")
            } catch let error as LocalGitError {
                guard case .libgit2(let detail) = error else { return XCTFail("Unexpected error: \(error)") }
                // Named by the ref alone: no folder path, and never "unknown".
                XCTAssertTrue(detail.hasSuffix("failed to lock '\(name)'"), detail)
                XCTAssertFalse(detail.contains(repoURL.path), detail)
                XCTAssertEqual(SyncFailure.classify(error), .clearStaleLock)
            }
            // Nothing moved: the note, the branch and the lock are as they were.
            XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "base\n")
            let blockedInfo = try await setup.repoInfo()
            XCTAssertEqual(blockedInfo.commitSHA, baseSHA)
            try FileManager.default.removeItem(at: lock)
        }

        // With the leftovers gone the same pull goes through.
        let pulled = try await LocalGitService(localURL: repoURL).executePullOnly(pat: "", expectedBranch: "main")
        XCTAssertEqual(pulled.pullResult?.newCommitSHA, remoteSHA)
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "remote\n")
    }

    /// libgit2 keeps its last error per thread. Git work runs off the main
    /// thread, so the message must be read there too, not on the main actor.
    func testLocalGitErrorCarriesTheMessageFromTheThreadThatFailed() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-NoRepository-\(UUID().uuidString)", isDirectory: true)
        do {
            _ = try await LocalGitService(localURL: missing).pullFastForward(branch: "main", pat: "")
            XCTFail("Expected opening a missing repository to fail")
        } catch let error as LocalGitError {
            guard case .libgit2(let detail) = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertTrue(detail.hasPrefix("Open repo: "), detail)
            XCTAssertTrue(detail.contains(missing.lastPathComponent), detail)
        }
    }

    func testLocalGitPullOnlyRestoresLFSPointerStubWhenAlreadyUpToDate() async throws {
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-PullOnlyLFSRestore")
        let originURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-PullOnlyLFSRestore-Origin-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: repoURL)
            try? FileManager.default.removeItem(at: originURL)
        }

        try "*.pdf filter=lfs diff=lfs merge=lfs -text\n".write(
            to: repoURL.appendingPathComponent(".gitattributes"),
            atomically: true,
            encoding: .utf8
        )
        let fileURL = repoURL.appendingPathComponent("Manual.pdf")
        let realData = Data("%PDF-1.7\nrestorable attachment\n".utf8)
        try realData.write(to: fileURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll()
        let commitSHA = try await service.commitLocal(
            message: "Add LFS attachment",
            authorName: "Tests",
            authorEmail: "tests@example.com"
        )
        let pointerData = try XCTUnwrap(headTreeBlobData(repoURL: repoURL, path: "Manual.pdf"))
        XCTAssertNotNil(GitLFSPointer(data: pointerData))
        try pointerData.write(to: fileURL)

        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: commitSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: commitSHA, remoteSHA: commitSHA)
        try await service.setRemoteURL(name: "origin", url: "file://localhost\(originURL.path)")

        let execution = try await service.executePullOnly(pat: "", expectedBranch: "main")

        XCTAssertEqual(execution.plan.action, .upToDate)
        XCTAssertEqual(try Data(contentsOf: fileURL), realData)
    }

    func testPullPlanClassifierDistinguishesFastForwardBlockedAndDiverged() {
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 0, behind: 3, hasLocalChanges: false),
            .fastForward
        )
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 0, behind: 1, hasLocalChanges: true),
            .blockedByLocalChanges
        )
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 2, behind: 2, hasLocalChanges: false),
            .diverged
        )
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 4, behind: 0, hasLocalChanges: false),
            .upToDate
        )
        // A dirty tree blocks integration even when the branches diverged;
        // attempting the rebase would only fail later as a checkout conflict.
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 2, behind: 2, hasLocalChanges: true),
            .blockedByLocalChanges
        )
        // Ahead-only with local edits needs no integration at all.
        XCTAssertEqual(
            LocalGitService.classifyPullAction(ahead: 1, behind: 0, hasLocalChanges: true),
            .upToDate
        )
    }

    func testGitRemoteURLParsesGitHubSelfHostedAndSSHRemotes() {
        let gitHubShortcut = GitRemoteURL.parse("owner/repo")
        XCTAssertEqual(gitHubShortcut?.cloneURLString, "https://github.com/owner/repo.git")
        XCTAssertEqual(gitHubShortcut?.repoName, "repo")
        XCTAssertEqual(gitHubShortcut?.ownerName, "owner")
        XCTAssertEqual(gitHubShortcut?.isGitHub, true)

        let selfHosted = GitRemoteURL.parse("https://git.example.com/team/notes.git")
        XCTAssertEqual(selfHosted?.repoName, "notes")
        XCTAssertEqual(selfHosted?.ownerName, "team")
        XCTAssertEqual(selfHosted?.isGitHub, false)
        XCTAssertEqual(selfHosted?.cloneURLString, "https://git.example.com/team/notes.git")

        let ssh = GitRemoteURL.parse("git@git.example.com:team/notes.git")
        XCTAssertEqual(ssh?.repoName, "notes")
        XCTAssertEqual(ssh?.ownerName, "team")
        XCTAssertEqual(ssh?.username, "git")
        XCTAssertEqual(ssh?.isSSH, true)
    }

    func testGitRemoteCredentialsTransportPayloadRoundTripsAndSupportsLegacyPAT() {
        let placeholderPrivateKey = "-----BEGIN OPENSSH" + " PRIVATE KEY-----\nkey\n-----END OPENSSH PRIVATE KEY-----"
        let credentials = GitRemoteCredentials.sshKey(
            username: "git",
            privateKey: placeholderPrivateKey,
            publicKey: "ssh-ed25519 AAAA test",
            passphrase: "secret"
        )

        let decoded = GitRemoteCredentials.fromTransportPayload(credentials.transportPayload)
        XCTAssertEqual(decoded, credentials)

        let legacy = GitRemoteCredentials.fromTransportPayload("ghp_legacy")
        XCTAssertEqual(legacy.method, .gitHubPAT)
        XCTAssertEqual(legacy.username, "x-access-token")
        XCTAssertEqual(legacy.password, "ghp_legacy")
    }

    @MainActor
    func testAppStatePullBlockedByLocalChangesDoesNotMutateRepoState() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }

        fixture.repository.pullPlanResult = PullPlan(
            action: .blockedByLocalChanges,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "9999999999999999999999999999999999999999",
            hasLocalChanges: true,
            aheadBy: 0,
            behindBy: 1
        )

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        let completed = await appState.pull(repoID: fixture.repoConfig.id)

        XCTAssertTrue(completed, "Foreground pull preserves the legacy completed-classification contract")
        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, fixture.repoConfig.gitState.commitSHA)
        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .blockedByLocalChanges)
    }

    @MainActor
    func testAppStatePullFastForwardUpdatesCommitAndOutcome() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let newCommit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        fixture.repository.pullPlanResult = PullPlan(
            action: .fastForward,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: newCommit,
            hasLocalChanges: false,
            aheadBy: 0,
            behindBy: 1
        )
        fixture.repository.pullResult = .success(LocalPullResult(updated: true, newCommitSHA: newCommit))

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.pull(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, newCommit)
        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .fastForwarded)
    }

    @MainActor
    func testAppStatePushCurrentBranchPushesAheadCommitWithoutNewChanges() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "main",
            commitSHA: fixture.repoConfig.gitState.commitSHA,
            changeCount: 0,
            syncState: .upToDate,
            statusEntries: []
        )

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]
        appState.syncStateByRepo[fixture.repoConfig.id] = .ahead

        let succeeded = await appState.pushCurrentBranch(repoID: fixture.repoConfig.id)

        XCTAssertTrue(succeeded)
        XCTAssertTrue(fixture.repository.didPushCurrentBranch)
        XCTAssertEqual(appState.syncStateByRepo[fixture.repoConfig.id], .upToDate)
    }

    func testSSHHostKeyTrustRequestFormatsUnknownAndChangedHostMessages() {
        let unknown = SSHHostKeyTrustRequest(
            repoID: UUID(),
            operation: .clone,
            trustError: .unknownHostKey(host: "forgejo.lan", port: 2222, fingerprint: "SHA256:unknown")
        )
        XCTAssertEqual(unknown.title, "Trust SSH Host?")
        XCTAssertEqual(unknown.confirmButtonTitle, "Trust Host")
        XCTAssertEqual(unknown.host, "forgejo.lan")
        XCTAssertEqual(unknown.port, 2222)
        XCTAssertEqual(unknown.fingerprintToTrust, "SHA256:unknown")
        XCTAssertTrue(unknown.message.contains("forgejo.lan:2222"))
        XCTAssertTrue(unknown.message.contains("SHA256:unknown"))
        XCTAssertTrue(unknown.message.contains("Only trust it"))

        let changed = SSHHostKeyTrustRequest(
            repoID: UUID(),
            operation: .pull,
            trustError: .changedHostKey(
                host: "forgejo.lan",
                port: 22,
                expectedFingerprint: "SHA256:old",
                actualFingerprint: "SHA256:new"
            )
        )
        XCTAssertEqual(changed.title, "SSH Host Key Changed")
        XCTAssertEqual(changed.confirmButtonTitle, "Trust New Key")
        XCTAssertEqual(changed.host, "forgejo.lan")
        XCTAssertEqual(changed.port, 22)
        XCTAssertEqual(changed.fingerprintToTrust, "SHA256:new")
        XCTAssertTrue(changed.message.contains("Previously trusted"))
        XCTAssertTrue(changed.message.contains("SHA256:old"))
        XCTAssertTrue(changed.message.contains("SHA256:new"))
        XCTAssertTrue(changed.message.contains("Do not trust"))
    }

    @MainActor
    func testAppStateCloneUnknownSSHHostKeyPromptsInsteadOfShowingGenericError() async throws {
        let repoInfo = LocalRepoInfo(branch: "main", commitSHA: "1111111111111111111111111111111111111111", changeCount: 0)
        let repository = FakeGitRepository(repoInfoResult: repoInfo)
        repository.hasGitDirectoryValue = false
        let trustError = GitLFSSSHHostKeyTrustError.unknownHostKey(
            host: "forgejo.example.com",
            port: 22,
            fingerprint: "SHA256:clone-unknown"
        )
        repository.cloneResults = [.failure(LocalGitError.sshHostKeyTrustRequired(trustError))]
        let repo = RepoConfig(
            repoURL: "git@forgejo.example.com:team/notes.git",
            branch: "main",
            authorName: "Test User",
            authorEmail: "test@example.com",
            vaultFolderName: "SyncMD-SSHHostKey-\(UUID().uuidString)",
            authMethod: .sshKey,
            authUsername: "git"
        )
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let appState = AppState(
            gitRepositoryFactory: { _ in repository },
            sshHostKeyTrustStore: GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL),
            loadPersistedState: false
        )
        appState.repos = [repo]

        await appState.clone(repoID: repo.id)

        XCTAssertEqual(repository.cloneRemoteURLs, ["git@forgejo.example.com:team/notes.git"])
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.repoID, repo.id)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.operation, .clone)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.trustError, trustError)
        XCTAssertFalse(appState.showError)
        XCTAssertNil(appState.lastError)
    }

    @MainActor
    func testTrustingPendingSSHHostKeyPersistsFingerprintAndRetriesClone() async throws {
        let repoInfo = LocalRepoInfo(branch: "main", commitSHA: "2222222222222222222222222222222222222222", changeCount: 0)
        let repository = FakeGitRepository(repoInfoResult: repoInfo)
        repository.hasGitDirectoryValue = false
        let trustedFingerprint = "SHA256:clone-trusted-\(UUID().uuidString)"
        let trustError = GitLFSSSHHostKeyTrustError.unknownHostKey(
            host: "forgejo-retry.example.com",
            port: 2222,
            fingerprint: trustedFingerprint
        )
        let clonedCommit = "3333333333333333333333333333333333333333"
        repository.cloneResults = [
            .failure(LocalGitError.sshHostKeyTrustRequired(trustError)),
            .success(LocalCloneResult(commitSHA: clonedCommit, branch: "main", fileCount: 7))
        ]
        let repo = RepoConfig(
            repoURL: "ssh://git@forgejo-retry.example.com:2222/team/notes.git",
            branch: "main",
            authorName: "Test User",
            authorEmail: "test@example.com",
            vaultFolderName: "SyncMD-SSHHostKey-Retry-\(UUID().uuidString)",
            authMethod: .sshKey,
            authUsername: "git"
        )
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let trustStore = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        let appState = AppState(
            gitRepositoryFactory: { _ in repository },
            sshHostKeyTrustStore: trustStore,
            loadPersistedState: false
        )
        appState.repos = [repo]

        await appState.clone(repoID: repo.id)
        XCTAssertNotNil(appState.pendingSSHHostKeyTrustRequest)

        await appState.trustPendingSSHHostKeyAndRetry()

        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertEqual(repository.cloneRemoteURLs.count, 2)
        XCTAssertEqual(trustStore.trustedFingerprint(forHost: "forgejo-retry.example.com", port: 2222), trustedFingerprint)
        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, clonedCommit)
        XCTAssertFalse(appState.showError)
    }

    @MainActor
    func testCancelPendingSSHHostKeyTrustDoesNotPersistOrRetry() async throws {
        let repoInfo = LocalRepoInfo(branch: "main", commitSHA: "4444444444444444444444444444444444444444", changeCount: 0)
        let repository = FakeGitRepository(repoInfoResult: repoInfo)
        repository.hasGitDirectoryValue = false
        let trustError = GitLFSSSHHostKeyTrustError.unknownHostKey(
            host: "forgejo-cancel.example.com",
            port: 22,
            fingerprint: "SHA256:cancelled"
        )
        repository.cloneResults = [.failure(LocalGitError.sshHostKeyTrustRequired(trustError))]
        let repo = RepoConfig(
            repoURL: "git@forgejo-cancel.example.com:team/notes.git",
            branch: "main",
            authorName: "Test User",
            authorEmail: "test@example.com",
            vaultFolderName: "SyncMD-SSHHostKey-Cancel-\(UUID().uuidString)",
            authMethod: .sshKey,
            authUsername: "git"
        )
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let trustStore = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        let appState = AppState(
            gitRepositoryFactory: { _ in repository },
            sshHostKeyTrustStore: trustStore,
            loadPersistedState: false
        )
        appState.repos = [repo]

        await appState.clone(repoID: repo.id)
        appState.cancelPendingSSHHostKeyTrust()

        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertEqual(repository.cloneRemoteURLs.count, 1)
        XCTAssertNil(trustStore.trustedFingerprint(forHost: "forgejo-cancel.example.com", port: 22))
    }

    @MainActor
    func testAppStatePullSSHHostKeyFailurePromptsAndRetryUsesTrustedFingerprint() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let trustError = GitLFSSSHHostKeyTrustError.unknownHostKey(
            host: "forgejo-pull.example.com",
            port: 22,
            fingerprint: "SHA256:pull"
        )
        fixture.repository.pullPlanError = LocalGitError.sshHostKeyTrustRequired(trustError)
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let trustStore = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            sshHostKeyTrustStore: trustStore,
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        let firstResult = await appState.pull(repoID: fixture.repoConfig.id)
        XCTAssertFalse(firstResult)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.operation, .pull)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.trustError, trustError)
        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .failed)

        fixture.repository.pullPlanError = nil
        fixture.repository.pullPlanResult = PullPlan(
            action: .upToDate,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: fixture.repoConfig.gitState.commitSHA,
            hasLocalChanges: false,
            aheadBy: 0,
            behindBy: 0
        )
        await appState.trustPendingSSHHostKeyAndRetry()

        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 2)
        XCTAssertEqual(trustStore.trustedFingerprint(forHost: "forgejo-pull.example.com", port: 22), "SHA256:pull")
        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .upToDate)
    }

    @MainActor
    func testAppStatePushCurrentBranchSSHHostKeyFailurePromptsAndRetry() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let trustError = GitLFSSSHHostKeyTrustError.changedHostKey(
            host: "forgejo-push.example.com",
            port: 2200,
            expectedFingerprint: "SHA256:old-push",
            actualFingerprint: "SHA256:new-push"
        )
        fixture.repository.pushCurrentBranchResult = .failure(LocalGitError.sshHostKeyTrustRequired(trustError))
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "main",
            commitSHA: fixture.repoConfig.gitState.commitSHA,
            changeCount: 0,
            syncState: .upToDate,
            statusEntries: []
        )
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let trustStore = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            sshHostKeyTrustStore: trustStore,
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]
        appState.syncStateByRepo[fixture.repoConfig.id] = .ahead

        let firstResult = await appState.pushCurrentBranch(repoID: fixture.repoConfig.id)
        XCTAssertFalse(firstResult)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.operation, .pushCurrentBranch)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.trustError, trustError)

        fixture.repository.pushCurrentBranchResult = .success(())
        await appState.trustPendingSSHHostKeyAndRetry()

        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 2)
        XCTAssertEqual(trustStore.trustedFingerprint(forHost: "forgejo-push.example.com", port: 2200), "SHA256:new-push")
        XCTAssertEqual(appState.syncStateByRepo[fixture.repoConfig.id], .upToDate)
    }

    @MainActor
    func testAppStateCommitAndPushSSHHostKeyFailurePreservesCommitMessageOnRetry() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        let trustError = GitLFSSSHHostKeyTrustError.unknownHostKey(
            host: "forgejo-commit-push.example.com",
            port: 22,
            fingerprint: "SHA256:commit-push"
        )
        fixture.repository.commitAndPushResult = .failure(LocalGitError.sshHostKeyTrustRequired(trustError))
        let trustURL = FileManager.default.temporaryDirectory.appendingPathComponent("SyncMD-Trust-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }
        let trustStore = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            sshHostKeyTrustStore: trustStore,
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        let firstResult = await appState.push(repoID: fixture.repoConfig.id, message: "sync notes")
        XCTAssertFalse(firstResult)
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.operation, .pushCommit(message: "sync notes"))
        XCTAssertEqual(appState.pendingSSHHostKeyTrustRequest?.trustError, trustError)
        XCTAssertEqual(fixture.repository.commitAndPushMessages, ["sync notes"])

        fixture.repository.commitAndPushResult = .success(LocalPushResult(commitSHA: "5555555555555555555555555555555555555555"))
        await appState.trustPendingSSHHostKeyAndRetry()

        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertEqual(fixture.repository.commitAndPushMessages, ["sync notes", "sync notes"])
        XCTAssertEqual(trustStore.trustedFingerprint(forHost: "forgejo-commit-push.example.com", port: 22), "SHA256:commit-push")
        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, "5555555555555555555555555555555555555555")
    }

    @MainActor
    func testAppStateNonSSHHostKeyErrorsStillShowRegularErrorAlert() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanError = LocalGitError.fetchFailed("network down")
        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        let result = await appState.pull(repoID: fixture.repoConfig.id)

        XCTAssertFalse(result)
        XCTAssertNil(appState.pendingSSHHostKeyTrustRequest)
        XCTAssertTrue(appState.showError)
        XCTAssertEqual(appState.lastError, LocalGitError.fetchFailed("network down").localizedDescription)
    }

    @MainActor
    func testAppStatePullWithRebaseUpdatesCommitAndOutcome() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let rebasedCommit = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 1
        )
        fixture.repository.rebaseResult = .success(LocalPullResult(updated: true, newCommitSHA: rebasedCommit))

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.pullWithRebase(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, rebasedCommit)
        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .rebased)
    }

    @MainActor
    func testAppStatePullWithRebaseConflictStoresOutcome() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        fixture.repository.pullPlanResult = PullPlan(
            action: .diverged,
            branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 1
        )
        fixture.repository.rebaseResult = .failure(LocalGitError.rebaseConflictsDetected)
        fixture.repository.conflictSessionResult = ConflictSession(kind: .rebase, unmergedPaths: ["README.md"])

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.pullWithRebase(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.pullOutcomeByRepo[fixture.repoConfig.id]?.kind, .rebaseConflicts)
        XCTAssertEqual(appState.conflictSessionByRepo[fixture.repoConfig.id]?.kind, .rebase)
    }

    @MainActor
    func testAppStateLoadUnifiedDiffStoresDiffByRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }

        let expectedDiff = UnifiedDiffResult(
            files: [
                GitFileDiff(
                    path: "Inbox.md",
                    oldPath: "Inbox.md",
                    newPath: "Inbox.md",
                    changeType: .modified,
                    isBinary: false,
                    patch: "diff --git a/Inbox.md b/Inbox.md\n"
                )
            ],
            rawPatch: "diff --git a/Inbox.md b/Inbox.md\n"
        )
        fixture.repository.diffResult = expectedDiff

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadUnifiedDiff(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.diffByRepo[fixture.repoConfig.id], expectedDiff)
    }

    @MainActor
    func testAppStateLoadCommitHistoryStoresAndPaginatesByRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let pageData = [
            GitCommitSummary(
                oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                shortOID: "aaaaaaa",
                message: "Third",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                authoredDate: Date(timeIntervalSince1970: 300)
            ),
            GitCommitSummary(
                oid: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                shortOID: "bbbbbbb",
                message: "Second",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                authoredDate: Date(timeIntervalSince1970: 200)
            ),
            GitCommitSummary(
                oid: "cccccccccccccccccccccccccccccccccccccccc",
                shortOID: "ccccccc",
                message: "First",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                authoredDate: Date(timeIntervalSince1970: 100)
            )
        ]

        fixture.repository.commitHistoryResult = pageData

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadCommitHistory(repoID: fixture.repoConfig.id, pageSize: 2, reset: true)

        XCTAssertEqual(appState.commitHistoryByRepo[fixture.repoConfig.id]?.map(\.oid), [
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        ])
        XCTAssertEqual(appState.commitHistoryHasMoreByRepo[fixture.repoConfig.id], true)

        await appState.loadCommitHistory(repoID: fixture.repoConfig.id, pageSize: 2, reset: false)

        XCTAssertEqual(appState.commitHistoryByRepo[fixture.repoConfig.id]?.count, 3)
        XCTAssertEqual(appState.commitHistoryHasMoreByRepo[fixture.repoConfig.id], false)
    }

    @MainActor
    func testAppStateSaveApplyPopStashDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.saveStash(repoID: fixture.repoConfig.id, message: "WIP", includeUntracked: true)
        await appState.applyStash(repoID: fixture.repoConfig.id, index: 0, reinstateIndex: false)
        await appState.popStash(repoID: fixture.repoConfig.id, index: 0, reinstateIndex: false)

        XCTAssertEqual(fixture.repository.savedStashes.count, 1)
        XCTAssertEqual(fixture.repository.savedStashes.first?.message, "WIP")
        XCTAssertEqual(fixture.repository.appliedStashIndices, [0])
        XCTAssertEqual(fixture.repository.poppedStashIndices, [0])
    }

    @MainActor
    func testAppStateTagLifecycleDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        // Create lightweight
        await appState.createTag(repoID: fixture.repoConfig.id, name: "v1.0")
        XCTAssertEqual(fixture.repository.createdTags.count, 1)
        XCTAssertEqual(fixture.repository.createdTags.first?.name, "v1.0")
        XCTAssertNil(fixture.repository.createdTags.first?.message)

        // Create annotated
        await appState.createTag(repoID: fixture.repoConfig.id, name: "v2.0", message: "Release 2")
        XCTAssertEqual(fixture.repository.createdTags.count, 2)
        XCTAssertEqual(fixture.repository.createdTags[1].message, "Release 2")

        // Push
        await appState.pushTag(repoID: fixture.repoConfig.id, name: "v1.0")
        XCTAssertEqual(fixture.repository.pushedTagNames, ["v1.0"])

        // Delete
        await appState.deleteTag(repoID: fixture.repoConfig.id, name: "v1.0")
        XCTAssertEqual(fixture.repository.deletedTagNames, ["v1.0"])
    }

    @MainActor
    func testAppStateLoadTagsStoresTagsByRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        fixture.repository.tagsResult = [
            GitTag(name: "refs/tags/v1.0", oid: "aabb", kind: .lightweight, message: nil, targetOID: "ccdd"),
            GitTag(name: "refs/tags/v2.0", oid: "eeff", kind: .annotated, message: "Release 2", targetOID: "1122")
        ]

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadTags(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.tagsByRepo[fixture.repoConfig.id]?.count, 2)
        XCTAssertEqual(appState.tagsByRepo[fixture.repoConfig.id]?.first?.shortName, "v1.0")
    }

    @MainActor
    func testAppStateDropStashDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        fixture.repository.stashEntriesResult = [
            GitStashEntry(index: 0, oid: "aabbcc", message: "WIP: feature")
        ]

        await appState.dropStash(repoID: fixture.repoConfig.id, index: 0)

        XCTAssertEqual(fixture.repository.droppedStashIndices, [0])
        XCTAssertTrue(fixture.repository.stashEntriesResult.isEmpty)
    }

    @MainActor
    func testAppStateLoadCommitDetailStoresByRepoAndOID() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let oid = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        fixture.repository.commitDetailResultByOID[oid] = GitCommitDetail(
            oid: oid,
            message: "Add README",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com",
            authoredDate: Date(timeIntervalSince1970: 100),
            committerName: "SyncMD Tests",
            committerEmail: "tests@example.com",
            committedDate: Date(timeIntervalSince1970: 100),
            parentOIDs: [],
            changedFiles: [
                GitCommitFileChange(path: "README.md", oldPath: nil, newPath: "README.md", changeType: .added)
            ]
        )

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadCommitDetail(repoID: fixture.repoConfig.id, oid: oid)

        XCTAssertEqual(appState.commitDetailByRepo[fixture.repoConfig.id]?[oid]?.message, "Add README")
    }

    @MainActor
    func testAppStateStageAndUnstageDelegateToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.stageFile(repoID: fixture.repoConfig.id, path: "Inbox.md")
        await appState.unstageFile(repoID: fixture.repoConfig.id, path: "Inbox.md")

        XCTAssertEqual(fixture.repository.stagedPaths, ["Inbox.md"])
        XCTAssertEqual(fixture.repository.unstagedPaths, ["Inbox.md"])
    }

    @MainActor
    func testAppStateLoadBranchesStoresInventoryByRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let expected = BranchInventory(
            local: [
                GitBranchInfo(
                    name: "refs/heads/main",
                    shortName: "main",
                    scope: .local,
                    isCurrent: true,
                    upstreamShortName: "origin/main",
                    aheadBy: 0,
                    behindBy: 0
                )
            ],
            remote: [
                GitBranchInfo(
                    name: "refs/remotes/origin/main",
                    shortName: "origin/main",
                    scope: .remote,
                    isCurrent: false,
                    upstreamShortName: nil,
                    aheadBy: nil,
                    behindBy: nil
                )
            ],
            detachedHeadOID: nil
        )

        fixture.repository.branchInventoryResult = expected

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadBranches(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.branchesByRepo[fixture.repoConfig.id], expected)
    }

    @MainActor
    func testAppStateCreateSwitchDeleteBranchDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.createBranch(repoID: fixture.repoConfig.id, name: "feature")
        await appState.switchBranch(repoID: fixture.repoConfig.id, name: "feature")
        await appState.deleteBranch(repoID: fixture.repoConfig.id, name: "feature")

        XCTAssertEqual(fixture.repository.createdBranches, ["feature"])
        XCTAssertEqual(fixture.repository.switchedBranches, ["feature"])
        XCTAssertEqual(fixture.repository.deletedBranches, ["feature"])
    }

    @MainActor
    func testAppStateMergeBranchUpdatesCommitFromResult() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let mergedSHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        fixture.repository.mergeResult = MergeResult(kind: .fastForwarded, sourceBranch: "feature", newCommitSHA: mergedSHA)

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.mergeBranch(repoID: fixture.repoConfig.id, from: "feature")

        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, mergedSHA)
    }

    @MainActor
    func testAppStateRevertCommitUpdatesCommitOnSuccessfulRevert() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let revertedSHA = "dddddddddddddddddddddddddddddddddddddddd"
        fixture.repository.revertResult = RevertResult(
            kind: .reverted,
            targetOID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            newCommitSHA: revertedSHA
        )

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.revertCommit(repoID: fixture.repoConfig.id, oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", message: "Revert")

        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, revertedSHA)
    }

    @MainActor
    func testAppStateCompleteMergeUpdatesCommitFromResult() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let finalizedSHA = "cccccccccccccccccccccccccccccccccccccccc"
        fixture.repository.mergeFinalizeResult = MergeFinalizeResult(newCommitSHA: finalizedSHA)

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.completeMerge(repoID: fixture.repoConfig.id, message: "Resolve merge")

        XCTAssertEqual(appState.repos.first?.gitState.commitSHA, finalizedSHA)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 0, "Completing a merge must stay local until Upload is chosen")
    }

    @MainActor
    func testAppStateAbortMergeDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.abortMerge(repoID: fixture.repoConfig.id)

        XCTAssertTrue(fixture.repository.didAbortMerge)
    }

    @MainActor
    func testAppStateLoadConflictSessionStoresByRepo() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        fixture.repository.conflictSessionResult = ConflictSession(
            kind: .merge,
            unmergedPaths: ["README.md", "notes/today.md"]
        )

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.loadConflictSession(repoID: fixture.repoConfig.id)

        XCTAssertEqual(appState.conflictSessionByRepo[fixture.repoConfig.id]?.kind, .merge)
        XCTAssertEqual(appState.conflictSessionByRepo[fixture.repoConfig.id]?.unmergedPaths, ["README.md", "notes/today.md"])
    }

    @MainActor
    func testAppStateResolveConflictFileDelegatesToGitRepository() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }

        fixture.repository.conflictSessionResult = ConflictSession(kind: .merge, unmergedPaths: ["README.md"])

        let appState = AppState(
            gitRepositoryFactory: { _ in fixture.repository },
            loadPersistedState: false
        )
        appState.repos = [fixture.repoConfig]

        await appState.resolveConflictFile(repoID: fixture.repoConfig.id, path: "README.md", strategy: .ours)

        XCTAssertEqual(fixture.repository.resolvedConflicts.count, 1)
        XCTAssertEqual(fixture.repository.resolvedConflicts.first?.path, "README.md")
        XCTAssertEqual(fixture.repository.resolvedConflicts.first?.strategy, .ours)
    }

    func testLocalGitServiceListBranchesReportsCurrentLocalBranch() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-BranchInventory-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let readme = repoURL.appendingPathComponent("README.md")
        try "# Branch Test\n".write(to: readme, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")

        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected.
        }

        let repoInfo = try await service.repoInfo()
        let inventory = try await service.listBranches()

        XCTAssertTrue(inventory.remote.isEmpty)
        XCTAssertTrue(inventory.local.contains(where: { $0.shortName == repoInfo.branch && $0.isCurrent }))
    }

    func testLocalGitServiceCommitAndPushReportsMissingAuthorEmail() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-MissingAuthorEmail")
        defer { try? fm.removeItem(at: repoURL) }

        let service = LocalGitService(localURL: repoURL)
        let readme = repoURL.appendingPathComponent("README.md")
        try "# Identity Test\n".write(to: readme, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")

        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: " ",
                pat: ""
            )
            XCTFail("Expected missing author email to be reported before libgit2 signature creation")
        } catch LocalGitError.invalidAuthorIdentity(let message) {
            XCTAssertTrue(message.contains("Author Email"), message)
        } catch {
            XCTFail("Expected invalidAuthorIdentity, got \(error)")
        }
    }

    func testLocalGitServiceCommitHistoryReturnsDeterministicPages() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-HistoryPages-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        for idx in 1...3 {
            try "commit \(idx)\n".write(to: file, atomically: true, encoding: .utf8)
            try await service.stage(path: "README.md")
            do {
                _ = try await service.commitAndPush(
                    message: "Commit \(idx)",
                    authorName: "SyncMD Tests",
                    authorEmail: "tests@example.com",
                    pat: ""
                )
            } catch {
                // Expected push failure; commit still created.
            }
        }

        let firstPage = try await service.commitHistory(limit: 2, skip: 0)
        let secondPage = try await service.commitHistory(limit: 2, skip: 2)

        XCTAssertEqual(firstPage.count, 2)
        XCTAssertEqual(secondPage.count, 1)
        XCTAssertEqual(firstPage.first?.message, "Commit 3")
        XCTAssertEqual(firstPage.last?.message, "Commit 2")
        XCTAssertEqual(secondPage.first?.message, "Commit 1")
    }

    func testLocalGitServiceCommitDetailIncludesParentAndChangedFiles() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-CommitDetail-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "initial\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure.
        }

        try "updated\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Update README",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure.
        }

        let latest = try await service.commitHistory(limit: 1, skip: 0)
        let oid = try XCTUnwrap(latest.first?.oid)

        let detail = try await service.commitDetail(oid: oid)
        XCTAssertEqual(detail.oid, oid)
        XCTAssertEqual(detail.message, "Update README")
        XCTAssertEqual(detail.parentOIDs.count, 1)
        XCTAssertTrue(detail.changedFiles.contains(where: { $0.path == "README.md" && $0.changeType == .modified }))
    }

    func testIndexEntryInAnotherUnicodeFormIsSavedNotStuckAsDeleted() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-UnicodeTwin-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        // Another tool committed the attachment under a decomposed (NFD) name;
        // the phone's disk and status see the precomposed (NFC) form.
        let nfd = "attachments/Brahmananda Swarupa/Pasted image caf\u{0065}\u{0301}.jpg"
        let nfc = nfd.precomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(nfd.utf8), Array(nfc.utf8))
        try fm.createDirectory(at: repoURL.appendingPathComponent("attachments/Brahmananda Swarupa"), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 1024).write(to: repoURL.appendingPathComponent(nfd))
        try "note\n".write(to: repoURL.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        let service = LocalGitService(localURL: repoURL)
        // Fresh repository: precomposeunicode is not set yet, so the raw NFD
        // bytes land in the index exactly as a desktop tool would write them.
        try await service.stage(path: nfd)
        try await service.stage(path: "Note.md")
        let base = try await service.commitLocal(message: "Base", authorName: "T", authorEmail: "t@example.com")

        // The first inspection turns on core.precomposeunicode; from then on
        // libgit2 sees the NFD index entry as missing from an NFC disk.
        var info = try await service.repoInfo()
        if info.statusEntries.isEmpty { info = try await service.repoInfo() }
        // Status must not report the same file twice under two spellings.
        XCTAssertEqual(Set(info.statusEntries.map(\.path)).count, info.statusEntries.count)
        XCTAssertEqual(info.statusEntries.count, 1, "\(info.statusEntries)")
        let entry = try XCTUnwrap(info.statusEntries.first)
        XCTAssertEqual(entry.path, nfc)
        XCTAssertEqual(entry.workTreeStatus, .renamed, "A file that is on disk is not deleted; its index name form is")
        XCTAssertEqual(entry.oldPath.map { Array($0.utf8) }, Array(nfd.utf8))

        // A normal save records the normalization once and the vault is clean.
        try await service.stageChanges(info.statusEntries, lfsAutoTrack: false)
        let next = try await service.commitLocal(message: "Normalize", authorName: "T", authorEmail: "t@example.com")
        XCTAssertNotEqual(next, base)
        let after = try await service.repoInfo()
        XCTAssertTrue(after.statusEntries.isEmpty, "\(after.statusEntries)")
        let detail = try await service.commitDetail(oid: next)
        XCTAssertFalse(detail.changedFiles.isEmpty)
    }

    func testStoredWorktreePathKeepsActualBytesForAutoNoteMoverRename() throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent(
            "SyncMD-AutoNoteMoverPath-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        let folderNFD = "attachments/Brahmananda Swarupa caf\u{0065}\u{0301}"
        let fileNFD = "dada-dada-dada caf\u{0065}\u{0301}.jpg"
        let rawPath = folderNFD + "/" + fileNFD
        let normalizedPath = rawPath.precomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(rawPath.utf8), Array(normalizedPath.utf8))

        try fm.createDirectory(
            at: repoURL.appendingPathComponent(folderNFD),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x7A, count: 128).write(to: repoURL.appendingPathComponent(rawPath))

        let resolved = try XCTUnwrap(
            LocalGitService.workdirStoredForm(of: normalizedPath, in: repoURL)
        )
        XCTAssertEqual(Array(resolved.utf8), Array(rawPath.utf8),
                       "Staging must use the filename bytes AutoNoteMover actually wrote")
    }

    func testFileProviderPhantomDeleteIsIgnoredOnlyWhenDiskMatchesIndexBlob() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent(
            "SyncMD-FileProviderIdentity-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }
        var initializedRepo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&initializedRepo, repoURL.path, 0), 0)
        if let initializedRepo { git_repository_free(initializedRepo) }

        let path = "attachments/Brahmananda Swarupa/3192491EF2DE176C274BB75DA10439AC--20260903-211241--cover.jpg"
        try fm.createDirectory(
            at: repoURL.appendingPathComponent("attachments/Brahmananda Swarupa"),
            withIntermediateDirectories: true
        )
        let original = Data(repeating: 0xA7, count: 434_763)
        try original.write(to: repoURL.appendingPathComponent(path))
        let service = LocalGitService(localURL: repoURL)
        try await service.stage(path: path)
        _ = try await service.commitLocal(message: "Seed", authorName: "T", authorEmail: "t@example.com")

        var repo: OpaquePointer?
        defer { if let repo { git_repository_free(repo) } }
        XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)
        var index: OpaquePointer?
        defer { if let index { git_index_free(index) } }
        XCTAssertEqual(git_repository_index(&index, repo), 0)
        XCTAssertTrue(LocalGitService.workdirFileMatchesIndexBlob(
            repo: repo, index: index, repositoryURL: repoURL, indexPath: path, diskPath: path
        ))

        try Data(repeating: 0xB8, count: original.count).write(to: repoURL.appendingPathComponent(path))
        XCTAssertFalse(LocalGitService.workdirFileMatchesIndexBlob(
            repo: repo, index: index, repositoryURL: repoURL, indexPath: path, diskPath: path
        ), "A real same-size edit must still be saved")
    }

    /// Every combination of on-disk spelling and index spelling must converge
    /// to a clean vault within a few save passes, never ping-pong.
    func testUnicodeSpellingMismatchesConvergeInsteadOfPingPonging() async throws {
        let nfd = "attachments/Brahmananda Swarupa/Pasted image caf\u{0065}\u{0301}.jpg"
        let nfc = nfd.precomposedStringWithCanonicalMapping
        let cases: [(disk: String, index: [String], label: String)] = [
            (nfd, [nfd], "disk NFD, index NFD"),
            (nfc, [nfd], "disk NFC, index NFD"),
            (nfd, [nfc], "disk NFD, index NFC"),
            (nfc, [nfc], "disk NFC, index NFC"),
            (nfd, [nfd, nfc], "disk NFD, index both"),
            (nfc, [nfd, nfc], "disk NFC, index both"),
        ]
        for testCase in cases {
            let fm = FileManager.default
            let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-Spelling-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: repoURL) }
            var repo: OpaquePointer?
            XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
            if let repo { git_repository_free(repo) }

            try fm.createDirectory(at: repoURL.appendingPathComponent("attachments/Brahmananda Swarupa"), withIntermediateDirectories: true)
            try Data(repeating: 0xAB, count: 1024).write(to: repoURL.appendingPathComponent(testCase.disk))
            let service = LocalGitService(localURL: repoURL)
            // Seed the index with the raw spellings another tool would write
            // (precomposeunicode is still off on a fresh repository).
            for spelling in testCase.index { try await service.stage(path: spelling) }
            _ = try await service.commitLocal(message: "Seed", authorName: "T", authorEmail: "t@example.com")

            var commits = 0
            var lastCount = -1
            for pass in 1...4 {
                let info = try await service.repoInfo()
                lastCount = info.statusEntries.count
                if info.statusEntries.isEmpty { break }
                try await service.stageChanges(info.statusEntries, lfsAutoTrack: false)
                do {
                    _ = try await service.commitLocal(message: "Pass \(pass)", authorName: "T", authorEmail: "t@example.com")
                    commits += 1
                } catch LocalGitError.noChanges {
                    try await service.stageAll(lfsAutoTrack: false)
                    _ = try await service.commitLocal(message: "Pass \(pass) all", authorName: "T", authorEmail: "t@example.com")
                    commits += 1
                }
            }
            let final = try await service.repoInfo()
            XCTAssertTrue(final.statusEntries.isEmpty, "\(testCase.label): still dirty after \(commits) commits, last count \(lastCount): \(final.statusEntries)")
            XCTAssertLessThanOrEqual(commits, 1, "\(testCase.label): needed \(commits) commits to converge")
            XCTAssertTrue(fm.fileExists(atPath: repoURL.appendingPathComponent(nfc).path), "\(testCase.label): the file must survive")
        }
    }

    /// A folder whose names sort differently case-sensitively and
    /// case-insensitively must not make status report one file twice.
    func testMixedCaseFolderDoesNotReportSameFileAsDeletedAndNew() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-CaseSort-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }
        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        var config: OpaquePointer?
        XCTAssertEqual(git_repository_config(&config, repo), 0)
        XCTAssertEqual(git_config_set_bool(config, "core.ignorecase", 1), 0)
        git_config_free(config)
        if let repo { git_repository_free(repo) }

        let folder = "attachments/Brahmananda Swarupa"
        try fm.createDirectory(at: repoURL.appendingPathComponent(folder), withIntermediateDirectories: true)
        let names = [
            "3192491EF2DE176C274BB75DA10439AC--20260903-151536--Pasted image 20260903151536.jpg",
            "a note.md", "B image.jpg", "_draft.md", "Zed.md", "9F2A--x.jpg", "zeta.md", "Pasted image 1.jpg"
        ]
        for name in names {
            try Data(name.utf8).write(to: repoURL.appendingPathComponent(folder).appendingPathComponent(name))
        }
        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll()
        _ = try await service.commitLocal(message: "Seed", authorName: "T", authorEmail: "t@example.com")

        // Touch the target then save it, the way the phone did, several times.
        let target = "\(folder)/\(names[0])"
        for pass in 1...4 {
            var info = try await service.repoInfo()
            if pass == 1 {
                try Data("edited".utf8).write(to: repoURL.appendingPathComponent(target))
                info = try await service.repoInfo()
            }
            let paths = info.statusEntries.map(\.path)
            XCTAssertEqual(Set(paths).count, paths.count, "pass \(pass): duplicate paths \(paths)")
            if info.statusEntries.isEmpty { break }
            try await service.stageChanges(info.statusEntries, lfsAutoTrack: false)
            do {
                _ = try await service.commitLocal(message: "Pass \(pass)", authorName: "T", authorEmail: "t@example.com")
            } catch LocalGitError.noChanges {
                try await service.stageAll(lfsAutoTrack: false)
                _ = try await service.commitLocal(message: "Pass \(pass) all", authorName: "T", authorEmail: "t@example.com")
            }
        }
        let final = try await service.repoInfo()
        XCTAssertTrue(final.statusEntries.isEmpty, "still dirty: \(final.statusEntries)")
    }

    func testCaseMismatchedIndexSpellingConvergesForAutoNoteMoverImage() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent(
            "SyncMD-AutoNoteMoverCase-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }
        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        var config: OpaquePointer?
        XCTAssertEqual(git_repository_config(&config, repo), 0)
        // Reproduce an external iPhone repo whose config was created with the
        // wrong case-sensitivity setting.
        XCTAssertEqual(git_config_set_bool(config, "core.ignorecase", 0), 0)
        git_config_free(config)
        if let repo { git_repository_free(repo) }

        let actualFolder = "attachments/Brahmananda Swarupa"
        let indexedFolder = "attachments/Brahmananda swarupa"
        let name = "3192491EF2DE176C274BB75DA10439AC--20260903-211241--cover.jpg"
        let actualPath = "\(actualFolder)/\(name)"
        let indexedPath = "\(indexedFolder)/\(name)"
        try fm.createDirectory(at: repoURL.appendingPathComponent(indexedFolder), withIntermediateDirectories: true)
        let image = Data(repeating: 0xA7, count: 434_763)
        try image.write(to: repoURL.appendingPathComponent(indexedPath))

        let service = LocalGitService(localURL: repoURL)
        // Seed the index, then reproduce AutoNoteMover correcting only the
        // folder's case on disk. Use an intermediate name so this works on
        // both case-sensitive and case-insensitive test volumes.
        try await service.stage(path: indexedPath)
        _ = try await service.commitLocal(message: "Seed stale spelling", authorName: "T", authorEmail: "t@example.com")
        let intermediateFolder = "attachments/VaultBridge-case-move"
        try fm.moveItem(
            at: repoURL.appendingPathComponent(indexedFolder),
            to: repoURL.appendingPathComponent(intermediateFolder)
        )
        try fm.moveItem(
            at: repoURL.appendingPathComponent(intermediateFolder),
            to: repoURL.appendingPathComponent(actualFolder)
        )

        let before = try await service.repoInfo()
        XCTAssertEqual(before.statusEntries.count, 1, "\(before.statusEntries)")
        let entry = try XCTUnwrap(before.statusEntries.first)
        XCTAssertEqual(entry.path, actualPath)
        XCTAssertEqual(entry.oldPath, indexedPath)
        XCTAssertEqual(entry.workTreeStatus, .renamed)

        try await service.stageChanges(before.statusEntries, lfsAutoTrack: true)
        _ = try await service.commitLocal(message: "Converge spelling", authorName: "T", authorEmail: "t@example.com")
        let after = try await service.repoInfo()
        XCTAssertTrue(after.statusEntries.isEmpty, "must not alternate add/delete: \(after.statusEntries)")
        XCTAssertEqual(try Data(contentsOf: repoURL.appendingPathComponent(actualPath)), image)
    }

    func testEvictedICloudFilesAreNeitherDeletionsNorNewFiles() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-iCloudEviction-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        try "notes\n".write(to: repoURL.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        try Data(repeating: 0xFF, count: 2048).write(to: repoURL.appendingPathComponent("Photo 1536.jpeg"))
        try await service.stageAll()
        let base = try await service.commitLocal(message: "Base", authorName: "T", authorEmail: "t@example.com")

        // iCloud evicts the photo: the file vanishes and a placeholder appears.
        try fm.removeItem(at: repoURL.appendingPathComponent("Photo 1536.jpeg"))
        try Data("plist".utf8).write(to: repoURL.appendingPathComponent(".Photo 1536.jpeg.icloud"))

        let info = try await service.repoInfo()
        XCTAssertTrue(info.statusEntries.isEmpty, "Eviction must not show as changes: \(info.statusEntries.map(\.path))")

        // Neither the per-path nor the whole-tree pass may record a deletion.
        try await service.stageChanges(
            [GitStatusEntry(path: "Photo 1536.jpeg", indexStatus: nil, workTreeStatus: .deleted),
             GitStatusEntry(path: ".Photo 1536.jpeg.icloud", indexStatus: nil, workTreeStatus: .untracked)],
            lfsAutoTrack: false
        )
        await XCTAssertThrowsErrorAsync(try await service.commitLocal(message: "x", authorName: "T", authorEmail: "t@example.com"))
        try await service.stageAll(lfsAutoTrack: false)
        if let sha = try? await service.commitLocal(message: "x", authorName: "T", authorEmail: "t@example.com") {
            let detail = try await service.commitDetail(oid: sha)
            XCTFail("stageAll recorded eviction noise: \(detail.changedFiles.map { "\($0.path) \($0.changeType)" })")
        }
        try await service.rebuildIndexFromWorkingTree(lfsAutoTrack: false)
        if let sha = try? await service.commitLocal(message: "x", authorName: "T", authorEmail: "t@example.com") {
            let detail = try await service.commitDetail(oid: sha)
            XCTFail("rebuild recorded eviction noise: \(detail.changedFiles.map { "\($0.path) \($0.changeType)" })")
        }

        // A real edit alongside the eviction still commits, and the photo survives.
        try "notes edited\n".write(to: repoURL.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        try await service.rebuildIndexFromWorkingTree(lfsAutoTrack: false)
        let next = try await service.commitLocal(message: "Edit", authorName: "T", authorEmail: "t@example.com")
        XCTAssertNotEqual(next, base)
        let detail = try await service.commitDetail(oid: next)
        XCTAssertEqual(detail.changedFiles.map(\.path), ["Note.md"])
    }

    func testLocalGitServiceStashSaveAndApplyRoundtrip() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-StashRoundtrip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try "work in progress\n".write(to: file, atomically: true, encoding: .utf8)

        _ = try await service.saveStash(
            message: "WIP",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com",
            includeUntracked: true
        )

        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "base\n")

        let stashes = try await service.listStashes()
        XCTAssertEqual(stashes.count, 1)
        XCTAssertTrue(stashes[0].message.contains("WIP"))

        let applyResult = try await service.applyStash(index: 0, reinstateIndex: false)
        XCTAssertEqual(applyResult.kind, .applied)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "work in progress\n")
    }

    func testLocalGitServiceStashPopRemovesEntry() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-StashPop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try "stash me\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try await service.saveStash(
            message: "stash",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com",
            includeUntracked: true
        )

        let beforePop = try await service.listStashes()
        XCTAssertEqual(beforePop.count, 1)

        let popResult = try await service.popStash(index: 0, reinstateIndex: false)
        XCTAssertEqual(popResult.kind, .applied)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "stash me\n")

        let afterPop = try await service.listStashes()
        XCTAssertTrue(afterPop.isEmpty)
    }

    func testLocalGitServiceStashDropRemovesWithoutApplying() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-StashDrop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try "drop me\n".write(to: file, atomically: true, encoding: .utf8)
        _ = try await service.saveStash(
            message: "to be dropped",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com",
            includeUntracked: true
        )

        let beforeDrop = try await service.listStashes()
        XCTAssertEqual(beforeDrop.count, 1)
        // File should be back to base after stashing
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "base\n")

        try await service.dropStash(index: 0)

        let afterDrop = try await service.listStashes()
        XCTAssertTrue(afterDrop.isEmpty)
        // File stays at base — stash was discarded, not applied
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "base\n")
    }

    func testLocalGitServiceTagLightweightCreateListDelete() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-TagLW-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do { _ = try await service.commitAndPush(message: "Initial", authorName: "T", authorEmail: "t@t.com", pat: "") } catch {}

        // Create lightweight
        let tag = try await service.createTag(name: "v1.0", targetOID: nil, message: nil, authorName: "T", authorEmail: "t@t.com")
        XCTAssertEqual(tag.shortName, "v1.0")
        XCTAssertEqual(tag.kind, .lightweight)

        // List
        let tags = try await service.listTags()
        XCTAssertEqual(tags.count, 1)
        XCTAssertEqual(tags.first?.shortName, "v1.0")

        // Delete
        try await service.deleteTag(name: "v1.0")
        let afterDelete = try await service.listTags()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testLocalGitServiceTagAnnotatedCreateListDelete() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-TagAnnotated-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do { _ = try await service.commitAndPush(message: "Initial", authorName: "T", authorEmail: "t@t.com", pat: "") } catch {}

        // Create annotated
        let tag = try await service.createTag(name: "v2.0-annotated", targetOID: nil, message: "Release 2.0", authorName: "T", authorEmail: "t@t.com")
        XCTAssertEqual(tag.shortName, "v2.0-annotated")
        XCTAssertEqual(tag.kind, .annotated)
        XCTAssertEqual(tag.message, "Release 2.0")

        // List
        let tags = try await service.listTags()
        XCTAssertEqual(tags.count, 1)
        XCTAssertEqual(tags.first?.kind, .annotated)
        XCTAssertEqual(tags.first?.message, "Release 2.0")

        // Delete
        try await service.deleteTag(name: "v2.0-annotated")
        let afterDelete = try await service.listTags()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testLocalGitServiceTagDuplicateThrows() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-TagDup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do { _ = try await service.commitAndPush(message: "Initial", authorName: "T", authorEmail: "t@t.com", pat: "") } catch {}

        _ = try await service.createTag(name: "v1.0", targetOID: nil, message: nil, authorName: "T", authorEmail: "t@t.com")

        do {
            _ = try await service.createTag(name: "v1.0", targetOID: nil, message: nil, authorName: "T", authorEmail: "t@t.com")
            XCTFail("Expected tagAlreadyExists error")
        } catch LocalGitError.tagAlreadyExists(let name) {
            XCTAssertEqual(name, "v1.0")
        }
    }

    func testLocalGitServiceDeleteNonexistentTagThrows() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-TagMissing-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do { _ = try await service.commitAndPush(message: "Initial", authorName: "T", authorEmail: "t@t.com", pat: "") } catch {}

        do {
            try await service.deleteTag(name: "nonexistent")
            XCTFail("Expected tagNotFound error")
        } catch LocalGitError.tagNotFound(let name) {
            XCTAssertEqual(name, "nonexistent")
        }
    }

    func testLocalGitServiceRevertCommitCleanPathCreatesRevertCommit() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-RevertClean-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try "change\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Change README",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        let targetOID = try await service.repoInfo().commitSHA

        let revert = try await service.revertCommit(
            oid: targetOID,
            message: "Revert README change",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        XCTAssertEqual(revert.kind, .reverted)
        XCTAssertEqual(revert.targetOID, targetOID)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "base\n")

        let session = try await service.conflictSession()
        XCTAssertEqual(session, .none)
    }

    func testLocalGitServiceRevertCommitConflictPathReturnsConflictResult() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-RevertConflict-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("README.md")

        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try "one\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Commit A",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }
        let commitAOID = try await service.repoInfo().commitSHA

        try "two\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Commit B",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        let revert = try await service.revertCommit(
            oid: commitAOID,
            message: "",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        XCTAssertEqual(revert.kind, .conflicts)
        XCTAssertEqual(revert.targetOID, commitAOID)
        XCTAssertNil(revert.newCommitSHA)

        let session = try await service.conflictSession()
        XCTAssertEqual(session.kind, .revert)
        XCTAssertTrue(session.unmergedPaths.contains("README.md"))
    }

    func testLocalGitServiceSwitchBranchBlockedWhenDirtyWorkingTree() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-BranchSwitchDirty-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let readme = repoURL.appendingPathComponent("README.md")
        try "initial\n".write(to: readme, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")

        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        try await service.createBranch(name: "feature")

        try "dirty worktree\n".write(to: readme, atomically: true, encoding: .utf8)

        do {
            try await service.switchBranch(name: "feature")
            XCTFail("Expected switch to be blocked when working tree is dirty")
        } catch let error as LocalGitError {
            guard case .checkoutBlockedByLocalChanges = error else {
                XCTFail("Unexpected error: \(error.localizedDescription)")
                return
            }
        }
    }

    func testLocalGitServiceCreateSwitchDeleteBranchLifecycle() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-BranchLifecycle-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let readme = repoURL.appendingPathComponent("README.md")
        try "initial\n".write(to: readme, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")

        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let current = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        var inventory = try await service.listBranches()
        XCTAssertTrue(inventory.local.contains(where: { $0.shortName == "feature" }))

        try await service.switchBranch(name: "feature")
        let switchedInfo = try await service.repoInfo()
        XCTAssertEqual(switchedInfo.branch, "feature")

        try await service.switchBranch(name: current)
        try await service.deleteBranch(name: "feature")

        inventory = try await service.listBranches()
        XCTAssertFalse(inventory.local.contains(where: { $0.shortName == "feature" }))
    }

    func testLocalGitServiceMergeBranchFastForward() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-MergeFF-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "initial\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")

        try "feature change\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let featureSHA = try await service.repoInfo().commitSHA

        try await service.switchBranch(name: mainBranch)
        let mergeResult = try await service.mergeBranch(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")

        XCTAssertEqual(mergeResult.kind, .fastForwarded)
        XCTAssertEqual(mergeResult.newCommitSHA, featureSHA)
        let postMergeInfo = try await service.repoInfo()
        XCTAssertEqual(postMergeInfo.commitSHA, featureSHA)
    }

    func testLocalGitServiceMergeBranchCreatesMergeCommitWhenDiverged() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-MergeCommit-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let mainFile = repoURL.appendingPathComponent("Main.md")
        let featureFile = repoURL.appendingPathComponent("Feature.md")

        try "base\n".write(to: mainFile, atomically: true, encoding: .utf8)
        try await service.stage(path: "Main.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")

        try "feature side\n".write(to: featureFile, atomically: true, encoding: .utf8)
        try await service.stage(path: "Feature.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        try await service.switchBranch(name: mainBranch)

        try "main side\n".write(to: mainFile, atomically: true, encoding: .utf8)
        try await service.stage(path: "Main.md")
        do {
            _ = try await service.commitAndPush(
                message: "Main commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let mergeResult = try await service.mergeBranch(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")

        XCTAssertEqual(mergeResult.kind, .mergeCommitted)
        let mergedInfo = try await service.repoInfo()
        XCTAssertEqual(mergedInfo.branch, mainBranch)
    }

    func testLocalGitServiceConflictSessionReportsMergeConflicts() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-MergeConflictSession-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "line\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        try await service.switchBranch(name: mainBranch)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Main edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch {
            // Expected push failure; commit still created.
        }

        do {
            _ = try await service.mergeBranchAsking(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")
            XCTFail("Expected conflict during merge")
        } catch {
            guard let gitError = error as? LocalGitError else {
                XCTFail("Expected LocalGitError")
                return
            }
            if case .mergeConflictsDetected = gitError {
                // expected
            } else {
                XCTFail("Expected mergeConflictsDetected, got \(gitError)")
            }
        }

        let conflictSession = try await service.conflictSession()
        XCTAssertEqual(conflictSession.kind, .merge)
        XCTAssertTrue(conflictSession.unmergedPaths.contains("README.md"))
    }

    func testLocalGitServiceResolveConflictWithTheirsClearsConflictState() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-ResolveConflictTheirs-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "line\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try await service.switchBranch(name: mainBranch)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Main edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        do {
            _ = try await service.mergeBranchAsking(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")
            XCTFail("Expected merge conflict")
        } catch { }

        try await service.resolveConflict(path: "README.md", strategy: .theirs)

        let session = try await service.conflictSession()
        XCTAssertFalse(session.unmergedPaths.contains("README.md"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "feature\n")

        let repoInfo = try await service.repoInfo()
        XCTAssertFalse(repoInfo.statusEntries.contains(where: { $0.path == "README.md" && $0.isConflicted }))
    }

    func testLocalGitServiceResolveConflictManualClearsConflictState() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-ResolveConflictManual-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "line\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try await service.switchBranch(name: mainBranch)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Main edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        do {
            _ = try await service.mergeBranchAsking(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")
            XCTFail("Expected merge conflict")
        } catch { }

        try "manual resolution\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.resolveConflict(path: "README.md", strategy: .manual)

        let session = try await service.conflictSession()
        XCTAssertFalse(session.unmergedPaths.contains("README.md"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "manual resolution\n")

        let repoInfo = try await service.repoInfo()
        XCTAssertFalse(repoInfo.statusEntries.contains(where: { $0.path == "README.md" && $0.isConflicted }))
    }

    @MainActor
    func testAutomaticAuthenticationFailureNeedsActionWithoutRetryLoop() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanError = LocalGitError.authenticationFailed("Sign in again")
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()
        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)
        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .attention)
        XCTAssertFalse(coordinator.status(for: fixture.repoConfig.id).retrySuggested)
    }

    @MainActor
    func testGuidedSettingsReviewSavesAndVerifies() async throws {
        let state = AppState(loadPersistedState: false)
        try await SyncSafetyUIFixture.prepare(state)
        let repo = try XCTUnwrap(state.repos.first)
        let loaded = await state.loadConflictDetail(repoID: repo.id, path: "Note.md")
        let detail = try XCTUnwrap(loaded)
        await state.resolveConflictFile(repoID: repo.id, path: detail.lookupPath, strategy: .theirs, expected: detail)
        let coordinator = VaultBridgeSyncCoordinator()
        await coordinator.sync(repoID: repo.id, using: state)
        XCTAssertEqual(coordinator.status(for: repo.id).phase, .complete, coordinator.status(for: repo.id).message + " " + (state.lastError ?? ""))
    }

    func testProtectedNoteAndLFSMoveRequireBothDestinations() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MovedPair-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var raw: OpaquePointer?
        XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0)
        git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        func write(_ name: String, _ content: String) throws {
            try Data(content.utf8).write(to: root.appendingPathComponent(name))
        }
        try write(".gitattributes", "*.pdf filter=lfs diff=lfs merge=lfs -text\n")
        let note = "First line\nSecond line\nThird line\n![[Old.pdf]]\nLast line\n"
        let pdf = "%PDF-1.7\nsaved file\n"
        try write("Old.md", note)
        try write("Old.pdf", pdf)
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Incoming files")
        // Seed a received manifest from the actual index (including the LFS
        // pointer). Switching branches would check out the pointer as text.
        let incoming = try ["Old.md", "Old.pdf"].map { name in
            let bytes = Data(try headBlobString(repoURL: root, path: name).utf8)
            let header = Data("blob \(bytes.count)\0".utf8)
            let identifier = Insecure.SHA1.hash(data: header + bytes).map { String(format: "%02x", $0) }.joined()
            return ["path": name, "expected": identifier]
        }
        let folder = root.appendingPathComponent(".git/vaultbridge-safety")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(["incoming": incoming]).write(to: folder.appendingPathComponent("received.json"))
        for name in ["Old.md", "Old.pdf"] { try fm.removeItem(at: root.appendingPathComponent(name)) }
        try write("New.md", note)
        try write("Duplicate.md", note)
        try write("New.pdf", "%PDF-1.7\nother file\n")
        do { try await service.stageAll(); XCTFail("Ambiguous note and same-size PDF must stop") }
        catch LocalGitError.suspiciousChanges(let review) {
            XCTAssertEqual(review.paths, ["Old.md", "Old.pdf"])
            XCTAssertEqual(review.details?.first { $0.path == "Old.pdf" }?.savedByteCount, pdf.utf8.count)
        }
        try fm.removeItem(at: root.appendingPathComponent("Duplicate.md"))
        try write("New.pdf", pdf)
        try await service.stage(path: "Old.md")
        do { _ = try await commitLocalFixtureChanges(using: service, message: "Partial"); XCTFail("Destination not staged") }
        catch LocalGitError.suspiciousChanges(let review) { XCTAssertTrue(review.paths.contains("Old.md")) }
        try await service.unstage(path: "Old.md")
        let edited = note.replacingOccurrences(of: "Old.pdf", with: "New.pdf") + "New writing\n"
        try write("New.md", edited.replacingOccurrences(of: "Third line\n", with: ""))
        do { try await service.stageAll(); XCTFail("Missing text must stop") }
        catch LocalGitError.suspiciousChanges(let review) { XCTAssertEqual(review.paths, ["Old.md"]) }
        try write("New.md", edited)
        let changes = try await service.repoInfo().statusEntries
        try await service.stageChanges(changes, lfsAutoTrack: true)
        try write("New.pdf", "%PDF-1.7\nother file\n")
        do { _ = try await commitLocalFixtureChanges(using: service, message: "Changed"); XCTFail("Bytes changed after staging") }
        catch LocalGitError.suspiciousChanges(let review) { XCTAssertTrue(review.paths.contains("Old.pdf")) }
        try write("New.pdf", pdf)
        _ = try await commitLocalFixtureChanges(using: service, message: "Move note and PDF")
        XCTAssertEqual(try headBlobString(repoURL: root, path: "New.md"), edited)
        let pointer = try XCTUnwrap(GitLFSPointer(data: Data(try headBlobString(repoURL: root, path: "New.pdf").utf8)))
        XCTAssertEqual(pointer.oid, GitLFSPointer.sha256Hex(for: Data(pdf.utf8)))
    }

    func testLargeDeletionBatchRequiresExactApproval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DeletionSafety-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var raw: OpaquePointer?; XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0); git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        for index in 0..<6 { try Data("saved\n".utf8).write(to: root.appendingPathComponent("\(index).md")) }
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Saved files")
        for index in 0..<5 { try FileManager.default.removeItem(at: root.appendingPathComponent("\(index).md")) }
        var review: SyncSafetyReview?
        do { try await service.stageAll(); XCTFail("Deletion batch should stop") }
        catch LocalGitError.suspiciousChanges(let value) { review = value }
        let decision = try XCTUnwrap(review)
        XCTAssertEqual(decision.paths.count, 5)
        try await service.reviewSafetyChanges(approve: false, review: decision)
        for index in 0..<6 { XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("\(index).md"), encoding: .utf8), "saved\n") }
        try await service.stageAll()
        let clean = try await service.repoInfo()
        XCTAssertEqual(clean.changeCount, 0)
        for index in 0..<5 { try FileManager.default.removeItem(at: root.appendingPathComponent("\(index).md")) }
        try await service.reviewSafetyChanges(approve: true, review: decision)
        try FileManager.default.removeItem(at: root.appendingPathComponent("5.md"))
        do { try await service.stageAll(); XCTFail("Old approval must not cover a different deletion set") }
        catch LocalGitError.suspiciousChanges(let current) {
            XCTAssertEqual(current.paths.count, 6)
            try await service.reviewSafetyChanges(approve: true, review: current)
        }
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Approved deletions")
    }

    @MainActor
    func testCoordinatorDoesNotClaimSavedWhenFreshVerificationDisagrees() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.repoInfoResult = LocalRepoInfo(branch: "main", commitSHA: String(repeating: "1", count: 40), changeCount: 0, syncState: .behind, remoteCommitSHA: String(repeating: "2", count: 40))
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()
        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)
        XCTAssertNotEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete)
    }

    func testConflictResolutionMaterializesIncomingNotesBeforeNextSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MergeSafety-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var raw: OpaquePointer?
        XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0)
        git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        func write(_ name: String, _ value: String) throws {
            try value.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("settings.json", "{\"choice\":\"base\"}\n")
        try write("Existing.md", "original\n")
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Base")
        let branch = try await service.repoInfo().branch
        try await service.createBranch(name: "server")
        try await service.switchBranch(name: "server")
        try write("settings.json", "{\"choice\":\"server\"}\n")
        try write("Today.md", "Afternoon journal entry\n")
        try write("Existing.md", "Updated on desktop\n")
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Server notes")
        try await service.switchBranch(name: branch)
        try write("settings.json", "{\"choice\":\"phone\"}\n")
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Phone settings")
        do {
            _ = try await service.mergeBranchAsking(name: "server", authorName: "Test", authorEmail: "test@example.invalid")
            XCTFail("Expected settings conflict")
        } catch LocalGitError.mergeConflictsDetected { }
        // This is the incident: unrelated incoming content must already be on disk.
        XCTAssertEqual(try? String(contentsOf: root.appendingPathComponent("Today.md"), encoding: .utf8), "Afternoon journal entry\n")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Existing.md"), encoding: .utf8), "Updated on desktop\n")
        try await service.resolveConflict(path: "settings.json", strategy: .theirs)
        _ = try await service.completeMerge(message: "Choose server settings", authorName: "Test", authorEmail: "test@example.invalid")
        let before = try await service.repoInfo()
        XCTAssertEqual(before.changeCount, 0, "Incoming changes must not appear as phone deletions or reversions")
        try await service.stageAll()
        let after = try await service.repoInfo()
        XCTAssertEqual(after.changeCount, 0)
        XCTAssertEqual(before.commitSHA, after.commitSHA)
        let mergeDetail = try await service.commitDetail(oid: before.commitSHA)
        XCTAssertEqual(mergeDetail.parentOIDs.count, 2)
        try await service.restoreFile(path: "settings.json", from: mergeDetail.parentOIDs[0])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8), "{\"choice\":\"phone\"}\n")
        try await service.restoreFile(path: "settings.json", from: mergeDetail.parentOIDs[1])
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("settings.json"), encoding: .utf8), "{\"choice\":\"server\"}\n")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Today.md"), encoding: .utf8), "Afternoon journal entry\n")
    }

    func testLocalGitServiceCompleteMergeCreatesCommitAndCleansState() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-CompleteMerge-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "line\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Feature edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        try await service.switchBranch(name: mainBranch)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Main edit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
        } catch { }

        do {
            _ = try await service.mergeBranchAsking(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")
            XCTFail("Expected merge conflict")
        } catch { }

        try "resolved content\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.resolveConflict(path: "README.md", strategy: .manual)

        let result = try await service.completeMerge(
            message: "Resolve conflict",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        XCTAssertEqual(result.newCommitSHA.count, 40)

        let session = try await service.conflictSession()
        XCTAssertEqual(session, .none)

        let info = try await service.repoInfo()
        XCTAssertEqual(info.changeCount, 0)
        XCTAssertEqual(info.commitSHA, result.newCommitSHA)
    }

    func testLocalGitServiceAbortMergeRestoresHeadAndClearsState() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-AbortMerge-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let file = repoURL.appendingPathComponent("README.md")
        try "line\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        try await commitLocalFixtureChanges(using: service, message: "Initial")

        let mainBranch = try await service.repoInfo().branch

        try await service.createBranch(name: "feature")
        try await service.switchBranch(name: "feature")
        try "feature\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        try await commitLocalFixtureChanges(using: service, message: "Feature edit")

        try await service.switchBranch(name: mainBranch)
        try "main\n".write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        try await commitLocalFixtureChanges(using: service, message: "Main edit")

        do {
            _ = try await service.mergeBranchAsking(name: "feature", authorName: "Tester", authorEmail: "tests@example.com")
            XCTFail("Expected merge conflict")
        } catch LocalGitError.mergeConflictsDetected {
            let conflictSession = try await service.conflictSession()
            XCTAssertEqual(conflictSession.kind, .merge)
            XCTAssertTrue(conflictSession.unmergedPaths.contains("README.md"))
        } catch {
            XCTFail("Expected mergeConflictsDetected, got: \(error)")
            throw error
        }

        try await service.abortMerge()

        let session = try await service.conflictSession()
        XCTAssertEqual(session, .none)

        let fileContents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(fileContents, "main\n")

        let info = try await service.repoInfo()
        XCTAssertEqual(info.changeCount, 0)
    }

    func testLocalGitServiceCommitAndPushUsesStagedIndexOnly() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-StagedOnly-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let fileA = repoURL.appendingPathComponent("A.md")
        let fileB = repoURL.appendingPathComponent("B.md")

        try "alpha\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "bravo\n".write(to: fileB, atomically: true, encoding: .utf8)

        try await service.stage(path: "A.md")
        try await service.stage(path: "B.md")

        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected: commit succeeds, push fails due missing origin.
        }

        let cleanInfo = try await service.repoInfo()
        XCTAssertEqual(cleanInfo.changeCount, 0)

        try "alpha changed\n".write(to: fileA, atomically: true, encoding: .utf8)
        try "bravo changed\n".write(to: fileB, atomically: true, encoding: .utf8)

        try await service.stage(path: "A.md")

        do {
            _ = try await service.commitAndPush(
                message: "Commit staged only",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected push failure.
        }

        let info = try await service.repoInfo()
        XCTAssertEqual(info.changeCount, 1, "Unstaged file should remain modified after commit")

        let remaining = info.statusEntries.first { $0.path == "B.md" }
        XCTAssertEqual(remaining?.workTreeStatus, .modified)
        XCTAssertNil(remaining?.indexStatus)
        XCTAssertFalse(info.statusEntries.contains { $0.path == "A.md" }, "Staged file should be committed and clean")
    }

    func testLocalGitServiceStagesDeletionsRenamesAndMoves() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-StageDeletions-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)

        let keep = repoURL.appendingPathComponent("keep.md")
        let doomed = repoURL.appendingPathComponent("doomed.md")
        let renameOld = repoURL.appendingPathComponent("old-name.md")
        let subdir = repoURL.appendingPathComponent("subdir", isDirectory: true)
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
        let moveOld = subdir.appendingPathComponent("mover.md")

        try "keep\n".write(to: keep, atomically: true, encoding: .utf8)
        try "doomed\n".write(to: doomed, atomically: true, encoding: .utf8)
        try "rename me\n".write(to: renameOld, atomically: true, encoding: .utf8)
        try "move me\n".write(to: moveOld, atomically: true, encoding: .utf8)

        try await service.stage(path: "keep.md")
        try await service.stage(path: "doomed.md")
        try await service.stage(path: "old-name.md")
        try await service.stage(path: "subdir/mover.md")

        try await commitLocalFixtureChanges(using: service, message: "Initial")

        let cleanInfo = try await service.repoInfo()
        XCTAssertEqual(cleanInfo.changeCount, 0)

        // Deletion: remove a tracked file from disk.
        try fm.removeItem(at: doomed)

        // Rename: remove the old file and create a new file with a new name.
        try fm.removeItem(at: renameOld)
        let renameNew = repoURL.appendingPathComponent("new-name.md")
        try "rename me\n".write(to: renameNew, atomically: true, encoding: .utf8)

        // Move to a different folder: same as rename across directories.
        try fm.removeItem(at: moveOld)
        let moveNewDir = repoURL.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: moveNewDir, withIntermediateDirectories: true)
        let moveNew = moveNewDir.appendingPathComponent("mover.md")
        try "move me\n".write(to: moveNew, atomically: true, encoding: .utf8)

        // Staging the old halves (files no longer on disk) must succeed and
        // record the removal in the index. Before the fix, stage() called
        // git_index_add_bypath which requires the file to exist, so these
        // calls silently failed and the commit kept the old paths.
        try await service.stage(path: "doomed.md")
        try await service.stage(path: "old-name.md")
        try await service.stage(path: "subdir/mover.md")

        // Staging the new halves adds the new paths to the index.
        try await service.stage(path: "new-name.md")
        try await service.stage(path: "other/mover.md")

        try await commitLocalFixtureChanges(using: service, message: "Delete, rename, move")

        let afterInfo = try await service.repoInfo()
        XCTAssertEqual(afterInfo.changeCount, 0, "All deletions/renames/moves should be committed and the working tree clean")
        XCTAssertFalse(afterInfo.statusEntries.contains { $0.path == "doomed.md" })
        XCTAssertFalse(afterInfo.statusEntries.contains { $0.path == "old-name.md" })
        XCTAssertFalse(afterInfo.statusEntries.contains { $0.path == "new-name.md" })
        XCTAssertFalse(afterInfo.statusEntries.contains { $0.path == "subdir/mover.md" })
        XCTAssertFalse(afterInfo.statusEntries.contains { $0.path == "other/mover.md" })

        // Verify the HEAD tree actually reflects the deletions/renames/moves
        // by inspecting the latest commit's changed files.
        let latest = try await service.commitHistory(limit: 1, skip: 0)
        let oid = try XCTUnwrap(latest.first?.oid)
        let detail = try await service.commitDetail(oid: oid)

        let deletedPaths = detail.changedFiles
            .filter { $0.changeType == .deleted }
            .map(\.path)
            .sorted()
        XCTAssertTrue(deletedPaths.contains("doomed.md"), "Deleted file must appear as deleted in commit detail")

        // Rename/move may appear either as add+delete or as a rename delta
        // depending on libgit2's similarity detection. In both cases the new
        // path must be present in the commit's change set and the old path must
        // not still be tracked in HEAD.
        let changedPaths = Set(detail.changedFiles.map(\.path))
        XCTAssertTrue(changedPaths.contains("new-name.md"), "Renamed file's new path must appear in commit")
        XCTAssertFalse(changedPaths.contains("old-name.md") && !deletedPaths.contains("old-name.md"),
                       "old-name.md may only appear in commit as a deletion, not still tracked")
        XCTAssertTrue(changedPaths.contains("other/mover.md"), "Moved file's new path must appear in commit")
        XCTAssertFalse(changedPaths.contains("subdir/mover.md") && !deletedPaths.contains("subdir/mover.md"),
                       "subdir/mover.md may only appear in commit as a deletion, not still tracked")
    }

    func testLocalGitServiceUnifiedDiffShowsStagedOnlyJSONChanges() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-JSONDiff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let configDir = repoURL.appendingPathComponent("config", isDirectory: true)
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let file = configDir.appendingPathComponent("settings.json")

        try """
        {
          "theme": "light"
        }
        """.write(to: file, atomically: true, encoding: .utf8)

        try await service.stage(path: "config/settings.json")
        do {
            _ = try await service.commitAndPush(
                message: "Initial config",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected: commit succeeds, push fails due missing origin.
        }

        try """
        {
          "theme": "dark"
        }
        """.write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "config/settings.json")

        let diff = try await service.unifiedDiff(path: "config/settings.json")

        XCTAssertEqual(diff.files.count, 1)
        XCTAssertEqual(diff.files.first?.path, "config/settings.json")
        XCTAssertEqual(diff.files.first?.changeType, .modified)
        XCTAssertFalse(diff.rawPatch.isEmpty)
        XCTAssertTrue(diff.rawPatch.contains("diff --git a/config/settings.json b/config/settings.json"))
        XCTAssertTrue(diff.rawPatch.contains("-  \"theme\": \"light\""))
        XCTAssertTrue(diff.rawPatch.contains("+  \"theme\": \"dark\""))
    }

    func testLocalGitServiceUnifiedDiffShowsUntrackedJSONChanges() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-UntrackedJSONDiff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let readme = repoURL.appendingPathComponent("README.md")
        try "# SyncMD\n".write(to: readme, atomically: true, encoding: .utf8)
        try await service.stage(path: "README.md")
        do {
            _ = try await service.commitAndPush(
                message: "Initial commit",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected: commit succeeds, push fails due missing origin.
        }

        let configDir = repoURL.appendingPathComponent("config", isDirectory: true)
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)
        let file = configDir.appendingPathComponent("settings.json")
        try """
        {
          "theme": "dark"
        }
        """.write(to: file, atomically: true, encoding: .utf8)

        let diff = try await service.unifiedDiff(path: "config/settings.json")

        XCTAssertEqual(diff.files.count, 1)
        XCTAssertEqual(diff.files.first?.path, "config/settings.json")
        XCTAssertEqual(diff.files.first?.changeType, .added)
        XCTAssertFalse(diff.rawPatch.isEmpty)
        XCTAssertTrue(diff.rawPatch.contains("diff --git a/config/settings.json b/config/settings.json"))
        XCTAssertTrue(diff.rawPatch.contains("--- /dev/null"))
        XCTAssertTrue(diff.rawPatch.contains("+++ b/config/settings.json"))
        XCTAssertTrue(diff.rawPatch.contains("+  \"theme\": \"dark\""))
    }

    func testLocalGitServiceUnifiedDiffUsesHeadAsBaseForStagedAndUnstagedChanges() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-JSONMixedDiff-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        let service = LocalGitService(localURL: repoURL)
        let file = repoURL.appendingPathComponent("settings.json")

        try """
        {
          "theme": "light"
        }
        """.write(to: file, atomically: true, encoding: .utf8)

        try await service.stage(path: "settings.json")
        do {
            _ = try await service.commitAndPush(
                message: "Initial settings",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected push to fail without origin remote")
        } catch {
            // Expected: commit succeeds, push fails due missing origin.
        }

        try """
        {
          "theme": "dark"
        }
        """.write(to: file, atomically: true, encoding: .utf8)
        try await service.stage(path: "settings.json")

        try """
        {
          "theme": "solarized"
        }
        """.write(to: file, atomically: true, encoding: .utf8)

        let diff = try await service.unifiedDiff(path: "settings.json")

        XCTAssertEqual(diff.files.count, 1)
        XCTAssertFalse(diff.rawPatch.isEmpty)
        XCTAssertTrue(diff.rawPatch.contains("-  \"theme\": \"light\""))
        XCTAssertTrue(diff.rawPatch.contains("+  \"theme\": \"solarized\""))
        XCTAssertFalse(diff.rawPatch.contains("\"dark\""))
    }

    func testGitLFSPointerParsesAndSerializesCanonicalPointers() throws {
        let oid = String(repeating: "a", count: 64)
        let text = """
        version https://git-lfs.github.com/spec/v1
        oid sha256:\(oid)
        size 12345

        """

        let pointer = try XCTUnwrap(GitLFSPointer(data: Data(text.utf8)))

        XCTAssertEqual(pointer.oid, oid)
        XCTAssertEqual(pointer.size, 12_345)
        XCTAssertEqual(pointer.serializedString, text)
    }

    func testGitLFSAttributesMatchCommonGitattributesPatterns() {
        let attributes = GitLFSAttributes(text: """
        *.pdf filter=lfs diff=lfs merge=lfs -text lockable
        Attachments/** filter=lfs diff=lfs merge=lfs -text
        notes/*.png filter=lfs
        Secrets/** lockable
        Legacy/** -lockable
        *.md text
        """)

        XCTAssertTrue(attributes.isLFSTracked(path: "Manual.pdf"))
        XCTAssertTrue(attributes.isLFSTracked(path: "Attachments/2026/report.pdf"))
        XCTAssertTrue(attributes.isLFSTracked(path: "notes/diagram.png"))
        XCTAssertFalse(attributes.isLFSTracked(path: "notes/screens/deep.png"))
        XCTAssertFalse(attributes.isLFSTracked(path: "README.md"))
        XCTAssertTrue(attributes.isLockable(path: "Manual.pdf"))
        XCTAssertTrue(attributes.isLockable(path: "Secrets/plan.md"))
        XCTAssertFalse(attributes.isLockable(path: "Legacy/archive.pdf"))
        XCTAssertFalse(attributes.isLockable(path: "README.md"))
    }

    func testGitLFSHydrateDownloadsPointerFilesThroughBatchAPI() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSHydrate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repository, repoURL.path, 0), 0)
        defer { if let repository { git_repository_free(repository) } }
        var remote: OpaquePointer?
        XCTAssertEqual(git_remote_create(&remote, repository, "origin", "https://github.com/example/vault.git"), 0)
        if let remote { git_remote_free(remote) }

        let realData = Data("actual pdf bytes\n".utf8)
        let oid = GitLFSPointer.sha256Hex(for: realData)
        let pointer = GitLFSPointer(oid: oid, size: Int64(realData.count))
        let docsURL = repoURL.appendingPathComponent("Docs", isDirectory: true)
        try fm.createDirectory(at: docsURL, withIntermediateDirectories: true)
        let lfsFileURL = docsURL.appendingPathComponent("Manual.pdf")
        try Data(pointer.serializedString.utf8).write(to: lfsFileURL)
        var index: OpaquePointer?
        XCTAssertEqual(git_repository_index(&index, repository), 0)
        XCTAssertEqual(git_index_add_bypath(index, "Docs/Manual.pdf"), 0)
        XCTAssertEqual(git_index_write(index), 0)
        if let index { git_index_free(index) }

        let transport = MockGitLFSTransport { request, body in
            if request.url?.absoluteString == "https://github.com/example/vault.git/info/lfs/objects/batch" {
                let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(bodyString.contains("\"operation\":\"download\""))
                XCTAssertTrue(bodyString.contains(oid))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic eC1hY2Nlc3MtdG9rZW46Z2hwX3Rlc3Q=")
                let response = """
                {"transfer":"basic","objects":[{"oid":"\(oid)","size":\(realData.count),"actions":{"download":{"href":"https://lfs.example.test/objects/\(oid)","header":{"X-LFS-Test":"download"}}}}]}
                """
                return (Data(response.utf8), 200)
            }

            if request.url?.absoluteString == "https://lfs.example.test/objects/\(oid)" {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-LFS-Test"), "download")
                return (realData, 200)
            }

            XCTFail("Unexpected LFS request: \(request.url?.absoluteString ?? "<nil>")")
            return (Data(), 404)
        }

        let service = GitLFSService(
            localURL: repoURL,
            credentials: .gitHubPAT("ghp_test"),
            transport: transport
        )

        let result = try await service.hydrateWorktree()

        XCTAssertEqual(result.downloadedCount, 1)
        XCTAssertEqual(try Data(contentsOf: lfsFileURL), realData)
    }

    func testGitLFSHydrateUsesFileBackedDownloadTransport() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSFileDownload-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = https://github.com/example/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let realData = Data(repeating: 0x5a, count: 32 * 1024)
        let pointer = GitLFSPointer(
            oid: GitLFSPointer.sha256Hex(for: realData),
            size: Int64(realData.count)
        )
        let fileURL = repoURL.appendingPathComponent("archive.bin")
        try Data(pointer.serializedString.utf8).write(to: fileURL)

        let transport = FileDownloadOnlyLFSTransport(pointer: pointer, payload: realData)
        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .gitHubPAT("ghp_test"),
            transport: transport
        ).hydrateWorktree()

        XCTAssertEqual(result.downloadedCount, 1)
        XCTAssertEqual(transport.downloadCount, 1)
        XCTAssertEqual(try Data(contentsOf: fileURL), realData)
    }

    func testGitLFSHydrateCanBeLimitedToChangedPaths() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSHydrateScoped-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = https://github.com/example/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let changedData = Data("changed lfs data\n".utf8)
        let unchangedData = Data("unchanged lfs data\n".utf8)
        let changedPointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: changedData), size: Int64(changedData.count))
        let unchangedPointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: unchangedData), size: Int64(unchangedData.count))
        try changedPointer.serializedString.write(to: repoURL.appendingPathComponent("Changed.pdf"), atomically: true, encoding: .utf8)
        try unchangedPointer.serializedString.write(to: repoURL.appendingPathComponent("Unchanged.pdf"), atomically: true, encoding: .utf8)

        let transport = MockGitLFSTransport { request, body in
            if request.url?.absoluteString == "https://github.com/example/vault.git/info/lfs/objects/batch" {
                let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
                XCTAssertTrue(bodyString.contains(changedPointer.oid))
                XCTAssertFalse(bodyString.contains(unchangedPointer.oid))
                return (Data("""
                {"transfer":"basic","objects":[{"oid":"\(changedPointer.oid)","size":\(changedData.count),"actions":{"download":{"href":"https://lfs.example.test/objects/\(changedPointer.oid)"}}}]}
                """.utf8), 200)
            }

            if request.url?.absoluteString == "https://lfs.example.test/objects/\(changedPointer.oid)" {
                return (changedData, 200)
            }

            XCTFail("Unexpected LFS request: \(request.url?.absoluteString ?? "<nil>")")
            return (Data(), 404)
        }

        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .gitHubPAT("ghp_test"),
            transport: transport
        ).hydrateWorktree(candidatePaths: ["Changed.pdf"])

        XCTAssertEqual(result.checkedOutCount, 1)
        XCTAssertEqual(try Data(contentsOf: repoURL.appendingPathComponent("Changed.pdf")), changedData)
        XCTAssertNotNil(GitLFSPointer(data: try Data(contentsOf: repoURL.appendingPathComponent("Unchanged.pdf"))))
    }

    func testGitLFSBatchErrorsIncludeServerMessage() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSBatchError-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try "ref: refs/heads/main\n".write(to: repoURL.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try """
        [remote "origin"]
            url = https://github.com/example/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let pointer = GitLFSPointer(oid: String(repeating: "a", count: 64), size: 12_706_707)
        try pointer.serializedString.write(to: repoURL.appendingPathComponent("video.mp4"), atomically: true, encoding: .utf8)

        let transport = MockGitLFSTransport { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://github.com/example/vault.git/info/lfs/objects/batch")
            let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
            XCTAssertTrue(bodyString.contains("refs"))
            XCTAssertTrue(bodyString.contains("heads"))
            XCTAssertTrue(bodyString.contains("main"))
            return (Data("""
            {"message":"Repository is over its Git LFS data quota.","request_id":"abc123"}
            """.utf8), 422)
        }

        do {
            _ = try await GitLFSService(
                localURL: repoURL,
                credentials: .gitHubPAT("ghp_test"),
                transport: transport
            ).hydrateWorktree()
            XCTFail("Expected Git LFS batch error")
        } catch LocalGitError.lfsFailed(let message) {
            XCTAssertTrue(message.contains("HTTP 422"))
            XCTAssertTrue(message.contains("data quota"))
            XCTAssertTrue(message.contains("abc123"))
        }
    }

    func testGitLFSBatchUsesGitSuffixForGitHubHTTPSRemoteWithoutGitSuffix() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSGitHubSuffix-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = https://github.com/example/vault
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let realData = Data("large binary fixture\n".utf8)
        let oid = GitLFSPointer.sha256Hex(for: realData)
        let pointer = GitLFSPointer(oid: oid, size: Int64(realData.count))
        try pointer.serializedString.write(to: repoURL.appendingPathComponent("video.mp4"), atomically: true, encoding: .utf8)

        let transport = MockGitLFSTransport { request, _ in
            if request.url?.absoluteString == "https://github.com/example/vault.git/info/lfs/objects/batch" {
                let response = """
                {"transfer":"basic","objects":[{"oid":"\(oid)","size":\(realData.count),"actions":{"download":{"href":"https://lfs.example.test/objects/\(oid)"}}}]}
                """
                return (Data(response.utf8), 200)
            }

            if request.url?.absoluteString == "https://lfs.example.test/objects/\(oid)" {
                return (realData, 200)
            }

            XCTFail("Unexpected LFS request: \(request.url?.absoluteString ?? "<nil>")")
            return (Data(), 404)
        }

        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .gitHubPAT("ghp_test"),
            transport: transport
        ).hydrateWorktree()

        XCTAssertEqual(result.checkedOutCount, 1)
        XCTAssertEqual(try Data(contentsOf: repoURL.appendingPathComponent("video.mp4")), realData)
    }

    func testGitLFSBatchHTMLErrorsAreSummarized() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSHTMLBatchError-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = https://github.com/example/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let pointer = GitLFSPointer(oid: String(repeating: "c", count: 64), size: 42)
        try pointer.serializedString.write(to: repoURL.appendingPathComponent("asset.bin"), atomically: true, encoding: .utf8)

        let transport = MockGitLFSTransport { _, _ in
            let html = """
            <!DOCTYPE html>
            <html>
              <head><title>Oh no &middot; GitHub</title></head>
              <body>large diagnostic page that should not be shown verbatim</body>
            </html>
            """
            return (Data(html.utf8), 422)
        }

        do {
            _ = try await GitLFSService(
                localURL: repoURL,
                credentials: .gitHubPAT("ghp_test"),
                transport: transport
            ).hydrateWorktree()
            XCTFail("Expected Git LFS batch error")
        } catch LocalGitError.lfsFailed(let message) {
            XCTAssertTrue(message.contains("HTTP 422"))
            XCTAssertTrue(message.contains("Server returned an HTML error page"))
            XCTAssertTrue(message.contains("Oh no · GitHub"))
            XCTAssertFalse(message.contains("<!DOCTYPE html>"))
            XCTAssertFalse(message.contains("<html>"))
            XCTAssertFalse(message.contains("large diagnostic page"))
        }
    }

    func testLocalGitServiceCloneSucceedsWithWarningWhenLFSHydrationFails() async throws {
        let fm = FileManager.default
        let sourceURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSCloneSource")
        let cloneParentURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSCloneParent-\(UUID().uuidString)", isDirectory: true)
        let cloneURL = cloneParentURL.appendingPathComponent("clone", isDirectory: true)
        defer {
            try? fm.removeItem(at: sourceURL)
            try? fm.removeItem(at: cloneParentURL)
        }

        let pointer = GitLFSPointer(oid: String(repeating: "b", count: 64), size: 42)
        try pointer.serializedString.write(to: sourceURL.appendingPathComponent("asset.bin"), atomically: true, encoding: .utf8)
        let sourceService = LocalGitService(localURL: sourceURL)
        try await sourceService.stage(path: "asset.bin")
        _ = try await sourceService.commitLocal(
            message: "Add pointer fixture",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        try fm.createDirectory(at: cloneParentURL, withIntermediateDirectories: true)
        let cloneService = LocalGitService(localURL: cloneURL)
        let result = try await cloneService.clone(remoteURL: sourceURL.path, pat: "")

        XCTAssertEqual(result.fileCount, 1)
        XCTAssertTrue(result.lfsWarning?.contains("Git LFS") == true)
        XCTAssertTrue(cloneService.hasGitDirectory)
        XCTAssertNotNil(GitLFSPointer(data: try Data(contentsOf: cloneURL.appendingPathComponent("asset.bin"))))
    }

    func testGitLFSSSHAuthRequestBuildsAuthenticateCommandsForPrivateRemotes() throws {
        let sshURL = try XCTUnwrap(GitRemoteURL.parse("ssh://git@example.com:2222/owner/vault.git"))
        let download = try GitLFSSSHAuthRequest(
            remote: sshURL,
            credentials: .sshKey(username: "", privateKey: "test-key"),
            operation: .download
        )

        XCTAssertEqual(download.username, "git")
        XCTAssertEqual(download.host, "example.com")
        XCTAssertEqual(download.port, 2222)
        XCTAssertEqual(download.repositoryPath, "owner/vault.git")
        XCTAssertEqual(download.command, "git-lfs-authenticate 'owner/vault.git' download")

        let scpURL = try XCTUnwrap(GitRemoteURL.parse("git@github.com:owner/repo.git"))
        let upload = try GitLFSSSHAuthRequest(
            remote: scpURL,
            credentials: .sshKey(username: "deploy", privateKey: "test-key"),
            operation: .upload
        )

        XCTAssertEqual(upload.username, "deploy")
        XCTAssertEqual(upload.host, "github.com")
        XCTAssertEqual(upload.port, 22)
        XCTAssertEqual(upload.repositoryPath, "owner/repo.git")
        XCTAssertEqual(upload.command, "git-lfs-authenticate 'owner/repo.git' upload")
    }

    func testGitLFSHydrateUsesSSHLFSAuthenticateForPrivateSSHRemote() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSSSHHydrate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = git@github.com:example/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let realData = Data("private ssh lfs bytes\n".utf8)
        let oid = GitLFSPointer.sha256Hex(for: realData)
        let pointer = GitLFSPointer(oid: oid, size: Int64(realData.count))
        let fileURL = repoURL.appendingPathComponent("Manual.pdf")
        try Data(pointer.serializedString.utf8).write(to: fileURL)

        let ssh = MockGitLFSSSHAuthenticator { request, credentials in
            XCTAssertEqual(request.host, "github.com")
            XCTAssertEqual(request.username, "git")
            XCTAssertEqual(request.command, "git-lfs-authenticate 'example/vault.git' download")
            XCTAssertEqual(credentials.method, .sshKey)
            return GitLFSAccess(
                href: URL(string: "https://lfs.github.test/example/vault.git/info/lfs")!,
                headers: ["Authorization": "RemoteAuth download"],
                expiresAt: Date(timeIntervalSince1970: 4_000)
            )
        }

        let transport = MockGitLFSTransport { request, body in
            if request.url?.absoluteString == "https://lfs.github.test/example/vault.git/info/lfs/objects/batch" {
                let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "RemoteAuth download")
                XCTAssertTrue(bodyString.contains("\"operation\":\"download\""))
                return (Data("""
                {"objects":[{"oid":"\(oid)","size":\(realData.count),"actions":{"download":{"href":"https://objects.example.test/\(oid)"}}}]}
                """.utf8), 200)
            }

            if request.url?.absoluteString == "https://objects.example.test/\(oid)" {
                return (realData, 200)
            }

            XCTFail("Unexpected LFS request: \(request.url?.absoluteString ?? "<nil>")")
            return (Data(), 404)
        }

        let service = GitLFSService(
            localURL: repoURL,
            credentials: .sshKey(username: "git", privateKey: "test-private-key"),
            transport: transport,
            sshAuthenticator: ssh,
            now: { Date(timeIntervalSince1970: 1_000) }
        )

        let result = try await service.hydrateWorktree()

        XCTAssertEqual(result.downloadedCount, 1)
        XCTAssertEqual(ssh.requests.map(\.operation), [.download])
        XCTAssertEqual(try Data(contentsOf: fileURL), realData)
    }

    func testGitLFSUploadUsesSeparateSSHLFSAuthenticateOperationAndHeaders() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSSSHUpload-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = ssh://git@example.com:2222/owner/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let data = Data("upload me\n".utf8)
        let pointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: data), size: Int64(data.count))
        let objectURL = repoURL
            .appendingPathComponent(".git/lfs/objects", isDirectory: true)
            .appendingPathComponent(String(pointer.oid.prefix(2)), isDirectory: true)
            .appendingPathComponent(String(pointer.oid.dropFirst(2).prefix(2)), isDirectory: true)
            .appendingPathComponent(pointer.oid)
        try fm.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: objectURL)

        let ssh = MockGitLFSSSHAuthenticator { request, _ in
            XCTAssertEqual(request.host, "example.com")
            XCTAssertEqual(request.port, 2222)
            XCTAssertEqual(request.command, "git-lfs-authenticate 'owner/vault.git' upload")
            return GitLFSAccess(
                href: URL(string: "https://lfs.example.test/owner/vault.git/info/lfs")!,
                headers: ["Authorization": "RemoteAuth upload"]
            )
        }

        let transport = MockGitLFSTransport { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://lfs.example.test/owner/vault.git/info/lfs/objects/batch")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "RemoteAuth upload")
            let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
            XCTAssertTrue(bodyString.contains("\"operation\":\"upload\""))
            XCTAssertTrue(bodyString.contains(pointer.oid))
            return (Data("""
            {"objects":[{"oid":"\(pointer.oid)","size":\(pointer.size)}]}
            """.utf8), 200)
        }

        let uploaded = try await GitLFSService(
            localURL: repoURL,
            credentials: .sshKey(username: "git", privateKey: "test-private-key"),
            transport: transport,
            sshAuthenticator: ssh
        ).uploadObjects([pointer])

        XCTAssertEqual(uploaded, 0)
        XCTAssertEqual(ssh.requests.map(\.operation), [.upload])
    }

    func testGitLFSBatchRefreshesSSHAccessAfterAuthFailure() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSSSHRefresh-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        try """
        [remote "origin"]
            url = git@example.com:owner/vault.git
        """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let realData = Data("refresh token bytes\n".utf8)
        let oid = GitLFSPointer.sha256Hex(for: realData)
        let pointer = GitLFSPointer(oid: oid, size: Int64(realData.count))
        let fileURL = repoURL.appendingPathComponent("asset.bin")
        try Data(pointer.serializedString.utf8).write(to: fileURL)

        var batchAttempts = 0
        var authHeaders: [String] = []
        let ssh = MockGitLFSSSHAuthenticator { _, _ in
            let token = "Bearer token-\(authHeaders.count + 1)"
            return GitLFSAccess(
                href: URL(string: "https://lfs.example.test/owner/vault.git/info/lfs")!,
                headers: ["Authorization": token],
                expiresAt: Date(timeIntervalSince1970: 4_000)
            )
        }

        let transport = MockGitLFSTransport { request, _ in
            if request.url?.absoluteString == "https://lfs.example.test/owner/vault.git/info/lfs/objects/batch" {
                batchAttempts += 1
                authHeaders.append(request.value(forHTTPHeaderField: "Authorization") ?? "")
                if batchAttempts == 1 {
                    return (Data(), 401)
                }
                return (Data("""
                {"objects":[{"oid":"\(oid)","size":\(realData.count),"actions":{"download":{"href":"https://objects.example.test/\(oid)"}}}]}
                """.utf8), 200)
            }

            if request.url?.absoluteString == "https://objects.example.test/\(oid)" {
                return (realData, 200)
            }

            XCTFail("Unexpected LFS request: \(request.url?.absoluteString ?? "<nil>")")
            return (Data(), 404)
        }

        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .sshKey(username: "git", privateKey: "test-private-key"),
            transport: transport,
            sshAuthenticator: ssh,
            now: { Date(timeIntervalSince1970: 1_000) }
        ).hydrateWorktree()

        XCTAssertEqual(result.downloadedCount, 1)
        XCTAssertEqual(ssh.requests.count, 2)
        XCTAssertEqual(authHeaders, ["Bearer token-1", "Bearer token-2"])
    }

    func testLocalGitServiceStagesLFSTrackedFilesAsPointersAndKeepsHydratedWorktreeClean() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSStage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        try "*.pdf filter=lfs diff=lfs merge=lfs -text\n".write(
            to: repoURL.appendingPathComponent(".gitattributes"),
            atomically: true,
            encoding: .utf8
        )
        let docsURL = repoURL.appendingPathComponent("Docs", isDirectory: true)
        try fm.createDirectory(at: docsURL, withIntermediateDirectories: true)
        let pdfURL = docsURL.appendingPathComponent("Manual.pdf")
        let pdfData = Data("%PDF-1.7\nactual binary-ish content\n".utf8)
        try pdfData.write(to: pdfURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll()
        _ = try await service.commitLocal(
            message: "Add LFS PDF",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let committedBlob = try headBlobString(repoURL: repoURL, path: "Docs/Manual.pdf")
        let committedPointer = try XCTUnwrap(GitLFSPointer(data: Data(committedBlob.utf8)))

        XCTAssertEqual(committedPointer.oid, GitLFSPointer.sha256Hex(for: pdfData))
        XCTAssertEqual(committedPointer.size, Int64(pdfData.count))
        XCTAssertEqual(try Data(contentsOf: pdfURL), pdfData)

        let repoInfo = try await service.repoInfo()
        XCTAssertEqual(repoInfo.changeCount, 0)
    }

    func testLocalGitServiceTreatsExistingHydratedLFSObjectMirrorAsClean() async throws {
        let fm = FileManager.default
        let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSMirrorClean-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repoURL) }

        var repo: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repo, repoURL.path, 0), 0)
        if let repo { git_repository_free(repo) }

        try "*.pdf filter=lfs diff=lfs merge=lfs -text\n".write(
            to: repoURL.appendingPathComponent(".gitattributes"),
            atomically: true,
            encoding: .utf8
        )

        let data = Data("previously hydrated pdf bytes\n".utf8)
        let pointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: data), size: Int64(data.count))
        try pointer.serializedString.write(to: repoURL.appendingPathComponent("Manual.pdf"), atomically: true, encoding: .utf8)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll()
        _ = try await service.commitLocal(
            message: "Add LFS pointer",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let objectURL = lfsObjectURL(repoURL: repoURL, pointer: pointer)
        try fm.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: objectURL)
        try data.write(to: repoURL.appendingPathComponent("Manual.pdf"))

        let mirrorDate = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: mirrorDate], ofItemAtPath: objectURL.path)
        try fm.setAttributes([.modificationDate: mirrorDate], ofItemAtPath: repoURL.appendingPathComponent("Manual.pdf").path)

        let repoInfo = try await service.repoInfo()

        XCTAssertEqual(repoInfo.changeCount, 0)
    }

    func testLocalGitServiceReportsAutoLFSCandidatesWithoutModifyingGitattributes() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSCandidate")
        defer { try? fm.removeItem(at: repoURL) }

        let mediaURL = repoURL.appendingPathComponent("Media", isDirectory: true)
        try fm.createDirectory(at: mediaURL, withIntermediateDirectories: true)
        let movieURL = mediaURL.appendingPathComponent("clip.mov")
        try Data(repeating: 0xAA, count: 4096).write(to: movieURL)

        let service = LocalGitService(localURL: repoURL)
        let candidates = try await service.lfsAutoTrackingCandidates(paths: ["Media/clip.mov"])

        XCTAssertEqual(candidates.map(\.path), ["Media/clip.mov"])
        XCTAssertEqual(candidates.first?.patterns, ["*.mov", "*.MOV"])
        XCTAssertFalse(fm.fileExists(atPath: repoURL.appendingPathComponent(".gitattributes").path))

        try await service.stage(path: "Media/clip.mov")
        _ = try await service.commitLocal(
            message: "Stage without LFS confirmation",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        XCTAssertEqual(try Data(contentsOf: movieURL), Data(repeating: 0xAA, count: 4096))
        XCTAssertNil(GitLFSPointer(data: Data(try headBlobString(repoURL: repoURL, path: "Media/clip.mov").utf8)))
        XCTAssertFalse(fm.fileExists(atPath: repoURL.appendingPathComponent(".gitattributes").path))
    }

    func testLocalGitServiceAutoTracksPDFAsLFSWithoutExistingGitattributes() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-AutoLFSPDF")
        defer { try? fm.removeItem(at: repoURL) }

        let docsURL = repoURL.appendingPathComponent("Docs", isDirectory: true)
        try fm.createDirectory(at: docsURL, withIntermediateDirectories: true)
        let pdfURL = docsURL.appendingPathComponent("Manual.pdf")
        var pdfData = Data("%PDF-1.7\n".utf8)
        pdfData.append(Data(repeating: 0xA5, count: 1024))
        try pdfData.write(to: pdfURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll(lfsAutoTrack: true)
        _ = try await service.commitLocal(
            message: "Auto-track PDF",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let committedBlob = try headBlobString(repoURL: repoURL, path: "Docs/Manual.pdf")
        let pointer = try XCTUnwrap(GitLFSPointer(data: Data(committedBlob.utf8)))
        XCTAssertEqual(pointer.oid, GitLFSPointer.sha256Hex(for: pdfData))
        XCTAssertEqual(pointer.size, Int64(pdfData.count))
        XCTAssertEqual(try Data(contentsOf: pdfURL), pdfData)
        XCTAssertTrue(fm.fileExists(atPath: lfsObjectURL(repoURL: repoURL, pointer: pointer).path))

        let attributes = try headBlobString(repoURL: repoURL, path: ".gitattributes")
        XCTAssertTrue(attributes.contains("*.pdf filter=lfs diff=lfs merge=lfs -text"))
    }

    func testLocalGitServiceAutoTracksUppercaseMOVAndAppendsGitattributesRule() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-AutoLFSMOV")
        defer { try? fm.removeItem(at: repoURL) }

        try "*.mp4 filter=lfs diff=lfs merge=lfs -text\n".write(
            to: repoURL.appendingPathComponent(".gitattributes"),
            atomically: true,
            encoding: .utf8
        )

        let videosURL = repoURL.appendingPathComponent("raw/assets/videos", isDirectory: true)
        try fm.createDirectory(at: videosURL, withIntermediateDirectories: true)
        let movURL = videosURL.appendingPathComponent("IMG_3617.MOV")
        var movData = Data("ftypqt  ".utf8)
        movData.append(Data(repeating: 0xCC, count: 4096))
        try movData.write(to: movURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll(lfsAutoTrack: true)
        _ = try await service.commitLocal(
            message: "Auto-track MOV",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let committedBlob = try headBlobString(repoURL: repoURL, path: "raw/assets/videos/IMG_3617.MOV")
        let pointer = try XCTUnwrap(GitLFSPointer(data: Data(committedBlob.utf8)))
        XCTAssertEqual(pointer.oid, GitLFSPointer.sha256Hex(for: movData))
        XCTAssertEqual(pointer.size, Int64(movData.count))
        XCTAssertEqual(try Data(contentsOf: movURL), movData)

        let attributes = try headBlobString(repoURL: repoURL, path: ".gitattributes")
        XCTAssertTrue(attributes.contains("*.mp4 filter=lfs diff=lfs merge=lfs -text"))
        XCTAssertTrue(attributes.contains("*.MOV filter=lfs diff=lfs merge=lfs -text"))
    }

    func testLocalGitServiceAutoTracksUnknownLargeBinaryWithExactPathRule() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-AutoLFSUnknownLarge")
        defer { try? fm.removeItem(at: repoURL) }

        let blobsURL = repoURL.appendingPathComponent("raw/assets/blobs", isDirectory: true)
        try fm.createDirectory(at: blobsURL, withIntermediateDirectories: true)
        let blobURL = blobsURL.appendingPathComponent("session.capture")
        let largeData = Data(repeating: 0, count: Int(GitLFSAutoTrackingPolicy.default.largeFileThresholdBytes) + 1)
        try largeData.write(to: blobURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll(lfsAutoTrack: true)
        _ = try await service.commitLocal(
            message: "Auto-track large binary",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let committedBlob = try headBlobString(repoURL: repoURL, path: "raw/assets/blobs/session.capture")
        let pointer = try XCTUnwrap(GitLFSPointer(data: Data(committedBlob.utf8)))
        XCTAssertEqual(pointer.oid, GitLFSPointer.sha256Hex(for: largeData))
        XCTAssertEqual(pointer.size, Int64(largeData.count))
        XCTAssertEqual(try Data(contentsOf: blobURL), largeData)
        XCTAssertTrue(fm.fileExists(atPath: lfsObjectURL(repoURL: repoURL, pointer: pointer).path))

        let attributes = try headBlobString(repoURL: repoURL, path: ".gitattributes")
        XCTAssertTrue(attributes.contains("/raw/assets/blobs/session.capture filter=lfs diff=lfs merge=lfs -text"))
    }

    func testLocalGitServiceDoesNotAutoTrackSmallMarkdownFile() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-NoAutoLFSText")
        defer { try? fm.removeItem(at: repoURL) }

        let note = "# Notes\nThis should stay as normal Git text.\n"
        try note.write(to: repoURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        let service = LocalGitService(localURL: repoURL)
        try await service.stageAll()
        _ = try await service.commitLocal(
            message: "Add markdown",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let committedBlob = try headBlobString(repoURL: repoURL, path: "README.md")
        XCTAssertEqual(committedBlob, note)
        XCTAssertNil(GitLFSPointer(data: Data(committedBlob.utf8)))
        XCTAssertFalse(fm.fileExists(atPath: repoURL.appendingPathComponent(".gitattributes").path))
    }

    func testLocalGitServiceStagesAndCommitsGitattributesForAutoLFSRule() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-AutoLFSAttributes")
        defer { try? fm.removeItem(at: repoURL) }

        let designURL = repoURL.appendingPathComponent("Design", isDirectory: true)
        try fm.createDirectory(at: designURL, withIntermediateDirectories: true)
        let figURL = designURL.appendingPathComponent("mockup.fig")
        try Data(repeating: 0xFA, count: 256).write(to: figURL)

        let service = LocalGitService(localURL: repoURL)
        try await service.stage(path: "Design/mockup.fig", oldPath: nil, lfsAutoTrack: true)
        _ = try await service.commitLocal(
            message: "Add design asset",
            authorName: "SyncMD Tests",
            authorEmail: "tests@example.com"
        )

        let attributes = try headBlobString(repoURL: repoURL, path: ".gitattributes")
        XCTAssertTrue(attributes.contains("*.fig filter=lfs diff=lfs merge=lfs -text"))
        XCTAssertNotNil(GitLFSPointer(data: Data(try headBlobString(repoURL: repoURL, path: "Design/mockup.fig").utf8)))
    }

    func testLocalGitServicePrePushValidationBlocksLargeStagedNonLFSBlob() async throws {
        let fm = FileManager.default
        let repoURL = try makeTemporaryGitRepository(prefix: "SyncMD-LFSPrePushBlock")
        defer { try? fm.removeItem(at: repoURL) }

        let bypassURL = repoURL.appendingPathComponent("Bypass", isDirectory: true)
        try fm.createDirectory(at: bypassURL, withIntermediateDirectories: true)
        let largePath = "Bypass/large.customblob"
        let largeURL = repoURL.appendingPathComponent(largePath)
        let largeData = Data(repeating: 0, count: Int(GitLFSAutoTrackingPolicy.default.largeFileThresholdBytes) + 1)
        try largeData.write(to: largeURL)
        try stagePathBypassingLocalGitService(repoURL: repoURL, path: largePath)

        let service = LocalGitService(localURL: repoURL)
        do {
            _ = try await service.commitAndPush(
                message: "Bypass LFS",
                authorName: "SyncMD Tests",
                authorEmail: "tests@example.com",
                pat: ""
            )
            XCTFail("Expected pre-push validation to block the large non-LFS blob")
        } catch LocalGitError.lfsLargeBlobsNotTracked(let message) {
            XCTAssertTrue(message.contains(largePath))
            XCTAssertTrue(message.contains("Git LFS"))
        }
    }

    func testGitLFSSSHHostKeyTrustStoreAcceptsPersistedTrustedHostKey() throws {
        let trustURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-HostKeys-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }

        let store = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        try store.trust(fingerprint: "SHA256:trusted", host: "GitHub.com", port: 22)

        let reloaded = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        XCTAssertNoThrow(try reloaded.validate(fingerprint: "SHA256:trusted", host: "github.com", port: 22))
    }

    func testGitLFSSSHHostKeyTrustStoreRejectsUnknownHostKeyWithFingerprintDetails() throws {
        let trustURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-HostKeys-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }

        let store = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)

        XCTAssertThrowsError(try store.validate(fingerprint: "SHA256:new-key", host: "git.example.com", port: 2222)) { error in
            guard let trustError = error as? GitLFSSSHHostKeyTrustError,
                  case let .unknownHostKey(host, port, fingerprint) = trustError else {
                return XCTFail("Expected unknown host-key trust error, got \(error)")
            }
            XCTAssertEqual(host, "git.example.com")
            XCTAssertEqual(port, 2222)
            XCTAssertEqual(fingerprint, "SHA256:new-key")
            XCTAssertTrue(error.localizedDescription.contains("SHA256:new-key"))
            XCTAssertTrue(error.localizedDescription.contains("git.example.com:2222"))
        }
    }

    func testGitLFSSSHHostKeyTrustStoreRejectsChangedHostKey() throws {
        let trustURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-HostKeys-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }

        let store = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        try store.trust(fingerprint: "SHA256:old-key", host: "git.example.com", port: 22)

        XCTAssertThrowsError(try store.validate(fingerprint: "SHA256:new-key", host: "git.example.com", port: 22)) { error in
            guard let trustError = error as? GitLFSSSHHostKeyTrustError,
                  case let .changedHostKey(host, port, expected, actual) = trustError else {
                return XCTFail("Expected changed host-key trust error, got \(error)")
            }
            XCTAssertEqual(host, "git.example.com")
            XCTAssertEqual(port, 22)
            XCTAssertEqual(expected, "SHA256:old-key")
            XCTAssertEqual(actual, "SHA256:new-key")
            XCTAssertTrue(error.localizedDescription.contains("changed"))
            XCTAssertTrue(error.localizedDescription.contains("SHA256:old-key"))
            XCTAssertTrue(error.localizedDescription.contains("SHA256:new-key"))
        }
    }

    func testGitLFSSSHHostKeyTrustStoreKeepsHostPortsDistinct() throws {
        let trustURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-HostKeys-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: trustURL) }

        let store = GitLFSSSHHostKeyFileTrustStore(fileURL: trustURL)
        try store.trust(fingerprint: "SHA256:port-22", host: "git.example.com", port: 22)

        XCTAssertNoThrow(try store.validate(fingerprint: "SHA256:port-22", host: "git.example.com", port: 22))
        XCTAssertThrowsError(try store.validate(fingerprint: "SHA256:port-22", host: "git.example.com", port: 2222)) { error in
            guard let trustError = error as? GitLFSSSHHostKeyTrustError,
                  case .unknownHostKey = trustError else {
                return XCTFail("Expected unknown host-key trust error for distinct port, got \(error)")
            }
        }

        try store.trust(fingerprint: "SHA256:port-2222", host: "git.example.com", port: 2222)
        XCTAssertNoThrow(try store.validate(fingerprint: "SHA256:port-2222", host: "git.example.com", port: 2222))
        XCTAssertThrowsError(try store.validate(fingerprint: "SHA256:port-2222", host: "git.example.com", port: 22)) { error in
            guard let trustError = error as? GitLFSSSHHostKeyTrustError,
                  case .changedHostKey = trustError else {
                return XCTFail("Expected changed host-key trust error for the separately-pinned port, got \(error)")
            }
        }
    }

    func testGitLFSCreateLockPostsLocksAPI() async throws {
        let repoURL = try makeLFSLockingRepo()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let transport = MockGitLFSTransport { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://git.example.com/team/vault.git/info/lfs/locks")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.git-lfs+json")
            let bodyData = try XCTUnwrap(body)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["path"] as? String, "Docs/Manual.pdf")
            let ref = try XCTUnwrap(json["ref"] as? [String: Any])
            XCTAssertEqual(ref["name"] as? String, "refs/heads/main")
            return (Data("""
            {"lock":{"id":"lock-1","path":"Docs/Manual.pdf","locked_at":"2026-05-14T12:00:00Z","owner":{"name":"Cody"}}}
            """.utf8), 200)
        }

        let lock = try await GitLFSService(
            localURL: repoURL,
            credentials: .httpsToken(username: "cody", password: "secret"),
            transport: transport
        ).createLock(path: "Docs/Manual.pdf", refName: "refs/heads/main")

        XCTAssertEqual(lock?.id, "lock-1")
        XCTAssertEqual(lock?.path, "Docs/Manual.pdf")
        XCTAssertEqual(lock?.owner?.name, "Cody")
        XCTAssertEqual(lock?.lockedAt, ISO8601DateFormatter().date(from: "2026-05-14T12:00:00Z"))
    }

    func testGitLFSListLocksUsesLocksAPI() async throws {
        let repoURL = try makeLFSLockingRepo()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let transport = MockGitLFSTransport { request, body in
            XCTAssertNil(body)
            XCTAssertEqual(request.httpMethod, "GET")
            let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.path, "/team/vault.git/info/lfs/locks")
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == "path" })?.value, "Docs/Manual.pdf")
            return (Data("""
            {"locks":[{"id":"lock-1","path":"Docs/Manual.pdf","locked_at":"2026-05-14T12:00:00Z","owner":{"name":"Cody"}}],"next_cursor":"next-page"}
            """.utf8), 200)
        }

        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .none,
            transport: transport
        ).listLocks(path: "Docs/Manual.pdf")

        XCTAssertEqual(result.locks.map(\.id), ["lock-1"])
        XCTAssertEqual(result.nextCursor, "next-page")
    }

    func testGitLFSUnlockLockPostsUnlockAPI() async throws {
        let repoURL = try makeLFSLockingRepo()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let transport = MockGitLFSTransport { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://git.example.com/team/vault.git/info/lfs/locks/lock-1/unlock")
            XCTAssertEqual(request.httpMethod, "POST")
            let bodyString = String(data: try XCTUnwrap(body), encoding: .utf8) ?? ""
            XCTAssertTrue(bodyString.contains("\"force\":true"))
            return (Data("""
            {"lock":{"id":"lock-1","path":"Docs/Manual.pdf","locked_at":"2026-05-14T12:00:00Z","owner":{"name":"Cody"}}}
            """.utf8), 200)
        }

        let lock = try await GitLFSService(
            localURL: repoURL,
            credentials: .none,
            transport: transport
        ).unlockLock(id: "lock-1", force: true)

        XCTAssertEqual(lock?.id, "lock-1")
        XCTAssertEqual(lock?.path, "Docs/Manual.pdf")
    }

    func testGitLFSVerifyLocksReturnsOursAndTheirs() async throws {
        let repoURL = try makeLFSLockingRepo()
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let transport = MockGitLFSTransport { request, body in
            XCTAssertEqual(request.url?.absoluteString, "https://git.example.com/team/vault.git/info/lfs/locks/verify")
            XCTAssertEqual(request.httpMethod, "POST")
            let bodyData = try XCTUnwrap(body)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let ref = try XCTUnwrap(json["ref"] as? [String: Any])
            XCTAssertEqual(ref["name"] as? String, "refs/heads/main")
            return (Data("""
            {"ours":[{"id":"ours-1","path":"Mine.pdf","locked_at":"2026-05-14T12:00:00Z","owner":{"name":"Cody"}}],"theirs":[{"id":"theirs-1","path":"Theirs.pdf","locked_at":"2026-05-14T12:01:00Z","owner":{"name":"Alex"}}],"next_cursor":"cursor-2"}
            """.utf8), 200)
        }

        let result = try await GitLFSService(
            localURL: repoURL,
            credentials: .none,
            transport: transport
        ).verifyLocks(refName: "refs/heads/main")

        XCTAssertTrue(result.lockingSupported)
        XCTAssertEqual(result.ours.map(\.path), ["Mine.pdf"])
        XCTAssertEqual(result.theirs.map(\.owner?.name), ["Alex"])
        XCTAssertEqual(result.nextCursor, "cursor-2")
    }

    func testGitLFSPushVerificationBlocksChangedFileLockedBySomeoneElse() async throws {
        let repoURL = try makeLFSLockingRepo(attributes: "*.pdf filter=lfs diff=lfs merge=lfs -text lockable\n")
        defer { try? FileManager.default.removeItem(at: repoURL) }

        let transport = MockGitLFSTransport { request, _ in
            XCTAssertEqual(request.url?.absoluteString, "https://git.example.com/team/vault.git/info/lfs/locks/verify")
            return (Data("""
            {"ours":[],"theirs":[{"id":"theirs-1","path":"Docs/Manual.pdf","locked_at":"2026-05-14T12:01:00Z","owner":{"name":"Alex"}}]}
            """.utf8), 200)
        }

        let service = GitLFSService(localURL: repoURL, credentials: .none, transport: transport)

        do {
            try await service.verifyPushAllowed(
                changedPaths: ["Docs/Manual.pdf", "README.md"],
                refName: "refs/heads/main"
            )
            XCTFail("Expected push verification to reject another user's lock")
        } catch LocalGitError.lfsFailed(let message) {
            XCTAssertTrue(message.contains("Docs/Manual.pdf"))
            XCTAssertTrue(message.contains("Alex"))
        }
    }

    func testGitLFSUnsupportedLockingDegradesCleanly() async throws {
        let repoURL = try makeLFSLockingRepo(attributes: "*.pdf filter=lfs diff=lfs merge=lfs -text lockable\n")
        defer { try? FileManager.default.removeItem(at: repoURL) }

        var requestCount = 0
        let transport = MockGitLFSTransport { _, _ in
            requestCount += 1
            return (Data(), 501)
        }
        let service = GitLFSService(localURL: repoURL, credentials: .none, transport: transport)

        let result = try await service.verifyLocks(refName: "refs/heads/main")
        XCTAssertFalse(result.lockingSupported)
        XCTAssertTrue(GitLFSAttributes.load(from: repoURL).isLockable(path: "Docs/Manual.pdf"))
        try await service.verifyPushAllowed(changedPaths: ["Docs/Manual.pdf"], refName: "refs/heads/main")
        XCTAssertEqual(requestCount, 2)
    }

}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {}
}

private actor RecordingPremiumTransport: PremiumHTTPTransport {
    private var values: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        values.append(request)
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
    }
    func requests() -> [URLRequest] { values }
}

private func premiumTransaction(
    id: UInt64,
    productID: String = PremiumProductIdentifiers.default.monthly
) -> PremiumVerifiedTransaction {
    PremiumVerifiedTransaction(
        productID: productID,
        transactionID: id,
        originalTransactionID: 1,
        purchaseDate: Date(timeIntervalSince1970: 100),
        expirationDate: Date.distantFuture,
        revocationDate: nil,
        appAccountToken: nil,
        environment: .sandbox,
        signedTransaction: "signed-jws"
    )
}

private actor FakePremiumStorefront: PremiumStorefront {
    private var entitlements: [PremiumVerifiedTransaction] = []
    private var purchaseOutcome: PremiumPurchaseOutcome = .pending
    private var finishedIDs: [UInt64] = []
    private var syncs = 0
    private var continuation: AsyncStream<PremiumFinishableTransaction>.Continuation?

    func setAppAccountToken(_ token: UUID) {}
    func products(identifiers: [String]) async throws -> [PremiumProduct] {
        identifiers.map { PremiumProduct(id: $0, displayName: $0, displayPrice: "$1.99", period: .month) }
    }
    func currentEntitlements() async -> [PremiumVerifiedTransaction] { entitlements }
    func purchase(productID: String) async throws -> PremiumPurchaseOutcome { purchaseOutcome }
    func sync() async throws { syncs += 1 }
    nonisolated func transactionUpdates() -> AsyncStream<PremiumFinishableTransaction> {
        AsyncStream { continuation in Task { await self.setContinuation(continuation) } }
    }
    func finish(_ id: UInt64) { finishedIDs.append(id) }
    func setPurchase(_ value: PremiumPurchaseOutcome) { purchaseOutcome = value }
    func setEntitlements(_ values: [PremiumVerifiedTransaction]) { entitlements = values }
    func setContinuation(_ value: AsyncStream<PremiumFinishableTransaction>.Continuation) { continuation = value }
    func finishable(_ transaction: PremiumVerifiedTransaction) -> PremiumFinishableTransaction {
        PremiumFinishableTransaction(value: transaction) { await self.finish(transaction.transactionID) }
    }
    func emit(_ transaction: PremiumVerifiedTransaction) { continuation?.yield(finishable(transaction)) }
    func finished() -> [UInt64] { finishedIDs }
    func syncCount() -> Int { syncs }
}

@MainActor
private struct PremiumRuntimeTestHarness {
    let runtime: PremiumRuntime
    let provider: FakeAssistRepositoryProvider
    let registrar: RecordingRemoteNotificationRegistrar
    let defaultsSuite: String
    let installationID: UUID
    let keychain: any PremiumKeychainStoring

    static func make(
        api: ControllablePremiumRelayAPI,
        installationID: UUID = UUID(),
        repo existingRepo: RepoConfig? = nil,
        activeEntitlement: Bool = true,
        keychain: any PremiumKeychainStoring = SystemPremiumKeychainStore()
    ) async -> PremiumRuntimeTestHarness {
        let defaultsSuite = "premium-runtime-\(installationID.uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let storefront = FakePremiumStorefront()
        await storefront.setEntitlements(activeEntitlement ? [premiumTransaction(id: 501)] : [])
        let entitlement = PremiumEntitlementStore(storefront: storefront, identifiers: .default, defaults: defaults)
        var repo = existingRepo ?? RepoConfig(repoURL: "owner/repo", branch: "main", authorName: "One", authorEmail: "one@example.com", vaultFolderName: "one")
        if existingRepo == nil {
            repo.assist = RepoAssistSettings(enabled: true, channel: "channel_12345678", selectedBranch: "main")
        }
        let provider = FakeAssistRepositoryProvider(
            repo: repo,
            repository: FakeGitRepository(repoInfoResult: LocalRepoInfo(branch: "main", commitSHA: String(repeating: "1", count: 40), changeCount: 0))
        )
        let coordinator = BackgroundSyncCoordinator(
            entitlementIsActive: { entitlement.state.isActive },
            repositoryProvider: provider,
            conditionsProvider: PermissiveBackgroundSyncConditions()
        )
        let registrar = RecordingRemoteNotificationRegistrar()
        let runtime = PremiumRuntime(
            entitlementStore: entitlement,
            coordinator: coordinator,
            repositoryProvider: provider,
            api: api,
            registrar: registrar,
            installation: PremiumInstallation(installationID: installationID, bundleID: "bontecou.Sync-md", appVersion: "test"),
            environment: .sandbox,
            bridge: PremiumNotificationBridge(),
            keychain: keychain
        )
        return PremiumRuntimeTestHarness(
            runtime: runtime,
            provider: provider,
            registrar: registrar,
            defaultsSuite: defaultsSuite,
            installationID: installationID,
            keychain: keychain
        )
    }

    func cleanup() {
        UserDefaults.standard.removeObject(forKey: "premium.relay-consent.\(installationID.uuidString)")
        UserDefaults.standard.removeObject(forKey: "premium.apns-token-generation.sandbox.\(installationID.uuidString)")
        keychain.delete(key: "premium.apns-token-generation.keychain.sandbox.\(installationID.uuidString)")
        UserDefaults.standard.removeObject(forKey: "premium.relay-deletion-barrier.\(installationID.uuidString)")
        keychain.delete(key: "premium.relay-deletion-credential.\(installationID.uuidString)")
        keychain.delete(key: "premium.relay-deletion-state.\(installationID.uuidString)")
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        keychain.delete(key: "premium.apns-token.sandbox.\(installationID.uuidString)")
    }
}

private final class ControllablePremiumKeychain: PremiumKeychainStoring {
    private var values: [String: String] = [:]
    private var failingSaveKeys: Set<String> = []
    private var failingSaveValues: [String: Set<String>] = [:]
    private var failingLoadKeys: Set<String> = []

    func load(key: String) -> String? {
        guard !failingLoadKeys.contains(key) else { return nil }
        return values[key]
    }

    func save(key: String, value: String) -> OSStatus {
        guard !failingSaveKeys.contains(key), failingSaveValues[key]?.contains(value) != true else { return errSecNotAvailable }
        values[key] = value
        return errSecSuccess
    }

    func delete(key: String) { values.removeValue(forKey: key) }
    func value(for key: String) -> String? { values[key] }
    func failSave(for key: String) { failingSaveKeys.insert(key) }
    func allowSave(for key: String) { failingSaveKeys.remove(key) }
    func failSave(for key: String, value: String) { failingSaveValues[key, default: []].insert(value) }
    func allowSave(for key: String, value: String) { failingSaveValues[key]?.remove(value) }
    func failLoad(for key: String) { failingLoadKeys.insert(key) }
    func allowLoad(for key: String) { failingLoadKeys.remove(key) }
}

@MainActor
private final class RecordingRemoteNotificationRegistrar: RemoteNotificationRegistering, @unchecked Sendable {
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0
    func register() { registerCount += 1 }
    func unregister() { unregisterCount += 1 }
}

@MainActor
private final class ControllablePremiumRelayAPI: PremiumRelayManaging, @unchecked Sendable {
    private(set) var registrationRequests: [PremiumDeviceRegistrationRequest] = []
    private(set) var deviceDeletionRequests: [PremiumDeviceDeletionRequest] = []
    private(set) var installationDeletionCount = 0
    private(set) var authorizationCount = 0
    private(set) var githubLinkAttempts = 0
    var rejectFirstGitHubLinkAsUnauthorized = false
    private let firstGitHubLinkStarted: XCTestExpectation?
    private let firstGitHubLinkGate: AsyncGate?
    private(set) var blockOnlyFirstInstallationDeletion = false
    private(set) var relayToken: String?
    private(set) var relayRegistrationGeneration: UInt64 = 0
    private let firstRegistrationStarted: XCTestExpectation?
    private let firstRegistrationGate: AsyncGate?
    private var deletionStarted: XCTestExpectation?
    private let deletionGate: AsyncGate?
    private let enrollmentStarted: XCTestExpectation?
    private let enrollmentGate: AsyncGate?

    init(
        firstRegistrationStarted: XCTestExpectation? = nil,
        firstRegistrationGate: AsyncGate? = nil,
        deletionStarted: XCTestExpectation? = nil,
        deletionGate: AsyncGate? = nil,
        blockOnlyFirstInstallationDeletion: Bool = false,
        rejectFirstGitHubLinkAsUnauthorized: Bool = false,
        firstGitHubLinkStarted: XCTestExpectation? = nil,
        firstGitHubLinkGate: AsyncGate? = nil,
        enrollmentStarted: XCTestExpectation? = nil,
        enrollmentGate: AsyncGate? = nil
    ) {
        self.firstRegistrationStarted = firstRegistrationStarted
        self.firstRegistrationGate = firstRegistrationGate
        self.deletionStarted = deletionStarted
        self.deletionGate = deletionGate
        self.blockOnlyFirstInstallationDeletion = blockOnlyFirstInstallationDeletion
        self.rejectFirstGitHubLinkAsUnauthorized = rejectFirstGitHubLinkAsUnauthorized
        self.firstGitHubLinkStarted = firstGitHubLinkStarted
        self.firstGitHubLinkGate = firstGitHubLinkGate
        self.enrollmentStarted = enrollmentStarted
        self.enrollmentGate = enrollmentGate
    }

    func authorizeEntitlement(_ request: PremiumEntitlementUploadRequest) async throws -> PremiumInstallationCredential {
        authorizationCount += 1
        return PremiumInstallationCredential(installationID: request.installation.installationID, token: "test-bearer-\(authorizationCount)", deletionToken: "test-delete-\(authorizationCount)", expiresAt: .distantFuture)
    }
    func registerDevice(_ request: PremiumDeviceRegistrationRequest, credential: PremiumInstallationCredential) async throws {
        registrationRequests.append(request)
        if registrationRequests.count == 1, let firstRegistrationGate {
            firstRegistrationStarted?.fulfill()
            await firstRegistrationGate.wait()
        }
        if request.registrationGeneration >= relayRegistrationGeneration {
            relayToken = request.token
            relayRegistrationGeneration = request.registrationGeneration
        }
    }
    func deleteDevice(_ request: PremiumDeviceDeletionRequest, credential: PremiumInstallationCredential) async throws {
        deviceDeletionRequests.append(request)
        if request.token == nil || request.token == relayToken { relayToken = nil }
    }
    func startGitHubLink(credential: PremiumInstallationCredential) async throws -> PremiumGitHubLink {
        githubLinkAttempts += 1
        if githubLinkAttempts == 1, let firstGitHubLinkGate {
            firstGitHubLinkStarted?.fulfill()
            await firstGitHubLinkGate.wait()
        }
        if rejectFirstGitHubLinkAsUnauthorized && githubLinkAttempts == 1 { throw PremiumAPIError.rejected(401) }
        return PremiumGitHubLink(url: URL(string: "https://github.example/link")!, expiresAt: .distantFuture)
    }
    func githubInstallations(credential: PremiumInstallationCredential) async throws -> [PremiumGitHubInstallationSummary] { [] }
    func createEnrollment(_ request: PremiumRepositoryEnrollmentRequest, credential: PremiumInstallationCredential) async throws -> PremiumRepositoryEnrollment {
        enrollmentStarted?.fulfill()
        if let enrollmentGate { await enrollmentGate.wait() }
        return PremiumRepositoryEnrollment(channel: "channel_12345678")
    }
    func deleteEnrollment(channel: String, credential: PremiumInstallationCredential) async throws {}
    func deleteInstallation(credential: PremiumInstallationCredential) async throws {
        installationDeletionCount += 1
        if let deletionStarted {
            self.deletionStarted = nil
            deletionStarted.fulfill()
        }
        if let deletionGate, !blockOnlyFirstInstallationDeletion || installationDeletionCount == 1 {
            await deletionGate.wait()
        }
    }
}

private actor FakeAssistConditions: BackgroundSyncConditionsProviding {
    private var value: BackgroundSyncConditions
    init(_ value: BackgroundSyncConditions) { self.value = value }
    func current() async -> BackgroundSyncConditions { value }
    func set(_ value: BackgroundSyncConditions) { self.value = value }
}

@MainActor
private final class FakeAssistRepositoryProvider: AssistRepositoryProviding {
    var repo: RepoConfig
    let repository: any GitRepositoryProtocol
    init(repo: RepoConfig, repository: any GitRepositoryProtocol) {
        self.repo = repo
        self.repository = repository
    }
    func assistRepositories() -> [RepoConfig] { [repo] }
    func assistRepository(id: UUID) -> RepoConfig? { repo.id == id ? repo : nil }
    func assistRepositoryInstance(id: UUID) throws -> any GitRepositoryProtocol { repository }
    func assistCredentials(for repo: RepoConfig) -> String { "" }
    func recordAssist(result: RepositoryPullResult?, health: RepoAssistHealth, repoID: UUID) {
        guard repo.id == repoID else { return }
        if case .updated(_, let sha) = result { repo.gitState.commitSHA = sha }
        repo.assist.health = health
    }
    func updateAssistSettings(repoID: UUID, _ settings: RepoAssistSettings) {
        guard repo.id == repoID else { return }
        repo.assist = settings
    }
    func setAssistConfigurationChangeHandler(_ handler: (@MainActor @Sendable () -> Void)?) {}
}

private func makeLFSLockingRepo(attributes: String = "") throws -> URL {
    let fm = FileManager.default
    let repoURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-LFSLocking-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: repoURL.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
    try """
    [remote "origin"]
        url = https://git.example.com/team/vault.git
    """.write(to: repoURL.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
    if !attributes.isEmpty {
        try attributes.write(to: repoURL.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    }
    return repoURL
}

private final class MockGitLFSTransport: GitLFSHTTPTransport, @unchecked Sendable {
    typealias Handler = (URLRequest, Data?) throws -> (Data, Int)

    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func response(for request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
        let (data, statusCode) = try handler(request, body)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (data, response)
    }
}

private final class FileDownloadOnlyLFSTransport: GitLFSHTTPTransport, @unchecked Sendable {
    private let pointer: GitLFSPointer
    private let payload: Data
    private let lock = NSLock()
    private var recordedDownloadCount = 0

    init(pointer: GitLFSPointer, payload: Data) {
        self.pointer = pointer
        self.payload = payload
    }

    var downloadCount: Int { lock.withLock { recordedDownloadCount } }

    func response(for request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "POST" else {
            throw LocalGitError.lfsFailed("LFS object download unexpectedly used the in-memory response API")
        }
        let data = Data("""
        {"objects":[{"oid":"\(pointer.oid)","size":\(pointer.size),"actions":{"download":{"href":"https://objects.example.test/\(pointer.oid)"}}}]}
        """.utf8)
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func downloadResponse(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        lock.withLock { recordedDownloadCount += 1 }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncMD-LFSDownload-\(UUID().uuidString)")
        try payload.write(to: fileURL)
        return (fileURL, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Records file-backed LFS uploads and deliberately rejects attempts to send
/// upload payloads through the Data API, which would load large objects into
/// memory on iOS.
private final class RecordingFileUploadLFSTransport: GitLFSHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let onFirstBatch: @Sendable () throws -> Void
    private var recordedOIDs: [String] = []
    private var recordedDataUploadAttempts = 0
    private var didRunBatchHook = false

    init(onFirstBatch: @escaping @Sendable () throws -> Void = {}) {
        self.onFirstBatch = onFirstBatch
    }

    var uploadedOIDs: [String] {
        lock.withLock { recordedOIDs }
    }

    var dataUploadAttemptCount: Int {
        lock.withLock { recordedDataUploadAttempts }
    }

    func response(for request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
        if request.url?.host == "uploads.example.test" {
            lock.withLock { recordedDataUploadAttempts += 1 }
            throw LocalGitError.lfsFailed("Upload unexpectedly used an in-memory body")
        }

        let body = try XCTUnwrap(body)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let objects = try XCTUnwrap(payload["objects"] as? [[String: Any]])
        let shouldRunHook = lock.withLock {
            guard !didRunBatchHook else { return false }
            didRunBatchHook = true
            return true
        }
        if shouldRunHook {
            try onFirstBatch()
        }
        let responseObjects = try objects.map { object -> [String: Any] in
            let oid = try XCTUnwrap(object["oid"] as? String)
            let size = try XCTUnwrap(object["size"] as? Int)
            return [
                "oid": oid,
                "size": size,
                "actions": [
                    "upload": ["href": "https://uploads.example.test/\(oid)"]
                ]
            ]
        }
        return try httpResponse(
            for: request,
            statusCode: 200,
            data: JSONSerialization.data(withJSONObject: ["transfer": "basic", "objects": responseObjects])
        )
    }

    func response(for request: URLRequest, uploadingFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        let info = try GitLFSPointer.sha256HexAndSize(forFileAt: fileURL)
        lock.withLock { recordedOIDs.append(info.oid) }
        return try httpResponse(for: request, statusCode: 200, data: Data())
    }

    private func httpResponse(
        for request: URLRequest,
        statusCode: Int,
        data: Data
    ) throws -> (Data, HTTPURLResponse) {
        let response = try XCTUnwrap(
            HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: statusCode, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }
}

private final class MockGitLFSSSHAuthenticator: GitLFSSSHAuthenticator, @unchecked Sendable {
    typealias Handler = (GitLFSSSHAuthRequest, GitRemoteCredentials) async throws -> GitLFSAccess

    private let handler: Handler
    private(set) var requests: [GitLFSSSHAuthRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func authenticate(request: GitLFSSSHAuthRequest, credentials: GitRemoteCredentials) async throws -> GitLFSAccess {
        requests.append(request)
        return try await handler(request, credentials)
    }
}

private func makeTemporaryGitRepository(prefix: String) throws -> URL {
    let fm = FileManager.default
    let repoURL = fm.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)

    var repo: OpaquePointer?
    let code = git_repository_init(&repo, repoURL.path, 0)
    if let repo { git_repository_free(repo) }
    guard code == 0 else {
        throw NSError(domain: "SyncMDTests.GitRepositoryInit", code: Int(code))
    }
    return repoURL
}

private func makeBareOrigin(at originURL: URL, copyingObjectsFrom sourceURL: URL, headSHA: String) throws {
    var origin: OpaquePointer?
    XCTAssertEqual(git_repository_init(&origin, originURL.path, 1), 0)
    if let origin { git_repository_free(origin) }
    let sourceObjects = sourceURL.appendingPathComponent(".git/objects", isDirectory: true)
    let targetObjects = originURL.appendingPathComponent("objects", isDirectory: true)
    try FileManager.default.removeItem(at: targetObjects)
    try FileManager.default.copyItem(at: sourceObjects, to: targetObjects)
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, originURL.path), 0)
    var oid = git_oid()
    XCTAssertEqual(headSHA.withCString { git_oid_fromstr(&oid, $0) }, 0)
    var ref: OpaquePointer?
    defer { if let ref { git_reference_free(ref) } }
    XCTAssertEqual(git_reference_create(&ref, repo, "refs/heads/main", &oid, 1, "test origin"), 0)
    XCTAssertEqual(git_repository_set_head(repo, "refs/heads/main"), 0)
}

private func setLocalAndRemoteTrackingRefs(repoURL: URL, localSHA: String, remoteSHA: String) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)
    var localOID = git_oid(), remoteOID = git_oid()
    XCTAssertEqual(localSHA.withCString { git_oid_fromstr(&localOID, $0) }, 0)
    XCTAssertEqual(remoteSHA.withCString { git_oid_fromstr(&remoteOID, $0) }, 0)
    var localRef: OpaquePointer?, remoteRef: OpaquePointer?
    defer {
        if let localRef { git_reference_free(localRef) }
        if let remoteRef { git_reference_free(remoteRef) }
    }
    XCTAssertEqual(git_reference_create(&localRef, repo, "refs/heads/main", &localOID, 1, "test reset"), 0)
    XCTAssertEqual(git_reference_create(&remoteRef, repo, "refs/remotes/origin/main", &remoteOID, 1, "test remote"), 0)
    XCTAssertEqual(git_repository_set_head(repo, "refs/heads/main"), 0)
}

private func setLocalBranchRef(repoURL: URL, branch: String, sha: String) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not open repository")
    }
    var oid = git_oid()
    guard sha.withCString({ git_oid_fromstr(&oid, $0) }) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not parse branch OID")
    }
    var ref: OpaquePointer?
    defer { if let ref { git_reference_free(ref) } }
    guard git_reference_create(&ref, repo, "refs/heads/\(branch)", &oid, 1, "test concurrent ref update") == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not advance branch")
    }
}

private func setRepositoryHead(repoURL: URL, refName: String) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0,
          refName.withCString({ git_repository_set_head(repo, $0) }) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not move HEAD to \(refName)")
    }
}

private func refTargetSHA(repoURL: URL, refName: String) -> String? {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0 else { return nil }
    var ref: OpaquePointer?
    defer { if let ref { git_reference_free(ref) } }
    guard refName.withCString({ git_reference_lookup(&ref, repo, $0) }) == 0, let ref else { return nil }
    var resolved: OpaquePointer?
    defer { if let resolved { git_reference_free(resolved) } }
    guard git_reference_resolve(&resolved, ref) == 0, let resolved,
          let oid = git_reference_target(resolved) else { return nil }
    var chars = [CChar](repeating: 0, count: 41)
    git_oid_fmt(&chars, oid)
    return String(cString: chars)
}

private func vaultbridgeLFSBackupRefs(repoURL: URL) -> [String] {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0 else { return [] }
    var iterator: OpaquePointer?
    defer { if let iterator { git_reference_iterator_free(iterator) } }
    guard git_reference_iterator_glob_new(&iterator, repo, "refs/vaultbridge/*") == 0 else { return [] }
    var names: [String] = []
    var ref: OpaquePointer?
    while git_reference_next(&ref, iterator) == 0 {
        if let namePtr = git_reference_name(ref) {
            names.append(String(cString: namePtr))
        }
        git_reference_free(ref)
        ref = nil
    }
    return names
}

private func headTreeBlobData(repoURL: URL, path: String) -> Data? {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0 else { return nil }
    var headRef: OpaquePointer?
    defer { if let headRef { git_reference_free(headRef) } }
    guard git_repository_head(&headRef, repo) == 0,
          let headOid = git_reference_target(headRef) else { return nil }
    var commitOid = headOid.pointee
    var commit: OpaquePointer?
    defer { if let commit { git_commit_free(commit) } }
    guard git_commit_lookup(&commit, repo, &commitOid) == 0 else { return nil }
    var tree: OpaquePointer?
    defer { if let tree { git_tree_free(tree) } }
    guard git_commit_tree(&tree, commit) == 0 else { return nil }
    var entry: OpaquePointer?
    guard path.withCString({ git_tree_entry_bypath(&entry, tree, $0) }) == 0, let entry else { return nil }
    defer { git_tree_entry_free(entry) }
    guard let entryOid = git_tree_entry_id(entry) else { return nil }
    var blobOid = entryOid.pointee
    var blob: OpaquePointer?
    defer { if let blob { git_blob_free(blob) } }
    guard git_blob_lookup(&blob, repo, &blobOid) == 0, let blob else { return nil }
    let size = Int(git_blob_rawsize(blob))
    guard size > 0, let raw = git_blob_rawcontent(blob) else { return Data() }
    return Data(bytes: raw, count: size)
}

/// Creates a commit with the same tree as `parentSHA` but a new message, so
/// tests can simulate a commit that exists only on the remote side.
private func makeChildCommit(repoURL: URL, parentSHA: String, message: String) throws -> String {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, repoURL.path) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not open repository")
    }
    var parentOid = git_oid()
    guard parentSHA.withCString({ git_oid_fromstr(&parentOid, $0) }) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not parse parent OID")
    }
    var parent: OpaquePointer?
    defer { if let parent { git_commit_free(parent) } }
    guard git_commit_lookup(&parent, repo, &parentOid) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not look up parent commit")
    }
    var tree: OpaquePointer?
    defer { if let tree { git_tree_free(tree) } }
    guard git_commit_tree(&tree, parent) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not read parent tree")
    }
    var signature: UnsafeMutablePointer<git_signature>?
    defer { if let signature { git_signature_free(signature) } }
    guard git_signature_new(&signature, "Elsewhere", "elsewhere@example.com", 1_700_000_000, 0) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not create signature")
    }
    var commitOid = git_oid()
    var parents: [OpaquePointer?] = [parent]
    let code = parents.withUnsafeMutableBufferPointer { buf in
        git_commit_create(&commitOid, repo, nil, signature, signature, nil, message, tree, 1, buf.baseAddress)
    }
    guard code == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not create child commit")
    }
    var chars = [CChar](repeating: 0, count: 41)
    git_oid_fmt(&chars, &commitOid)
    return String(cString: chars)
}

private func forceBareBranch(originURL: URL, refName: String, sha: String) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    guard git_repository_open(&repo, originURL.path) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not open bare origin")
    }
    var oid = git_oid()
    guard sha.withCString({ git_oid_fromstr(&oid, $0) }) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not parse OID")
    }
    var ref: OpaquePointer?
    defer { if let ref { git_reference_free(ref) } }
    guard refName.withCString({ git_reference_create(&ref, repo, $0, &oid, 1, "test bare update") }) == 0 else {
        throw LocalGitError.repositoryCorrupted("Test could not update bare branch")
    }
}

private func checkoutHeadTree(repoURL: URL) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)
    var head: OpaquePointer?, commit: OpaquePointer?, tree: OpaquePointer?
    defer {
        if let head { git_reference_free(head) }
        if let commit { git_commit_free(commit) }
        if let tree { git_tree_free(tree) }
    }
    XCTAssertEqual(git_repository_head(&head, repo), 0)
    guard let oid = git_reference_target(head) else { throw LocalGitError.repositoryCorrupted("HEAD missing") }
    var copy = oid.pointee
    XCTAssertEqual(git_commit_lookup(&commit, repo, &copy), 0)
    XCTAssertEqual(git_commit_tree(&tree, commit), 0)
    var options = git_checkout_options()
    XCTAssertEqual(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)), 0)
    options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
    XCTAssertEqual(git_checkout_tree(repo, tree, &options), 0)
    var index: OpaquePointer?
    defer { if let index { git_index_free(index) } }
    XCTAssertEqual(git_repository_index(&index, repo), 0)
    XCTAssertEqual(git_index_read_tree(index, tree), 0)
    XCTAssertEqual(git_index_write(index), 0)
}

private func stagePathBypassingLocalGitService(repoURL: URL, path: String) throws {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)

    var index: OpaquePointer?
    defer { if let index { git_index_free(index) } }
    XCTAssertEqual(git_repository_index(&index, repo), 0)
    XCTAssertEqual(path.withCString { git_index_add_bypath(index, $0) }, 0)
    XCTAssertEqual(git_index_write(index), 0)
}

private func lfsObjectURL(repoURL: URL, pointer: GitLFSPointer) -> URL {
    repoURL
        .appendingPathComponent(".git/lfs/objects", isDirectory: true)
        .appendingPathComponent(String(pointer.oid.prefix(2)), isDirectory: true)
        .appendingPathComponent(String(pointer.oid.dropFirst(2).prefix(2)), isDirectory: true)
        .appendingPathComponent(pointer.oid)
}

private func headBlobString(repoURL: URL, path: String) throws -> String {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)

    var head: OpaquePointer?
    defer { if let head { git_reference_free(head) } }
    XCTAssertEqual(git_repository_head(&head, repo), 0)

    guard let headOID = git_reference_target(head) else {
        throw LocalGitError.repositoryCorrupted("HEAD missing")
    }

    var oid = headOID.pointee
    var commit: OpaquePointer?
    defer { if let commit { git_commit_free(commit) } }
    XCTAssertEqual(git_commit_lookup(&commit, repo, &oid), 0)

    var tree: OpaquePointer?
    defer { if let tree { git_tree_free(tree) } }
    XCTAssertEqual(git_commit_tree(&tree, commit), 0)

    var entry: OpaquePointer?
    defer { if let entry { git_tree_entry_free(entry) } }
    XCTAssertEqual(path.withCString { git_tree_entry_bypath(&entry, tree, $0) }, 0)

    guard let entryOID = git_tree_entry_id(entry) else {
        throw LocalGitError.repositoryCorrupted("Tree entry missing OID")
    }

    var blobOID = entryOID.pointee
    var blob: OpaquePointer?
    defer { if let blob { git_blob_free(blob) } }
    XCTAssertEqual(git_blob_lookup(&blob, repo, &blobOID), 0)

    let size = Int(git_blob_rawsize(blob))
    guard let raw = git_blob_rawcontent(blob) else { return "" }
    return String(decoding: Data(bytes: raw, count: size), as: UTF8.self)
}

private enum GitFixtureState: String, CaseIterable {
    case clean
    case dirty
    case diverged
    case conflicted

    var commitSHA: String {
        switch self {
        case .clean: "1111111111111111111111111111111111111111"
        case .dirty: "2222222222222222222222222222222222222222"
        case .diverged: "3333333333333333333333333333333333333333"
        case .conflicted: "4444444444444444444444444444444444444444"
        }
    }

    var expectedChangeCount: Int {
        switch self {
        case .clean: 0
        case .dirty: 2
        case .diverged: 3
        case .conflicted: 4
        }
    }
}

private struct GitFixtureFactory {
    static func make(state: GitFixtureState) throws -> GitFixture {
        let fm = FileManager.default
        let rootURL = fm.temporaryDirectory.appendingPathComponent("SyncMDTests-\(state.rawValue)-\(UUID().uuidString)", isDirectory: true)
        let gitURL = rootURL.appendingPathComponent(".git", isDirectory: true)
        try fm.createDirectory(at: gitURL, withIntermediateDirectories: true)

        try "ref: refs/heads/main\n".write(
            to: gitURL.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )
        try "state=\(state.rawValue)\n".write(
            to: gitURL.appendingPathComponent("FIXTURE_STATE"),
            atomically: true,
            encoding: .utf8
        )
        try "# Inbox\n- sync notes\n".write(
            to: rootURL.appendingPathComponent("Inbox.md"),
            atomically: true,
            encoding: .utf8
        )

        switch state {
        case .clean:
            break
        case .dirty:
            try "# Local edits\n- changed\n".write(
                to: rootURL.appendingPathComponent("LocalEdits.md"),
                atomically: true,
                encoding: .utf8
            )
            try "staged=1\nuntracked=1\n".write(
                to: gitURL.appendingPathComponent("STATUS"),
                atomically: true,
                encoding: .utf8
            )
        case .diverged:
            try "local=ahead\nremote=ahead\n".write(
                to: gitURL.appendingPathComponent("DIVERGED"),
                atomically: true,
                encoding: .utf8
            )
            try "# Diverged\nlocal branch differs\n".write(
                to: rootURL.appendingPathComponent("Diverged.md"),
                atomically: true,
                encoding: .utf8
            )
        case .conflicted:
            try "<<<<<<< ours\nlocal\n=======\nremote\n>>>>>>> theirs\n".write(
                to: rootURL.appendingPathComponent("Conflict.md"),
                atomically: true,
                encoding: .utf8
            )
            try "conflicts=1\n".write(
                to: gitURL.appendingPathComponent("MERGE_STATE"),
                atomically: true,
                encoding: .utf8
            )
        }

        let repoID = UUID()
        let repoConfig = RepoConfig(
            id: repoID,
            repoURL: "https://example.com/syncmd-fixture.git",
            branch: "main",
            authorName: "Fixture",
            authorEmail: "fixture@example.com",
            vaultFolderName: rootURL.lastPathComponent,
            customVaultBookmarkData: nil,
            customLocationIsParent: false,
            gitState: GitState(
                commitSHA: state.commitSHA,
                treeSHA: "",
                branch: "main",
                blobSHAs: [:],
                lastSyncDate: Date(timeIntervalSince1970: 0)
            )
        )

        let statusEntries = (0..<state.expectedChangeCount).map { index in
            GitStatusEntry(
                path: "Fixture-\(index + 1).md",
                indexStatus: nil,
                workTreeStatus: state == .conflicted && index == 0 ? .conflicted : .modified
            )
        }
        let repoInfo = LocalRepoInfo(
            branch: "main",
            commitSHA: state.commitSHA,
            changeCount: state.expectedChangeCount,
            statusEntries: statusEntries
        )

        return GitFixture(
            rootURL: rootURL,
            repoConfig: repoConfig,
            repoInfo: repoInfo,
            repository: FakeGitRepository(repoInfoResult: repoInfo)
        )
    }
}

private struct GitFixture {
    let rootURL: URL
    let repoConfig: RepoConfig
    let repoInfo: LocalRepoInfo
    let repository: FakeGitRepository

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func snapshot() -> [String: String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return [:]
        }

        var result: [String: String] = [:]
        for case let fileURL as URL in enumerator {
            let isDirectory = (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard !isDirectory else { continue }

            let relativePath = fileURL.path.replacingOccurrences(of: rootURL.path + "/", with: "")
            let content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? "<binary>"
            result[relativePath] = content
        }
        return result
    }
}

private final class FakeGitRepository: GitRepositoryProtocol, @unchecked Sendable {
    var hasGitDirectoryValue: Bool = true
    var repoInfoResult: LocalRepoInfo
    var pullPlanResult: PullPlan
    var pullResult: Result<LocalPullResult, Error>
    var rebaseResult: Result<LocalPullResult, Error>?
    var continueRebaseResult: Result<LocalPullResult, Error>?
    var didAbortRebase = false
    var diffResult: UnifiedDiffResult = .empty
    var commitHistoryResult: [GitCommitSummary] = []
    var commitDetailResultByOID: [String: GitCommitDetail] = [:]
    var stashEntriesResult: [GitStashEntry] = []
    var savedStashes: [(message: String, includeUntracked: Bool)] = []
    var appliedStashIndices: [Int] = []
    var poppedStashIndices: [Int] = []
    var droppedStashIndices: [Int] = []
    var discardedPaths: [String] = []
    var didDiscardAllChanges = false
    var tagsResult: [GitTag] = []
    var createdTags: [(name: String, message: String?)] = []
    var deletedTagNames: [String] = []
    var pushedTagNames: [String] = []
    var branchInventoryResult: BranchInventory = .empty
    var createdBranches: [String] = []
    var switchedBranches: [String] = []
    var deletedBranches: [String] = []
    var mergeResult: MergeResult = MergeResult(kind: .upToDate, sourceBranch: "main", newCommitSHA: "")
    var revertResult: RevertResult = RevertResult(kind: .reverted, targetOID: "", newCommitSHA: nil)
    var mergeFinalizeResult: MergeFinalizeResult = MergeFinalizeResult(newCommitSHA: "")
    var didPushCurrentBranch = false
    var didAbortMerge = false
    var conflictSessionResult: ConflictSession = .none
    var resolvedConflicts: [(path: String, strategy: ConflictResolutionStrategy)] = []
    var stagedPaths: [String] = []
    var lfsAutoTrackStageFlags: [Bool] = []
    var unstagedPaths: [String] = []
    var lfsAutoTrackingCandidatesResult: [GitLFSAutoTrackingCandidate] = []
    var lfsAutoTrackingCandidatePathRequests: [[String]?] = []
    var cloneResults: [Result<LocalCloneResult, Error>] = []
    var cloneRemoteURLs: [String] = []
    var setRemoteURLCalls: [(name: String, url: String)] = []
    var setRemoteURLGate: AsyncGate?
    var pullPlanError: Error?
    /// Consumed in order before `pullPlanError` / `pullPlanResult` apply.
    var pullPlanQueue: [Result<PullPlan, Error>] = []
    /// One entry per pushCurrentBranch call, consumed in order; nil means succeed.
    var pushErrorQueue: [Error?] = []
    /// One entry per pullFastForward call, consumed in order; nil means succeed.
    var pullFastForwardErrorQueue: [Error?] = []
    var pullPlanCallCount = 0
    var executePullOnlyCallCount = 0
    var executePullOnlyResult: Result<PullExecutionResult, Error>?
    var pullFastForwardCallCount = 0
    var pullRebaseCallCount = 0
    var continueRebaseCallCount = 0
    var mergeBranchCallCount = 0
    var completeMergeCallCount = 0
    var commitLocalCallCount = 0
    var pushCurrentBranchResult: Result<Void, Error>?
    var pushCurrentBranchCallCount = 0
    var backfillLFSResult: GitLFSBackfillResult = .empty
    var backfillLFSCallCount = 0
    var repoInfoCallCount = 0
    var commitLocalError: Error?
    /// One entry per commitLocal call, consumed in order; nil means succeed.
    var commitLocalErrorQueue: [Error?] = []
    var stageAllCallCount = 0
    var mergeBranchError: Error?
    var applyStashResultKind: StashApplyResultKind = .applied
    var recoveryReferences: [String] = []
    var hardResetReferences: [String] = []
    /// Ordered record of the mutating and network calls, for tests that care
    /// about which step happens before which.
    var operationLog: [String] = []
    var onSaveStash: ((FakeGitRepository) -> Void)?
    var onMergeBranch: ((FakeGitRepository) -> Void)?
    var onCompleteMerge: ((FakeGitRepository) -> Void)?
    var commitAndPushResult: Result<LocalPushResult, Error>?
    var commitAndPushMessages: [String] = []
    var executePullOnlyGate: AsyncGate?

    init(repoInfoResult: LocalRepoInfo) {
        self.repoInfoResult = repoInfoResult
        self.pullPlanResult = PullPlan(
            action: .upToDate,
            branch: repoInfoResult.branch,
            localCommitSHA: repoInfoResult.commitSHA,
            remoteCommitSHA: repoInfoResult.commitSHA,
            hasLocalChanges: repoInfoResult.changeCount > 0,
            aheadBy: 0,
            behindBy: 0
        )
        self.pullResult = .success(LocalPullResult(updated: false, newCommitSHA: repoInfoResult.commitSHA))
    }

    var hasGitDirectory: Bool {
        hasGitDirectoryValue
    }

    func clone(remoteURL: String, pat: String) async throws -> LocalCloneResult {
        cloneRemoteURLs.append(remoteURL)
        if !cloneResults.isEmpty {
            switch cloneResults.removeFirst() {
            case .success(let result):
                return result
            case .failure(let error):
                throw error
            }
        }
        return LocalCloneResult(commitSHA: repoInfoResult.commitSHA, branch: repoInfoResult.branch, fileCount: 1)
    }

    func setRemoteURL(name: String, url: String) async throws {
        if let setRemoteURLGate { await setRemoteURLGate.wait() }
        setRemoteURLCalls.append((name: name, url: url))
    }

    func pullPlan(pat: String) async throws -> PullPlan {
        pullPlanCallCount += 1
        operationLog.append("pullPlan")
        if !pullPlanQueue.isEmpty { return try pullPlanQueue.removeFirst().get() }
        if let pullPlanError { throw pullPlanError }
        return pullPlanResult
    }

    private func recordHead(_ sha: String) {
        guard !sha.isEmpty else { return }
        repoInfoResult = LocalRepoInfo(branch: repoInfoResult.branch, commitSHA: sha,
            changeCount: repoInfoResult.changeCount, syncState: repoInfoResult.syncState,
            statusEntries: repoInfoResult.statusEntries, remoteCommitSHA: repoInfoResult.remoteCommitSHA)
    }

    private func recordedPull(_ result: LocalPullResult) -> LocalPullResult {
        if result.updated { recordHead(result.newCommitSHA) }
        return result
    }

    func pull(pat: String) async throws -> LocalPullResult {
        let plan = try await pullPlan(pat: pat)
        switch plan.action {
        case .upToDate:
            return LocalPullResult(updated: false, newCommitSHA: plan.localCommitSHA)
        case .blockedByLocalChanges:
            throw LocalGitError.pullBlockedByLocalChanges
        case .diverged:
            throw LocalGitError.pullDiverged
        case .remoteBranchMissing:
            throw LocalGitError.pullRemoteBranchMissing(plan.branch)
        case .fastForward:
            return recordedPull(try pullResult.get())
        }
    }

    func executePullOnly(pat: String, expectedBranch: String?) async throws -> PullExecutionResult {
        executePullOnlyCallCount += 1
        if let executePullOnlyGate { await executePullOnlyGate.wait() }
        if let executePullOnlyResult { return try executePullOnlyResult.get() }
        let plan = try await pullPlan(pat: pat)
        if let expectedBranch, expectedBranch != plan.branch {
            throw LocalGitError.wrongBranch(expected: expectedBranch, actual: plan.branch)
        }
        switch plan.action {
        case .fastForward:
            pullFastForwardCallCount += 1
            return PullExecutionResult(plan: plan, pullResult: recordedPull(try pullResult.get()))
        case .upToDate, .blockedByLocalChanges, .diverged, .remoteBranchMissing:
            return PullExecutionResult(plan: plan, pullResult: nil)
        }
    }

    func pullFastForward(branch: String, pat: String) async throws -> LocalPullResult {
        pullFastForwardCallCount += 1
        if !pullFastForwardErrorQueue.isEmpty, let queued = pullFastForwardErrorQueue.removeFirst() { throw queued }
        return recordedPull(try pullResult.get())
    }

    func pullRebase(branch: String, pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult {
        pullRebaseCallCount += 1
        switch rebaseResult ?? pullResult {
        case .success(let result):
            return recordedPull(result)
        case .failure(let error):
            throw error
        }
    }

    func unifiedDiff(path: String?) async throws -> UnifiedDiffResult {
        diffResult
    }

    func listBranches() async throws -> BranchInventory {
        branchInventoryResult
    }

    func createBranch(name: String) async throws {
        createdBranches.append(name)
    }

    func switchBranch(name: String) async throws {
        switchedBranches.append(name)
    }

    func deleteBranch(name: String) async throws {
        deletedBranches.append(name)
    }

    func mergeBranch(name: String, authorName: String, authorEmail: String) async throws -> MergeResult {
        mergeBranchCallCount += 1
        operationLog.append("mergeBranch")
        onMergeBranch?(self)
        if let mergeBranchError { throw mergeBranchError }
        recordHead(mergeResult.newCommitSHA)
        return mergeResult
    }

    func pushCurrentBranch(pat: String) async throws {
        didPushCurrentBranch = true
        pushCurrentBranchCallCount += 1
        operationLog.append("pushCurrentBranch")
        if !pushErrorQueue.isEmpty, let queued = pushErrorQueue.removeFirst() { throw queued }
        if let pushCurrentBranchResult {
            switch pushCurrentBranchResult {
            case .success:
                break
            case .failure(let error):
                throw error
            }
        }
        repoInfoResult = LocalRepoInfo(branch: repoInfoResult.branch, commitSHA: repoInfoResult.commitSHA,
            changeCount: repoInfoResult.changeCount, syncState: .upToDate,
            statusEntries: repoInfoResult.statusEntries, remoteCommitSHA: repoInfoResult.commitSHA)
    }

    func backfillLFSObjects(pat: String) async throws -> GitLFSBackfillResult {
        backfillLFSCallCount += 1
        operationLog.append("backfillLFSObjects")
        return backfillLFSResult
    }

    var repairUnpushedLargeBlobsCallCount = 0
    var repairUnpushedLargeBlobsResult: Result<GitLFSRepairResult, Error>?

    func repairUnpushedLargeBlobs(pat: String) async throws -> GitLFSRepairResult {
        repairUnpushedLargeBlobsCallCount += 1
        switch repairUnpushedLargeBlobsResult {
        case .success(let result):
            return result
        case .failure(let error):
            throw error
        case nil:
            return GitLFSRepairResult(
                outcome: .nothingToRepair, rewrittenCommitCount: 0, convertedPaths: [],
                convertedByteCount: 0, backupRefName: nil, newHeadSHA: repoInfoResult.commitSHA
            )
        }
    }

    func fetchRemote(pat: String) async throws {
        operationLog.append("fetchRemote")
    }

    func createRecoveryReference() async throws -> GitRecoverySnapshot {
        operationLog.append("createRecoveryReference")
        let name = "refs/vaultbridge/recovery/test-\(recoveryReferences.count + 1)"
        recoveryReferences.append(name)
        return GitRecoverySnapshot(referenceName: name, commitSHA: repoInfoResult.commitSHA)
    }

    func hardReset(referenceName: String) async throws -> String {
        operationLog.append("hardReset")
        hardResetReferences.append(referenceName)
        repoInfoResult = LocalRepoInfo(
            branch: repoInfoResult.branch,
            commitSHA: "ffffffffffffffffffffffffffffffffffffffff",
            changeCount: 0,
            syncState: .upToDate,
            statusEntries: []
        )
        return repoInfoResult.commitSHA
    }

    func revertCommit(oid: String, message: String, authorName: String, authorEmail: String) async throws -> RevertResult {
        revertResult
    }

    func completeMerge(message: String, authorName: String, authorEmail: String) async throws -> MergeFinalizeResult {
        completeMergeCallCount += 1
        operationLog.append("completeMerge")
        onCompleteMerge?(self)
        return mergeFinalizeResult
    }

    func abortMerge() async throws {
        didAbortMerge = true
    }

    func continueRebase(pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult {
        continueRebaseCallCount += 1
        switch continueRebaseResult ?? rebaseResult ?? pullResult {
        case .success(let result):
            return recordedPull(result)
        case .failure(let error):
            throw error
        }
    }

    func abortRebase() async throws {
        didAbortRebase = true
    }

    func conflictSession() async throws -> ConflictSession {
        conflictSessionResult
    }

    func resolveConflict(path: String, strategy: ConflictResolutionStrategy) async throws {
        resolvedConflicts.append((path: path, strategy: strategy))
    }

    func conflictDetail(path: String) async throws -> ConflictFileDetail {
        ConflictFileDetail(lookupPath: path, ancestor: nil, ours: nil, theirs: nil)
    }

    func resolveConflictWithContent(
        path: String,
        content: Data,
        additionalPathsToRemove: [String]
    ) async throws {
        resolvedConflicts.append((path: path, strategy: .manual))
    }

    func commitLocal(message: String, authorName: String, authorEmail: String) async throws -> String {
        commitLocalCallCount += 1
        operationLog.append("commitLocal")
        if !commitLocalErrorQueue.isEmpty, let queued = commitLocalErrorQueue.removeFirst() { throw queued }
        if let commitLocalError { throw commitLocalError }
        let commitSHA = repoInfoResult.commitSHA
        repoInfoResult = LocalRepoInfo(
            branch: repoInfoResult.branch,
            commitSHA: commitSHA,
            changeCount: 0,
            syncState: .ahead,
            statusEntries: []
        )
        pullPlanResult = PullPlan(
            action: .upToDate,
            branch: repoInfoResult.branch,
            localCommitSHA: commitSHA,
            remoteCommitSHA: commitSHA,
            hasLocalChanges: false,
            aheadBy: 1,
            behindBy: 0
        )
        return commitSHA
    }

    func lfsAutoTrackingCandidates(paths: [String]?) async throws -> [GitLFSAutoTrackingCandidate] {
        lfsAutoTrackingCandidatePathRequests.append(paths)
        return lfsAutoTrackingCandidatesResult
    }

    func stageAll() async throws {
        try await stageAll(lfsAutoTrack: false)
    }

    func stageAll(lfsAutoTrack: Bool) async throws {
        stagedPaths.append("*")
        stageAllCallCount += 1
        operationLog.append("stageAll")
        lfsAutoTrackStageFlags.append(lfsAutoTrack)
    }

    var rebuildIndexCallCount = 0

    func rebuildIndexFromWorkingTree(lfsAutoTrack: Bool) async throws {
        rebuildIndexCallCount += 1
        operationLog.append("rebuildIndexFromWorkingTree")
        lfsAutoTrackStageFlags.append(lfsAutoTrack)
    }

    func stage(path: String, oldPath: String?) async throws {
        try await stage(path: path, oldPath: oldPath, lfsAutoTrack: false)
    }

    func stage(path: String, oldPath: String?, lfsAutoTrack: Bool) async throws {
        stagedPaths.append(path)
        if let oldPath { stagedPaths.append(oldPath) }
        lfsAutoTrackStageFlags.append(lfsAutoTrack)
    }

    func unstage(path: String, oldPath: String?) async throws {
        unstagedPaths.append(path)
        if let oldPath { unstagedPaths.append(oldPath) }
    }

    func discardChanges(path: String) async throws {
        discardedPaths.append(path)
    }

    func discardAllChanges() async throws {
        didDiscardAllChanges = true
    }

    func commitAndPush(
        message: String,
        authorName: String,
        authorEmail: String,
        pat: String
    ) async throws -> LocalPushResult {
        commitAndPushMessages.append(message)
        if let commitAndPushResult {
            switch commitAndPushResult {
            case .success(let result):
                recordHead(result.commitSHA)
                return result
            case .failure(let error):
                throw error
            }
        }
        return LocalPushResult(commitSHA: repoInfoResult.commitSHA)
    }

    func listStashes() async throws -> [GitStashEntry] {
        stashEntriesResult
    }

    func saveStash(message: String, authorName: String, authorEmail: String, includeUntracked: Bool) async throws -> GitStashEntry {
        savedStashes.append((message: message, includeUntracked: includeUntracked))
        operationLog.append("saveStash")
        let entry = GitStashEntry(index: 0, oid: UUID().uuidString.replacingOccurrences(of: "-", with: ""), message: message)
        stashEntriesResult = [entry] + stashEntriesResult.map {
            GitStashEntry(index: $0.index + 1, oid: $0.oid, message: $0.message)
        }
        onSaveStash?(self)
        return entry
    }

    func applyStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult {
        appliedStashIndices.append(index)
        operationLog.append("applyStash")
        return StashApplyResult(kind: applyStashResultKind, index: index)
    }

    func popStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult {
        poppedStashIndices.append(index)
        if index < stashEntriesResult.count {
            stashEntriesResult.remove(at: index)
        }
        return StashApplyResult(kind: .applied, index: index)
    }

    func dropStash(index: Int) async throws {
        droppedStashIndices.append(index)
        if index < stashEntriesResult.count {
            stashEntriesResult.remove(at: index)
        }
    }

    func listTags() async throws -> [GitTag] { tagsResult }

    func createTag(name: String, targetOID: String?, message: String?, authorName: String, authorEmail: String) async throws -> GitTag {
        createdTags.append((name: name, message: message))
        let tag = GitTag(name: "refs/tags/\(name)", oid: UUID().uuidString.replacingOccurrences(of: "-", with: ""), kind: message == nil ? .lightweight : .annotated, message: message, targetOID: "deadbeef")
        tagsResult.append(tag)
        return tag
    }

    func deleteTag(name: String) async throws {
        deletedTagNames.append(name)
        tagsResult.removeAll { $0.shortName == name }
    }

    func pushTag(name: String, pat: String) async throws {
        pushedTagNames.append(name)
    }

    func commitHistory(limit: Int, skip: Int) async throws -> [GitCommitSummary] {
        guard limit > 0 else { return [] }
        guard skip < commitHistoryResult.count else { return [] }
        let upperBound = min(commitHistoryResult.count, skip + limit)
        return Array(commitHistoryResult[skip..<upperBound])
    }

    func commitDetail(oid: String) async throws -> GitCommitDetail {
        if let detail = commitDetailResultByOID[oid] {
            return detail
        }
        throw LocalGitError.libgit2("Commit not found: \(oid)")
    }

    func repoInfo() async throws -> LocalRepoInfo {
        repoInfoCallCount += 1
        return repoInfoResult
    }
}

final class OnboardingAnalyticsEventModelTests: XCTestCase {
    func testPayloadEncodesOnlyCoarseOnboardingProperties() {
        let event = OnboardingAnalyticsEvent(
            name: .onboardingCompleted,
            properties: OnboardingAnalyticsProperties(
                appVersion: "1.7.0",
                buildNumber: "2026053001",
                platform: .iOS,
                onboardingStep: .ready,
                authMethod: .githubOAuth,
                saveLocationPreference: .customFolder
            )
        )

        let payload = event.encodedPayload()

        XCTAssertEqual(payload.eventName, "sync_onboarding_completed")
        XCTAssertEqual(payload.properties[.appVersion], .string("1.7.0"))
        XCTAssertEqual(payload.properties[.buildNumber], .string("2026053001"))
        XCTAssertEqual(payload.properties[.platform], .string("ios"))
        XCTAssertEqual(payload.properties[.onboardingStep], .string("ready"))
        XCTAssertEqual(payload.properties[.authMethod], .string("github_oauth"))
        XCTAssertEqual(payload.properties[.saveLocationPreference], .string("custom_folder"))
        XCTAssertNil(payload.properties[.errorCategory])
    }

    func testInvalidFreeFormMetadataIsDropped() {
        let properties = OnboardingAnalyticsProperties(
            appVersion: "1.7.0-beta",
            buildNumber: "build-123"
        )

        XCTAssertTrue(properties.encodedProperties().isEmpty)
    }
}

final class OnboardingAnalyticsClientTests: XCTestCase {
    func testOfflineTransportPersistsQueuedPayloadWithStableMetadata() async {
        let defaults = TestOnboardingAnalyticsDefaults()
        let queueKey = "onboarding.analytics.test.offline.\(UUID().uuidString)"
        let client = OnboardingAnalyticsClient(
            transport: OfflineOnboardingAnalyticsTransport(),
            defaults: defaults,
            queueKey: queueKey,
            isEnabled: true,
            retryDelayNanoseconds: 0,
            metadataProvider: {
                OnboardingAnalyticsAppMetadata(appVersion: "1.7.0", buildNumber: "123", platform: .iOS)
            }
        )

        client.trackOnboardingStepViewed(.saveLocation)
        await client.flushAndWait()

        let queued = await client.queuedPayloads()
        XCTAssertEqual(queued.count, 1)
        XCTAssertNotNil(queued.first?.eventId)
        XCTAssertEqual(queued.first?.eventName, "sync_onboarding_step_viewed")
        XCTAssertEqual(queued.first?.properties[.appVersion], .string("1.7.0"))
        XCTAssertEqual(queued.first?.properties[.buildNumber], .string("123"))
        XCTAssertEqual(queued.first?.properties[.platform], .string("ios"))
        XCTAssertEqual(queued.first?.properties[.onboardingStep], .string("save_location"))
        XCTAssertNotNil(defaults.data(forKey: queueKey))
    }

    func testSuccessfulTransportDrainsQueue() async {
        let defaults = TestOnboardingAnalyticsDefaults()
        let transport = RecordingOnboardingAnalyticsTransport()
        let client = OnboardingAnalyticsClient(
            transport: transport,
            defaults: defaults,
            queueKey: "onboarding.analytics.test.success.\(UUID().uuidString)",
            isEnabled: true,
            retryDelayNanoseconds: 0,
            metadataProvider: {
                OnboardingAnalyticsAppMetadata(appVersion: "1.7.0", buildNumber: "123", platform: .iOS)
            }
        )

        client.trackOnboardingCompleted(
            authMethod: .githubOAuth,
            saveLocationPreference: .customFolder
        )
        await client.flushAndWait()

        let queuedPayloads = await client.queuedPayloads()
        XCTAssertTrue(queuedPayloads.isEmpty)
        let payloads = await transport.payloadsValue()
        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(payloads.first?.eventName, "sync_onboarding_completed")
        XCTAssertEqual(payloads.first?.properties[.authMethod], .string("github_oauth"))
        XCTAssertEqual(payloads.first?.properties[.saveLocationPreference], .string("custom_folder"))
    }
}

private final class TestOnboardingAnalyticsDefaults: OnboardingAnalyticsDefaultsStoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "test.onboarding.analytics.defaults")
    private var storage: [String: Any] = [:]

    func data(forKey defaultName: String) -> Data? {
        queue.sync { storage[defaultName] as? Data }
    }

    func string(forKey defaultName: String) -> String? {
        queue.sync { storage[defaultName] as? String }
    }

    func set(_ value: Any?, forKey defaultName: String) {
        queue.sync {
            if let value {
                storage[defaultName] = value
            } else {
                storage.removeValue(forKey: defaultName)
            }
        }
    }

    func removeObject(forKey defaultName: String) {
        queue.sync { _ = storage.removeValue(forKey: defaultName) }
    }
}

private actor RecordingOnboardingAnalyticsTransport: OnboardingAnalyticsTransport {
    private var payloads: [OnboardingAnalyticsPayload] = []

    func send(_ payload: OnboardingAnalyticsPayload) async throws {
        payloads.append(payload)
    }

    func payloadsValue() -> [OnboardingAnalyticsPayload] {
        payloads
    }
}

private actor EventRecorder {
    private var events: [String] = []
    func append(_ event: String) { events.append(event) }
    func values() -> [String] { events }
}

private actor AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private final class SerializationProbeRepository: GitRepositoryProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var concurrentOperations = 0
    private(set) var maximumConcurrentOperations = 0
    private(set) var completedOperations = 0

    var hasGitDirectory: Bool { true }

    func stageAll() async throws {
        lock.lock()
        concurrentOperations += 1
        maximumConcurrentOperations = max(maximumConcurrentOperations, concurrentOperations)
        lock.unlock()
        try await Task.sleep(for: .milliseconds(50))
        lock.lock()
        concurrentOperations -= 1
        completedOperations += 1
        lock.unlock()
    }

    func clone(remoteURL: String, pat: String) async throws -> LocalCloneResult { fatalError() }
    func setRemoteURL(name: String, url: String) async throws { fatalError() }
    func pullPlan(pat: String) async throws -> PullPlan { fatalError() }
    func pull(pat: String) async throws -> LocalPullResult { fatalError() }
    func executePullOnly(pat: String, expectedBranch: String?) async throws -> PullExecutionResult { fatalError() }
    func pullFastForward(branch: String, pat: String) async throws -> LocalPullResult { fatalError() }
    func pullRebase(branch: String, pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult { fatalError() }
    func unifiedDiff(path: String?) async throws -> UnifiedDiffResult { fatalError() }
    func listBranches() async throws -> BranchInventory { fatalError() }
    func createBranch(name: String) async throws { fatalError() }
    func switchBranch(name: String) async throws { fatalError() }
    func deleteBranch(name: String) async throws { fatalError() }
    func mergeBranch(name: String, authorName: String, authorEmail: String) async throws -> MergeResult { fatalError() }
    func pushCurrentBranch(pat: String) async throws { fatalError() }
    func repairUnpushedLargeBlobs(pat: String) async throws -> GitLFSRepairResult { fatalError() }
    func revertCommit(oid: String, message: String, authorName: String, authorEmail: String) async throws -> RevertResult { fatalError() }
    func completeMerge(message: String, authorName: String, authorEmail: String) async throws -> MergeFinalizeResult { fatalError() }
    func abortMerge() async throws { fatalError() }
    func continueRebase(pat: String, authorName: String, authorEmail: String) async throws -> LocalPullResult { fatalError() }
    func abortRebase() async throws { fatalError() }
    func conflictSession() async throws -> ConflictSession { fatalError() }
    func conflictDetail(path: String) async throws -> ConflictFileDetail { fatalError() }
    func resolveConflict(path: String, strategy: ConflictResolutionStrategy) async throws { fatalError() }
    func resolveConflictWithContent(path: String, content: Data, additionalPathsToRemove: [String]) async throws { fatalError() }
    func commitLocal(message: String, authorName: String, authorEmail: String) async throws -> String { fatalError() }
    func lfsAutoTrackingCandidates(paths: [String]?) async throws -> [GitLFSAutoTrackingCandidate] { fatalError() }
    func stage(path: String, oldPath: String?) async throws { fatalError() }
    func stage(path: String, oldPath: String?, lfsAutoTrack: Bool) async throws { fatalError() }
    func stageAll(lfsAutoTrack: Bool) async throws { try await stageAll() }
    func unstage(path: String, oldPath: String?) async throws { fatalError() }
    func discardChanges(path: String) async throws { fatalError() }
    func discardAllChanges() async throws { fatalError() }
    func commitAndPush(message: String, authorName: String, authorEmail: String, pat: String) async throws -> LocalPushResult { fatalError() }
    func listStashes() async throws -> [GitStashEntry] { fatalError() }
    func saveStash(message: String, authorName: String, authorEmail: String, includeUntracked: Bool) async throws -> GitStashEntry { fatalError() }
    func applyStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult { fatalError() }
    func popStash(index: Int, reinstateIndex: Bool) async throws -> StashApplyResult { fatalError() }
    func dropStash(index: Int) async throws { fatalError() }
    func listTags() async throws -> [GitTag] { fatalError() }
    func createTag(name: String, targetOID: String?, message: String?, authorName: String, authorEmail: String) async throws -> GitTag { fatalError() }
    func deleteTag(name: String) async throws { fatalError() }
    func pushTag(name: String, pat: String) async throws { fatalError() }
    func fetchRemote(pat: String) async throws { fatalError() }
    func commitHistory(limit: Int, skip: Int) async throws -> [GitCommitSummary] { fatalError() }
    func commitDetail(oid: String) async throws -> GitCommitDetail { fatalError() }
    func repoInfo() async throws -> LocalRepoInfo { fatalError() }
}

extension SyncMDTests {
    func testProtectedTextCountsRepeatedLinesAndIgnoresLineEndingConversion() throws {
        XCTAssertEqual(ProtectedNoteText.missing(expected: "a\na\n🧘\n", current: "a\n🧘"), ["a"])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "a\nb\n", current: "b\r\na"), [])
        XCTAssertEqual(ProtectedNoteText.missing(expected: "- [ ] shower\n", current: "- [x] shower\n"), [])
        XCTAssertThrowsError(try ProtectedNoteText.decode(Data([0xff])))
    }

    func testOrdinaryEditsToAReceivedNoteNeverAskButGoingBackDoes() {
        let received = "# Routines\n- [ ] 🫁 CPAP previous night?\n- [ ] Compliant?\n"
        // The exact edit that stopped the phone: reword and tick one line, tick the next.
        XCTAssertNil(ProtectedNoteText.loss(expected: received, previous: nil, current: "# Routines\n- [x] 🫁 No CPAP previous night?\n- [x] Compliant?\n"))
        let older = "heading\ncontext\n- [ ] shower\n", newer = "heading\nFinished at 12:00\ncontext\n- [ ] shower\n"
        for current in [
            "heading\nFinished at 12:30\ncontext\n- [x] shower\n",
            "heading\nFinished at 12:00\n- [ ] shower\n",
            "context\nheading\nFinished at 12:00\n- [x] shower  \n",
            newer.replacingOccurrences(of: "\n", with: "\r\n"),
        ] { XCTAssertNil(ProtectedNoteText.loss(expected: newer, previous: older, current: current), current) }
        for current in [older, "heading\ncontext\n- [x] shower\n", "heading\ncontext\n- [x] shower\nnew typing\n"] {
            let loss = ProtectedNoteText.loss(expected: newer, previous: older, current: current)
            XCTAssertEqual(loss?.kind, .wentBack, current)
            XCTAssertEqual(loss?.removed, ["Finished at 12:00"])
        }
        XCTAssertNil(ProtectedNoteText.loss(expected: "- [x] task\n", previous: "- [ ] task\n", current: "- [ ] task\n"))
        let long = (0..<24).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(ProtectedNoteText.loss(expected: long, previous: nil, current: "line 0\nline 1\n")?.kind, .mostlyRemoved)
        XCTAssertNil(ProtectedNoteText.loss(expected: long, previous: nil, current: long.replacingOccurrences(of: "line", with: "entry")))
    }

    func testSafeCombinationsNeedNoChoiceAndWordingClashesDo() throws {
        for (base, phone, server, expected) in [
            ("- [ ] task\n", "- [x] task\n", "- [-] task\n", "- [x] task\n"),
            ("- [ ] task\n", "- [x] task\n", "- [ ] task today\n", "- [x] task today\n"),
            ("log\n", "log\nphone line\n", "log\nserver line\n", "log\nserver line\nphone line\n"),
            ("a\nb\n", "a  \nB\n", "a\nb\n", "a  \nB\n"),
            ("one\ntwo\n", "ONE\ntwo\n", "one\nTWO\n", "ONE\nTWO\n"),
            ("- [ ] 🫁 CPAP?\n- [ ] ok\n", "- [x] 🫁 No CPAP?\n- [x] ok\n", "- [ ] 🫁 CPAP?\n- [x] ok\n", "- [x] 🫁 No CPAP?\n- [x] ok\n"),
        ] {
            XCTAssertEqual(AutomaticCombine.note(base: base, phone: phone, server: server), expected, phone)
        }
        XCTAssertNil(AutomaticCombine.note(base: "old wording\n", phone: "phone wording\n", server: "server wording\n"))
        // Both devices created the note: identical or one holding the other is safe.
        XCTAssertEqual(AutomaticCombine.note(base: nil, phone: "a\nb\n", server: "a\nb\nc\n"), "a\nb\nc\n")
        XCTAssertNil(AutomaticCombine.note(base: nil, phone: "a\nphone\n", server: "a\nserver\n"))
        // A clash plus a safe overlap: only the clash is a question.
        let draft = ConflictMergeDraft(phone: "# T\n- [x] Stretch for 10 minutes\n- [ ] Walk\n", server: "# T\n- [ ] Stretch for 20 minutes\n- [x] Walk\n", ancestor: "# T\n- [ ] Stretch\n- [ ] Walk\n")
        let clashes = AutomaticCombine.clashes(in: draft)
        XCTAssertEqual(clashes.count, 1)
        XCTAssertNil(AutomaticCombine.compose(draft, choices: [:]))
        XCTAssertEqual(AutomaticCombine.compose(draft, choices: [clashes[0].id: .server]), "# T\n- [ ] Stretch for 20 minutes\n- [x] Walk\n")
    }

    func testSettingsCombineKeyByKeyAndTheNewerSaveWinsAClash() throws {
        let base = Data(#"{"a":1,"b":{"x":1,"y":1},"gone":true}"#.utf8)
        let phone = Data(#"{"a":2,"b":{"x":5,"y":1},"gone":true,"phone":1}"#.utf8)
        let server = Data(#"{"a":3,"b":{"x":1,"y":9},"server":1}"#.utf8)
        func object(_ newer: Bool) throws -> NSDictionary {
            let data = try XCTUnwrap(AutomaticCombine.settings(base: base, phone: phone, server: server, serverIsNewer: newer))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        XCTAssertEqual(try object(true), ["a": 3, "b": ["x": 5, "y": 9], "phone": 1, "server": 1] as NSDictionary)
        XCTAssertEqual(try object(false), ["a": 2, "b": ["x": 5, "y": 9], "phone": 1, "server": 1] as NSDictionary)
        XCTAssertNil(AutomaticCombine.settings(base: base, phone: Data("{ broken".utf8), server: server, serverIsNewer: true))
    }

    /// The incident: a daily note arrives from the computer, then one line is
    /// reworded and ticked on the phone. It must save with no question, and a
    /// later edit must not be compared with the long-gone received version.
    func testEditingANoteReceivedFromAnotherDeviceSavesWithoutReview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReceivedEdit-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var raw: OpaquePointer?; XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0); git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        try write("Readme.md", "vault\n"); try write(".obsidian/app.json", "{\"fontSize\":16,\"theme\":\"dark\"}\n"); try write("Plan.md", "# Plan\nMeet at 3pm\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Base")
        let branch = try await service.repoInfo().branch
        try await service.createBranch(name: "computer"); try await service.switchBranch(name: "computer")
        try write("Daily.md", "# Routines\n- [ ] 🫁 CPAP previous night?\n- [ ] Compliant?\n")
        try write(".obsidian/app.json", "{\"fontSize\":18,\"theme\":\"dark\"}\n"); try write("Plan.md", "# Plan\nMeet at 4pm\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Computer")
        try await service.switchBranch(name: branch)
        try write(".obsidian/app.json", "{\"fontSize\":16,\"theme\":\"light\"}\n"); try write("Plan.md", "# Plan\nMeet at 5pm\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Phone")
        // Settings combine by key. The reworded line keeps both wordings, the
        // other device's first, with no question and no conflict markers.
        let combined = try await service.mergeBranch(name: "computer", authorName: "Test", authorEmail: "test@example.invalid")
        XCTAssertEqual(combined.keptBoth, 1)
        let session = try await service.conflictSession()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Plan.md"), encoding: .utf8), "# Plan\nMeet at 4pm\nMeet at 5pm\n")
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(".obsidian/app.json"))) as? NSDictionary)
        XCTAssertEqual(settings, ["fontSize": 18, "theme": "light"] as NSDictionary)
        try write("Daily.md", "# Routines\n- [x] 🫁 No CPAP previous night?\n- [x] Compliant?\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Phone edit")
        try write("Daily.md", "# Routines\n- [x] 🫁 No CPAP previous night?\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Second phone edit")
        let info = try await service.repoInfo()
        XCTAssertEqual(info.changeCount, 0)
    }

    func testPersistentIncomingProtectionReviewsPartialLossAcrossUnrelatedMergeAndRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PersistentProtection-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var raw: OpaquePointer?; XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0); git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
        try write("Today.md", "header\ncontext\n- [ ] shower\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Base")
        let branch = try await service.repoInfo().branch
        try await service.createBranch(name: "incoming-time"); try await service.switchBranch(name: "incoming-time")
        try write("Today.md", "header\nFinished practices at 12:00\ncontext\n- [ ] shower\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Time")
        try await service.switchBranch(name: branch)
        _ = try await service.mergeBranch(name: "incoming-time", authorName: "Test", authorEmail: "test@example.invalid")
        try await service.createBranch(name: "unrelated"); try await service.switchBranch(name: "unrelated")
        try write("Other.md", "independent note\n")
        try await service.stageAll(); _ = try await commitLocalFixtureChanges(using: service, message: "Unrelated")
        try await service.switchBranch(name: branch)
        _ = try await service.mergeBranch(name: "unrelated", authorName: "Test", authorEmail: "test@example.invalid")
        let reopened = LocalGitService(localURL: root)
        try write("Today.md", "header\ncontext\n- [x] shower\n")
        var review: SyncSafetyReview?
        do { try await reopened.stageAll(); XCTFail("Missing time must stop even with another edit") }
        catch LocalGitError.suspiciousChanges(let value) { review = value }
        let decision = try XCTUnwrap(review)
        XCTAssertTrue(decision.details?.contains { $0.removed.contains("Finished practices at 12:00") } == true)
        try write("Today.md", "header\ncontext\n- [x] shower\nnewer edit\n")
        do { try await reopened.reviewSafetyChanges(approve: true, review: decision); XCTFail("Stale approval") }
        catch LocalGitError.repositoryCorrupted { }
        do { try await reopened.stageAll(); XCTFail("Still needs review") }
        catch LocalGitError.suspiciousChanges(let fresh) { try await reopened.reviewSafetyChanges(approve: true, review: fresh) }
        try await reopened.stageAll()
        _ = try await commitLocalFixtureChanges(using: reopened, message: "Explicitly approved")
        try await reopened.stageAll()
        try FileManager.default.removeItem(at: root.appendingPathComponent("Other.md"))
        do { try await reopened.stageAll(); XCTFail("Unrelated received file retains protection") }
        catch LocalGitError.suspiciousChanges(let value) {
            let detail = try XCTUnwrap(value.details?.first { $0.path == "Other.md" })
            XCTAssertEqual(detail.missingOnPhone, true)
            XCTAssertEqual(detail.savedByteCount, "independent note\n".utf8.count)
            XCTAssertEqual(detail.removed, ["independent note"])
        }
    }

    func testSelectiveNoteRecoveryKeepsNewerCheckboxAndRejectsStalePreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SelectiveRecovery-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var raw: OpaquePointer?; XCTAssertEqual(git_repository_init(&raw, root.path, 0), 0); git_repository_free(raw)
        let service = LocalGitService(localURL: root)
        let file = root.appendingPathComponent("Today.md")
        try Data("header\nTime 12:00\ncontext\n- [ ] shower\n".utf8).write(to: file)
        try await service.stageAll(); let oid = try await commitLocalFixtureChanges(using: service, message: "Time")
        try Data("header\ncontext\n- [x] shower\n".utf8).write(to: file)
        let notes = try await service.recoveryNotes(); XCTAssertTrue(notes.contains("Today.md"))
        let history = try await service.noteHistory(path: "Today.md", limit: 50, skip: 0); XCTAssertFalse(history.isEmpty)
        let preview = try await service.recoveryPreview(path: "Today.md", commit: oid)
        let selected = Set(preview.draft.changes.filter { $0.server.contains("Time 12:00") }.map(\.id))
        try Data("header\ncontext\n- [x] shower\nnew edit\n".utf8).write(to: file)
        do { try await service.restoreSelection(preview: preview, selected: selected); XCTFail("Stale preview") }
        catch LocalGitError.repositoryCorrupted { }
        let fresh = try await service.recoveryPreview(path: "Today.md", commit: oid)
        try await service.restoreSelection(preview: fresh, selected: Set(fresh.draft.changes.filter { $0.server.contains("Time 12:00") }.map(\.id)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "header\nTime 12:00\ncontext\n- [x] shower\nnew edit\n")
        let recoveredHistory = try await service.noteHistory(path: "Today.md", limit: 50, skip: 0)
        let copy = try XCTUnwrap(recoveredHistory.first { $0.oid.hasPrefix("copy:") })
        let copyPreview = try await service.recoveryPreview(path: "Today.md", commit: copy.oid)
        XCTAssertTrue(copyPreview.historical.contains("new edit"))
        let beforeCommit = try await service.repoInfo(); XCTAssertEqual(beforeCommit.commitSHA, oid, "Recovery does not create or upload a commit")
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Recovered selected text")
    }
}

// MARK: - Sync cost

private final class LFSBatchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Set<String>] = []
    var asked: [Set<String>] { lock.withLock { recorded } }
    func record(_ oids: Set<String>) { lock.withLock { recorded.append(oids) } }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var date: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

private func looseObjectNames(repoURL: URL) -> Set<String> {
    let fm = FileManager.default
    let objects = repoURL.appendingPathComponent(".git/objects", isDirectory: true)
    var found: Set<String> = []
    for folder in (try? fm.contentsOfDirectory(atPath: objects.path)) ?? [] where folder.count == 2 {
        for file in (try? fm.contentsOfDirectory(atPath: objects.appendingPathComponent(folder).path)) ?? [] {
            found.insert(folder + file)
        }
    }
    return found
}

private func gitBlobName(for data: Data) -> String {
    var hasher = Insecure.SHA1()
    hasher.update(data: Data("blob \(data.count)\0".utf8))
    hasher.update(data: data)
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// The attachment list two ways: through the saved list, and by opening
/// every saved file the slow way.
private func attachmentLists(repoURL: URL) throws -> (cached: Set<GitLFSPointer>, direct: Set<GitLFSPointer>) {
    var repo: OpaquePointer?
    defer { if let repo { git_repository_free(repo) } }
    XCTAssertEqual(git_repository_open(&repo, repoURL.path), 0)
    var index: OpaquePointer?
    defer { if let index { git_index_free(index) } }
    XCTAssertEqual(git_repository_index(&index, repo), 0)
    var paths: [String] = []
    for position in 0..<git_index_entrycount(index) {
        if let entry = git_index_get_byindex(index, position), let path = entry.pointee.path {
            paths.append(String(cString: path))
        }
    }
    return (
        Set(try GitLFSService.pointersInIndex(repo: repo, index: index)),
        Set(try GitLFSService.pointersInIndex(repo: repo, index: index, candidatePaths: paths))
    )
}

extension SyncMDTests {
    @MainActor
    func testSyncRunCostIsOneScanWhenNothingChangedAndFourForOneNote() async throws {
        let fm = FileManager.default
        let folder = "SyncMDTests-Cost-\(UUID().uuidString)"
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        let repoURL = docs.appendingPathComponent(folder, isDirectory: true)
        let originURL = fm.temporaryDirectory.appendingPathComponent("SyncMD-Cost-Origin-\(UUID().uuidString)", isDirectory: true)
        let persistence = fm.temporaryDirectory.appendingPathComponent("SyncMD-Cost-\(UUID().uuidString).json")
        try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: repoURL)
            try? fm.removeItem(at: originURL)
            try? fm.removeItem(at: persistence)
        }
        var raw: OpaquePointer?
        XCTAssertEqual(git_repository_init(&raw, repoURL.path, 0), 0)
        git_repository_free(raw)

        let noteURL = repoURL.appendingPathComponent("Daily.md")
        let setup = LocalGitService(localURL: repoURL)
        try "morning\n".write(to: noteURL, atomically: true, encoding: .utf8)
        try await setup.stageAll()
        let baseSHA = try await setup.commitLocal(message: "Base", authorName: "Tests", authorEmail: "tests@example.com")
        try makeBareOrigin(at: originURL, copyingObjectsFrom: repoURL, headSHA: baseSHA)
        try setLocalAndRemoteTrackingRefs(repoURL: repoURL, localSHA: baseSHA, remoteSHA: baseSHA)
        let remote = "file://localhost\(originURL.path)"
        try await setup.setRemoteURL(name: "origin", url: remote)

        let config = RepoConfig(
            id: UUID(),
            repoURL: remote,
            branch: "main",
            authorName: "Tests",
            authorEmail: "tests@example.com",
            vaultFolderName: folder,
            customVaultBookmarkData: nil,
            customLocationIsParent: false,
            gitState: GitState(commitSHA: baseSHA, treeSHA: "", branch: "main", blobSHAs: [:], lastSyncDate: Date(timeIntervalSince1970: 0))
        )
        let state = AppState(reposFileURL: persistence, loadPersistedState: false)
        state.repos = [config]
        let coordinator = VaultBridgeSyncCoordinator()

        // Nothing to do: one look at the files, one question to the server.
        await coordinator.sync(repoID: config.id, using: state)
        XCTAssertEqual(coordinator.status(for: config.id).phase, .complete, coordinator.status(for: config.id).message)
        let quiet = try XCTUnwrap(coordinator.lastRunByRepo[config.id])
        XCTAssertEqual(quiet.work, SyncWork(scans: 1, fetches: 1, pushes: 0, attachmentRequests: 0), quiet.logDetail)
        XCTAssertEqual(quiet.outcome, .complete)

        // One edited note: look, look again after saving, guard the upload,
        // confirm. One fetch before, one upload, one fetch to confirm it.
        try "morning\nphone line\n".write(to: noteURL, atomically: true, encoding: .utf8)
        await coordinator.sync(repoID: config.id, using: state)
        XCTAssertEqual(coordinator.status(for: config.id).phase, .complete, coordinator.status(for: config.id).message)
        let oneNote = try XCTUnwrap(coordinator.lastRunByRepo[config.id])
        XCTAssertEqual(oneNote.work, SyncWork(scans: 4, fetches: 2, pushes: 1, attachmentRequests: 0), oneNote.logDetail)
        let uploadedSHA = try XCTUnwrap(state.repo(id: config.id)?.gitState.commitSHA)
        XCTAssertNotEqual(uploadedSHA, baseSHA)
        XCTAssertEqual(refTargetSHA(repoURL: originURL, refName: "refs/heads/main"), uploadedSHA)
        XCTAssertEqual(state.repo(id: config.id)?.gitState.remoteCommitSHA, uploadedSHA)
        XCTAssertTrue(oneNote.steps.contains { $0.name == "save" })
        XCTAssertFalse(oneNote.logDetail.contains("Daily"), "Timing lines carry counts, never names")

        // The other device saved something: one fetch brings it in.
        let serverSHA = try makeChildCommit(repoURL: originURL, parentSHA: uploadedSHA, message: "Computer")
        try forceBareBranch(originURL: originURL, refName: "refs/heads/main", sha: serverSHA)
        await coordinator.sync(repoID: config.id, using: state)
        XCTAssertEqual(coordinator.status(for: config.id).phase, .complete, coordinator.status(for: config.id).message)
        let received = try XCTUnwrap(coordinator.lastRunByRepo[config.id])
        XCTAssertEqual(received.work.fetches, 1, received.logDetail)
        XCTAssertEqual(received.work.pushes, 0, received.logDetail)
        XCTAssertLessThanOrEqual(received.work.scans, 4, received.logDetail)
        XCTAssertEqual(state.repo(id: config.id)?.gitState.commitSHA, serverSHA)
    }

    func testSafetyCheckLeavesNoCopiesOfReceivedFilesInsideGit() async throws {
        let fm = FileManager.default
        let root = try makeTemporaryGitRepository(prefix: "SyncMD-SafetyNoCopies")
        defer { try? fm.removeItem(at: root) }
        let service = LocalGitService(localURL: root)
        func write(_ name: String, _ data: Data) throws {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try write(".gitattributes", Data("*.pdf filter=lfs diff=lfs merge=lfs -text\n".utf8))
        try write("Readme.md", Data("vault\n".utf8))
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Base")
        let branch = try await service.repoInfo().branch

        // The other device adds a note and an attachment.
        let scan = Data((0..<6000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let pointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: scan), size: Int64(scan.count))
        try await service.createBranch(name: "computer"); try await service.switchBranch(name: "computer")
        let daily = (0..<24).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try write("Daily.md", Data(daily.utf8))
        // Saved the way it travels: a small pointer standing in for the file.
        try write("Docs/Scan.pdf", Data(pointer.serializedString.utf8))
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Computer")
        try await service.switchBranch(name: branch)
        try write("Phone.md", Data("phone\n".utf8))
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Phone")
        _ = try await service.mergeBranch(name: "computer", authorName: "Test", authorEmail: "test@example.invalid")

        // The attachment arrives as its real file, as it does after a sync.
        let objectURL = lfsObjectURL(repoURL: root, pointer: pointer)
        if !fm.fileExists(atPath: objectURL.path) {
            try fm.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try scan.write(to: objectURL)
        }
        let confirmed = try await service.confirmSync(pat: "", reusing: nil)
        XCTAssertEqual(confirmed.changeCount, 0)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Docs/Scan.pdf")), scan)

        // Every guarded step, with nothing changed: nothing new inside .git.
        let before = looseObjectNames(repoURL: root)
        try await service.stageAll()
        _ = try await service.repoInfo()
        XCTAssertEqual(looseObjectNames(repoURL: root), before)

        // A save of one unrelated note adds that note, its folder listing and
        // the save itself, and never a copy of the received attachment.
        try write("Phone.md", Data("phone\nsecond line\n".utf8))
        let info = try await service.repoInfo()
        XCTAssertEqual(info.statusEntries.map(\.path), ["Phone.md"])
        try await service.stageChanges(info.statusEntries, lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Phone edit")
        let after = looseObjectNames(repoURL: root)
        XCTAssertEqual(after.subtracting(before).count, 3)
        XCTAssertFalse(after.contains(gitBlobName(for: scan)), "The safety check must not store the attachment's bytes in .git")

        // An attachment made on this iPhone is saved as its pointer only,
        // whether it is staged by name or with everything else.
        let photo = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
        try write("Docs/Photo.pdf", photo)
        let withPhoto = try await service.repoInfo()
        XCTAssertEqual(withPhoto.statusEntries.map(\.path), ["Docs/Photo.pdf"])
        try await service.stageChanges(withPhoto.statusEntries, lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Photo")
        let voice = Data((0..<7000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
        try write("Docs/Voice.pdf", voice)
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Voice")
        let third = Data((0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 9) })
        try write("Docs/Third.pdf", third)
        try await service.stage(path: "Docs/Third.pdf")
        _ = try await commitLocalFixtureChanges(using: service, message: "Third")
        let stored = looseObjectNames(repoURL: root)
        for (name, bytes) in [("Docs/Photo.pdf", photo), ("Docs/Voice.pdf", voice), ("Docs/Third.pdf", third)] {
            XCTAssertFalse(stored.contains(gitBlobName(for: bytes)), name)
            let saved = try XCTUnwrap(GitLFSPointer(data: Data(try headBlobString(repoURL: root, path: name).utf8)), name)
            XCTAssertEqual(saved.oid, GitLFSPointer.sha256Hex(for: bytes), name)
            XCTAssertEqual(try Data(contentsOf: lfsObjectURL(repoURL: root, pointer: saved)), bytes, name)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), bytes, name)
        }
        let settled = try await service.repoInfo()
        XCTAssertEqual(settled.changeCount, 0)

        // A run that changed nothing reuses its own look at the files.
        let known = try await service.repoInfo()
        let workBefore = SyncWorkCounters.shared.total(repositoryPath: root.path)
        let reused = try await service.confirmSync(pat: "", reusing: known)
        XCTAssertEqual((SyncWorkCounters.shared.total(repositoryPath: root.path) - workBefore).scans, 0)
        XCTAssertEqual(reused.commitSHA, known.commitSHA)

        // Protection still works: losing the received note's lines is caught.
        try write("Daily.md", Data("line 0\nline 1\n".utf8))
        do {
            try await service.stageAll()
            XCTFail("Losing most of a received note needs a review")
        } catch LocalGitError.suspiciousChanges { }
    }

    func testAttachmentListCacheMatchesAFullReadAfterAddChangeDeleteAndRename() async throws {
        let fm = FileManager.default
        let root = try makeTemporaryGitRepository(prefix: "SyncMD-LFSInventory")
        defer { try? fm.removeItem(at: root) }
        let service = LocalGitService(localURL: root)
        func bytes(_ seed: Int) -> Data { Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* seed &+ seed) }) }
        func expected(_ contents: [Data]) -> Set<GitLFSPointer> {
            Set(contents.map { GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: $0), size: Int64($0.count)) })
        }
        func save(_ message: String) async throws {
            try await service.stageAll()
            _ = try await commitLocalFixtureChanges(using: service, message: message)
        }
        func assertLists(_ contents: [Data], _ step: String) throws {
            let lists = try attachmentLists(repoURL: root)
            XCTAssertEqual(lists.direct, expected(contents), step)
            XCTAssertEqual(lists.cached, lists.direct, step)
            // And again, now answered from the saved list.
            XCTAssertEqual(try attachmentLists(repoURL: root).cached, lists.direct, step)
        }

        try "*.pdf filter=lfs diff=lfs merge=lfs -text\n".write(to: root.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try "note\n".write(to: root.appendingPathComponent("Note.md"), atomically: true, encoding: .utf8)
        try bytes(3).write(to: root.appendingPathComponent("A.pdf"))
        try bytes(5).write(to: root.appendingPathComponent("B.pdf"))
        try await save("Base")
        try assertLists([bytes(3), bytes(5)], "first read")
        let cacheURL = root.appendingPathComponent(".git/syncmd/lfs-inventory.json")
        XCTAssertTrue(fm.fileExists(atPath: cacheURL.path))

        try bytes(7).write(to: root.appendingPathComponent("C.pdf"))
        try await save("Add")
        try assertLists([bytes(3), bytes(5), bytes(7)], "added")

        // Same size, moments later: only reading the file can tell.
        try bytes(11).write(to: root.appendingPathComponent("A.pdf"))
        try await save("Change")
        try assertLists([bytes(11), bytes(5), bytes(7)], "changed")

        try fm.removeItem(at: root.appendingPathComponent("B.pdf"))
        try await save("Delete")
        try assertLists([bytes(11), bytes(7)], "deleted")

        try fm.createDirectory(at: root.appendingPathComponent("Moved"), withIntermediateDirectories: true)
        try fm.moveItem(at: root.appendingPathComponent("C.pdf"), to: root.appendingPathComponent("Moved/C.pdf"))
        try await save("Rename")
        try assertLists([bytes(11), bytes(7)], "renamed")

        // A damaged list is rebuilt, never trusted.
        try Data("not json".utf8).write(to: cacheURL)
        try assertLists([bytes(11), bytes(7)], "damaged list")
    }

    func testUploadAsksTheServerOnlyAboutAttachmentsItHasNotConfirmed() async throws {
        let fm = FileManager.default
        let root = try makeTemporaryGitRepository(prefix: "SyncMD-LFSConfirmed")
        defer { try? fm.removeItem(at: root) }
        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, root.path), 0)
        var remote: OpaquePointer?
        XCTAssertEqual(git_remote_create(&remote, repository, "origin", "https://github.com/example/vault.git"), 0)
        if let remote { git_remote_free(remote) }
        if let repository { git_repository_free(repository) }

        func attachment(_ text: String) throws -> GitLFSPointer {
            let data = Data(text.utf8)
            let pointer = GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: data), size: Int64(data.count))
            let url = lfsObjectURL(repoURL: root, pointer: pointer)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return pointer
        }
        let first = try attachment("first\n"), second = try attachment("second\n"), third = try attachment("third\n")

        let recorder = LFSBatchRecorder()
        let transport = MockGitLFSTransport { _, body in
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: Any])
            let objects = try XCTUnwrap(payload["objects"] as? [[String: Any]])
            recorder.record(Set(objects.compactMap { $0["oid"] as? String }))
            // No actions: the server already holds every one it was asked about.
            let held = objects.map { ["oid": $0["oid"] ?? "", "size": $0["size"] ?? 0] }
            return (try JSONSerialization.data(withJSONObject: ["objects": held]), 200)
        }
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let service = GitLFSService(
            localURL: root,
            credentials: .gitHubPAT("ghp_test"),
            transport: transport,
            now: { clock.date }
        )

        // Never checked: everything is asked once.
        var check = try await service.uploadUnconfirmedObjects([first, second])
        XCTAssertTrue(check.wasFullCheck)
        XCTAssertEqual(check.asked, 2)
        XCTAssertEqual(recorder.asked, [[first.oid, second.oid]])

        // Nothing new: no call at all.
        check = try await service.uploadUnconfirmedObjects([first, second])
        XCTAssertFalse(check.wasFullCheck)
        XCTAssertEqual(check.asked, 0)
        XCTAssertEqual(recorder.asked.count, 1)

        // One new attachment: only that one is asked about.
        check = try await service.uploadUnconfirmedObjects([first, second, third])
        XCTAssertEqual(check.asked, 1)
        XCTAssertEqual(recorder.asked.last, [third.oid])
        check = try await service.uploadUnconfirmedObjects([first, second, third])
        XCTAssertEqual(check.asked, 0)
        XCTAssertEqual(recorder.asked.count, 2)

        // A week later everything is asked again.
        clock.advance(by: GitLFSServerConfirmedStore.fullCheckInterval + 60)
        check = try await service.uploadUnconfirmedObjects([first, second, third])
        XCTAssertTrue(check.wasFullCheck)
        XCTAssertEqual(recorder.asked.last, [first.oid, second.oid, third.oid])
        check = try await service.uploadUnconfirmedObjects([first, second, third])
        XCTAssertEqual(check.asked, 0)
        XCTAssertEqual(recorder.asked.count, 3)

        // Git Tools' check forgets the answers and asks about everything.
        check = try await service.uploadUnconfirmedObjects([first, second, third], fullCheck: true)
        XCTAssertTrue(check.wasFullCheck)
        XCTAssertEqual(recorder.asked.count, 4)
        XCTAssertEqual(recorder.asked.last?.count, 3)

        // So does an app update, and so does a different server.
        let all = [first, second, third]
        var pending = GitLFSServerConfirmedStore.pending(all, repositoryURL: root, server: "elsewhere", now: clock.date)
        XCTAssertTrue(pending.isFullCheck)
        XCTAssertEqual(pending.pointers.count, 3)
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(".git/syncmd/lfs-server-confirmed.json"))) as? [String: Any])
        let server = try XCTUnwrap(stored["server"] as? String)
        XCTAssertFalse(server.contains("github.com"), "The list keeps a digest of the server, never its address")
        pending = GitLFSServerConfirmedStore.pending(all, repositoryURL: root, server: server, now: clock.date)
        XCTAssertFalse(pending.isFullCheck)
        XCTAssertTrue(pending.pointers.isEmpty)
        pending = GitLFSServerConfirmedStore.pending(all, repositoryURL: root, server: server, now: clock.date, appBuild: "another build")
        XCTAssertTrue(pending.isFullCheck)
    }
}

// MARK: - Self-driving sync

extension SyncMDTests {
    func testSyncFailureClassificationTable() {
        struct Row { let error: any Error; let online: Bool; let expected: SyncFailure }
        let rows: [Row] = [
            // Notes still being written: save again, never ask.
            Row(error: LocalGitError.pullBlockedByLocalChanges, online: true, expected: .saveAgain),
            Row(error: LocalGitError.mergeBlockedByLocalChanges, online: true, expected: .saveAgain),
            Row(error: LocalGitError.checkoutBlockedByLocalChanges, online: true, expected: .saveAgain),
            // The server moved under an upload: combine again.
            Row(error: LocalGitError.pushFailed("Push to origin: cannot push non-fastforwardable reference"), online: true, expected: .combineAgain),
            Row(error: LocalGitError.pushFailed("Push to origin: cannot push because a reference that you are trying to update on the remote contains commits that are not present locally."), online: true, expected: .combineAgain),
            Row(error: LocalGitError.pushFailed("rejected: fetch first"), online: true, expected: .combineAgain),
            Row(error: LocalGitError.pushFailed("non-fast-forward"), online: false, expected: .combineAgain),
            Row(error: LocalGitError.pullDiverged, online: true, expected: .combineAgain),
            // No connection: wait, quietly.
            Row(error: LocalGitError.fetchFailed("Fetch: failed to resolve address for example.com: nodename nor servname provided, or not known"), online: true, expected: .waitForConnection),
            Row(error: LocalGitError.fetchFailed("Fetch: failed to connect to example.com: Network is unreachable"), online: true, expected: .waitForConnection),
            Row(error: LocalGitError.pushFailed("Push to origin: timed out"), online: true, expected: .waitForConnection),
            Row(error: LocalGitError.fetchFailed("Fetch: something unfamiliar"), online: false, expected: .waitForConnection),
            Row(error: LocalGitError.lfsFailed("The Internet connection appears to be offline."), online: true, expected: .waitForConnection),
            Row(error: URLError(.notConnectedToInternet), online: true, expected: .waitForConnection),
            Row(error: URLError(.timedOut), online: true, expected: .waitForConnection),
            Row(error: URLError(.badServerResponse), online: false, expected: .waitForConnection),
            // A lock left by an interrupted save: clear it and carry on.
            Row(error: LocalGitError.libgit2("Write index: failed to create locked file 'index.lock': File exists"), online: true, expected: .clearStaleLock),
            Row(error: LocalGitError.commitFailed("the index is locked; this might be due to a concurrent or crashed process"), online: true, expected: .clearStaleLock),
            // A lock left by an interrupted pull or combine: the same.
            Row(error: LocalGitError.libgit2("Lock HEAD for fast-forward: failed to lock 'HEAD.lock'"), online: true, expected: .clearStaleLock),
            Row(error: LocalGitError.libgit2("Lock branch for fast-forward: failed to lock 'refs/heads/main.lock'"), online: true, expected: .clearStaleLock),
            Row(error: LocalGitError.libgit2("Lock merge HEAD: failed to lock 'HEAD.lock'"), online: false, expected: .clearStaleLock),
            // Only a person can decide.
            Row(error: LocalGitError.authenticationFailed("401"), online: true, expected: .needsPerson),
            Row(error: LocalGitError.authenticationFailed("401"), online: false, expected: .needsPerson),
            Row(error: LocalGitError.mergeConflictsDetected, online: true, expected: .needsPerson),
            Row(error: LocalGitError.conflictSessionInProgress(.merge), online: true, expected: .needsPerson),
            Row(error: LocalGitError.invalidAuthorIdentity("missing"), online: true, expected: .needsPerson),
            Row(error: LocalGitError.lfsLargeBlobsNotTracked("big"), online: true, expected: .needsPerson),
            Row(error: LocalGitError.wrongBranch(expected: "main", actual: "other"), online: true, expected: .needsPerson),
            Row(error: LocalGitError.notCloned, online: true, expected: .needsPerson),
            // Abandoned on purpose.
            Row(error: CancellationError(), online: true, expected: .cancelled),
            Row(error: URLError(.cancelled), online: true, expected: .cancelled),
            // Not understood: say so, try later.
            Row(error: LocalGitError.fetchFailed("Fetch: unexpected http status code: 503"), online: true, expected: .failed),
            Row(error: LocalGitError.libgit2("object not found"), online: true, expected: .failed),
            Row(error: URLError(.badServerResponse), online: true, expected: .failed),
        ]
        for row in rows {
            XCTAssertEqual(SyncFailure.classify(row.error, isOnline: row.online), row.expected, "\(row.error) online=\(row.online)")
        }

        // A pull or upload that only reported an outcome.
        XCTAssertEqual(SyncFailure.classify(outcome: .blockedByLocalChanges, error: nil, needsUserAction: false), .saveAgain)
        XCTAssertEqual(SyncFailure.classify(outcome: .mergeConflicts, error: nil, needsUserAction: false), .needsPerson)
        XCTAssertEqual(SyncFailure.classify(outcome: .diverged, error: nil, needsUserAction: false), .combineAgain)
        XCTAssertEqual(SyncFailure.classify(outcome: .cancelled, error: nil, needsUserAction: true), .cancelled)
        XCTAssertEqual(SyncFailure.classify(outcome: .failed, error: nil, needsUserAction: true), .needsPerson)
        XCTAssertEqual(SyncFailure.classify(outcome: .failed, error: nil, needsUserAction: false), .failed)
        XCTAssertEqual(SyncFailure.classify(outcome: .failed, error: nil, needsUserAction: false, isOnline: false), .waitForConnection)
        XCTAssertEqual(SyncFailure.classify(outcome: .failed, error: LocalGitError.pushFailed("fetch first"), needsUserAction: false), .combineAgain)

        // Only a real choice may notify, and only repairs are attempted in-run.
        let all: [SyncFailure] = [.cancelled, .waitForConnection, .saveAgain, .combineAgain, .clearStaleLock, .needsPerson, .failed]
        XCTAssertEqual(all.filter(\.mayNotify), [.needsPerson])
        XCTAssertEqual(all.filter { $0.repairsPerRun > 0 }, [.saveAgain, .combineAgain, .clearStaleLock])
        XCTAssertEqual(all.filter { $0.handling == .fixAndContinue }, [.saveAgain, .combineAgain, .clearStaleLock])
    }

    private func blockedPlan(_ fixture: GitFixture) -> PullPlan {
        PullPlan(
            action: .blockedByLocalChanges, branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA,
            remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: true, aheadBy: 0, behindBy: 1
        )
    }

    @MainActor
    func testNotesStillBeingWrittenAreSavedAgainInsideTheSameRun() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        // The server check finds a note mid-write once; the run saves again
        // and carries on without asking anyone.
        let sha = fixture.repoConfig.gitState.commitSHA
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "main", commitSHA: sha, changeCount: 0, syncState: .upToDate, remoteCommitSHA: sha
        )
        fixture.repository.pullPlanResult = PullPlan(
            action: .upToDate, branch: "main", localCommitSHA: sha, remoteCommitSHA: sha,
            hasLocalChanges: false, aheadBy: 0, behindBy: 0
        )
        fixture.repository.pullPlanQueue = [.success(blockedPlan(fixture))]
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete, coordinator.status(for: fixture.repoConfig.id).message)
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 2)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testNotesThatNeverSettleLeaveTheRunWaitingQuietly() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanResult = blockedPlan(fixture)
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        let status = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertEqual(status.phase, .idle, "Still-moving notes never ask for attention")
        XCTAssertTrue(status.retrySuggested)
        XCTAssertEqual(status.message, "Notes are still being written. VaultBridge syncs again in a moment.")
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 3, "One try and two repairs")
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testUploadRefusedBecauseTheServerMovedCombinesAgainAndUploads() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: "main", commitSHA: fixture.repoConfig.gitState.commitSHA, changeCount: 0, syncState: .ahead
        )
        fixture.repository.pullPlanResult = PullPlan(
            action: .upToDate, branch: "main",
            localCommitSHA: fixture.repoConfig.gitState.commitSHA, remoteCommitSHA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            hasLocalChanges: false, aheadBy: 1, behindBy: 0
        )
        fixture.repository.pushErrorQueue = [LocalGitError.pushFailed("Push to origin: rejected, fetch first")]
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete, coordinator.status(for: fixture.repoConfig.id).message)
        XCTAssertEqual(fixture.repository.pushCurrentBranchCallCount, 2)
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 2, "The second try checks the server again first")
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testNoConnectionWaitsQuietlyEvenOnAManualSync() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        fixture.repository.pullPlanError = LocalGitError.fetchFailed("Fetch: an unfamiliar transport message")
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator(isOnline: { false })

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        let status = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertEqual(status.phase, .idle)
        XCTAssertTrue(status.retrySuggested)
        XCTAssertEqual(status.message, "No connection. Your work is saved on this iPhone and uploads when you’re back online.")
        XCTAssertFalse(state.showError, "Being offline is not an error to dismiss")
        XCTAssertEqual(fixture.repository.pullPlanCallCount, 1)

        // The same message while online is a real failure, said plainly.
        let online = VaultBridgeSyncCoordinator(isOnline: { true })
        await online.sync(repoID: fixture.repoConfig.id, using: state)
        XCTAssertEqual(online.status(for: fixture.repoConfig.id).phase, .failed)
        XCTAssertTrue(state.showError)
    }

    @MainActor
    func testLeftoverGitLockIsRemovedOnlyWhenOld() async throws {
        let fm = FileManager.default
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let vault = state.vaultURL(for: fixture.repoConfig.id)
        let lock = vault.appendingPathComponent(".git/index.lock")
        try fm.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: vault) }

        // No lock at all: nothing in the way.
        let nothingThere = await state.clearStaleGitLocks(repoID: fixture.repoConfig.id)
        XCTAssertTrue(nothingThere)

        // A lock made just now may belong to something still running.
        try Data().write(to: lock)
        let fresh = await state.clearStaleGitLocks(repoID: fixture.repoConfig.id)
        XCTAssertFalse(fresh)
        XCTAssertTrue(fm.fileExists(atPath: lock.path))

        // One left behind minutes ago is removed.
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: lock.path)
        let stale = await state.clearStaleGitLocks(repoID: fixture.repoConfig.id)
        XCTAssertTrue(stale)
        XCTAssertFalse(fm.fileExists(atPath: lock.path))
    }

    @MainActor
    func testLeftoverHeadAndBranchLocksAreRemovedOnlyWhenOld() async throws {
        let fm = FileManager.default
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let vault = state.vaultURL(for: fixture.repoConfig.id)
        let git = vault.appendingPathComponent(".git", isDirectory: true)
        try fm.createDirectory(at: git.appendingPathComponent("refs/heads/notes"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: vault) }
        let old = Date().addingTimeInterval(-600)
        func leave(_ name: String, modified: Date = old) throws -> URL {
            let url = git.appendingPathComponent(name)
            try Data().write(to: url)
            try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return url
        }
        // What a pull cut off between its checks and its last write leaves.
        let locks = try ["HEAD.lock", "refs/heads/main.lock", "refs/heads/notes/daily.lock", "packed-refs.lock"].map { try leave($0) }
        // Everything else under .git stays, whatever it is called.
        let kept = try ["HEAD", "refs/heads/main", "config.lock", "objects.lock"].map { try leave($0) }
        try fm.createDirectory(at: git.appendingPathComponent("refs/heads/folder.lock"), withIntermediateDirectories: true)

        // One recent lock may belong to something still running: touch none.
        let recent = try leave("index.lock", modified: Date())
        let blocked = await state.clearStaleGitLocks(repoID: fixture.repoConfig.id)
        XCTAssertFalse(blocked)
        XCTAssertTrue((locks + [recent]).allSatisfy { fm.fileExists(atPath: $0.path) })

        try fm.setAttributes([.modificationDate: old], ofItemAtPath: recent.path)
        let cleared = await state.clearStaleGitLocks(repoID: fixture.repoConfig.id)
        XCTAssertTrue(cleared)
        XCTAssertEqual((locks + [recent]).filter { fm.fileExists(atPath: $0.path) }, [])
        XCTAssertTrue(kept.allSatisfy { fm.fileExists(atPath: $0.path) })
        XCTAssertTrue(fm.fileExists(atPath: git.appendingPathComponent("refs/heads/folder.lock").path))
    }

    @MainActor
    func testRunInterruptedByALeftoverHeadLockClearsItAndFinishes() async throws {
        let fm = FileManager.default
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let newCommit = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
        fixture.repository.pullPlanResult = PullPlan(action: .fastForward, branch: "main", localCommitSHA: fixture.repoConfig.gitState.commitSHA, remoteCommitSHA: newCommit, hasLocalChanges: false, aheadBy: 0, behindBy: 1)
        fixture.repository.pullResult = .success(LocalPullResult(updated: true, newCommitSHA: newCommit))
        fixture.repository.pullFastForwardErrorQueue = [
            LocalGitError.libgit2("Lock HEAD for fast-forward: failed to lock 'HEAD.lock'")
        ]
        // The server is one save ahead; the pull brings this phone level.
        let before = fixture.repository.repoInfoResult
        fixture.repository.repoInfoResult = LocalRepoInfo(
            branch: before.branch, commitSHA: before.commitSHA, changeCount: 0,
            syncState: .upToDate, statusEntries: [], remoteCommitSHA: newCommit
        )
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let vault = state.vaultURL(for: fixture.repoConfig.id)
        let locks = ["HEAD.lock", "refs/heads/main.lock"].map { vault.appendingPathComponent(".git/\($0)") }
        try fm.createDirectory(at: vault.appendingPathComponent(".git/refs/heads"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: vault) }
        for lock in locks {
            try Data().write(to: lock)
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: lock.path)
        }
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete, coordinator.status(for: fixture.repoConfig.id).message)
        XCTAssertEqual(locks.filter { fm.fileExists(atPath: $0.path) }, [])
        XCTAssertEqual(fixture.repository.pullFastForwardCallCount, 2)
        XCTAssertFalse(state.showError)
    }

    @MainActor
    func testRunInterruptedByALeftoverLockClearsItAndFinishes() async throws {
        let fm = FileManager.default
        let fixture = try GitFixtureFactory.make(state: .dirty)
        defer { fixture.cleanup() }
        fixture.repository.commitLocalErrorQueue = [
            LocalGitError.libgit2("Write index: failed to create locked file 'index.lock': File exists")
        ]
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let vault = state.vaultURL(for: fixture.repoConfig.id)
        let lock = vault.appendingPathComponent(".git/index.lock")
        try fm.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: vault) }
        try Data().write(to: lock)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: lock.path)
        let coordinator = VaultBridgeSyncCoordinator()

        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)

        XCTAssertEqual(coordinator.status(for: fixture.repoConfig.id).phase, .complete, coordinator.status(for: fixture.repoConfig.id).message)
        XCTAssertFalse(fm.fileExists(atPath: lock.path))
        XCTAssertEqual(fixture.repository.commitLocalCallCount, 2)
        XCTAssertFalse(state.showError)
    }
}

// MARK: - Keeping both versions

extension SyncMDTests {
    /// A vault with one saved state, a `computer` branch standing in for the
    /// other device, and this iPhone's own later save, ready to combine.
    private func makeTwoDeviceVault(
        prefix: String,
        base: [String: Data],
        computer: (_ write: (String, Data?) throws -> Void) throws -> Void,
        phone: (_ write: (String, Data?) throws -> Void) throws -> Void,
        beforePhone: ((LocalGitService, URL) async throws -> Void)? = nil
    ) async throws -> (root: URL, service: LocalGitService) {
        let fm = FileManager.default
        let root = try makeTemporaryGitRepository(prefix: prefix)
        let service = LocalGitService(localURL: root)
        let write: (String, Data?) throws -> Void = { name, data in
            let url = root.appendingPathComponent(name)
            guard let data else { try fm.removeItem(at: url); return }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try write("Readme.md", Data("vault\n".utf8))
        for (name, data) in base { try write(name, data) }
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Base")
        let branch = try await service.repoInfo().branch
        try await service.createBranch(name: "computer"); try await service.switchBranch(name: "computer")
        try computer(write)
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Computer")
        try await service.switchBranch(name: branch)
        try await beforePhone?(service, root)
        try phone(write)
        try await service.stageAll()
        _ = try await commitLocalFixtureChanges(using: service, message: "Phone")
        return (root, service)
    }

    private func combine(_ service: LocalGitService) async throws -> MergeResult {
        try await service.mergeBranch(name: "computer", authorName: "Test", authorEmail: "test@example.invalid")
    }

    private func text(_ root: URL, _ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }

    func testKeepingBothRuleForNoteText() {
        // A reworded line on both devices: both wordings, the other device's first.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(base: "old wording\n", phone: "phone wording\n", server: "server wording\n"),
            .init(text: "server wording\nphone wording\n", keptBoth: 1)
        )
        // Only the clashing line of a passage is doubled.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(base: "a\nb\nc\n", phone: "a1\nb\nc1\n", server: "a2\nb\nc\n"),
            .init(text: "a2\na1\nb\nc1\n", keptBoth: 1)
        )
        // A passage rewritten to different lengths keeps each whole.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(base: "top\nold\nend\n", phone: "top\np1\np2\nend\n", server: "top\ns1\ns2\ns3\nend\n"),
            .init(text: "top\ns1\ns2\ns3\np1\np2\nend\n", keptBoth: 1)
        )
        // One device deleted the lines the other reworded: the rewording stays.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(base: "top\nold\nend\n", phone: "top\nend\n", server: "top\nnew\nend\n"),
            .init(text: "top\nnew\nend\n", keptBoth: 1)
        )
        // Both created the note with different text.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(base: nil, phone: "a\nphone\n", server: "a\nserver\n"),
            .init(text: "a\nserver\nphone\n", keptBoth: 1)
        )
        // Everything rule B already settles is unchanged and not reported.
        for (base, phone, server) in [
            ("- [ ] task\n", "- [x] task\n", "- [ ] task today\n"),
            ("log\n", "log\nphone line\n", "log\nserver line\n"),
            ("one\ntwo\n", "ONE\ntwo\n", "one\nTWO\n"),
        ] {
            let settled = AutomaticCombine.note(base: base, phone: phone, server: server)
            XCTAssertNotNil(settled)
            XCTAssertEqual(AutomaticCombine.noteKeepingBoth(base: base, phone: phone, server: server), .init(text: settled ?? "", keptBoth: 0))
        }
        // A clash beside a safe change: the safe one combines, the clash is doubled.
        XCTAssertEqual(
            AutomaticCombine.noteKeepingBoth(
                base: "# T\n- [ ] Stretch\n- [ ] Walk\n",
                phone: "# T\n- [x] Stretch for 10 minutes\n- [ ] Walk\n",
                server: "# T\n- [ ] Stretch for 20 minutes\n- [x] Walk\n"
            ),
            .init(text: "# T\n- [ ] Stretch for 20 minutes\n- [x] Stretch for 10 minutes\n- [x] Walk\n", keptBoth: 1)
        )
        XCTAssertEqual(KeptBothNaming.otherDevicePath(for: "Docs/Scan.pdf", taken: { _ in false }), "Docs/Scan (other device).pdf")
        XCTAssertEqual(KeptBothNaming.otherDevicePath(for: "Notes", taken: { $0 == "Notes (other device)" }), "Notes (other device 2)")
    }

    func testClashingNotesKeepBothWithoutAQuestionAndCanBeUndone() async throws {
        let (root, service) = try await makeTwoDeviceVault(
            prefix: "SyncMD-KeepBothNotes",
            base: [
                "One.md": Data("# One\nold wording\nshared\n".utf8),
                "Two.md": Data("# Two\nold wording\nshared\n".utf8),
                "Three.md": Data("# Three\nold wording\nshared\n".utf8),
            ],
            computer: { write in
                for name in ["One", "Two", "Three"] { try write("\(name).md", Data("# \(name)\ncomputer wording\nshared\n".utf8)) }
                try write("New.md", Data("a\ncomputer\n".utf8))
            },
            phone: { write in
                for name in ["One", "Two", "Three"] { try write("\(name).md", Data("# \(name)\nphone wording\nshared\n".utf8)) }
                try write("New.md", Data("a\nphone\n".utf8))
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try await combine(service)
        XCTAssertEqual(result.kind, .mergeCommitted)
        XCTAssertEqual(result.keptBoth, 4)
        for name in ["One", "Two", "Three"] {
            XCTAssertEqual(try text(root, "\(name).md"), "# \(name)\ncomputer wording\nphone wording\nshared\n")
        }
        XCTAssertEqual(try text(root, "New.md"), "a\ncomputer\nphone\n")
        let session = try await service.conflictSession()
        XCTAssertFalse(session.isActive)
        let afterCombine = try await service.repoInfo()
        XCTAssertEqual(afterCombine.changeCount, 0)

        let records = try await service.keptBothRecords()
        XCTAssertEqual(Set(records.map(\.path)), ["One.md", "Two.md", "Three.md", "New.md"])
        XCTAssertEqual(records.first { $0.path == "New.md" }?.kind, .created)
        XCTAssertEqual(records.first { $0.path == "One.md" }?.kind, .lines)
        XCTAssertEqual(records.first { $0.path == "One.md" }?.passages, 1)
        func id(_ path: String) throws -> UUID { try XCTUnwrap(records.first { $0.path == path }?.id) }

        // Either original comes back with one choice.
        try await service.settleKeptBoth(id: try id("One.md"), choice: .phone)
        XCTAssertEqual(try text(root, "One.md"), "# One\nphone wording\nshared\n")
        try await service.settleKeptBoth(id: try id("Two.md"), choice: .other)
        XCTAssertEqual(try text(root, "Two.md"), "# Two\ncomputer wording\nshared\n")
        try await service.settleKeptBoth(id: try id("New.md"), choice: .keepBoth)
        XCTAssertEqual(try text(root, "New.md"), "a\ncomputer\nphone\n")

        // A note edited since is never overwritten by an old version.
        let edited = "# Three\ncomputer wording\nphone wording\nshared\nand a new line\n"
        try Data(edited.utf8).write(to: root.appendingPathComponent("Three.md"))
        do {
            try await service.settleKeptBoth(id: try id("Three.md"), choice: .phone)
            XCTFail("An edited note must be left alone")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("changed since"), error.localizedDescription)
        }
        XCTAssertEqual(try text(root, "Three.md"), edited)
        let remaining = try await service.keptBothRecords()
        XCTAssertTrue(remaining.isEmpty)

        // The choices save like any other edit: no safety pause.
        let info = try await service.repoInfo()
        XCTAssertEqual(Set(info.statusEntries.map(\.path)), ["One.md", "Two.md", "Three.md"])
        try await service.stageChanges(info.statusEntries, lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Chosen")
    }

    func testADeletedNoteTheOtherDeviceEditedIsKept() async throws {
        let long = (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let (root, service) = try await makeTwoDeviceVault(
            prefix: "SyncMD-KeepEdited",
            base: ["DeletedHere.md": Data(long.utf8), "DeletedThere.md": Data(long.utf8)],
            computer: { write in
                try write("DeletedHere.md", Data((long + "computer edit\n").utf8))
                try write("DeletedThere.md", nil)
            },
            phone: { write in
                try write("DeletedHere.md", nil)
                try write("DeletedThere.md", Data((long + "phone edit\n").utf8))
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try await combine(service)
        XCTAssertEqual(result.keptBoth, 2)
        XCTAssertEqual(try text(root, "DeletedHere.md"), long + "computer edit\n")
        XCTAssertEqual(try text(root, "DeletedThere.md"), long + "phone edit\n")
        let afterCombine = try await service.repoInfo()
        XCTAssertEqual(afterCombine.changeCount, 0)

        let records = try await service.keptBothRecords()
        let here = try XCTUnwrap(records.first { $0.path == "DeletedHere.md" })
        let there = try XCTUnwrap(records.first { $0.path == "DeletedThere.md" })
        XCTAssertEqual(here.kind, .editedOverDelete); XCTAssertTrue(here.deletedHere)
        XCTAssertEqual(there.kind, .editedOverDelete); XCTAssertFalse(there.deletedHere)

        // Choosing the edit changes nothing; choosing the deletion removes it.
        try await service.settleKeptBoth(id: there.id, choice: .phone)
        XCTAssertEqual(try text(root, "DeletedThere.md"), long + "phone edit\n")
        try await service.settleKeptBoth(id: here.id, choice: .phone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("DeletedHere.md").path))
        let info = try await service.repoInfo()
        XCTAssertEqual(info.statusEntries.map(\.path), ["DeletedHere.md"])
        try await service.stageChanges(info.statusEntries, lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Deleted after all")
    }

    func testAnAttachmentChangedOnBothDevicesKeepsBothRealFiles() async throws {
        let fm = FileManager.default
        let original = Data((0..<6000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let fromComputer = Data((0..<6100).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 1) })
        let fromPhone = Data((0..<6200).map { UInt8(truncatingIfNeeded: $0 &* 23 &+ 2) })
        func pointer(_ data: Data) -> GitLFSPointer { GitLFSPointer(oid: GitLFSPointer.sha256Hex(for: data), size: Int64(data.count)) }
        func cache(_ data: Data, in root: URL) throws {
            let url = lfsObjectURL(repoURL: root, pointer: pointer(data))
            guard !fm.fileExists(atPath: url.path) else { return }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let (root, service) = try await makeTwoDeviceVault(
            prefix: "SyncMD-KeepBothFiles",
            base: [
                ".gitattributes": Data("*.pdf filter=lfs diff=lfs merge=lfs -text\n".utf8),
                // Saved the way it travels: a small pointer standing in for the file.
                "Docs/Scan.pdf": Data(pointer(original).serializedString.utf8),
                "Board.canvas": Data("{\"nodes\":[]}\n".utf8),
            ],
            computer: { write in
                try write("Docs/Scan.pdf", Data(pointer(fromComputer).serializedString.utf8))
                try write("Board.canvas", Data("{\"nodes\":[\"computer\"]}\n".utf8))
            },
            phone: { write in
                try write("Docs/Scan.pdf", fromPhone)
                try write("Board.canvas", Data("{\"nodes\":[\"phone\"]}\n".utf8))
            },
            beforePhone: { service, root in
                // The phone has the real attachment, as it does after a sync.
                try cache(original, in: root)
                _ = try await service.confirmSync(pat: "", reusing: nil)
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Docs/Scan.pdf")), original)
            }
        )
        defer { try? fm.removeItem(at: root) }

        let result: MergeResult
        do { result = try await combine(service) } catch { XCTFail("combine: \(error)"); return }
        XCTAssertEqual(result.keptBoth, 2)
        // The other device's attachment arrives as its real file.
        try cache(fromComputer, in: root)
        let confirmed = try await service.confirmSync(pat: "", reusing: nil)
        XCTAssertEqual(confirmed.changeCount, 0, "\(confirmed.statusEntries.map(\.path))")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Docs/Scan.pdf")), fromPhone)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Docs/Scan (other device).pdf")), fromComputer)
        XCTAssertEqual(try text(root, "Board.canvas"), "{\"nodes\":[\"phone\"]}\n")
        XCTAssertEqual(try text(root, "Board (other device).canvas"), "{\"nodes\":[\"computer\"]}\n")
        // Neither attachment's bytes were copied into Git.
        let stored = looseObjectNames(repoURL: root)
        XCTAssertFalse(stored.contains(gitBlobName(for: fromPhone)))
        XCTAssertFalse(stored.contains(gitBlobName(for: fromComputer)))

        let records = try await service.keptBothRecords()
        let scan = try XCTUnwrap(records.first { $0.path == "Docs/Scan.pdf" })
        let board = try XCTUnwrap(records.first { $0.path == "Board.canvas" })
        XCTAssertEqual(scan.kind, .file); XCTAssertEqual(scan.otherPath, "Docs/Scan (other device).pdf")

        // Use the other device's attachment; keep only this iPhone's board.
        try await service.settleKeptBoth(id: scan.id, choice: .other)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Docs/Scan.pdf")), fromComputer)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Docs/Scan (other device).pdf").path))
        try await service.settleKeptBoth(id: board.id, choice: .phone)
        XCTAssertEqual(try text(root, "Board.canvas"), "{\"nodes\":[\"phone\"]}\n")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Board (other device).canvas").path))
        let info = try await service.repoInfo()
        XCTAssertEqual(Set(info.statusEntries.map(\.path)), ["Docs/Scan.pdf", "Docs/Scan (other device).pdf", "Board (other device).canvas"])
        try await service.stageChanges(info.statusEntries, lfsAutoTrack: true)
        _ = try await commitLocalFixtureChanges(using: service, message: "Chosen")
    }

    func testAFileRenamedTwoWaysStillAsks() async throws {
        let body = (0..<30).map { "a line that makes this note recognisable \($0)" }.joined(separator: "\n") + "\n"
        let (root, service) = try await makeTwoDeviceVault(
            prefix: "SyncMD-RenamedTwoWays",
            base: ["Plan.md": Data(body.utf8)],
            computer: { write in try write("Plan.md", nil); try write("Plan (computer name).md", Data(body.utf8)) },
            phone: { write in try write("Plan.md", nil); try write("Plan (phone name).md", Data(body.utf8)) }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            _ = try await combine(service)
            XCTFail("Two different names for one note need a person")
        } catch LocalGitError.mergeConflictsDetected {
        }
        let records = try await service.keptBothRecords()
        XCTAssertTrue(records.isEmpty)
    }
}

// MARK: - Syncing without being asked

@MainActor
private final class FakeRefreshTask: BackgroundRefreshTask {
    var expirationHandler: (() -> Void)?
    var completions: [Bool] = []
    func setTaskCompleted(success: Bool) { completions.append(success) }
}

extension SyncMDTests {
    @MainActor
    func testBackgroundRefreshRunsASyncAndReportsItOnce() async throws {
        let task = FakeRefreshTask()
        var ran = 0
        VaultBridgeBackgroundRefresh.run(task) { ran += 1; return true }
        for _ in 0..<200 where task.completions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(task.completions, [true])
        XCTAssertNil(task.expirationHandler)
    }

    @MainActor
    func testBackgroundRefreshStopsCleanlyWhenTimeIsUp() async throws {
        let task = FakeRefreshTask()
        var sawCancellation = false
        var finishedItsStep = false
        VaultBridgeBackgroundRefresh.run(task) {
            // A long sync: it notices the stop at its next checkpoint and
            // still gets to finish the step it is in.
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            sawCancellation = true
            await Task.yield()
            finishedItsStep = true
            return true
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(task.completions.isEmpty)
        let expire = try XCTUnwrap(task.expirationHandler)
        expire()
        for _ in 0..<200 where task.completions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(sawCancellation)
        XCTAssertTrue(finishedItsStep, "The work is awaited, not abandoned")
        XCTAssertEqual(task.completions, [false], "Reported once, as not finished")
    }

    @MainActor
    func testEditsSyncOnTheirOwnOnceTheySettleWhileTheAppIsOpen() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        var config = fixture.repoConfig
        config.autoSyncEnabled = true
        config.gitState.lastRemoteCheckDate = Date()
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [config]
        let id = config.id
        let coordinator = VaultBridgeSyncCoordinator(isOnline: { true })
        let start = Date()
        func at(_ seconds: TimeInterval) -> Bool { coordinator.shouldSyncWhileOpen(repoID: id, using: state, now: start.addingTimeInterval(seconds)) }
        func edits(_ paths: [String]) {
            state.statusEntriesByRepo[id] = paths.map { GitStatusEntry(path: $0, indexStatus: nil, workTreeStatus: .modified) }
        }

        // Nothing changed and the server was checked just now: nothing to do.
        state.statusEntriesByRepo[id] = []
        state.syncStateByRepo[id] = .upToDate
        XCTAssertFalse(at(0))

        // An edit appears: wait for it to sit still, then sync by itself.
        edits(["Note.md"])
        XCTAssertFalse(at(15), "First sight of the edit")
        XCTAssertFalse(at(20), "Not settled yet")
        // Still typing: another note joins, so the wait starts again.
        edits(["Note.md", "Other.md"])
        XCTAssertFalse(at(30))
        XCTAssertTrue(at(45), "Unchanged for 15 seconds")
        // Never twice in a row for the same moment.
        XCTAssertFalse(at(46))
        XCTAssertFalse(at(61))

        // Ten minutes without a server check brings one, with nothing edited.
        state.statusEntriesByRepo[id] = []
        XCTAssertFalse(at(300))
        state.repos[0].gitState.lastRemoteCheckDate = start.addingTimeInterval(-700)
        XCTAssertTrue(at(301))
        state.repos[0].gitState.lastRemoteCheckDate = start.addingTimeInterval(301)

        // Saved work that has not been uploaded goes up without a tap.
        state.syncStateByRepo[id] = .ahead
        XCTAssertTrue(at(400))
        state.syncStateByRepo[id] = .upToDate

        // Never while a check is waiting for a person, or with auto-sync off.
        edits(["Note.md"])
        _ = at(500)
        state.safetyReviewByRepo[id] = SyncSafetyReview(paths: ["Note.md"], fingerprint: "test")
        XCTAssertFalse(at(600))
        state.safetyReviewByRepo[id] = nil
        _ = at(700)
        state.repos[0].autoSyncEnabled = false
        XCTAssertFalse(at(800))
        state.repos[0].autoSyncEnabled = true

        // Offline: nothing is attempted; the connection returning does it.
        let offline = VaultBridgeSyncCoordinator(isOnline: { false })
        _ = offline.shouldSyncWhileOpen(repoID: id, using: state, now: start)
        XCTAssertFalse(offline.shouldSyncWhileOpen(repoID: id, using: state, now: start.addingTimeInterval(60)))
    }
}

// MARK: - Playful status

extension SyncMDTests {
    func testPlayfulWordsFollowTheStepAndNeverReplaceResults() {
        let working: [VaultBridgeSyncPhase] = [.inspecting, .committing, .fetching, .comparing, .reconciling, .pulling, .pushing, .verifying]
        // Every working step has words; a result or a problem never does.
        for phase in working {
            let pool = SyncWhimsy.pool(for: phase) ?? []
            XCTAssertGreaterThanOrEqual(pool.count, 4, "\(phase)")
            XCTAssertNotNil(phase.stage, "\(phase) is a working step")
        }
        for phase in [VaultBridgeSyncPhase.idle, .complete, .attention, .failed] {
            XCTAssertNil(SyncWhimsy.pool(for: phase))
            XCTAssertNil(SyncWhimsy.word(for: phase, seed: 7, elapsed: 0))
        }
        // Tidy words: each ends in an ellipsis and appears once.
        let all = [SyncWhimsy.checking, SyncWhimsy.saving, SyncWhimsy.server, SyncWhimsy.combining,
                   SyncWhimsy.uploading, SyncWhimsy.confirming, SyncWhimsy.general].flatMap { $0 }
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertTrue(all.allSatisfy { $0.hasSuffix("…") && $0.count <= 24 && $0.first?.isUppercase == true })
        XCTAssertTrue(SyncWhimsy.general.contains("Flibbertigibbeting…"))

        for seed in [0, 1, 42, -9, Int.max] {
            for phase in working {
                let own = SyncWhimsy.pool(for: phase) ?? []
                let first = SyncWhimsy.word(for: phase, seed: seed, elapsed: 0)
                // Repeatable, so the vault and the dashboard show the same word.
                XCTAssertEqual(first, SyncWhimsy.word(for: phase, seed: seed, elapsed: 0))
                XCTAssertEqual(first, SyncWhimsy.word(for: phase, seed: seed, elapsed: SyncWhimsy.rotation - 0.1))
                // A step opens with its own words...
                XCTAssertTrue(own.contains(first ?? ""), "\(phase) opened with \(first ?? "nothing")")
                // ...changes every few seconds, and reaches the general ones if it runs long.
                XCTAssertNotEqual(first, SyncWhimsy.word(for: phase, seed: seed, elapsed: SyncWhimsy.rotation))
                let long = (0..<(own.count + SyncWhimsy.general.count)).compactMap {
                    SyncWhimsy.word(for: phase, seed: seed, elapsed: Double($0) * SyncWhimsy.rotation)
                }
                XCTAssertEqual(Set(long), Set(own + SyncWhimsy.general))
            }
            // A new step brings a new word.
            XCTAssertNotEqual(SyncWhimsy.word(for: .inspecting, seed: seed, elapsed: 0), SyncWhimsy.word(for: .committing, seed: seed, elapsed: 0))
        }
        // Different runs do not all open the same way.
        let openers = Set((0..<40).compactMap { SyncWhimsy.word(for: .pushing, seed: $0, elapsed: 0) })
        XCTAssertGreaterThan(openers.count, 2)
    }

    @MainActor
    func testResultsAndProblemsStayPlainAfterAPlayfulRun() async throws {
        let fixture = try GitFixtureFactory.make(state: .clean)
        defer { fixture.cleanup() }
        let state = AppState(gitRepositoryFactory: { _ in fixture.repository }, loadPersistedState: false)
        state.repos = [fixture.repoConfig]
        let coordinator = VaultBridgeSyncCoordinator()
        await coordinator.sync(repoID: fixture.repoConfig.id, using: state)
        let done = coordinator.status(for: fixture.repoConfig.id)
        XCTAssertFalse(done.isRunning)
        XCTAssertNil(done.stageStarted)
        XCTAssertNil(SyncWhimsy.word(for: done.phase, seed: done.runSeed, elapsed: 0))
        XCTAssertFalse(done.message.hasSuffix("…"))
        let words = Set([SyncWhimsy.checking, SyncWhimsy.saving, SyncWhimsy.server, SyncWhimsy.combining,
                         SyncWhimsy.uploading, SyncWhimsy.confirming, SyncWhimsy.general].flatMap { $0 })
        XCTAssertFalse(words.contains(done.message))
    }
}
