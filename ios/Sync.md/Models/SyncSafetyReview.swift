import Foundation

nonisolated struct SyncSafetyReview: Codable, Equatable, Sendable {
    struct Detail: Codable, Equatable, Sendable {
        let path: String
        let reason: String
        let removed: [String]
        var missingOnPhone: Bool? = nil
        var savedByteCount: Int? = nil
    }
    let paths: [String]
    let fingerprint: String
    var details: [Detail]? = nil
}

nonisolated enum ProtectedNoteText {
    /// Accept extra lines, but require every original nonblank line in order,
    /// including duplicates. Only a proven attachment move can change an embed.
    static func preservesMovedNote(_ original: String, in current: String, attachments: [String: String]) -> Bool {
        let before = lines(original).filter { !$0.isEmpty }
        guard before.count >= 4, !attachments.isEmpty else { return false }
        var remaining = lines(current)[...]
        var updatedEmbed = false
        for line in before {
            let targets = attachments.compactMap { old, new -> String? in
                let basename = (old as NSString).lastPathComponent
                guard line == "![[\(old)]]" || line == "![[\(basename)]]" else { return nil }
                return new
            }
            var replacements = Set<String>()
            if targets.count == 1, let path = targets.first {
                replacements = ["![[\(path)]]", "![[\((path as NSString).lastPathComponent)]]"]
            }
            guard let match = remaining.firstIndex(where: { $0 == line || replacements.contains($0) }) else { return false }
            if remaining[match] != line { updatedEmbed = true }
            remaining = remaining[remaining.index(after: match)...]
        }
        return updatedEmbed
    }

    static func decode(_ data: Data) throws -> String {
        guard data.count <= 4 * 1024 * 1024, let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw LocalGitError.repositoryCorrupted("This protected note cannot be previewed safely. Review its whole-file version.")
        }
        return text
    }
    static func lines(_ text: String) -> [String] { text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") }
    static func missing(expected: String, current: String) -> [String] {
        var counts: [String: Int] = [:]
        for line in lines(current) { counts[line, default: 0] += 1 }
        // Match exact occurrences first, so duplicate tasks cannot consume
        // another task's protection. Completing an unchanged task is not text
        // loss; reopening a received completed task still requires review.
        let unmatched = lines(expected).filter { line in
            if counts[line, default: 0] > 0 { counts[line, default: 0] -= 1; return false }
            return !line.isEmpty
        }
        return unmatched.filter { line in
            guard let task = MarkdownTaskLine(line), task.marker == " " || task.isCompleted else { return true }
            for marker in ["x", "X"] {
                let completed = task.prefix + marker + task.suffix
                if counts[completed, default: 0] > 0 {
                    counts[completed, default: 0] -= 1
                    return false
                }
            }
            return true
        }
    }

    /// Ordinary editing is never a loss: Git keeps the received version, so
    /// rewording, ticking, unticking, moving, or deleting a few lines saves
    /// silently. Only two shapes stop for a person (SYNC_RULES.md, rule A):
    /// the note went back to what it was before the other device's work
    /// arrived, or most of it vanished with nothing put in its place.
    enum Loss: String, Sendable {
        case wentBack = "This note went back to an older version"
        case mostlyRemoved = "Most of this note was removed"
    }

    /// Non-empty lines as a reader compares them: trailing spaces are not
    /// text, and a task's tick is not wording.
    private static func content(_ text: String) -> [String] {
        lines(text).compactMap { line in
            var end = line.endIndex
            while end > line.startIndex, line[line.index(before: end)] == " " || line[line.index(before: end)] == "\t" {
                end = line.index(before: end)
            }
            let trimmed = String(line[..<end])
            if trimmed.isEmpty { return nil }
            return MarkdownTaskLine(trimmed)?.identity ?? trimmed
        }
    }

    /// Two lines share at least half of their words.
    private static func similar(_ a: String, _ b: String) -> Bool {
        func words(_ line: String) -> Set<String> {
            Set(line.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        let x = words(a), y = words(b), shared = x.intersection(y).count
        return shared > 0 && shared * 2 >= x.union(y).count
    }

    /// Lines of `wanted` absent from `text`, compared as a multiset.
    private static func absent(_ wanted: [String], from text: [String]) -> [String] {
        var counts: [String: Int] = [:]
        for line in text { counts[line, default: 0] += 1 }
        return wanted.filter { line in
            if counts[line, default: 0] > 0 { counts[line, default: 0] -= 1; return false }
            return true
        }
    }

    static func loss(expected: String, previous: String?, current: String) -> (kind: Loss, removed: [String])? {
        let received = content(expected), now = content(current)
        guard received != now else { return nil }
        if let previous, previous != expected {
            let before = content(previous)
            // What the other device contributed when this note arrived.
            let contributed = absent(received, from: before)
            // A stale editor buffer saved over the note has this exact shape:
            // everything the older version had is still here, and everything
            // the other device added is gone. Ticks and new typing on top of
            // the stale text do not hide it.
            // A contributed line that was reworded here is an edit, not a
            // dropped line.
            let fresh = absent(absent(now, from: before), from: received)
            let gone = absent(contributed, from: now).filter { line in !fresh.contains { similar(line, $0) } }
            if !contributed.isEmpty,
               gone.count == contributed.count,
               absent(before, from: now).isEmpty {
                return (.wentBack, contributed)
            }
        }
        let shrink = received.count - now.count
        if shrink >= 10, now.count * 2 <= received.count { return (.mostlyRemoved, absent(received, from: now)) }
        return nil
    }
}

struct NoteRecoveryPreview: Sendable {
    let path: String
    let commit: String
    let fingerprint: String
    let current: String
    let historical: String
    var draft: ConflictMergeDraft { ConflictMergeDraft(phone: current, server: historical) }
}
