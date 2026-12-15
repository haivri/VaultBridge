import SwiftUI

/// The playful word for a running sync, as plain text that changes every
/// few seconds. VoiceOver hears the plain step instead.
struct SyncWhimsyText: View {
    let status: VaultBridgeSyncStatus

    var body: some View {
        let started = status.stageStarted ?? status.date ?? .now
        TimelineView(.periodic(from: started, by: SyncWhimsy.rotation)) { context in
            Text(verbatim: SyncWhimsy.word(
                for: status.phase, seed: status.runSeed, elapsed: context.date.timeIntervalSince(started)
            ) ?? status.message)
        }
        .accessibilityLabel(status.phase.stage?.title ?? status.message)
    }
}

/// Shared by the vault and the review sheet, so progress is visible at the
/// point where syncing was started, rather than hidden behind a presentation.
/// One line: a spinner and a word. The plain step is the accessibility label
/// and value, and is spelled out in Sync details.
struct VaultSyncProgressView: View {
    let status: VaultBridgeSyncStatus
    let identifier: String

    var body: some View {
        if let stage = status.phase.stage {
            HStack(alignment: .center, spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                SyncWhimsyText(status: status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stage.title)
            .accessibilityValue("Step \(stage.number) of 5")
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier(identifier)
        }
    }
}
