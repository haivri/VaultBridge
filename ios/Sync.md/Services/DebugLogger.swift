import Foundation
import UIKit

/// Severity level for debug log entries.
enum LogLevel: String, Codable, Sendable, CaseIterable {
    case info
    case warning
    case error
}

/// A single timestamped log entry.
struct LogEntry: Identifiable, Codable, Sendable {
    let id: UUID
    let date: Date
    let level: LogLevel
    let category: String   // e.g. "pull", "push", "revert", "clone"
    let message: String
    let detail: String?    // optional extra context (error description, path, etc.)

    init(level: LogLevel, category: String, message: String, detail: String? = nil) {
        self.id = UUID()
        self.date = Date()
        self.level = level
        self.category = category
        self.message = message
        self.detail = detail
    }
}

/// Singleton in-memory log buffer with persistence.
@MainActor
final class DebugLogger {
    static let shared = DebugLogger()

    private(set) var entries: [LogEntry] = []
    private let maxEntries = 500
    private let storageKey = "debug_log_entries"
    private var saveIsPending = false

    private init() {
        load()
        // Lines written in the last second are still only in memory.
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
    }

    // MARK: - Public API

    func log(_ level: LogLevel, category: String, _ message: String, detail: String? = nil) {
        let entry = LogEntry(level: level, category: category, message: message, detail: detail)
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        scheduleSave()
    }

    func info(_ category: String, _ message: String, detail: String? = nil) {
        log(.info, category: category, message, detail: detail)
    }

    func warning(_ category: String, _ message: String, detail: String? = nil) {
        log(.warning, category: category, message, detail: detail)
    }

    func error(_ category: String, _ message: String, detail: String? = nil) {
        log(.error, category: category, message, detail: detail)
    }

    func clear() {
        entries.removeAll()
        saveIsPending = false
        save()
    }

    /// Formats all entries (or filtered) as a shareable plain-text string.
    func exportText(filter: LogLevel? = nil) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate, .withFullTime, .withFractionalSeconds]

        let filtered = filter == nil ? entries : entries.filter { $0.level == filter }
        return filtered.map { entry in
            var line = "[\(iso.string(from: entry.date))] [\(entry.level.rawValue.uppercased())] [\(entry.category)] \(entry.message)"
            if let detail = entry.detail {
                line += "\n  → \(detail)"
            }
            return line
        }.joined(separator: "\n")
    }

    // MARK: - Persistence

    /// Writes any lines not yet stored. A sync writes dozens of lines;
    /// storing the whole log once per line cost more than the lines did.
    func flush() {
        guard saveIsPending else { return }
        saveIsPending = false
        save()
    }

    private func scheduleSave() {
        guard !saveIsPending else { return }
        saveIsPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.flush()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([LogEntry].self, from: data) else { return }
        entries = decoded
    }
}
