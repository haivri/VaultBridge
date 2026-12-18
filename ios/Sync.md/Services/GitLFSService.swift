import Foundation
import CryptoKit
import Clibgit2
import libgit2

/// `nonisolated` so it reads libgit2's per-thread error on the thread that
/// made the failing call, not the main thread's.
@discardableResult
nonisolated private func lfsGitCheck(_ code: Int32, context: String) throws -> Int32 {
    guard code >= 0 else {
        let message: String
        if let err = git_error_last(), let cMessage = err.pointee.message {
            message = String(cString: cMessage)
        } else {
            message = String(localized: "Unknown git error")
        }
        throw LocalGitError.lfsFailed("\(context): \(message)")
    }
    return code
}

// MARK: - Git LFS Pointer

struct GitLFSPointer: Equatable, Hashable, Sendable {
    static let versionLine = "version https://git-lfs.github.com/spec/v1"

    let oid: String
    let size: Int64

    init(oid: String, size: Int64) {
        self.oid = oid.lowercased()
        self.size = size
    }

    init?(data: Data) {
        guard data.count <= 2048,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.first == Self.versionLine else { return nil }

        var parsedOID: String?
        var parsedSize: Int64?

        for line in lines.dropFirst() {
            if line.hasPrefix("oid sha256:") {
                let value = String(line.dropFirst("oid sha256:".count)).lowercased()
                guard value.count == 64,
                      value.allSatisfy({ $0.isHexDigit }) else {
                    return nil
                }
                parsedOID = value
            } else if line.hasPrefix("size ") {
                parsedSize = Int64(line.dropFirst("size ".count))
            }
        }

        guard let parsedOID, let parsedSize, parsedSize >= 0 else { return nil }
        self.oid = parsedOID
        self.size = parsedSize
    }

    var serializedString: String {
        """
        \(Self.versionLine)
        oid sha256:\(oid)
        size \(size)

        """
    }

    static func sha256Hex(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256HexAndSize(forFileAt url: URL) throws -> (oid: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        var totalSize: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            totalSize += Int64(chunk.count)
        }

        let digest = hasher.finalize()
        return (digest.map { String(format: "%02x", $0) }.joined(), totalSize)
    }
}

// MARK: - Hydrated LFS Clean-Status Cache

private enum GitLFSCleanStatusCacheStore {
    struct FileRecord {
        let path: String
        let pointer: GitLFSPointer
        let fileURL: URL
    }

    private struct Entry: Codable {
        let pointerOID: String
        let pointerSize: Int64
        let fileSize: Int64
        let modificationTime: TimeInterval
    }

    private struct Cache: Codable {
        var entries: [String: Entry] = [:]
    }

    private static let lock = NSLock()
    private static var memory: [String: Cache] = [:]

    static func isKnownClean(repositoryURL: URL, path: String, pointer: GitLFSPointer, fileURL: URL) -> Bool {
        guard let metadata = metadata(for: fileURL), metadata.fileSize == pointer.size else { return false }
        let cacheURL = cacheURL(repositoryURL: repositoryURL)
        let key = normalizedPath(path)

        lock.lock()
        defer { lock.unlock() }

        let cache = loadLocked(cacheURL: cacheURL)
        guard let entry = cache.entries[key] else { return false }
        return entry.pointerOID == pointer.oid
            && entry.pointerSize == pointer.size
            && entry.fileSize == metadata.fileSize
            && abs(entry.modificationTime - metadata.modificationTime) < 0.000_001
    }

    static func isCachedObjectMirror(repositoryURL: URL, pointer: GitLFSPointer, fileURL: URL) -> Bool {
        guard let fileMetadata = metadata(for: fileURL), fileMetadata.fileSize == pointer.size else { return false }
        let objectURL = cachedObjectURL(repositoryURL: repositoryURL, oid: pointer.oid)
        guard let objectMetadata = metadata(for: objectURL), objectMetadata.fileSize == pointer.size else { return false }

        // Existing Sync.md clones hydrated LFS files by copying the cached object
        // into the worktree before the persistent clean-status cache existed.
        // Foundation preserves the object mtime during that copy, so matching
        // size+mtime lets us migrate those files into the cache without hashing
        // gigabytes of media on first launch after an update.
        return abs(objectMetadata.modificationTime - fileMetadata.modificationTime) < 1.0
    }

    static func markClean(repositoryURL: URL, records: [FileRecord]) {
        guard !records.isEmpty else { return }
        let cacheURL = cacheURL(repositoryURL: repositoryURL)

        lock.lock()
        defer { lock.unlock() }

        var cache = loadLocked(cacheURL: cacheURL)
        var didChange = false

        for record in records {
            let key = normalizedPath(record.path)
            guard let metadata = metadata(for: record.fileURL), metadata.fileSize == record.pointer.size else {
                if cache.entries.removeValue(forKey: key) != nil { didChange = true }
                continue
            }

            cache.entries[key] = Entry(
                pointerOID: record.pointer.oid,
                pointerSize: record.pointer.size,
                fileSize: metadata.fileSize,
                modificationTime: metadata.modificationTime
            )
            didChange = true
        }

        guard didChange else { return }
        memory[cacheURL.path] = cache
        saveLocked(cache, cacheURL: cacheURL)
    }

    private static func cacheURL(repositoryURL: URL) -> URL {
        repositoryURL
            .appendingPathComponent(".git/syncmd", isDirectory: true)
            .appendingPathComponent("lfs-clean-cache.json")
    }

    private static func cachedObjectURL(repositoryURL: URL, oid: String) -> URL {
        repositoryURL
            .appendingPathComponent(".git/lfs/objects", isDirectory: true)
            .appendingPathComponent(String(oid.prefix(2)), isDirectory: true)
            .appendingPathComponent(String(oid.dropFirst(2).prefix(2)), isDirectory: true)
            .appendingPathComponent(oid)
    }

    private static func normalizedPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/").precomposedStringWithCanonicalMapping
    }

    private static func metadata(for fileURL: URL) -> (fileSize: Int64, modificationTime: TimeInterval)? {
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let fileSize = values.fileSize else { return nil }
        return (Int64(fileSize), values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    private static func loadLocked(cacheURL: URL) -> Cache {
        if let cached = memory[cacheURL.path] { return cached }
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else {
            let empty = Cache()
            memory[cacheURL.path] = empty
            return empty
        }
        memory[cacheURL.path] = cache
        return cache
    }

    private static func saveLocked(_ cache: Cache, cacheURL: URL) {
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            // Best-effort performance cache only; correctness falls back to hashing.
        }
    }
}

// MARK: - Attachment Inventory

/// Remembers, by content id, which saved files are Git LFS pointers. Finding
/// the vault's attachments then means reading the index, not unpacking every
/// saved note. A content id never changes meaning, so an answer cannot go
/// stale; the list is trimmed to the ids the index still holds.
private enum GitLFSPointerInventory {
    private struct Record: Codable {
        let oid: String
        let size: Int64
    }

    private struct Stored: Codable {
        var version = 1
        /// Base64 content id of a pointer blob, and the attachment it names.
        var pointers: [String: Record] = [:]
        /// Raw content ids, end to end, of blobs known not to be pointers.
        var plain = Data()
    }

    private struct State {
        var pointers: [Data: GitLFSPointer] = [:]
        var plain: Set<Data> = []
    }

    private enum Kind {
        case pointer(GitLFSPointer)
        case plain
    }

    private static let lock = NSLock()
    private static var memory: [String: State] = [:]

    /// Every index entry whose saved content is a pointer.
    static func entries(repo: OpaquePointer, index: OpaquePointer) -> [(path: String, pointer: GitLFSPointer)] {
        let cacheURL = git_repository_path(repo).map {
            URL(fileURLWithPath: String(cString: $0), isDirectory: true)
                .appendingPathComponent("syncmd", isDirectory: true)
                .appendingPathComponent("lfs-inventory.json")
        }

        lock.lock()
        defer { lock.unlock() }

        let known = cacheURL.map(loadLocked) ?? State()
        var current = State()
        var learned = false
        var result: [(path: String, pointer: GitLFSPointer)] = []
        var odb: OpaquePointer?
        defer { if let odb { git_odb_free(odb) } }

        let count = git_index_entrycount(index)
        current.plain.reserveCapacity(count)
        for offset in 0..<count {
            guard let entry = git_index_get_byindex(index, offset),
                  let pathPointer = entry.pointee.path else { continue }
            var oid = entry.pointee.id
            let key = withUnsafeBytes(of: oid.id) { Data($0) }

            if let pointer = known.pointers[key] ?? current.pointers[key] {
                current.pointers[key] = pointer
                result.append((String(cString: pathPointer), pointer))
                continue
            }
            if known.plain.contains(key) || current.plain.contains(key) {
                current.plain.insert(key)
                continue
            }

            if odb == nil, git_repository_odb(&odb, repo) != 0 { odb = nil }
            guard let kind = classify(&oid, repo: repo, odb: odb) else { continue }
            learned = true
            switch kind {
            case .pointer(let pointer):
                current.pointers[key] = pointer
                result.append((String(cString: pathPointer), pointer))
            case .plain:
                current.plain.insert(key)
            }
        }

        if let cacheURL,
           learned || current.plain.count != known.plain.count || current.pointers.count != known.pointers.count {
            memory[cacheURL.path] = current
            saveLocked(current, cacheURL: cacheURL)
        }
        return result
    }

    /// Nil when the object cannot be read: nothing is remembered about it.
    private static func classify(_ oid: inout git_oid, repo: OpaquePointer, odb: OpaquePointer?) -> Kind? {
        // The header answers "too big to be a pointer" without unpacking a
        // long note or a photo that was saved without Git LFS.
        if let odb {
            var size = 0
            var type = GIT_OBJECT_BLOB
            if git_odb_read_header(&size, &type, odb, &oid) == 0,
               type != GIT_OBJECT_BLOB || size == 0 || size > 2048 {
                return .plain
            }
        }
        var blob: OpaquePointer?
        defer { if let blob { git_blob_free(blob) } }
        guard git_blob_lookup(&blob, repo, &oid) == 0, let blob else { return nil }
        let size = Int(git_blob_rawsize(blob))
        guard size > 0, size <= 2048,
              let raw = git_blob_rawcontent(blob),
              let pointer = GitLFSPointer(data: Data(bytes: raw, count: size)) else { return .plain }
        return .pointer(pointer)
    }

    private static func loadLocked(cacheURL: URL) -> State {
        if let cached = memory[cacheURL.path] { return cached }
        var state = State()
        if let data = try? Data(contentsOf: cacheURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data),
           stored.version == 1 {
            for (key, record) in stored.pointers {
                guard let id = Data(base64Encoded: key) else { continue }
                state.pointers[id] = GitLFSPointer(oid: record.oid, size: record.size)
            }
            let width = MemoryLayout.size(ofValue: git_oid().id)
            if stored.plain.count % width == 0 {
                state.plain.reserveCapacity(stored.plain.count / width)
                var start = stored.plain.startIndex
                while start < stored.plain.endIndex {
                    let end = start + width
                    state.plain.insert(Data(stored.plain[start..<end]))
                    start = end
                }
            }
        }
        memory[cacheURL.path] = state
        return state
    }

    private static func saveLocked(_ state: State, cacheURL: URL) {
        var stored = Stored()
        for (key, pointer) in state.pointers {
            stored.pointers[key.base64EncodedString()] = Record(oid: pointer.oid, size: pointer.size)
        }
        stored.plain.reserveCapacity(state.plain.count * MemoryLayout.size(ofValue: git_oid().id))
        for key in state.plain { stored.plain.append(key) }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: cacheURL, options: .atomic)
        } catch {
            // Best-effort performance cache only; the next pass classifies again.
        }
    }
}

// MARK: - Server-confirmed Attachments

/// Attachments this server has said it holds. An upload only asks about the
/// ones not listed, so a sync that adds no attachment makes no Git LFS call.
/// Everything is asked again weekly, after an app update, and on request,
/// so an attachment the server later lost does not stay hidden.
enum GitLFSServerConfirmedStore {
    static let fullCheckInterval: TimeInterval = 7 * 24 * 60 * 60

    private struct Stored: Codable {
        /// Digest of the endpoint the answers came from; never the address.
        var server = ""
        var appBuild = ""
        var lastFullCheck: Date?
        var objects: [String] = []
    }

    private struct State {
        var server = ""
        var appBuild = ""
        var lastFullCheck: Date?
        var objects: Set<String> = []
    }

    private static let lock = NSLock()
    private static var memory: [String: State] = [:]

    static var currentAppBuild: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(version) (\(build))"
    }

    /// The pointers the server still has to be asked about, and whether this
    /// is a full check of everything.
    static func pending(
        _ pointers: [GitLFSPointer],
        repositoryURL: URL,
        server: String,
        now: Date,
        appBuild: String = currentAppBuild
    ) -> (pointers: [GitLFSPointer], isFullCheck: Bool) {
        lock.lock()
        defer { lock.unlock() }
        let state = loadLocked(cacheURL: cacheURL(repositoryURL: repositoryURL))
        let isFresh = state.server == server
            && state.appBuild == appBuild
            && state.lastFullCheck.map { now.timeIntervalSince($0) >= 0 && now.timeIntervalSince($0) < fullCheckInterval } == true
        guard isFresh else { return (pointers, true) }
        return (pointers.filter { !state.objects.contains($0.oid) }, false)
    }

    /// Records that the server holds these. `fullCheckAt` is set only when
    /// every attachment in the vault was part of the same question.
    static func confirm(
        _ pointers: [GitLFSPointer],
        repositoryURL: URL,
        server: String,
        fullCheckAt: Date? = nil,
        appBuild: String = currentAppBuild
    ) {
        guard !pointers.isEmpty || fullCheckAt != nil else { return }
        let url = cacheURL(repositoryURL: repositoryURL)
        lock.lock()
        defer { lock.unlock() }
        var state = loadLocked(cacheURL: url)
        if state.server != server {
            // Another server's answers say nothing about this one.
            state = State(server: server)
        }
        let before = state.objects.count
        if let fullCheckAt {
            // A full check replaces the list, so it cannot grow without bound.
            state.objects = Set(pointers.map(\.oid))
            state.lastFullCheck = fullCheckAt
            state.appBuild = appBuild
        } else {
            state.objects.formUnion(pointers.map(\.oid))
            guard state.objects.count != before else { return }
        }
        memory[url.path] = state
        saveLocked(state, cacheURL: url)
    }

    /// Forgets every answer, so the next upload asks about everything.
    static func reset(repositoryURL: URL) {
        let url = cacheURL(repositoryURL: repositoryURL)
        lock.lock()
        defer { lock.unlock() }
        memory[url.path] = State()
        try? FileManager.default.removeItem(at: url)
    }

    private static func cacheURL(repositoryURL: URL) -> URL {
        repositoryURL
            .appendingPathComponent(".git/syncmd", isDirectory: true)
            .appendingPathComponent("lfs-server-confirmed.json")
    }

    private static func loadLocked(cacheURL: URL) -> State {
        if let cached = memory[cacheURL.path] { return cached }
        var state = State()
        if let data = try? Data(contentsOf: cacheURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            state = State(
                server: stored.server,
                appBuild: stored.appBuild,
                lastFullCheck: stored.lastFullCheck,
                objects: Set(stored.objects)
            )
        }
        memory[cacheURL.path] = state
        return state
    }

    private static func saveLocked(_ state: State, cacheURL: URL) {
        let stored = Stored(
            server: state.server,
            appBuild: state.appBuild,
            lastFullCheck: state.lastFullCheck,
            objects: state.objects.sorted()
        )
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: cacheURL, options: .atomic)
        } catch {
            // Best-effort: without the list the next upload simply asks again.
        }
    }
}

struct GitLFSUploadCheck: Sendable, Equatable {
    /// Attachments the vault refers to.
    let referenced: Int
    /// How many of them the server was asked about.
    let asked: Int
    let uploaded: Int
    let wasFullCheck: Bool
}

// MARK: - .gitattributes LFS Matching

struct GitLFSAttributes: Sendable {
    private struct Rule: Sendable {
        let pattern: String
        let isLFS: Bool?
        let isLockable: Bool?
    }

    private let rules: [Rule]

    init(text: String) {
        self.rules = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .compactMap { rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }

                let tokens = Self.tokens(in: trimmed)
                guard let pattern = tokens.first else { return nil }
                let attributes = tokens.dropFirst()
                let isLFS: Bool? = attributes.contains("filter=lfs") ? true : (attributes.contains("-filter") ? false : nil)
                let isLockable: Bool? = attributes.contains("lockable") ? true : (attributes.contains("-lockable") ? false : nil)
                return Rule(pattern: pattern, isLFS: isLFS, isLockable: isLockable)
            }
    }

    static func load(from repositoryURL: URL) -> GitLFSAttributes {
        let attributesURL = repositoryURL.appendingPathComponent(".gitattributes")
        let text = (try? String(contentsOf: attributesURL, encoding: .utf8)) ?? ""
        return GitLFSAttributes(text: text)
    }

    func isLFSTracked(path: String) -> Bool {
        lfsTrackingDecision(path: path) ?? false
    }

    func lfsTrackingDecision(path: String) -> Bool? {
        attributeValue(path: path, keyPath: \.isLFS)
    }

    func isLockable(path: String) -> Bool {
        attributeValue(path: path, keyPath: \.isLockable) ?? false
    }

    func hasExplicitLFSTrackingPattern(_ pattern: String) -> Bool {
        rules.contains { $0.pattern == pattern && $0.isLFS == true }
    }

    private func attributeValue(path: String, keyPath: KeyPath<Rule, Bool?>) -> Bool? {
        let normalizedPath = path.replacingOccurrences(of: "\\", with: "/")
        var result: Bool?

        for rule in rules {
            guard Self.matches(pattern: rule.pattern, path: normalizedPath),
                  let value = rule[keyPath: keyPath] else { continue }
            result = value
        }

        return result
    }

    private static func tokens(in line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var isQuoted = false
        var isEscaped = false

        for character in line {
            if isEscaped {
                current.append("\\")
                current.append(character)
                isEscaped = false
                continue
            }

            if character == "\\" {
                isEscaped = true
                continue
            }

            if character == "\"" {
                isQuoted.toggle()
                continue
            }

            if !isQuoted, character == " " || character == "\t" {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
                continue
            }

            current.append(character)
        }

        if isEscaped {
            current.append("\\")
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func matches(pattern rawPattern: String, path: String) -> Bool {
        var pattern = rawPattern
        if pattern.hasPrefix("/") {
            pattern.removeFirst()
        }

        if !pattern.contains("/") {
            return wildcardMatch(pattern: pattern, text: URL(fileURLWithPath: path).lastPathComponent)
        }

        return wildcardMatch(pattern: pattern, text: path)
    }

    private static func wildcardMatch(pattern: String, text: String) -> Bool {
        let patternChars = Array(pattern)
        let textChars = Array(text)
        var memo: [String: Bool] = [:]

        func match(_ p: Int, _ t: Int) -> Bool {
            let key = "\(p):\(t)"
            if let cached = memo[key] { return cached }

            let result: Bool
            if p == patternChars.count {
                result = t == textChars.count
            } else if patternChars[p] == "\\" {
                if p + 1 < patternChars.count {
                    result = t < textChars.count && patternChars[p + 1] == textChars[t] && match(p + 2, t + 1)
                } else {
                    result = t < textChars.count && textChars[t] == "\\" && match(p + 1, t + 1)
                }
            } else if patternChars[p] == "*" {
                if p + 1 < patternChars.count, patternChars[p + 1] == "*" {
                    var next = p + 2
                    if next < patternChars.count, patternChars[next] == "/" {
                        next += 1
                    }
                    result = match(next, t) || (t < textChars.count && match(p, t + 1))
                } else {
                    result = match(p + 1, t) || (t < textChars.count && textChars[t] != "/" && match(p, t + 1))
                }
            } else if patternChars[p] == "?" {
                result = t < textChars.count && textChars[t] != "/" && match(p + 1, t + 1)
            } else {
                result = t < textChars.count && patternChars[p] == textChars[t] && match(p + 1, t + 1)
            }

            memo[key] = result
            return result
        }

        return match(0, 0)
    }
}

// MARK: - Git LFS Auto Tracking Policy

struct GitLFSAutoTrackingCandidate: Equatable, Sendable, Identifiable {
    enum Reason: Equatable, Sendable {
        case knownBinaryExtension(String)
        case largeBinary
    }

    var id: String { path }
    let path: String
    let sizeBytes: Int64
    let patterns: [String]
    let reason: Reason
}

struct GitLFSAutoTrackingPolicy: Sendable {
    struct Rule: Sendable {
        let patterns: [String]
    }

    static let lfsAttributes = "filter=lfs diff=lfs merge=lfs -text"

    static let defaultBinaryExtensions: Set<String> = [
        "pdf",
        "mp4", "mov", "m4v", "webm",
        "mp3", "wav", "m4a", "aac", "flac",
        "zip", "tar", "gz", "tgz", "7z", "rar", "dmg",
        "psd", "ai", "sketch", "fig",
        "heic", "heif", "raw", "dng"
    ]

    static let `default` = GitLFSAutoTrackingPolicy()
    static let disabled = GitLFSAutoTrackingPolicy(binaryExtensions: [], largeFileThresholdBytes: .max)

    let binaryExtensions: Set<String>
    let largeFileThresholdBytes: Int64

    init(
        binaryExtensions: Set<String> = GitLFSAutoTrackingPolicy.defaultBinaryExtensions,
        largeFileThresholdBytes: Int64 = 10 * 1024 * 1024
    ) {
        self.binaryExtensions = Set(binaryExtensions.map { $0.lowercased() })
        self.largeFileThresholdBytes = largeFileThresholdBytes
    }

    func rule(forPath path: String, fileURL: URL) throws -> Rule? {
        let normalizedPath = path.replacingOccurrences(of: "\\", with: "/")
        let ext = URL(fileURLWithPath: normalizedPath).pathExtension
        if !ext.isEmpty, binaryExtensions.contains(ext.lowercased()) {
            return Rule(patterns: extensionPatterns(for: ext))
        }

        let size = try fileSize(at: fileURL)
        guard size > largeFileThresholdBytes,
              try isBinaryFile(at: fileURL) else {
            return nil
        }

        return Rule(patterns: [Self.exactPathPattern(for: normalizedPath)])
    }

    /// Patterns for a file that is being converted to LFS during history
    /// repair. Unlike `rule(forPath:fileURL:)` this never touches the
    /// filesystem: the blob already met the size criterion inside a commit,
    /// and the file may no longer exist in the working tree.
    func repairPatterns(forPath path: String) -> [String] {
        let normalizedPath = path.replacingOccurrences(of: "\\", with: "/")
        // A repair is deliberately narrower than future auto-tracking. Adding
        // `*.mp4`, for example, would retroactively classify unrelated media
        // already inherited from the remote as LFS without rewriting those
        // reachable commits. Track only the paths actually repaired; later
        // additions still use the ordinary extension policy in `rule`.
        return [Self.exactPathPattern(for: normalizedPath)]
    }

    private func extensionPatterns(for pathExtension: String) -> [String] {
        let lower = pathExtension.lowercased()
        let upper = lower.uppercased()
        var variants: [String] = []
        for candidate in [lower, upper, pathExtension] where !candidate.isEmpty && !variants.contains(candidate) {
            variants.append(candidate)
        }
        return variants.map { "*.\($0)" }
    }

    private func fileSize(at fileURL: URL) throws -> Int64 {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values.fileSize ?? 0)
    }

    private func isBinaryFile(at fileURL: URL, sampleSize: Int = 8192) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let sample = try handle.read(upToCount: sampleSize) ?? Data()
        guard !sample.isEmpty else { return false }
        if sample.contains(0) { return true }
        return String(data: sample, encoding: .utf8) == nil
    }

    private static func exactPathPattern(for path: String) -> String {
        "/" + path.map { character in
            switch character {
            case " ", "\t", "\\", "\"", "*", "?", "[", "]", "#":
                return "\\\(character)"
            default:
                return String(character)
            }
        }.joined()
    }
}

// MARK: - HTTP Transport

protocol GitLFSHTTPTransport: AnyObject, Sendable {
    func response(for request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse)
    func response(for request: URLRequest, uploadingFile fileURL: URL) async throws -> (Data, HTTPURLResponse)
    func downloadResponse(for request: URLRequest) async throws -> (URL, HTTPURLResponse)
}

extension GitLFSHTTPTransport {
    /// Test and custom transports can keep implementing the data-based API.
    /// URLSession overrides this with a file-backed upload so production never
    /// loads a multi-gigabyte LFS object into memory.
    func response(for request: URLRequest, uploadingFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await response(for: request, body: Data(contentsOf: fileURL))
    }

    /// Compatibility path for tests and custom transports. Production
    /// URLSession overrides this and streams directly to a temporary file.
    func downloadResponse(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let (data, response) = try await response(for: request, body: nil)
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultBridge-LFS-\(UUID().uuidString)")
        try data.write(to: temporaryURL, options: .atomic)
        return (temporaryURL, response)
    }
}

extension URLSession: GitLFSHTTPTransport {
    func response(for request: URLRequest, body: Data?) async throws -> (Data, HTTPURLResponse) {
        let tuple: (Data, URLResponse)
        if let body {
            tuple = try await upload(for: request, from: body)
        } else {
            tuple = try await data(for: request)
        }

        guard let response = tuple.1 as? HTTPURLResponse else {
            throw LocalGitError.lfsFailed(String(localized: "Git LFS server returned a non-HTTP response."))
        }
        return (tuple.0, response)
    }

    func response(for request: URLRequest, uploadingFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        let tuple = try await upload(for: request, fromFile: fileURL)
        guard let response = tuple.1 as? HTTPURLResponse else {
            throw LocalGitError.lfsFailed(String(localized: "Git LFS server returned a non-HTTP response."))
        }
        return (tuple.0, response)
    }

    func downloadResponse(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let tuple = try await download(for: request)
        guard let response = tuple.1 as? HTTPURLResponse else {
            throw LocalGitError.lfsFailed(String(localized: "Git LFS server returned a non-HTTP response."))
        }
        return (tuple.0, response)
    }
}

// MARK: - Git LFS Auth

enum GitLFSOperation: String, Sendable {
    case download
    case upload
}

struct GitLFSAccess: Equatable, Sendable {
    let href: URL
    let headers: [String: String]
    let expiresAt: Date?

    init(href: URL, headers: [String: String] = [:], expiresAt: Date? = nil) {
        self.href = href
        self.headers = headers
        self.expiresAt = expiresAt
    }

    func isExpired(now: Date, leeway: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leeway) >= expiresAt
    }
}

// MARK: - Git LFS Locking

struct GitLFSLockOwner: Codable, Equatable, Sendable {
    let name: String?
    let email: String?

    init(name: String? = nil, email: String? = nil) {
        self.name = name
        self.email = email
    }
}

struct GitLFSLock: Codable, Equatable, Sendable {
    let id: String
    let path: String
    let lockedAt: Date?
    let owner: GitLFSLockOwner?

    init(id: String, path: String, lockedAt: Date? = nil, owner: GitLFSLockOwner? = nil) {
        self.id = id
        self.path = path
        self.lockedAt = lockedAt
        self.owner = owner
    }

    enum CodingKeys: String, CodingKey {
        case id
        case path
        case lockedAt = "locked_at"
        case owner
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.path = try container.decode(String.self, forKey: .path)
        self.owner = try container.decodeIfPresent(GitLFSLockOwner.self, forKey: .owner)
        if let lockedAtString = try container.decodeIfPresent(String.self, forKey: .lockedAt) {
            self.lockedAt = Self.parseDate(lockedAtString)
        } else {
            self.lockedAt = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encodeIfPresent(owner, forKey: .owner)
        if let lockedAt {
            try container.encode(Self.dateFormatter.string(from: lockedAt), forKey: .lockedAt)
        }
    }

    private static func parseDate(_ string: String) -> Date? {
        if let date = dateFormatter.date(from: string) { return date }
        return fractionalDateFormatter.date(from: string)
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

struct GitLFSListLocksResult: Equatable, Sendable {
    let locks: [GitLFSLock]
    let nextCursor: String?
    let lockingSupported: Bool

    static let unsupported = GitLFSListLocksResult(locks: [], nextCursor: nil, lockingSupported: false)
}

struct GitLFSLockVerificationResult: Equatable, Sendable {
    let ours: [GitLFSLock]
    let theirs: [GitLFSLock]
    let nextCursor: String?
    let lockingSupported: Bool

    static let unsupported = GitLFSLockVerificationResult(ours: [], theirs: [], nextCursor: nil, lockingSupported: false)
}

struct GitLFSSSHAuthRequest: Equatable, Sendable {
    let username: String
    let host: String
    let port: Int
    let repositoryPath: String
    let operation: GitLFSOperation

    init(remote: GitRemoteURL, credentials: GitRemoteCredentials, operation: GitLFSOperation) throws {
        guard remote.isSSH, let host = remote.host else {
            throw LocalGitError.lfsFailed(String(localized: "Git LFS SSH authentication requires an SSH remote URL."))
        }

        let configuredUsername = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = configuredUsername.isEmpty ? (remote.username ?? "git") : configuredUsername
        self.host = host
        self.port = remote.sshPort ?? 22
        self.repositoryPath = remote.pathComponents.joined(separator: "/")
        self.operation = operation

        guard !repositoryPath.isEmpty else {
            throw LocalGitError.lfsFailed(String(localized: "Git LFS SSH authentication could not determine the repository path."))
        }
    }

    var command: String {
        "git-lfs-authenticate \(Self.shellQuote(repositoryPath)) \(operation.rawValue)"
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

protocol GitLFSSSHAuthenticator: AnyObject, Sendable {
    func authenticate(request: GitLFSSSHAuthRequest, credentials: GitRemoteCredentials) async throws -> GitLFSAccess
}

private struct GitLFSAuthenticationHTTPError: Error {
    let statusCode: Int
    let context: String
    let responseMessage: String?

    init(statusCode: Int, context: String, responseMessage: String? = nil) {
        self.statusCode = statusCode
        self.context = context
        self.responseMessage = responseMessage
    }

    var isAuthFailure: Bool { statusCode == 401 || statusCode == 403 }

    var message: String {
        let base = "\(context) failed with HTTP \(statusCode)."
        guard let responseMessage,
              !responseMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return base
        }
        return "\(base) \(responseMessage)"
    }
}

// MARK: - Git LFS Service

struct GitLFSHydrateResult: Equatable, Sendable {
    let pointerCount: Int
    let downloadedCount: Int
    let checkedOutCount: Int

    static let empty = GitLFSHydrateResult(pointerCount: 0, downloadedCount: 0, checkedOutCount: 0)
}

struct GitLFSBackfillResult: Equatable, Sendable {
    let referencedCount: Int
    let uploadedCount: Int

    static let empty = GitLFSBackfillResult(referencedCount: 0, uploadedCount: 0)
}

final class GitLFSService: @unchecked Sendable {
    private struct DiscoveredPointer: Sendable {
        let path: String
        let fileURL: URL
        let pointer: GitLFSPointer
    }

    private struct BatchObject: Codable {
        let oid: String
        let size: Int64
    }

    private struct BatchRequest: Encodable {
        let operation: String
        let transfers: [String]
        let ref: LockRef?
        let objects: [BatchObject]
    }

    private struct BatchResponse: Decodable {
        let transfer: String?
        let objects: [BatchObjectResponse]
    }

    private struct BatchObjectResponse: Decodable {
        struct ObjectError: Decodable {
            let code: Int?
            let message: String?
        }

        let oid: String
        let size: Int64?
        let authenticated: Bool?
        let actions: [String: BatchAction]?
        let error: ObjectError?
    }

    private struct BatchAction: Decodable {
        let href: String
        let header: [String: String]?
        let expiresAt: String?

        enum CodingKeys: String, CodingKey {
            case href
            case header
            case expiresAt = "expires_at"
        }
    }

    private struct LockRef: Codable {
        let name: String
    }

    private struct CreateLockRequest: Encodable {
        let path: String
        let ref: LockRef?
    }

    private struct LockResponse: Decodable {
        let lock: GitLFSLock
    }

    private struct ListLocksResponse: Decodable {
        let locks: [GitLFSLock]
        let nextCursor: String?

        enum CodingKeys: String, CodingKey {
            case locks
            case nextCursor = "next_cursor"
        }
    }

    private struct UnlockLockRequest: Encodable {
        let force: Bool
        let ref: LockRef?
    }

    private struct VerifyLocksRequest: Encodable {
        let ref: LockRef?
        let cursor: String?
        let limit: Int?
    }

    private struct VerifyLocksResponse: Decodable {
        let ours: [GitLFSLock]
        let theirs: [GitLFSLock]
        let nextCursor: String?

        enum CodingKeys: String, CodingKey {
            case ours
            case theirs
            case nextCursor = "next_cursor"
        }
    }

    let localURL: URL
    let credentials: GitRemoteCredentials
    private let transport: GitLFSHTTPTransport
    private let sshAuthenticator: GitLFSSSHAuthenticator?
    private let fileManager: FileManager
    private let now: @Sendable () -> Date
    private var accessCache: [GitLFSOperation: GitLFSAccess] = [:]

    init(
        localURL: URL,
        credentials: GitRemoteCredentials,
        transport: GitLFSHTTPTransport = URLSession.shared,
        sshAuthenticator: GitLFSSSHAuthenticator? = GitLFSCitadelSSHAuthenticator(),
        fileManager: FileManager = .default,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.localURL = localURL
        self.credentials = credentials
        self.transport = transport
        self.sshAuthenticator = sshAuthenticator
        self.fileManager = fileManager
        self.now = now
    }

    func hydrateWorktree(candidatePaths: [String]? = nil) async throws -> GitLFSHydrateResult {
        let discovered = try discoverPointerFiles(candidatePaths: candidatePaths)
        guard !discovered.isEmpty else { return .empty }

        let uniquePointers = Array(Set(discovered.map(\.pointer))).sorted { $0.oid < $1.oid }
        let missingPointers = uniquePointers.filter { !fileManager.fileExists(atPath: cachedObjectURL(for: $0).path) }
        if !missingPointers.isEmpty {
            try await downloadObjects(missingPointers)
        }

        var checkedOut = 0
        var cleanCacheRecords: [GitLFSCleanStatusCacheStore.FileRecord] = []
        for item in discovered {
            let objectURL = cachedObjectURL(for: item.pointer)
            guard fileManager.fileExists(atPath: objectURL.path) else {
                throw LocalGitError.lfsFailed(String(localized: "Missing downloaded LFS object \(item.pointer.oid) for \(item.path)."))
            }
            try fileManager.copyReplacingItem(at: objectURL, to: item.fileURL)
            cleanCacheRecords.append(
                GitLFSCleanStatusCacheStore.FileRecord(path: item.path, pointer: item.pointer, fileURL: item.fileURL)
            )
            checkedOut += 1
        }
        GitLFSCleanStatusCacheStore.markClean(repositoryURL: localURL, records: cleanCacheRecords)

        return GitLFSHydrateResult(
            pointerCount: discovered.count,
            downloadedCount: missingPointers.count,
            checkedOutCount: checkedOut
        )
    }

    @discardableResult
    func uploadObjects(_ pointers: [GitLFSPointer]) async throws -> Int {
        let uniquePointers = Array(Set(pointers)).sorted { $0.oid < $1.oid }
        guard !uniquePointers.isEmpty else { return 0 }

        var uploaded = 0

        for pointerBatch in batches(of: uniquePointers) {
            let response = try await batch(operation: .upload, pointers: pointerBatch)

            for pointer in pointerBatch {
                guard let object = response.objects.first(where: { $0.oid == pointer.oid }) else {
                    throw LocalGitError.lfsFailed(String(localized: "Git LFS upload response omitted object \(pointer.oid)."))
                }
                if let error = object.error {
                    throw LocalGitError.lfsFailed(error.message ?? String(localized: "Git LFS upload rejected object \(pointer.oid)."))
                }

                guard let upload = object.actions?["upload"] else {
                    // No upload action means the server already has the object.
                    continue
                }

                let objectURL = cachedObjectURL(for: pointer)
                guard fileManager.fileExists(atPath: objectURL.path) else {
                    throw LocalGitError.lfsFailed(String(localized: "Missing local LFS object \(pointer.oid)."))
                }

                var uploadRequest = try request(urlString: upload.href, method: "PUT")
                for (key, value) in upload.header ?? [:] {
                    uploadRequest.setValue(value, forHTTPHeaderField: key)
                }
                let (_, uploadResponse) = try await transport.response(for: uploadRequest, uploadingFile: objectURL)
                try validateHTTP(uploadResponse, context: "Upload LFS object \(pointer.oid)")
                uploaded += 1

                if let verify = object.actions?["verify"] {
                    var verifyRequest = try request(urlString: verify.href, method: "POST")
                    verifyRequest.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Content-Type")
                    verifyRequest.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Accept")
                    for (key, value) in verify.header ?? [:] {
                        verifyRequest.setValue(value, forHTTPHeaderField: key)
                    }
                    let verifyBody = try JSONEncoder().encode(BatchObject(oid: pointer.oid, size: pointer.size))
                    let (_, verifyResponse) = try await transport.response(for: verifyRequest, body: verifyBody)
                    try validateHTTP(verifyResponse, context: "Verify LFS object \(pointer.oid)")
                }
            }
            // The server either already had each of these or has just taken
            // it. Remember that, so later uploads need not ask again.
            GitLFSServerConfirmedStore.confirm(pointerBatch, repositoryURL: localURL, server: serverKey)
        }

        return uploaded
    }

    /// Uploads whatever the server is missing, asking only about attachments
    /// it has not already confirmed. Everything is asked again weekly, after
    /// an app update, and when `fullCheck` is set.
    @discardableResult
    func uploadUnconfirmedObjects(_ pointers: [GitLFSPointer], fullCheck: Bool = false) async throws -> GitLFSUploadCheck {
        let unique = Array(Set(pointers))
        let server = serverKey
        if fullCheck { GitLFSServerConfirmedStore.reset(repositoryURL: localURL) }
        let pending = GitLFSServerConfirmedStore.pending(unique, repositoryURL: localURL, server: server, now: now())
        let uploaded = try await uploadObjects(pending.pointers)
        if pending.isFullCheck {
            GitLFSServerConfirmedStore.confirm(unique, repositoryURL: localURL, server: server, fullCheckAt: now())
        }
        return GitLFSUploadCheck(
            referenced: unique.count,
            asked: pending.pointers.count,
            uploaded: uploaded,
            wasFullCheck: pending.isFullCheck
        )
    }

    /// Identifies the server the confirmations belong to without storing its
    /// address anywhere new.
    private var serverKey: String {
        let source = configuredLFSURL()?.absoluteString ?? originRemoteURL() ?? ""
        return GitLFSPointer.sha256Hex(for: Data(source.utf8))
    }

    func createLock(path: String, refName: String? = nil) async throws -> GitLFSLock? {
        let body = try JSONEncoder().encode(
            CreateLockRequest(path: path, ref: refName.map { LockRef(name: $0) })
        )
        let response: LockResponse? = try await lockingRequest(
            method: "POST",
            pathComponents: ["locks"],
            body: body,
            context: "Create Git LFS lock"
        )
        return response?.lock
    }

    func listLocks(
        path: String? = nil,
        id: String? = nil,
        cursor: String? = nil,
        limit: Int? = nil,
        refspec: String? = nil
    ) async throws -> GitLFSListLocksResult {
        var queryItems: [URLQueryItem] = []
        if let path { queryItems.append(URLQueryItem(name: "path", value: path)) }
        if let id { queryItems.append(URLQueryItem(name: "id", value: id)) }
        if let cursor { queryItems.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let limit { queryItems.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let refspec { queryItems.append(URLQueryItem(name: "refspec", value: refspec)) }

        let response: ListLocksResponse? = try await lockingRequest(
            method: "GET",
            pathComponents: ["locks"],
            queryItems: queryItems,
            body: nil,
            context: "List Git LFS locks",
            accessOperation: .download
        )
        guard let response else { return .unsupported }
        return GitLFSListLocksResult(locks: response.locks, nextCursor: response.nextCursor, lockingSupported: true)
    }

    func unlockLock(id: String, force: Bool = false, refName: String? = nil) async throws -> GitLFSLock? {
        let body = try JSONEncoder().encode(
            UnlockLockRequest(force: force, ref: refName.map { LockRef(name: $0) })
        )
        let response: LockResponse? = try await lockingRequest(
            method: "POST",
            pathComponents: ["locks", id, "unlock"],
            body: body,
            context: "Unlock Git LFS lock"
        )
        return response?.lock
    }

    func verifyLocks(refName: String? = nil, cursor: String? = nil, limit: Int? = nil) async throws -> GitLFSLockVerificationResult {
        let body = try JSONEncoder().encode(
            VerifyLocksRequest(ref: refName.map { LockRef(name: $0) }, cursor: cursor, limit: limit)
        )
        let response: VerifyLocksResponse? = try await lockingRequest(
            method: "POST",
            pathComponents: ["locks", "verify"],
            body: body,
            context: "Verify Git LFS locks"
        )
        guard let response else { return .unsupported }
        return GitLFSLockVerificationResult(
            ours: response.ours,
            theirs: response.theirs,
            nextCursor: response.nextCursor,
            lockingSupported: true
        )
    }

    func verifyPushAllowed(changedPaths: [String], refName: String? = nil) async throws {
        let attributes = GitLFSAttributes.load(from: localURL)
        let lockableChangedPaths = Set(
            changedPaths
                .map { $0.replacingOccurrences(of: "\\", with: "/") }
                .filter { attributes.isLockable(path: $0) }
        )
        guard !lockableChangedPaths.isEmpty else { return }

        var cursor: String?
        repeat {
            let verification = try await verifyLocks(refName: refName, cursor: cursor)
            guard verification.lockingSupported else { return }

            let blockingLocks = verification.theirs.filter { lockableChangedPaths.contains($0.path) }
            guard blockingLocks.isEmpty else {
                let detail = blockingLocks
                    .map { lock in
                        if let owner = lock.owner?.name, !owner.isEmpty {
                            return "\(lock.path) (locked by \(owner))"
                        }
                        return lock.path
                    }
                    .joined(separator: ", ")
                throw LocalGitError.lfsFailed(String(localized: "Cannot push because these files are locked by another user: \(detail)."))
            }
            cursor = verification.nextCursor
        } while cursor != nil
    }

    private func discoverPointerFiles(candidatePaths: [String]? = nil) throws -> [DiscoveredPointer] {
        if let candidatePaths {
            var result: [DiscoveredPointer] = []
            let normalizedPaths = Set(candidatePaths.map { $0.replacingOccurrences(of: "\\", with: "/") })
            for path in normalizedPaths.sorted() {
                guard !path.isEmpty, path != ".git", !path.hasPrefix(".git/") else { continue }
                let fileURL = localURL.appendingPathComponent(path)
                if let pointer = try pointerFileCandidate(path: path, fileURL: fileURL) {
                    result.append(pointer)
                }
            }
            return result
        }

        var repository: OpaquePointer?
        defer { if let repository { git_repository_free(repository) } }
        if git_repository_open(&repository, localURL.path) == 0 {
            var index: OpaquePointer?
            defer { if let index { git_index_free(index) } }
            if git_repository_index(&index, repository) == 0, let repository, let index {
                var result: [DiscoveredPointer] = []
                let paths = Set(GitLFSPointerInventory.entries(repo: repository, index: index).map(\.path))
                for path in paths.sorted() {
                    if let pointer = try pointerFileCandidate(
                        path: path,
                        fileURL: localURL.appendingPathComponent(path)
                    ) {
                        result.append(pointer)
                    }
                }
                return result
            }
        }

        // Test fixtures and partially initialized repositories may not have a
        // readable index yet. Keep a filesystem fallback for those cases.
        guard let enumerator = fileManager.enumerator(
            at: localURL,
            includingPropertiesForKeys: nil,
            options: [.skipsPackageDescendants]
        ) else { return [] }
        var result: [DiscoveredPointer] = []
        for case let fileURL as URL in enumerator {
            let relative = relativePath(for: fileURL)
            if relative == ".git" || relative.hasPrefix(".git/") {
                enumerator.skipDescendants()
                continue
            }
            if let pointer = try pointerFileCandidate(path: relative, fileURL: fileURL) {
                result.append(pointer)
            }
        }
        return result
    }

    private func pointerFileCandidate(path: String, fileURL: URL) throws -> DiscoveredPointer? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        // A downloaded attachment is far larger than a pointer. Its size
        // says so without opening it.
        if let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 2048 { return nil }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 2049) ?? Data()
        guard data.count <= 2048 else { return nil }
        guard let pointer = GitLFSPointer(data: data) else { return nil }
        return DiscoveredPointer(path: path, fileURL: fileURL, pointer: pointer)
    }

    private func downloadObjects(_ pointers: [GitLFSPointer]) async throws {
        for pointerBatch in batches(of: pointers) {
            let response = try await batch(operation: .download, pointers: pointerBatch)

            for pointer in pointerBatch {
                guard let object = response.objects.first(where: { $0.oid == pointer.oid }) else {
                    throw LocalGitError.lfsFailed(String(localized: "Git LFS download response omitted object \(pointer.oid)."))
                }
                if let error = object.error {
                    throw LocalGitError.lfsFailed(error.message ?? String(localized: "Git LFS download rejected object \(pointer.oid)."))
                }
                guard let download = object.actions?["download"] else {
                    throw LocalGitError.lfsFailed(String(localized: "Git LFS server did not provide a download action for \(pointer.oid)."))
                }

                var request = try request(urlString: download.href, method: "GET")
                for (key, value) in download.header ?? [:] {
                    request.setValue(value, forHTTPHeaderField: key)
                }

                let (downloadedURL, httpResponse) = try await transport.downloadResponse(for: request)
                defer { try? fileManager.removeItem(at: downloadedURL) }
                try validateHTTP(httpResponse, context: "Download LFS object \(pointer.oid)")
                let downloaded = try GitLFSPointer.sha256HexAndSize(forFileAt: downloadedURL)
                guard downloaded.size == pointer.size,
                      downloaded.oid == pointer.oid else {
                    throw LocalGitError.lfsFailed(String(localized: "Downloaded LFS object \(pointer.oid) failed SHA-256/size verification."))
                }

                try storeObject(fileAt: downloadedURL, pointer: pointer)
            }
            // Just received from this server, so it certainly has them.
            GitLFSServerConfirmedStore.confirm(pointerBatch, repositoryURL: localURL, server: serverKey)
        }
    }

    private func batches(of pointers: [GitLFSPointer], size: Int = 100) -> [[GitLFSPointer]] {
        guard pointers.count > size else { return [pointers] }
        return stride(from: 0, to: pointers.count, by: size).map { start in
            Array(pointers[start..<min(start + size, pointers.count)])
        }
    }

    private func batch(operation: GitLFSOperation, pointers: [GitLFSPointer]) async throws -> BatchResponse {
        do {
            return try await performBatch(operation: operation, pointers: pointers, forceRefreshAccess: false)
        } catch let error as GitLFSAuthenticationHTTPError where error.isAuthFailure {
            do {
                return try await performBatch(operation: operation, pointers: pointers, forceRefreshAccess: true)
            } catch let retryError as GitLFSAuthenticationHTTPError {
                throw LocalGitError.lfsFailed(retryError.message)
            }
        } catch let error as GitLFSAuthenticationHTTPError {
            throw LocalGitError.lfsFailed(error.message)
        }
    }

    private func performBatch(operation: GitLFSOperation, pointers: [GitLFSPointer], forceRefreshAccess: Bool) async throws -> BatchResponse {
        SyncWorkCounters.shared.record(.attachmentRequest, repositoryPath: localURL.path)
        let access = try await lfsAccess(for: operation, forceRefresh: forceRefreshAccess)
        var request = URLRequest(url: appendBatchPath(to: access.href))
        request.httpMethod = "POST"
        request.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Accept")
        request.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Content-Type")
        for (key, value) in access.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let body = try JSONEncoder().encode(
            BatchRequest(
                operation: operation.rawValue,
                transfers: ["basic"],
                ref: currentHEADRefName().map { LockRef(name: $0) },
                objects: pointers.map { BatchObject(oid: $0.oid, size: $0.size) }
            )
        )

        let (data, response) = try await transport.response(for: request, body: body)
        guard (200..<300).contains(response.statusCode) else {
            throw GitLFSAuthenticationHTTPError(
                statusCode: response.statusCode,
                context: "Git LFS \(operation.rawValue) batch",
                responseMessage: batchErrorMessage(from: data)
            )
        }
        return try JSONDecoder().decode(BatchResponse.self, from: data)
    }

    private func lockingRequest<Response: Decodable>(
        method: String,
        pathComponents: [String],
        queryItems: [URLQueryItem] = [],
        body: Data?,
        context: String,
        accessOperation: GitLFSOperation = .upload
    ) async throws -> Response? {
        do {
            return try await performLockingRequest(
                method: method,
                pathComponents: pathComponents,
                queryItems: queryItems,
                body: body,
                context: context,
                accessOperation: accessOperation,
                forceRefreshAccess: false
            )
        } catch let error as GitLFSAuthenticationHTTPError where error.isAuthFailure {
            do {
                return try await performLockingRequest(
                    method: method,
                    pathComponents: pathComponents,
                    queryItems: queryItems,
                    body: body,
                    context: context,
                    accessOperation: accessOperation,
                    forceRefreshAccess: true
                )
            } catch let retryError as GitLFSAuthenticationHTTPError {
                throw LocalGitError.lfsFailed(retryError.message)
            }
        } catch let error as GitLFSAuthenticationHTTPError {
            throw LocalGitError.lfsFailed(error.message)
        }
    }

    private func performLockingRequest<Response: Decodable>(
        method: String,
        pathComponents: [String],
        queryItems: [URLQueryItem],
        body: Data?,
        context: String,
        accessOperation: GitLFSOperation,
        forceRefreshAccess: Bool
    ) async throws -> Response? {
        let access = try await lfsAccess(for: accessOperation, forceRefresh: forceRefreshAccess)
        var request = URLRequest(url: appendLFSPath(pathComponents, queryItems: queryItems, to: access.href))
        request.httpMethod = method
        request.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/vnd.git-lfs+json", forHTTPHeaderField: "Content-Type")
        }
        for (key, value) in access.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, response) = try await transport.response(for: request, body: body)
        if response.statusCode == 404 || response.statusCode == 501 {
            return nil
        }
        guard (200..<300).contains(response.statusCode) else {
            throw GitLFSAuthenticationHTTPError(statusCode: response.statusCode, context: context)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    private func lfsAccess(for operation: GitLFSOperation, forceRefresh: Bool) async throws -> GitLFSAccess {
        if !forceRefresh,
           let cached = accessCache[operation],
           !cached.isExpired(now: now()) {
            return cached
        }

        let access = try await resolveLFSAccess(for: operation)
        accessCache[operation] = access
        return access
    }

    private func resolveLFSAccess(for operation: GitLFSOperation) async throws -> GitLFSAccess {
        if let configured = configuredLFSURL() {
            return try accessForConfiguredLFSURL(configured)
        }

        if let remote = originRemoteURL(), let parsed = GitRemoteURL.parse(remote) {
            if parsed.isSSH {
                guard credentials.method == .sshKey else {
                    throw LocalGitError.lfsFailed(String(localized: "Git LFS SSH authentication requires SSH key credentials."))
                }
                guard let sshAuthenticator else {
                    throw LocalGitError.lfsFailed(String(localized: "Git LFS SSH authentication is unavailable in this build."))
                }
                let request = try GitLFSSSHAuthRequest(remote: parsed, credentials: credentials, operation: operation)
                return try await sshAuthenticator.authenticate(request: request, credentials: credentials)
            }

            if let baseURL = lfsBaseURL(fromRemoteURL: remote) {
                return GitLFSAccess(href: baseURL, headers: basicAuthHeaders())
            }
        }

        throw LocalGitError.lfsFailed(String(localized: "Could not determine the Git LFS endpoint for this repository."))
    }

    private func configuredLFSURL() -> URL? {
        for url in [
            localURL.appendingPathComponent(".lfsconfig"),
            localURL.appendingPathComponent(".git/config")
        ] {
            if let value = Self.gitConfigValue(fileURL: url, section: "lfs", key: "url"),
               let parsed = URL(string: value) {
                return parsed
            }
        }
        return nil
    }

    private func accessForConfiguredLFSURL(_ url: URL) throws -> GitLFSAccess {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw LocalGitError.lfsFailed(String(localized: "Configured Git LFS URL must be HTTP(S) for this build: \(url.absoluteString)"))
        }
        return GitLFSAccess(href: lfsBaseURL(from: url), headers: basicAuthHeaders())
    }

    private func originRemoteURL() -> String? {
        Self.gitConfigValue(fileURL: localURL.appendingPathComponent(".git/config"), section: "remote \"origin\"", key: "url")
    }

    private func lfsBaseURL(fromRemoteURL remote: String) -> URL? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return lfsBaseURL(from: githubHTTPSRemoteURLWithGitSuffixIfNeeded(url))
        }

        return nil
    }

    private func githubHTTPSRemoteURLWithGitSuffixIfNeeded(_ url: URL) -> URL {
        guard url.host?.lowercased() == "github.com" else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }

        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, !path.hasSuffix(".git") else { return url }

        components.percentEncodedPath = path + ".git"
        return components.url ?? url
    }

    private func lfsBaseURL(from url: URL) -> URL {
        var absolute = url.absoluteString
        while absolute.hasSuffix("/") { absolute.removeLast() }
        if absolute.hasSuffix("/objects/batch") {
            absolute = String(absolute.dropLast("/objects/batch".count))
        }
        if absolute.hasSuffix("/info/lfs") {
            return URL(string: absolute)!
        }
        return URL(string: absolute + "/info/lfs")!
    }

    private func appendBatchPath(to url: URL) -> URL {
        var absolute = url.absoluteString
        while absolute.hasSuffix("/") { absolute.removeLast() }
        if absolute.hasSuffix("/objects/batch") {
            return URL(string: absolute)!
        }
        if absolute.hasSuffix("/info/lfs") {
            return URL(string: absolute + "/objects/batch")!
        }
        return URL(string: absolute + "/info/lfs/objects/batch")!
    }

    private func appendLFSPath(_ pathComponents: [String], queryItems: [URLQueryItem], to url: URL) -> URL {
        var absolute = url.absoluteString
        while absolute.hasSuffix("/") { absolute.removeLast() }
        if absolute.hasSuffix("/objects/batch") {
            absolute = String(absolute.dropLast("/objects/batch".count))
        }
        if !absolute.hasSuffix("/info/lfs") {
            absolute += "/info/lfs"
        }

        for component in pathComponents {
            absolute += "/" + component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        }

        var components = URLComponents(string: absolute)!
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        return components.url!
    }

    private func currentHEADRefName() -> String? {
        let headURL = localURL.appendingPathComponent(".git/HEAD")
        guard let text = try? String(contentsOf: headURL, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("ref: ") else { return nil }
        return String(trimmed.dropFirst("ref: ".count))
    }

    private func batchErrorMessage(from data: Data) -> String? {
        struct ErrorResponse: Decodable {
            let message: String?
            let documentationURL: String?
            let requestID: String?

            enum CodingKeys: String, CodingKey {
                case message
                case documentationURL = "documentation_url"
                case requestID = "request_id"
            }
        }

        if let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
            return [decoded.message, decoded.documentationURL, decoded.requestID.map { "Request ID: \($0)" }]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }

        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let htmlTitle = htmlTitle(from: trimmed) {
            return String(localized: "Server returned an HTML error page: \(htmlTitle).")
        }
        if looksLikeHTML(trimmed) {
            return String(localized: "Server returned an HTML error page.")
        }

        return trimmed.count > 500 ? String(trimmed.prefix(500)) + "…" : trimmed
    }

    private func looksLikeHTML(_ text: String) -> Bool {
        let lowercased = text.lowercased()
        return lowercased.contains("<!doctype html") || lowercased.contains("<html")
    }

    private func htmlTitle(from text: String) -> String? {
        guard let range = text.range(of: "<title", options: [.caseInsensitive]) else { return nil }
        guard let start = text[range.upperBound...].firstIndex(of: ">") else { return nil }
        guard let end = text[start...].range(of: "</title>", options: [.caseInsensitive])?.lowerBound else { return nil }

        let title = text[text.index(after: start)..<end]
            .replacingOccurrences(of: "&middot;", with: "·")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    private static func gitConfigValue(fileURL: URL, section targetSection: String, key targetKey: String) -> String? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        var currentSection: String?

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") else { continue }

            if line.hasPrefix("["), line.hasSuffix("]") {
                currentSection = String(line.dropFirst().dropLast())
                continue
            }

            guard currentSection == targetSection,
                  let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespacesAndNewlines)
            guard key == targetKey else { continue }
            return line[line.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return nil
    }

    private func request(urlString: String, method: String) throws -> URLRequest {
        guard let url = URL(string: urlString) else {
            throw LocalGitError.lfsFailed(String(localized: "Invalid Git LFS URL: \(urlString)"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        return request
    }

    private func basicAuthHeaders() -> [String: String] {
        let username = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = credentials.password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else { return [:] }

        let authUsername = username.isEmpty ? "x-access-token" : username
        let token = Data("\(authUsername):\(password)".utf8).base64EncodedString()
        return ["Authorization": "Basic \(token)"]
    }

    private func validateHTTP(_ response: HTTPURLResponse, context: String) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw LocalGitError.lfsFailed(String(localized: "\(context) failed with HTTP \(response.statusCode)."))
        }
    }

    private func cachedObjectURL(for pointer: GitLFSPointer) -> URL {
        cachedObjectURL(oid: pointer.oid)
    }

    private func cachedObjectURL(oid: String) -> URL {
        localURL
            .appendingPathComponent(".git/lfs/objects", isDirectory: true)
            .appendingPathComponent(String(oid.prefix(2)), isDirectory: true)
            .appendingPathComponent(String(oid.dropFirst(2).prefix(2)), isDirectory: true)
            .appendingPathComponent(oid)
    }

    private func storeObject(data: Data, pointer: GitLFSPointer) throws {
        let objectURL = cachedObjectURL(for: pointer)
        if fileManager.fileExists(atPath: objectURL.path) { return }
        try fileManager.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: objectURL, options: .atomic)
    }

    private func storeObject(fileAt sourceURL: URL, pointer: GitLFSPointer) throws {
        let objectURL = cachedObjectURL(for: pointer)
        if fileManager.fileExists(atPath: objectURL.path) { return }
        try fileManager.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stagingURL = objectURL.deletingLastPathComponent()
            .appendingPathComponent(".\(pointer.oid).\(UUID().uuidString).tmp")
        defer { try? fileManager.removeItem(at: stagingURL) }
        try fileManager.copyItem(at: sourceURL, to: stagingURL)
        try fileManager.moveItem(at: stagingURL, to: objectURL)
    }

    private func relativePath(for fileURL: URL) -> String {
        let root = localURL.standardizedFileURL.path
        let path = fileURL.standardizedFileURL.path
        if path == root { return "" }
        return String(path.dropFirst(root.count + 1))
    }
}

// MARK: - Local libgit2 Integration

extension GitLFSService {
    static func autoTrackingCandidates(
        repositoryURL: URL,
        candidatePaths: [String]? = nil,
        autoTrackingPolicy: GitLFSAutoTrackingPolicy = .default
    ) throws -> [GitLFSAutoTrackingCandidate] {
        let attributes = GitLFSAttributes.load(from: repositoryURL)
        let paths = try candidatePaths ?? enumerateWorktreeFiles(in: repositoryURL)
        var candidates: [GitLFSAutoTrackingCandidate] = []

        for rawPath in paths {
            let path = rawPath.replacingOccurrences(of: "\\", with: "/")
            let fileURL = repositoryURL.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            guard attributes.lfsTrackingDecision(path: path) == nil else { continue }
            guard let rule = try autoTrackingPolicy.rule(forPath: path, fileURL: fileURL) else { continue }

            let ext = URL(fileURLWithPath: path).pathExtension
            let reason: GitLFSAutoTrackingCandidate.Reason = !ext.isEmpty && autoTrackingPolicy.binaryExtensions.contains(ext.lowercased())
                ? .knownBinaryExtension(ext)
                : .largeBinary
            candidates.append(
                GitLFSAutoTrackingCandidate(
                    path: path,
                    sizeBytes: fileSize(at: fileURL),
                    patterns: rule.patterns,
                    reason: reason
                )
            )
        }

        return candidates.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
    }

    /// Decides, before anything is staged, which files `cleanAndStageLFSFiles`
    /// will store as attachments. Staging one of those the ordinary way first
    /// writes a second full copy of it into `.git` that nothing ever uses.
    /// A file this names must be handed to `cleanAndStageLFSFiles`, and staged
    /// the ordinary way if that call does not report it back.
    struct StagingFilter {
        private let repositoryURL: URL
        private let attributes: GitLFSAttributes
        private let policy: GitLFSAutoTrackingPolicy
        private let isActive: Bool

        init(repositoryURL: URL, autoTrackingPolicy: GitLFSAutoTrackingPolicy) {
            self.repositoryURL = repositoryURL
            self.policy = autoTrackingPolicy
            let text = (try? String(contentsOf: repositoryURL.appendingPathComponent(".gitattributes"), encoding: .utf8)) ?? ""
            self.attributes = GitLFSAttributes(text: text)
            let autoTrackingOff = autoTrackingPolicy.binaryExtensions.isEmpty
                && autoTrackingPolicy.largeFileThresholdBytes == .max
            self.isActive = !(autoTrackingOff && text.isEmpty)
        }

        func isAttachment(path: String) -> Bool {
            guard isActive else { return false }
            let fileURL = repositoryURL.appendingPathComponent(path)
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return false }
            // The cleaning step may see this name in either Unicode form, so
            // both have to agree before the ordinary step is skipped.
            let normalized = path.replacingOccurrences(of: "\\", with: "/")
            for form in Set([normalized.precomposedStringWithCanonicalMapping, normalized.decomposedStringWithCanonicalMapping]) {
                if let decision = attributes.lfsTrackingDecision(path: form) {
                    if !decision { return false }
                    continue
                }
                guard let rule = try? policy.rule(forPath: form, fileURL: fileURL), rule != nil else { return false }
            }
            return true
        }

        static func key(_ path: String) -> String {
            path.replacingOccurrences(of: "\\", with: "/").precomposedStringWithCanonicalMapping
        }
    }

    /// Returns the files it staged as attachments, as `StagingFilter.key`s.
    @discardableResult
    static func cleanAndStageLFSFiles(
        repo: OpaquePointer?,
        index: OpaquePointer?,
        candidatePaths: [String]? = nil,
        autoTrackingPolicy: GitLFSAutoTrackingPolicy = .default
    ) throws -> Set<String> {
        guard let repo,
              let index,
              let workdirPointer = git_repository_workdir(repo) else { return [] }

        let repositoryURL = URL(fileURLWithPath: String(cString: workdirPointer), isDirectory: true)
        let attributesURL = repositoryURL.appendingPathComponent(".gitattributes")
        let isAutoTrackingDisabled = autoTrackingPolicy.binaryExtensions.isEmpty
            && autoTrackingPolicy.largeFileThresholdBytes == .max
        if candidatePaths == nil,
           isAutoTrackingDisabled,
           !FileManager.default.fileExists(atPath: attributesURL.path) {
            return []
        }

        var attributesText = (try? String(contentsOf: attributesURL, encoding: .utf8)) ?? ""
        var attributes = GitLFSAttributes(text: attributesText)
        let paths = try candidatePaths ?? enumerateWorktreeFiles(in: repositoryURL)
        var didModifyAttributes = false
        var cleanCacheRecords: [GitLFSCleanStatusCacheStore.FileRecord] = []
        var staged: Set<String> = []

        for rawPath in paths {
            let path = rawPath.replacingOccurrences(of: "\\", with: "/")
            let fileURL = repositoryURL.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }

            let autoRule: GitLFSAutoTrackingPolicy.Rule?
            let shouldTrack: Bool
            if let existingDecision = attributes.lfsTrackingDecision(path: path) {
                shouldTrack = existingDecision
                autoRule = nil
            } else if let rule = try autoTrackingPolicy.rule(forPath: path, fileURL: fileURL) {
                shouldTrack = true
                autoRule = rule
            } else {
                shouldTrack = false
                autoRule = nil
            }
            guard shouldTrack else { continue }

            if let autoRule {
                let appended = try appendLFSAttributeRules(
                    autoRule.patterns,
                    attributesURL: attributesURL,
                    attributesText: &attributesText,
                    attributes: &attributes
                )
                didModifyAttributes = didModifyAttributes || appended
            }

            // Every attachment handed to this step is read in full, even one
            // the status pass believes is unchanged. Staging is the check
            // that does not rely on remembered sizes and times.
            let pointer: GitLFSPointer
            if let existingPointer = try pointerFile(at: fileURL) {
                pointer = existingPointer
            } else {
                let info = try GitLFSPointer.sha256HexAndSize(forFileAt: fileURL)
                pointer = GitLFSPointer(oid: info.oid, size: info.size)
                try cacheObject(fileURL: fileURL, pointer: pointer, repositoryURL: repositoryURL)
            }

            try addPointer(pointer, path: path, to: index)
            staged.insert(StagingFilter.key(path))
            cleanCacheRecords.append(
                GitLFSCleanStatusCacheStore.FileRecord(path: path, pointer: pointer, fileURL: fileURL)
            )
        }

        GitLFSCleanStatusCacheStore.markClean(repositoryURL: repositoryURL, records: cleanCacheRecords)

        if didModifyAttributes {
            try stageGitattributes(in: index)
        }
        return staged
    }

    static func pointersInIndex(
        repo: OpaquePointer?,
        index: OpaquePointer?,
        candidatePaths: [String]? = nil
    ) throws -> [GitLFSPointer] {
        guard let repo, let index else { return [] }
        var pointers: Set<GitLFSPointer> = []

        func collectPointer(from entry: UnsafePointer<git_index_entry>?) {
            guard let entry else { return }
            var oid = entry.pointee.id
            var blob: OpaquePointer?
            defer { if let blob { git_blob_free(blob) } }
            guard git_blob_lookup(&blob, repo, &oid) == 0,
                  let blob else { return }

            if let pointer = pointer(in: blob) {
                pointers.insert(pointer)
            }
        }

        if let candidatePaths {
            let normalizedPaths = Set(
                candidatePaths.map {
                    $0.replacingOccurrences(of: "\\", with: "/")
                        .precomposedStringWithCanonicalMapping
                }
            )
            var unresolvedPaths = normalizedPaths
            for path in candidatePaths.map({ $0.replacingOccurrences(of: "\\", with: "/") }) {
                let entry = path.withCString { git_index_get_bypath(index, $0, 0) }
                collectPointer(from: entry)
                if entry != nil {
                    unresolvedPaths.remove(path.precomposedStringWithCanonicalMapping)
                }
            }

            if !unresolvedPaths.isEmpty {
                let count = git_index_entrycount(index)
                for i in 0..<count {
                    guard let entry = git_index_get_byindex(index, i),
                          let entryPath = entry.pointee.path else { continue }
                    let normalizedEntryPath = String(cString: entryPath)
                        .replacingOccurrences(of: "\\", with: "/")
                        .precomposedStringWithCanonicalMapping
                    guard unresolvedPaths.contains(normalizedEntryPath) else { continue }
                    collectPointer(from: entry)
                }
            }
        } else {
            pointers.formUnion(GitLFSPointerInventory.entries(repo: repo, index: index).map(\.pointer))
        }

        return Array(pointers).sorted { $0.oid < $1.oid }
    }

    static func validateNoLargeNonLFSBlobs(
        repo: OpaquePointer?,
        index: OpaquePointer?,
        candidatePaths: [String]? = nil,
        autoTrackingPolicy: GitLFSAutoTrackingPolicy = .default
    ) throws {
        guard let repo, let index else { return }
        let candidateSet = candidatePaths.map {
            Set($0.map { $0.replacingOccurrences(of: "\\", with: "/").precomposedStringWithCanonicalMapping })
        }
        let count = git_index_entrycount(index)
        var offenders: [(path: String, size: Int64)] = []

        for i in 0..<count {
            guard let entry = git_index_get_byindex(index, i),
                  let entryPath = entry.pointee.path else { continue }
            let path = String(cString: entryPath)
                .replacingOccurrences(of: "\\", with: "/")
                .precomposedStringWithCanonicalMapping
            if let candidateSet, !candidateSet.contains(path) { continue }

            var oid = entry.pointee.id
            var blob: OpaquePointer?
            defer { if let blob { git_blob_free(blob) } }
            guard git_blob_lookup(&blob, repo, &oid) == 0,
                  let blob else { continue }

            let size = Int64(git_blob_rawsize(blob))
            guard size > autoTrackingPolicy.largeFileThresholdBytes else { continue }
            guard pointer(in: blob) == nil else { continue }
            offenders.append((path: path, size: size))
        }

        guard offenders.isEmpty else {
            let detail = offenders
                .map { "\($0.path) (\(byteCountDescription($0.size)))" }
                .joined(separator: ", ")
            throw LocalGitError.lfsLargeBlobsNotTracked(
                "Large files not tracked by Git LFS are staged as regular Git blobs: \(detail). Track them with Git LFS before pushing."
            )
        }
    }

    /// Appends `filter=lfs` rules for `patterns` to a .gitattributes text,
    /// skipping patterns that are already explicitly tracked. Returns nil when
    /// nothing needed to change. Pure text transform — no filesystem access —
    /// so history repair can rebuild committed .gitattributes blobs with it.
    static func attributesTextAppendingLFSRules(_ text: String, patterns: [String]) -> String? {
        let attributes = GitLFSAttributes(text: text)
        let newLines = patterns
            .filter { !attributes.hasExplicitLFSTrackingPattern($0) }
            .map { "\($0) \(GitLFSAutoTrackingPolicy.lfsAttributes)" }
        guard !newLines.isEmpty else { return nil }

        var result = text
        if !result.isEmpty, !result.hasSuffix("\n") {
            result.append("\n")
        }
        result.append(newLines.joined(separator: "\n"))
        result.append("\n")
        return result
    }

    /// Pre-warms the hydrated-clean status cache for files whose index entry is
    /// a pointer while the working tree holds the real content, so the first
    /// status pass after an LFS repair does not re-hash gigabytes of media.
    static func markFilesKnownClean(repositoryURL: URL, files: [(path: String, pointer: GitLFSPointer)]) {
        let records = files.map {
            GitLFSCleanStatusCacheStore.FileRecord(
                path: $0.path,
                pointer: $0.pointer,
                fileURL: repositoryURL.appendingPathComponent($0.path)
            )
        }
        GitLFSCleanStatusCacheStore.markClean(repositoryURL: repositoryURL, records: records)
    }

    static func isCleanHydratedLFSFile(repo: OpaquePointer?, path: String, statusFlags: UInt32) -> Bool {
        guard let repo, let workdirPointer = git_repository_workdir(repo) else { return false }
        var index: OpaquePointer?
        defer { if let index { git_index_free(index) } }
        guard git_repository_index(&index, repo) == 0, let index else { return false }

        return isCleanHydratedLFSFile(
            repo: repo,
            index: index,
            repositoryURL: URL(fileURLWithPath: String(cString: workdirPointer), isDirectory: true),
            path: path,
            statusFlags: statusFlags
        )
    }

    static func isCleanHydratedLFSFile(
        repo: OpaquePointer?,
        index: OpaquePointer?,
        repositoryURL: URL?,
        path: String,
        statusFlags: UInt32
    ) -> Bool {
        let indexMask = GIT_STATUS_INDEX_NEW.rawValue
            | GIT_STATUS_INDEX_MODIFIED.rawValue
            | GIT_STATUS_INDEX_DELETED.rawValue
            | GIT_STATUS_INDEX_RENAMED.rawValue
            | GIT_STATUS_INDEX_TYPECHANGE.rawValue
        let allowedWorktreeMask = GIT_STATUS_WT_MODIFIED.rawValue
        guard statusFlags & indexMask == 0,
              statusFlags & allowedWorktreeMask != 0,
              statusFlags & ~allowedWorktreeMask == 0,
              let repo,
              let index,
              let repositoryURL else {
            return false
        }

        guard let pointer = indexPointer(repo: repo, index: index, path: path) else { return false }
        let fileURL = repositoryURL.appendingPathComponent(path)

        // Hydrated LFS files are intentionally different from the pointer blob
        // stored in the Git index, so libgit2 reports them as WT_MODIFIED. Hashing
        // every hydrated object on each status refresh can make app launch and
        // pull/push screens stall for seconds on media-heavy vaults. Cache the
        // verified-clean result by pointer OID + file size + mtime; unchanged
        // hydrated files then skip the expensive full-file SHA-256 pass.
        if GitLFSCleanStatusCacheStore.isKnownClean(
            repositoryURL: repositoryURL,
            path: path,
            pointer: pointer,
            fileURL: fileURL
        ) {
            return true
        }

        if GitLFSCleanStatusCacheStore.isCachedObjectMirror(
            repositoryURL: repositoryURL,
            pointer: pointer,
            fileURL: fileURL
        ) {
            GitLFSCleanStatusCacheStore.markClean(
                repositoryURL: repositoryURL,
                records: [GitLFSCleanStatusCacheStore.FileRecord(path: path, pointer: pointer, fileURL: fileURL)]
            )
            return true
        }

        guard let info = try? GitLFSPointer.sha256HexAndSize(forFileAt: fileURL) else { return false }
        let isClean = info.oid == pointer.oid && info.size == pointer.size
        if isClean {
            GitLFSCleanStatusCacheStore.markClean(
                repositoryURL: repositoryURL,
                records: [GitLFSCleanStatusCacheStore.FileRecord(path: path, pointer: pointer, fileURL: fileURL)]
            )
        }
        return isClean
    }

    private static func appendLFSAttributeRules(
        _ patterns: [String],
        attributesURL: URL,
        attributesText: inout String,
        attributes: inout GitLFSAttributes
    ) throws -> Bool {
        let newLines = patterns
            .filter { !attributes.hasExplicitLFSTrackingPattern($0) }
            .map { "\($0) \(GitLFSAutoTrackingPolicy.lfsAttributes)" }
        guard !newLines.isEmpty else { return false }

        if !attributesText.isEmpty, !attributesText.hasSuffix("\n") {
            attributesText.append("\n")
        }
        attributesText.append(newLines.joined(separator: "\n"))
        attributesText.append("\n")
        try attributesText.write(to: attributesURL, atomically: true, encoding: .utf8)
        attributes = GitLFSAttributes(text: attributesText)
        return true
    }

    private static func stageGitattributes(in index: OpaquePointer?) throws {
        _ = try ".gitattributes".withCString { path in
            try lfsGitCheck(
                git_index_add_bypath(index, path),
                context: "Stage .gitattributes for Git LFS auto-tracking"
            )
        }
    }

    private static func pointer(in blob: OpaquePointer?) -> GitLFSPointer? {
        guard let blob else { return nil }
        let size = Int(git_blob_rawsize(blob))
        guard size > 0, size <= 2048, let raw = git_blob_rawcontent(blob) else { return nil }
        return GitLFSPointer(data: Data(bytes: raw, count: size))
    }

    private static func byteCountDescription(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func fileSize(at fileURL: URL) -> Int64 {
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func enumerateWorktreeFiles(in repositoryURL: URL) throws -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: repositoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }

        var paths: [String] = []
        for case let fileURL as URL in enumerator {
            let relative = relativePath(fileURL, root: repositoryURL)
            if relative == ".git" || relative.hasPrefix(".git/") {
                enumerator.skipDescendants()
                continue
            }
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values.isRegularFile == true {
                paths.append(relative)
            }
        }
        return paths
    }

    private static func pointerFile(at fileURL: URL) throws -> GitLFSPointer? {
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size <= 2048 else { return nil }
        return GitLFSPointer(data: try Data(contentsOf: fileURL))
    }

    private static func cacheObject(fileURL: URL, pointer: GitLFSPointer, repositoryURL: URL) throws {
        let objectURL = cachedObjectURL(oid: pointer.oid, repositoryURL: repositoryURL)
        if FileManager.default.fileExists(atPath: objectURL.path) { return }
        try FileManager.default.createDirectory(at: objectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fileURL, to: objectURL)
    }

    private static func cachedObjectURL(oid: String, repositoryURL: URL) -> URL {
        repositoryURL
            .appendingPathComponent(".git/lfs/objects", isDirectory: true)
            .appendingPathComponent(String(oid.prefix(2)), isDirectory: true)
            .appendingPathComponent(String(oid.dropFirst(2).prefix(2)), isDirectory: true)
            .appendingPathComponent(oid)
    }

    /// Canonical on-disk location for a cached LFS object, shared with the
    /// history repair so repaired blobs land where uploads expect them.
    static func objectStorageURL(oid: String, repositoryURL: URL) -> URL {
        cachedObjectURL(oid: oid, repositoryURL: repositoryURL)
    }

    /// Short, name-free description of a path's Git LFS state, for the debug
    /// log: whether .gitattributes tracks it, whether the index holds a
    /// pointer, and whether the pointed-to object exists locally.
    static func diagnosticSummary(repositoryURL: URL?, index: OpaquePointer?, path: String) -> String {
        guard let repositoryURL else { return "lfs=unknown" }
        let attributes = GitLFSAttributes.load(from: repositoryURL)
        let tracked = attributes.lfsTrackingDecision(path: path)
        let trackedText = tracked.map { $0 ? "yes" : "no" } ?? "unset"
        var pointerText = "none"
        var objectText = "n/a"
        if let index, let entry = path.withCString({ git_index_get_bypath(index, $0, 0) }) {
            pointerText = "size=\(entry.pointee.file_size)"
            objectText = FileManager.default.fileExists(
                atPath: repositoryURL.appendingPathComponent(path).path
            ) ? "disk=present" : "disk=missing"
        }
        return "lfs-tracked=\(trackedText) index-\(pointerText) \(objectText)"
    }

    static func addPointer(_ pointer: GitLFSPointer, path: String, to index: OpaquePointer?) throws {
        var entry = git_index_entry()
        entry.mode = UInt32(GIT_FILEMODE_BLOB.rawValue)
        entry.file_size = UInt32(pointer.serializedString.utf8.count)

        let pointerData = Data(pointer.serializedString.utf8)
        try path.withCString { pathCString in
            entry.path = pathCString
            try pointerData.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                try lfsGitCheck(
                    git_index_add_from_buffer(index, &entry, baseAddress, pointerData.count),
                    context: "Stage Git LFS pointer for \(path)"
                )
            }
        }
    }

    private static func indexPointer(repo: OpaquePointer?, index: OpaquePointer?, path: String) -> GitLFSPointer? {
        guard let repo, let index else { return nil }
        guard let entry = path.withCString({ git_index_get_bypath(index, $0, 0) }) else { return nil }

        var oid = entry.pointee.id
        var blob: OpaquePointer?
        defer { if let blob { git_blob_free(blob) } }
        guard git_blob_lookup(&blob, repo, &oid) == 0,
              let blob else { return nil }

        let size = Int(git_blob_rawsize(blob))
        guard size > 0, size <= 2048, let raw = git_blob_rawcontent(blob) else { return nil }
        return GitLFSPointer(data: Data(bytes: raw, count: size))
    }

    private static func relativePath(_ fileURL: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = fileURL.standardizedFileURL.path
        if path == rootPath { return "" }
        return String(path.dropFirst(rootPath.count + 1))
    }
}

private extension FileManager {
    func copyReplacingItem(at source: URL, to destination: URL) throws {
        if fileExists(atPath: destination.path) {
            try removeItem(at: destination)
        }
        try copyItem(at: source, to: destination)
    }
}
