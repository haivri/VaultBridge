import Foundation

/// The combine rules VaultBridge applies without asking (SYNC_RULES.md, rules
/// B and C). Every function is pure. The rule B functions return nil on a
/// true clash; the keeping-both functions then keep both wordings. Nothing
/// here can discard an edit: both originals also stay in Git history and in
/// the recovery references the caller creates before combining.
nonisolated enum AutomaticCombine {
    /// Compare text the way a reader would: line endings and trailing spaces
    /// are not edits.
    static func comparable(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let previous = line.index(before: end)
            guard line[previous] == " " || line[previous] == "\t" || line[previous] == "\r" || line[previous] == "\r\n" else { break }
            end = previous
        }
        return String(line[..<end])
    }

    private static func same(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { comparable($0) == comparable($1) }
    }

    /// True when every line of `small` appears in `large`, in order.
    private static func contains(_ large: [String], _ small: [String]) -> Bool {
        var index = 0
        for line in large where index < small.count && comparable(line) == comparable(small[index]) { index += 1 }
        return index == small.count
    }

    /// One task changed on both devices: keep the wording edit and the tick.
    /// When both changed the state differently, completed wins; a finished
    /// task that reappears unfinished is the more surprising outcome.
    private static func task(before: String, phone: String, server: String) -> String? {
        guard let b = MarkdownTaskLine(before), let p = MarkdownTaskLine(phone), let s = MarkdownTaskLine(server) else { return nil }
        let marker: String
        if p.marker == s.marker || s.marker == b.marker { marker = p.marker }
        else if p.marker == b.marker { marker = s.marker }
        else if p.isCompleted { marker = p.marker }
        else if s.isCompleted { marker = s.marker }
        else { return nil }
        let text: MarkdownTaskLine
        if p.identity == s.identity || s.identity == b.identity { text = p }
        else if p.identity == b.identity { text = s }
        else { return nil }
        return text.prefix + marker + text.suffix
    }

    private static func line(before: String, phone: String, server: String) -> String? {
        if comparable(phone) == comparable(server) { return phone }
        if comparable(phone) == comparable(before) { return server }
        if comparable(server) == comparable(before) { return phone }
        return task(before: before, phone: phone, server: server)
    }

    /// Resolve one overlapping passage, or nil when the wording truly clashes.
    static func passage(before: [String], phone: [String], server: [String]) -> [String]? {
        if same(phone, server) { return phone }
        if same(phone, before) { return server }
        if same(server, before) { return phone }
        if before.isEmpty {
            // Both devices added lines at the same place. Keep everything;
            // the other device's lines go first so this device's newest
            // typing stays where the cursor left it.
            if contains(phone, server) { return phone }
            if contains(server, phone) { return server }
            return server + phone
        }
        if before.count == phone.count, before.count == server.count {
            var merged: [String] = []
            for index in before.indices {
                guard let value = line(before: before[index], phone: phone[index], server: server[index]) else { return nil }
                merged.append(value)
            }
            return merged
        }
        return nil
    }

    /// The passages that need a person. A draft without a common ancestor
    /// cannot say who changed what, so all of its differences are clashes.
    static func clashes(in draft: ConflictMergeDraft) -> [ConflictMergeDraft.Block] {
        draft.changes.filter { block in
            guard let before = block.ancestor else { return true }
            return passage(before: before, phone: block.phone, server: block.server) == nil
        }
    }

    /// The finished note once every clash has a choice; nil until then.
    static func compose(_ draft: ConflictMergeDraft, choices: [Int: ConflictMergeDraft.Choice]) -> String? {
        var lines: [String] = []
        for block in draft.blocks {
            if block.shared { lines += block.phone; continue }
            if let before = block.ancestor, let merged = passage(before: before, phone: block.phone, server: block.server) {
                lines += merged; continue
            }
            switch choices[block.id] {
            case .phone: lines += block.phone
            case .server: lines += block.server
            case .both: lines += block.phone + block.server
            case nil: return nil
            }
        }
        return lines.joined(separator: "\n")
    }

    /// A whole note. `base` is nil when both devices created the note.
    static func note(base: String?, phone: String, server: String) -> String? {
        let phoneLines = phone.components(separatedBy: "\n"), serverLines = server.components(separatedBy: "\n")
        if same(phoneLines, serverLines) { return phone }
        guard let base else {
            if contains(phoneLines, serverLines) { return phone }
            if contains(serverLines, phoneLines) { return server }
            return nil
        }
        let draft = ConflictMergeDraft(phone: phone, server: server, ancestor: base)
        var lines: [String] = []
        for block in draft.blocks {
            if block.shared { lines += block.phone; continue }
            guard let merged = passage(before: block.ancestor ?? [], phone: block.phone, server: block.server) else { return nil }
            lines += merged
        }
        return lines.joined(separator: "\n")
    }

    /// A note combined without a question, and how many passages had to keep
    /// both devices' wording to get there.
    struct Combined: Equatable, Sendable {
        let text: String
        let keptBoth: Int
    }

    /// One clashing passage with nobody to ask: keep both wordings, the
    /// other device's first. Where the passage has the same number of lines
    /// on every side, only the lines that really clash are doubled.
    static func passageKeepingBoth(before: [String], phone: [String], server: [String]) -> [String] {
        guard !before.isEmpty, before.count == phone.count, before.count == server.count else {
            return server + phone
        }
        var merged: [String] = []
        for index in before.indices {
            if let value = line(before: before[index], phone: phone[index], server: server[index]) {
                merged.append(value)
            } else {
                merged += [server[index], phone[index]]
            }
        }
        return merged
    }

    /// A whole note that never asks (SYNC_RULES.md, rule C). Everything rule
    /// B can settle is settled the same way; a true clash keeps both
    /// wordings, the other device's first. `base` is nil when both devices
    /// created the note.
    static func noteKeepingBoth(base: String?, phone: String, server: String) -> Combined {
        if let settled = note(base: base, phone: phone, server: server) { return Combined(text: settled, keptBoth: 0) }
        let draft = ConflictMergeDraft(phone: phone, server: server, ancestor: base)
        var lines: [String] = []
        var keptBoth = 0
        for block in draft.blocks {
            if block.shared { lines += block.phone; continue }
            let before = block.ancestor ?? []
            if base != nil, let merged = passage(before: before, phone: block.phone, server: block.server) {
                lines += merged
                continue
            }
            if block.phone.isEmpty || block.server.isEmpty {
                // Only one device has text here; nothing is doubled.
                lines += block.server + block.phone
                if base != nil { keptBoth += 1 }
                continue
            }
            lines += passageKeepingBoth(before: before, phone: block.phone, server: block.server)
            keptBoth += 1
        }
        return Combined(text: lines.joined(separator: "\n"), keptBoth: max(keptBoth, 1))
    }

    /// Obsidian settings: combine key by key. Two different values for the
    /// same key keep the newer save; settings never interrupt the user.
    static func settings(base: Data?, phone: Data, server: Data, serverIsNewer: Bool) -> Data? {
        guard let p = try? JSONSerialization.jsonObject(with: phone),
              let s = try? JSONSerialization.jsonObject(with: server) else { return nil }
        let b = base.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let merged = value(base: b, phone: p, server: s, serverIsNewer: serverIsNewer)
        guard JSONSerialization.isValidJSONObject(merged),
              var data = try? JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        if phone.last == 0x0A { data.append(0x0A) }
        return data
    }

    private static func equal(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a as NSObject, b as NSObject): return a.isEqual(b)
        default: return false
        }
    }

    private static func value(base: Any?, phone: Any, server: Any, serverIsNewer: Bool) -> Any {
        if equal(phone, server) { return phone }
        if equal(phone, base) { return server }
        if equal(server, base) { return phone }
        guard let p = phone as? [String: Any], let s = server as? [String: Any] else { return serverIsNewer ? server : phone }
        let b = base as? [String: Any] ?? [:]
        var result: [String: Any] = [:]
        for key in Set(p.keys).union(s.keys) {
            switch (p[key], s[key]) {
            case let (left?, right?): result[key] = value(base: b[key], phone: left, server: right, serverIsNewer: serverIsNewer)
            case let (left?, nil):
                // The server removed a key the phone left alone: honour the removal.
                if b[key] == nil || !equal(left, b[key]) { result[key] = left }
            case let (nil, right?):
                if b[key] == nil || !equal(right, b[key]) { result[key] = right }
            default: break
            }
        }
        return result
    }
}
