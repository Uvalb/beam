// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit

/// Claude Code projects live on Claude's servers; the only names on disk are in the desktop app's
/// recently visited pages (Chromium session storage). Undocumented, like the sessions store: see
/// decisions 0014 and 0026. A project never opened in the app isn't listed.
enum ClaudeProjectProvider {
    private static let store = NSHomeDirectory() + "/Library/Application Support/Claude/Session Storage"
    private static let historyKeyMarker = Array("-cmdk-navigation-history:".utf8)
    private static let entryKeyPrefix = "epitaxy-project:"
    private static let idPrefix = "chan_"
    /// Claude's placeholder while a project is still being created; its link opens nothing.
    private static let pendingIDPrefix = "chan_pending_"
    /// Claude forgets a visit after 30 days, and a deleted project can't be told from a forgotten one.
    static let keepFor: TimeInterval = 90 * 24 * 60 * 60

    struct Project: Codable, Equatable {
        let id: String
        let title: String
        let lastOpened: Date
    }

    static func load() -> [SearchItem] {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ClaudeSessionProvider.bundleID) else { return [] }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        let (visited, health) = scan(store)
        let notice = ProviderHealth.record(.claudeProjects, health, appURL: appURL)
        let saved = SavedProjects.read()
        let projects = merge(saved: saved, visited: visited)
        if projects != saved { SavedProjects.write(projects) }
        return projects.map { p in
            SearchItem(kind: .claudeProject, title: p.title, subtitle: "Claude Code", keys: [p.title],
                       id: "claude-project.\(p.id)", icon: icon, activate: { open(p.id) })
        } + (notice.map { [$0] } ?? [])
    }

    /// Most recently opened first. The later visit has the current name of a renamed project.
    static func merge(saved: [Project], visited: [Project], now: Date = Date()) -> [Project] {
        Dictionary((saved + visited).map { ($0.id, $0) }, uniquingKeysWith: { $1.lastOpened >= $0.lastOpened ? $1 : $0 })
            .values
            .filter { now.timeIntervalSince($0.lastOpened) < keepFor }
            .sorted { ($0.lastOpened, $0.id) > ($1.lastOpened, $1.id) }
    }

    // MARK: Reading Claude's history

    /// History records per file, kept while the file is unchanged (as in `ClaudeSessionProvider`).
    /// `nil` caches a file that couldn't be read as LevelDB.
    private static var cache: [String: (modified: Date, records: [LevelDB.Record]?)] = [:]
    private static let cacheLock = NSLock()

    static func scan(_ root: String) -> (projects: [Project], health: ProviderHealth.Observation) {
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: root),
                                                                  includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        cacheLock.lock(); defer { cacheLock.unlock() }
        var seen: [String: (modified: Date, records: [LevelDB.Record]?)] = [:]
        for url in files where LevelDB.fileExtensions.contains(url.pathExtension) {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if let hit = cache[url.path], hit.modified == modified { seen[url.path] = hit; continue }
            // Compaction may delete a file between the listing and the read; that's not a failure.
            guard let data = FileManager.default.contents(atPath: url.path) else { continue }
            let records = try? LevelDB.records(in: [UInt8](data), fileExtension: url.pathExtension).filter { isHistoryKey($0.key) }
            seen[url.path] = (modified, records)
        }
        cache = seen
        let readable = seen.values.compactMap(\.records)
        guard !seen.isEmpty else { return ([], .init(outcome: .noData)) }
        guard !readable.isEmpty else { return ([], .init(outcome: .broken(.decodeFailed), filesSeen: seen.count)) }
        return projects(from: readable.flatMap { $0 }, filesSeen: seen.count, isPartial: readable.count < seen.count)
    }

    private static func isHistoryKey(_ key: [UInt8]) -> Bool {
        Data(key).range(of: Data(historyKeyMarker)) != nil
    }

    /// No history at all is `noData`: Claude clears it, so it doesn't mean the format changed. Unless
    /// some file was unreadable (`isPartial`): the history may be in there.
    private static func projects(from records: [LevelDB.Record], filesSeen: Int, isPartial: Bool) -> (projects: [Project], health: ProviderHealth.Observation) {
        let current = Dictionary(records.map { ($0.key, $0) }, uniquingKeysWith: { $1.sequence > $0.sequence ? $1 : $0 })
        let histories = current.values.compactMap(\.value)
        guard !histories.isEmpty else {
            return ([], isPartial ? .init(outcome: .broken(.decodeFailed), filesSeen: filesSeen) : .init(outcome: .noData))
        }
        let parsed = histories.compactMap(parse)
        guard !parsed.isEmpty else { return ([], .init(outcome: .broken(.decodeFailed), filesSeen: filesSeen)) }
        let visits = parsed.flatMap { $0 }
        let projects = visits.compactMap(\.project)
        let isMissingFields = projects.isEmpty && visits.contains { $0.title == nil || $0.at == nil }
        return (projects, .init(outcome: isMissingFields ? .broken(.missingField) : .ok, filesSeen: filesSeen, parsed: projects.count))
    }

    private struct Visit: Decodable {
        let key: String?
        let title: String?
        /// Milliseconds since 1970.
        let at: Double?

        private enum CodingKeys: CodingKey { case key, title, at }

        /// A field of another type reads as absent, so one odd page can't fail the whole list.
        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            key = try? c?.decode(String.self, forKey: .key)
            title = try? c?.decode(String.self, forKey: .title)
            at = try? c?.decode(Double.self, forKey: .at)
        }

        var projectID: String? {
            guard let key, key.hasPrefix(entryKeyPrefix) else { return nil }
            let id = String(key.dropFirst(entryKeyPrefix.count))
            return id.hasPrefix(idPrefix) && !id.hasPrefix(pendingIDPrefix) ? id : nil
        }

        var project: Project? {
            guard let id = projectID, let title, !title.isEmpty, let at else { return nil }
            return Project(id: id, title: title, lastOpened: Date(timeIntervalSince1970: at / 1000))
        }
    }

    /// The project visits in one history value (JSON as UTF-16), or nil if it isn't one.
    private static func parse(_ value: [UInt8]) -> [Visit]? {
        guard let json = String(bytes: value, encoding: .utf16LittleEndian),
              let visits = try? JSONDecoder().decode([Visit].self, from: Data(json.utf8)) else { return nil }
        let isUnknownShape = !visits.isEmpty && visits.allSatisfy { $0.key == nil }
        return isUnknownShape ? nil : visits.filter { $0.projectID != nil }
    }

    // MARK: Opening

    static func url(for id: String) -> URL? {
        var c = URLComponents()
        c.scheme = "claude"
        c.host = "code"
        c.path = "/project/\(id)"
        return c.url
    }

    private static func open(_ id: String) {
        guard let url = url(for: id) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Beam's own copy of the names, in Beam's Application Support folder, so a project stays
    /// listed after Claude drops it from its history.
    private enum SavedProjects {
        private static let path = NSHomeDirectory() + "/Library/Application Support/Beam/claude-projects.json"

        static func read() -> [Project] {
            FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode([Project].self, from: $0) } ?? []
        }

        static func write(_ projects: [Project]) {
            guard let data = try? JSONEncoder().encode(projects) else { return }
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
