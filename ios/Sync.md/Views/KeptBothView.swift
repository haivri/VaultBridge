import SwiftUI

/// The files where VaultBridge kept both devices' versions instead of
/// asking. Nothing here blocks syncing; it is a list to look through when
/// convenient, with one-tap ways to keep only one version.
struct KeptBothView: View {
    let repoID: UUID

    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var problem: String?

    private var records: [KeptBothRecord] { state.keptBothByRepo[repoID] ?? [] }

    var body: some View {
        List {
            Section {
                Text("Both devices changed the same thing, so VaultBridge kept both versions and carried on. Every earlier version is also in Recover previous work.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "info.circle")
                        .font(.subheadline)
                        .accessibilityIdentifier("keptBoth.problem")
                }
            }
            ForEach(records) { record in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.name).font(.headline)
                        Text(record.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    if record.kind == .editedOverDelete {
                        Button("Keep the note") { choose(.keepBoth, for: record) }
                        Button("Delete it after all", role: .destructive) { choose(record.deletedHere ? .phone : .other, for: record) }
                    } else {
                        Button("Keep both") { choose(.keepBoth, for: record) }
                        Button("Use this iPhone’s only") { choose(.phone, for: record) }
                        Button("Use the other device’s only") { choose(.other, for: record) }
                    }
                }
                .disabled(working)
            }
        }
        .navigationTitle(KeptBothNaming.headline(records))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onChange(of: records.isEmpty) { _, empty in
            if empty && problem == nil { dismiss() }
        }
    }

    private func choose(_ choice: KeptBothChoice, for record: KeptBothRecord) {
        working = true
        Task {
            problem = await state.settleKeptBoth(repoID: repoID, id: record.id, choice: choice)
            working = false
        }
    }
}
