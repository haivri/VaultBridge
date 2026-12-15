import SwiftUI

/// The rare stop before saving (SYNC_RULES.md, rule A): a note went back to
/// an older version, lost most of its text, or was deleted after it arrived.
/// Keeping what is on the phone is the ordinary answer, so it is never red.
struct SafetyReviewView: View {
    @Environment(AppState.self) private var state
    @Environment(VaultBridgeSyncCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    let repoID: UUID
    @State private var busy = false
    @State private var failure: String?
    @State private var confirmRestore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let review = state.safetyReviewByRepo[repoID] {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(review.paths.count == 1 ? "Check this file" : "Check \(review.paths.count) files")
                            .font(.title2.weight(.bold)).accessibilityIdentifier("safety.title")
                        Label("Nothing is lost. Saving is paused until you choose.", systemImage: "checkmark.shield")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(review.paths.count > 1 ? "The buttons below apply to all listed files. You can leave with Later without changing anything." : "Compare what’s on this iPhone with the last saved version.")
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                    ForEach(review.paths, id: \.self) { path in
                        let detail = review.details?.first(where: { $0.path == path })
                        VStack(alignment: .leading, spacing: 8) {
                            Text((path as NSString).lastPathComponent).font(.headline)
                            Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            Text(detail?.reason ?? "Many files were deleted at once").font(.subheadline)
                            if let size = detail?.savedByteCount {
                                Text("Last saved · \(size) bytes").font(.caption).foregroundStyle(.secondary)
                                Text("VaultBridge couldn’t verify a move. The saved copy is still in Git.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let removed = detail?.removed, !removed.isEmpty {
                                Text(detail?.missingOnPhone == true ? "LAST SAVED TEXT" : "GONE FROM THIS IPHONE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                                Text(removed.prefix(12).joined(separator: "\n") + (removed.count > 12 ? "\n… and \(removed.count - 12) more lines" : ""))
                                    .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                    .background(Color(.tertiarySystemGroupedBackground)).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .textSelection(.enabled)
                            }
                            if path.lowercased().hasSuffix(".md") {
                                NavigationLink("Pick lines to bring back") { RecoveryNoteVersionsView(repoID: repoID, path: path) }
                                    .font(.subheadline)
                            }
                        }
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground)).clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    VStack(spacing: 10) {
                        if review.details?.contains(where: { $0.missingOnPhone == true }) == true {
                            Text("Keeping the iPhone version also removes the missing paths from the server on sync. Bringing them back restores the saved files at their old locations.")
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        }
                        Button { apply(review, approve: true) } label: {
                            Text("Keep what’s on this iPhone").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("safety.keep")
                        Button { confirmRestore = true } label: {
                            Text("Bring back the other device’s version").font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.bordered).tint(.primary).accessibilityIdentifier("safety.restore")
                    }
                } else if !busy {
                    Label("Nothing needs checking", systemImage: "checkmark.circle").font(.title3)
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                if busy { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .disabled(busy)
        .navigationTitle("Before saving")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        .confirmationDialog("Bring back the other device’s version?", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("Bring it back") { if let review = state.safetyReviewByRepo[repoID] { apply(review, approve: false) } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This replaces what is on this iPhone for these files. A backup of the current text is kept first.")
        }
    }

    private func apply(_ review: SyncSafetyReview, approve: Bool) {
        busy = true
        Task {
            do {
                let repository = try state.serializedRepository(repoID: repoID)
                try await repository.reviewSafetyChanges(approve: approve, review: review)
                state.safetyReviewByRepo.removeValue(forKey: repoID)
                await coordinator.sync(repoID: repoID, using: state)
                dismiss()
            } catch { failure = error.localizedDescription }
            busy = false
        }
    }
}
