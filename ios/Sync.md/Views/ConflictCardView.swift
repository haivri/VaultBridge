import SwiftUI

/// Words in `text` that are not in `before`, marked so the eye lands on what
/// changed instead of re-reading the passage.
enum ChangedWords {
    private static func tokens(_ text: String) -> [Substring] {
        var result: [Substring] = [], start = text.startIndex
        var kind: Int? = nil
        for index in text.indices {
            let character = text[index]
            let next = character.isLetter || character.isNumber ? 0 : character.isWhitespace ? 1 : 2
            if let kind, kind != next || next == 2 { result.append(text[start..<index]); start = index }
            kind = next
        }
        if start < text.endIndex { result.append(text[start...]) }
        return result
    }

    static func attributed(before: String?, text: String) -> AttributedString {
        guard let before else { return AttributedString(text) }
        let old = tokens(before), new = tokens(text)
        guard old.count * new.count <= 250_000 else { return AttributedString(text) }
        let kept = Set(new.difference(from: old).compactMap { change -> Int? in
            if case .insert(let offset, _, _) = change { return offset }
            return nil
        })
        var result = AttributedString()
        for (offset, token) in new.enumerated() {
            var piece = AttributedString(String(token))
            if kept.contains(offset), !token.allSatisfy(\.isWhitespace) {
                piece.backgroundColor = Color.accentColor.opacity(0.28)
                piece.inlinePresentationIntent = .stronglyEmphasized
            }
            result += piece
        }
        return result
    }
}

/// One conflict, one card, one tap. Safe combinations never reach this screen
/// (SYNC_RULES.md); what is left is a real choice between two wordings.
struct ConflictCardView: View {
    @Environment(AppState.self) private var state
    @Environment(VaultBridgeSyncCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    let repoID: UUID
    @State private var details: [ConflictFileDetail] = []
    @State private var draft: ConflictMergeDraft?
    @State private var loading = true
    @State private var busy = false
    @State private var finishing = false

    private var detail: ConflictFileDetail? { details.first }
    private var memoryKey: String? {
        detail.map { "\(repoID)|\($0.lookupPath)|\($0.ours?.oid ?? "")|\($0.theirs?.oid ?? "")" }
    }
    private var choices: [Int: ConflictMergeDraft.Choice] { memoryKey.flatMap { state.conflictChoiceMemory[$0] } ?? [:] }
    private var clashes: [ConflictMergeDraft.Block] { draft.map(AutomaticCombine.clashes(in:)) ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if loading {
                    ProgressView("Looking…").frame(maxWidth: .infinity).padding(.top, 60)
                } else if finishing || details.isEmpty {
                    finishingView
                } else if let detail {
                    header(detail)
                    if detail.isRenameRename {
                        Text("This file was renamed two different ways.").font(.title3)
                        NavigationLink("Choose a name") { ConflictReviewView(repoID: repoID) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    } else if draft != nil, !clashes.isEmpty {
                        textChoice(detail)
                    } else {
                        wholeFileChoice(detail)
                    }
                    NavigationLink("More options") { ConflictReviewView(repoID: repoID) }
                        .font(.subheadline).frame(maxWidth: .infinity).padding(.top, 4)
                        .accessibilityIdentifier("card.moreOptions")
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Your choice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } } }
        .disabled(busy || (state.isSyncing && !finishing))
        .task { await reload() }
        .onChange(of: state.conflictSessionByRepo[repoID]) { Task { await reload() } }
    }

    @ViewBuilder private var finishingView: some View {
        let status = coordinator.status(for: repoID)
        VStack(spacing: 16) {
            if status.isRunning || busy {
                ProgressView().controlSize(.large)
                Text("Saving and uploading…").font(.title3)
            } else if status.phase == .complete {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(Color.brutalSuccess)
                Text("All set").font(.title2.weight(.semibold))
            } else {
                Text(status.message).font(.body).multilineTextAlignment(.center)
                Button("Try again") { Task { await finish() } }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity).padding(.top, 60)
        .accessibilityIdentifier("card.finishing")
    }

    private func header(_ detail: ConflictFileDetail) -> some View {
        let settings = detail.lookupPath.hasPrefix(".obsidian/")
        let name = settings ? "Obsidian settings" : ((detail.lookupPath as NSString).lastPathComponent as NSString).deletingPathExtension
        return VStack(alignment: .leading, spacing: 6) {
            if details.count > 1 {
                Text("1 of \(details.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(name).font(.title2.weight(.bold)).accessibilityIdentifier("card.title")
            Text(detail.lookupPath).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Label("Nothing is lost. Both versions are saved.", systemImage: "checkmark.shield")
                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 2)
        }
    }

    // MARK: Text: the same lines changed on both devices

    @ViewBuilder private func textChoice(_ detail: ConflictFileDetail) -> some View {
        Text(clashes.count == 1
            ? "This iPhone and your other device both changed the same lines. Everything else is already combined."
            : "This iPhone and your other device both changed the same lines in \(clashes.count) places. Everything else is already combined.")
            .font(.body).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("card.what")
        ForEach(Array(clashes.enumerated()), id: \.element.id) { index, block in
            VStack(alignment: .leading, spacing: 12) {
                if clashes.count > 1 {
                    Text("Place \(index + 1) of \(clashes.count)").font(.headline)
                }
                let before = block.ancestor.map { $0.joined(separator: "\n") }
                if let before, !before.isEmpty { pane("Before", text: before, before: nil, dimmed: true) }
                pane("This iPhone", text: block.phone.joined(separator: "\n"), before: before, dimmed: false)
                pane("Other device", text: block.server.joined(separator: "\n"), before: before, dimmed: false)
                HStack(spacing: 10) {
                    choiceButton("Keep iPhone’s", .phone, block, "card.keepPhone.\(index)")
                    choiceButton("Keep other’s", .server, block, "card.keepOther.\(index)")
                    choiceButton("Keep both", .both, block, "card.keepBoth.\(index)")
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private func pane(_ title: String, text: String, before: String?, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Group {
                if text.isEmpty { Text("(removed)").italic().foregroundStyle(.secondary) }
                else { Text(ChangedWords.attributed(before: before, text: text)) }
            }
            .font(.callout)
            .foregroundStyle(dimmed ? .secondary : .primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(.tertiarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityElement(children: .combine)
    }

    private func choiceButton(_ title: String, _ choice: ConflictMergeDraft.Choice, _ block: ConflictMergeDraft.Block, _ identifier: String) -> some View {
        let selected = choices[block.id] == choice
        return Button {
            choose(choice, for: block)
        } label: {
            Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered)
        .tint(selected ? .accentColor : .primary)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func choose(_ choice: ConflictMergeDraft.Choice, for block: ConflictMergeDraft.Block) {
        guard let memoryKey, let draft, let detail else { return }
        var current = choices
        current[block.id] = choice
        state.conflictChoiceMemory[memoryKey] = current
        // The last choice saves the note; there is no extra confirm step.
        guard let result = AutomaticCombine.compose(draft, choices: current) else { return }
        busy = true
        Task {
            await state.resolveConflictWithContent(repoID: repoID, path: detail.lookupPath, content: Data(result.utf8), expected: detail)
            state.conflictChoiceMemory[memoryKey] = nil
            await reload(); busy = false
        }
    }

    // MARK: Whole file: deleted on one side, attachments, files that cannot be combined

    @ViewBuilder private func wholeFileChoice(_ detail: ConflictFileDetail) -> some View {
        let binary = detail.ours?.isBinary == true || detail.theirs?.isBinary == true
        Text(detail.ours == nil ? "You deleted this file on this iPhone. Your other device edited it."
            : detail.theirs == nil ? "Your other device deleted this file. You edited it on this iPhone."
            : binary ? "This attachment changed on both this iPhone and your other device."
            : "This file changed on both this iPhone and your other device, and the two versions cannot be combined line by line.")
            .font(.body).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("card.what")
        VStack(spacing: 10) {
            wholeButton(detail.ours == nil ? "Keep it deleted" : "Keep iPhone’s", "card.keepPhone.0") {
                await state.resolveConflictFile(repoID: repoID, path: detail.lookupPath, strategy: .ours, expected: detail)
            }
            wholeButton(detail.theirs == nil ? "Delete it here too" : "Keep other device’s", "card.keepOther.0") {
                await state.resolveConflictFile(repoID: repoID, path: detail.lookupPath, strategy: .theirs, expected: detail)
            }
            if let server = detail.theirs, detail.ours?.content != nil, server.content != nil, !detail.lookupPath.hasPrefix(".obsidian/") {
                wholeButton("Keep both", "card.keepBoth.0") {
                    let name = URL(fileURLWithPath: server.path)
                    let copy = (server.path as NSString).deletingPathExtension + " (Server copy \(UUID().uuidString.prefix(8)))"
                        + (name.pathExtension.isEmpty ? "" : "." + name.pathExtension)
                    _ = await state.resolveConflictKeepingBoth(repoID: repoID, detail: detail, serverCopyPath: copy)
                }
                Text("Keep both saves the other device’s version beside this one as a second file.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func wholeButton(_ title: String, _ identifier: String, action: @escaping () async -> Void) -> some View {
        Button {
            busy = true
            Task { await action(); await reload(); busy = false }
        } label: {
            Text(title).font(.body.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered).tint(.primary)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Loading and finishing

    private func reload() async {
        await state.loadConflictSession(repoID: repoID)
        let paths = state.conflictSessionByRepo[repoID]?.unmergedPaths ?? []
        var result: [ConflictFileDetail] = []
        for path in paths {
            if let detail = await state.loadConflictDetail(repoID: repoID, path: path) { result.append(detail) }
        }
        var next: ConflictMergeDraft?
        if let first = result.first, !first.isRenameRename,
           first.ours?.isBinary == false, first.theirs?.isBinary == false,
           let phone = first.ours?.content.flatMap({ String(data: $0, encoding: .utf8) }),
           let server = first.theirs?.content.flatMap({ String(data: $0, encoding: .utf8) }) {
            let ancestor = first.ancestor?.content.flatMap { String(data: $0, encoding: .utf8) }
            next = await Task.detached(priority: .userInitiated) {
                ConflictMergeDraft(phone: phone, server: server, ancestor: ancestor)
            }.value
        }
        let hadChoices = !details.isEmpty
        details = result; draft = next; loading = false
        if result.isEmpty, paths.isEmpty, hadChoices || state.conflictSessionByRepo[repoID]?.kind == .merge, !finishing {
            await finish()
        }
    }

    private func finish() async {
        finishing = true
        await coordinator.sync(repoID: repoID, using: state)
        if coordinator.status(for: repoID).phase == .complete {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            try? await Task.sleep(for: .milliseconds(700))
            dismiss()
        }
    }
}
