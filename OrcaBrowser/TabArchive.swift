import Foundation

nonisolated struct ArchivedTab: Codable, Identifiable, Sendable {
    /// Why the tab is here: you closed it, or it sat idle long enough to be
    /// archived automatically.
    nonisolated enum Reason: String, Codable, Sendable {
        case closed, inactive
    }

    var tab: SavedTab
    var archivedAt: Date
    var reason: Reason = .inactive

    var id: UUID { tab.id }
    var title: String { tab.title.flatMap { $0.isEmpty ? nil : $0 } ?? tab.url?.host() ?? "Untitled Tab" }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || title.localizedStandardContains(query)
            || (tab.url?.absoluteString.localizedStandardContains(query) ?? false)
    }
}

extension ArchivedTab {
    /// Entries saved before closed tabs were archived have no reason; they
    /// were all archived for inactivity.
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tab = try container.decode(SavedTab.self, forKey: .tab)
        archivedAt = try container.decode(Date.self, forKey: .archivedAt)
        reason = try container.decodeIfPresent(Reason.self, forKey: .reason) ?? .inactive
    }
}

nonisolated struct TabArchive: Sendable {
    static var shared: TabArchive { TabArchive(directory: StorageRoot.url.appending(path: "ArchivedTabs", directoryHint: .isDirectory)) }
    let directory: URL

    private var listFile: URL { directory.appending(path: "archive.json") }

    func load() throws -> [ArchivedTab] {
        switch DiskRead(listFile) {
        case .missing: return []
        case .data(let data): return try JSONDecoder().decode([ArchivedTab].self, from: data)
        case .failed(let error): throw error
        }
    }

    func save(_ entries: [ArchivedTab]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: listFile, options: .atomic)
    }

    /// Like `load`, but a list that reads yet can't be decoded is renamed
    /// out of the way instead of being overwritten by the next save, and the
    /// archive starts empty. One that can't be read just now is left alone,
    /// and this throws.
    func loadSettingAsideUnreadable() throws -> [ArchivedTab] {
        let data: Data
        switch DiskRead(listFile) {
        case .missing: return []
        case .failed(let error): throw error
        case .data(let read): data = read
        }
        do {
            return try JSONDecoder().decode([ArchivedTab].self, from: data)
        } catch {
            // Each one gets its own name, so an earlier one is never lost.
            let stamp = Int(Date.now.timeIntervalSince1970)
            let aside = directory.appending(path: "archive.unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json")
            if (try? FileManager.default.moveItem(at: listFile, to: aside)) == nil {
                // Keep a copy at least, before a save replaces the original.
                try? FileManager.default.copyItem(at: listFile, to: aside)
            }
            return []
        }
    }
}
