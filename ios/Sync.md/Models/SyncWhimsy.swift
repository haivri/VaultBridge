import Foundation

/// The playful word shown while a sync is working. Decoration only: it says
/// which step is running in spirit, never in fact. The plain step lives in
/// Sync details, VoiceOver, the journal and the debug log; results and
/// problems are always plain. The words are English in every language.
nonisolated enum SyncWhimsy {
    /// How long one word stays up inside a long step.
    static let rotation: TimeInterval = 4

    static let checking = ["Rummaging…", "Taking stock…", "Peeking in…", "Leafing through…", "Poking around…", "Sniffing about…"]
    static let saving = ["Squirreling away…", "Tucking in…", "Stashing…", "Bookmarking…", "Jotting down…", "Pocketing…"]
    static let server = ["Phoning home…", "Eavesdropping…", "Comparing notes…", "Catching up…", "Checking the mailbox…", "Knocking…"]
    static let combining = ["Braiding…", "Matchmaking…", "Weaving…", "Shuffling the deck…", "Stitching…", "Zippering…"]
    static let uploading = ["Beaming up…", "Hoisting…", "Shipping…", "Catapulting…", "Sending postcards…", "Launching…"]
    static let confirming = ["Counting heads…", "Dotting i’s…", "Double-checking…", "Crossing t’s…", "Taking attendance…", "Squinting…"]
    static let general = [
        "Noodling…", "Percolating…", "Flibbertigibbeting…", "Pondering…", "Whirring…",
        "Simmering…", "Tinkering…", "Finagling…", "Marinating…", "Conjuring…",
    ]

    static func pool(for phase: VaultBridgeSyncPhase) -> [String]? {
        switch phase {
        case .inspecting: checking
        case .committing: saving
        case .fetching, .comparing: server
        case .reconciling, .pulling: combining
        case .pushing: uploading
        case .verifying: confirming
        case .idle, .complete, .attention, .failed: nil
        }
    }

    /// The word for a working step, or nil when nothing is running. The
    /// same seed, step and moment always give the same word, so every
    /// place that shows it agrees. A step opens with its own words and
    /// moves on to the general ones if it runs long.
    static func word(for phase: VaultBridgeSyncPhase, seed: Int, elapsed: TimeInterval) -> String? {
        guard let own = pool(for: phase) else { return nil }
        var generator = SplitMix(seed: UInt64(bitPattern: Int64(seed)) &+ UInt64(own.count &* 31 &+ (own.first?.count ?? 0)))
        let sequence = own.shuffled(using: &generator) + general.shuffled(using: &generator)
        let tick = max(0, Int(elapsed / rotation))
        return sequence[tick % sequence.count]
    }

    /// Small, fast and repeatable; the system generator is neither seedable
    /// nor the same from one launch to the next.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
