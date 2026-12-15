import SwiftUI

/// Shared by the vault and the review sheet, so progress is visible at the
/// point where syncing was started, rather than hidden behind a presentation.
struct VaultSyncProgressView: View {
    let status: VaultBridgeSyncStatus
    let identifier: String

    var body: some View {
        if let stage = status.phase.stage {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("Step \(stage.number) of 5")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                        .accessibilityIdentifier(identifier + ".stage")
                    ProgressView(value: Double(stage.number - 1), total: 5)
                        .progressViewStyle(.linear)
                        .frame(minWidth: 48)
                        .accessibilityLabel("Sync stages completed")
                        .accessibilityValue("\(stage.number - 1) of 5, \(stage.title) in progress")
                        .accessibilityIdentifier(identifier)
                }
                HStack(alignment: .top, spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(status.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(identifier + ".activity")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .transaction { $0.animation = nil }
        }
    }
}
