import Foundation

/// One time VaultBridge kept both devices' versions instead of asking
/// (SYNC_RULES.md, rule C). Stored inside the vault's `.git` folder, never
/// uploaded, and removed once the person has looked at it.
nonisolated struct KeptBothRecord: Codable, Sendable, Hashable, Identifiable {
    enum Kind: String, Codable, Sendable {
        /// The same lines were reworded on both devices.
        case lines
        /// Both devices created the note with different text.
        case created
        /// One device deleted the note; the other edited it. The edit stays.
        case editedOverDelete
        /// A file that cannot be combined changed on both devices. This
        /// iPhone's stays in place; the other device's is saved beside it.
        case file
    }

    var id = UUID()
    var path: String
    var kind: Kind
    /// How many passages keep both wordings (notes only).
    var passages = 0
    /// Where the other device's file was saved (`file` only).
    var otherPath: String?
    /// True when this iPhone is the device that deleted the note
    /// (`editedOverDelete` only).
    var deletedHere = false
    /// This iPhone's history just before the combine, and the other
    /// device's. Both stay protected by the recovery references.
    var phoneCommit: String
    var otherCommit: String
    /// What the combined note looked like, to tell whether it has been
    /// edited since.
    var combined: String?
    var date = Date()

    var name: String {
        let file = (path as NSString).lastPathComponent
        return file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file
    }

    /// One plain sentence for the review list.
    var summary: String {
        switch kind {
        case .lines:
            return passages == 1
                ? "The same passage was changed on both devices. Both wordings are in the note, the other device’s first."
                : "\(passages) passages were changed on both devices. Both wordings are in the note, the other device’s first."
        case .created:
            return "Both devices created this note with different text. The note now holds both."
        case .editedOverDelete:
            return deletedHere
                ? "You deleted this note on this iPhone, and the other device edited it. The edited note was kept."
                : "The other device deleted this note, and you edited it on this iPhone. Your edited note was kept."
        case .file:
            let other = otherPath.map { ($0 as NSString).lastPathComponent } ?? "a second file"
            return "This file changed on both devices. This iPhone’s version is in place; the other device’s is saved beside it as “\(other)”."
        }
    }
}

nonisolated enum KeptBothChoice: String, Sendable {
    /// Keep things as combined and stop mentioning it.
    case keepBoth
    /// Go back to this iPhone's version alone.
    case phone
    /// Use the other device's version alone.
    case other
}

nonisolated enum KeptBothNaming {
    /// "Photo.png" becomes "Photo (other device).png"; a later clash on the
    /// same file becomes "Photo (other device 2).png".
    static func otherDevicePath(for path: String, taken: (String) -> Bool) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        let stem = ext.isEmpty ? file : String(file.dropLast(ext.count + 1))
        var attempt = 1
        while true {
            let label = attempt == 1 ? " (other device)" : " (other device \(attempt))"
            let name = stem + label + (ext.isEmpty ? "" : "." + ext)
            let candidate = folder.isEmpty ? name : folder + "/" + name
            if !taken(candidate) { return candidate }
            attempt += 1
        }
    }

    static func headline(_ records: [KeptBothRecord]) -> String {
        let notes = Set(records.map(\.path)).count
        return notes == 1 ? "Kept both versions in 1 file" : "Kept both versions in \(notes) files"
    }
}
