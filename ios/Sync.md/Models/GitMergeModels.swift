import Foundation

enum MergeResultKind: String, Codable, Sendable {
    case upToDate
    case fastForwarded
    case mergeCommitted
}

struct MergeResult: Codable, Sendable, Equatable {
    let kind: MergeResultKind
    let sourceBranch: String
    let newCommitSHA: String
    /// Files where both devices' versions were kept instead of asking.
    var keptBoth: Int? = nil
}

struct MergeFinalizeResult: Codable, Sendable, Equatable {
    let newCommitSHA: String
}
