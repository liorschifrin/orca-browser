import UIKit

/// What we remember about one tab between launches. The heavier things (the
/// card's picture, the icon, the web view's history) live in files beside it.
nonisolated struct SavedTab: Codable, Sendable {
    var id: UUID
    var url: URL?
    var title: String?
    var recency: Int
    var searchText: String? = nil
    var searchProviderID: String? = nil
    var peek: SavedPeek? = nil
    var lastOpenedAt: Date? = nil
    var keepsOffline: Bool? = nil
}

nonisolated struct SavedPeek: Codable, Sendable {
    var url: URL
    var currentURL: URL?
    var title: String?
}

nonisolated private struct SavedSession: Codable, Sendable {
    var tabs: [SavedTab]
    var selectedID: UUID?
    /// Missing in sessions saved before tabs could share the screen.
    var splits: [TabSplit]?
}

/// Saves open tabs to disk and brings them back at launch.
///
/// Everything goes in one folder inside Application Support (private to the
/// app, backed up, never cleared by iOS):
///
///     Tabs/session.json     the list of tabs and which one was current
///     Tabs/<id>.state       the web view's back/forward list + scroll position
///     Tabs/<id>.peek.state  the held link's web view state, when open
///     Tabs/<id>.peek.jpg    the held link's page picture
///     Tabs/<id>.jpg         the card's picture
///     Tabs/<id>.png         the site's icon
///     Tabs/<id>.offline-*   pages saved with Save Offline (see `OfflinePages`)
///
/// Blank tabs aren't saved; there's nothing in them to keep.
/// Closed and auto-archived tabs go to a second folder, ArchivedTabs, laid
/// out the same way, with `archive.json` holding the list.
@MainActor
enum TabPersistence {
    nonisolated private static let directory = URL.applicationSupportDirectory.appending(path: "Tabs", directoryHint: .isDirectory)

    nonisolated struct Startup: Sendable {
        var tabs: [SavedTab] = []
        var selectedID: UUID?
        var splits: [TabSplit] = []
        var files: Set<String> = []
        var archived: [ArchivedTab] = []
    }

    static func loadStartup() async -> Startup {
        await withCheckedContinuation { continuation in
            queue.async {
                var result = Startup()
                if let data = try? Data(contentsOf: directory.appending(path: "session.json")),
                   let session = try? JSONDecoder().decode(SavedSession.self, from: data) {
                    result.tabs = session.tabs
                    result.selectedID = session.selectedID
                    result.splits = session.splits ?? []
                }
                result.files = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? [])
                result.archived = migrateClosedTabs(into: TabArchive.shared.loadSettingAsideUnreadable())
                // Quitting partway through archiving can leave a tab in both
                // lists. It was on its way out, so the archive keeps it.
                let archivedIDs = Set(result.archived.map(\.id))
                result.tabs.removeAll { archivedIDs.contains($0.id) }
                continuation.resume(returning: result)
            }
        }
    }

    static func restoreRecord(_ saved: SavedTab, files: Set<String>) -> Tab {
        let hasSnapshot = files.contains("\(saved.id.uuidString).jpg")
        let peekHasSnapshot = files.contains("\(saved.id.uuidString).peek.jpg")
        let tab = Tab(restoring: saved, hasSnapshot: hasSnapshot, favicon: nil, peekHasSnapshot: peekHasSnapshot)
        if hasSnapshot { writtenSnapshots[tab.id] = tab.snapshotRevision }
        if let peek = tab.peek?.tab, peekHasSnapshot { writtenPeekSnapshots[tab.id] = peek.snapshotRevision }
        return tab
    }

    /// Revisions already on disk, so unchanged pictures aren't re-encoded.
    private static var writtenSnapshots: [UUID: Int] = [:]
    private static var writtenPeekSnapshots: [UUID: Int] = [:]
    private static var writtenFavicons: [UUID: Int] = [:]
    /// History blobs already on disk, so unchanged ones aren't rewritten.
    private static var writtenStates: [UUID: Data] = [:]
    private static var writtenPeekStates: [UUID: Data] = [:]
    /// Pictures handed to `queue` that aren't on disk yet. Readers check here
    /// first, so they never get the file's older contents.
    private static var unwrittenPictures: [URL: UIImage] = [:]

    /// Encoding pictures and writing files happens here, in order, so saving
    /// never holds up the main thread (and so never drops frames).
    private static let queue = DispatchQueue(label: "TabPersistence", qos: .utility)
    /// Tabs whose archiving failed: their files stay put until a save lists
    /// the tab again. Only touched on `queue`.
    nonisolated(unsafe) private static var heldFiles: Set<UUID> = []
    /// Whether the latest session write failed. Only touched on `queue`.
    nonisolated(unsafe) private static var sessionWriteFailed = false

    /// One piece of disk work, prepared on the main thread and run on `queue`.
    nonisolated private enum Write: @unchecked Sendable {
        case data(Data, URL)
        case session(SavedSession, URL)
        case jpeg(UIImage, URL)
        case png(UIImage, URL)
    }

    /// Where a tab saved with Save Offline keeps a page. Filed under the tab,
    /// so its copies go wherever the tab's files go, and are deleted with them
    /// when it's closed.
    nonisolated static func keptOfflineFile(for id: UUID, _ name: String) -> URL {
        directory.appending(path: "\(id.uuidString).offline-\(name)")
    }

    nonisolated static func keptOfflineFiles(for id: UUID) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix("\(id.uuidString).offline-") }.map { directory.appending(path: $0) }
    }

    /// Every tab's Save Offline pages: open tabs', closed-all tabs' and
    /// archived tabs'.
    nonisolated static func allKeptOfflineFiles() -> [URL] {
        let closed = URL.applicationSupportDirectory.appending(path: "ClosedTabs", directoryHint: .isDirectory)
        let archived = URL.applicationSupportDirectory.appending(path: "ArchivedTabs", directoryHint: .isDirectory)
        return [directory, closed, archived].flatMap { folder in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            return names.filter { $0.contains(".offline-") }.map { folder.appending(path: $0) }
        }
    }

    private static func file(_ id: UUID, _ ext: String) -> URL {
        directory.appending(path: "\(id.uuidString).\(ext)")
    }

    /// The picture file for a tab (a held link's page is filed under the tab
    /// it belongs to).
    static func snapshotFile(for tab: Tab) -> URL {
        file(tab.fileOwner.id, tab.fileOwner.isPeek ? "peek.jpg" : "jpg")
    }

    private static func stateFile(for tab: Tab) -> URL {
        file(tab.fileOwner.id, tab.fileOwner.isPeek ? "peek.state" : "state")
    }

    private static func savedTab(_ tab: Tab) -> SavedTab {
        SavedTab(
            id: tab.id, url: tab.url, title: tab.title, recency: tab.recency,
            searchText: tab.searchText,
            searchProviderID: tab.searchProviderID,
            peek: tab.peek.map { SavedPeek(url: $0.url, currentURL: $0.tab.url, title: $0.tab.title) },
            lastOpenedAt: tab.lastOpenedAt,
            keepsOffline: tab.keepsOffline ? true : nil
        )
    }

    /// A tab from disk. Only what the tab list needs is read now; the picture
    /// and history are read when the tab is shown.
    private static func restoredTab(_ saved: SavedTab, snapshotRevision: Int? = nil) -> Tab {
        let fileManager = FileManager.default
        let hasSnapshot = fileManager.fileExists(atPath: file(saved.id, "jpg").path(percentEncoded: false))
        let peekHasSnapshot = fileManager.fileExists(atPath: file(saved.id, "peek.jpg").path(percentEncoded: false))
        let tab = Tab(
            restoring: saved,
            hasSnapshot: hasSnapshot,
            favicon: image(file(saved.id, "png")),
            peekHasSnapshot: peekHasSnapshot
        )
        if let snapshotRevision { tab.continueSnapshotRevisions(from: snapshotRevision) }
        // These files are already on disk, so the next save needn't write
        // them again.
        if hasSnapshot { writtenSnapshots[tab.id] = tab.snapshotRevision }
        if let peekTab = tab.peek?.tab, peekHasSnapshot {
            writtenPeekSnapshots[tab.id] = peekTab.snapshotRevision
        }
        if tab.favicon != nil { writtenFavicons[tab.id] = tab.faviconRevision }
        return tab
    }

    /// A tab's picture, read back from disk (or from a save still under way).
    static func loadSnapshot(for tab: Tab) -> UIImage? {
        guard !tab.isIncognito else { return nil }
        let url = snapshotFile(for: tab)
        return unwrittenPictures[url] ?? image(url)
    }

    /// Memory-only lookup: thumbnail callers must never synchronously read a JPEG.
    static func pendingSnapshot(for tab: Tab) -> UIImage? {
        unwrittenPictures[snapshotFile(for: tab)]
    }

    static func readInteractionState(for tab: Tab) async -> Data? {
        guard !tab.isIncognito else { return nil }
        let file = stateFile(for: tab)
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: file) }.value
        guard !Task.isCancelled else { return nil }
        if tab.fileOwner.isPeek { writtenPeekStates[tab.fileOwner.id] = data }
        else { writtenStates[tab.fileOwner.id] = data }
        return data
    }

    static func save(tabs: [Tab], selectedID: Tab.ID, splits: [TabSplit] = []) {
        let saved = tabs.filter { !$0.isBlank && !$0.isIncognito }
        var writes: [Write] = []

        // The selected tab may be a private one, which is never saved.
        let session = SavedSession(tabs: saved.map(savedTab), selectedID: saved.first(where: { $0.id == selectedID })?.id
            ?? saved.max(by: { $0.recency < $1.recency })?.id,
            splits: splits.filter { split in saved.filter { split.contains($0.id) }.count == 2 })
        writes.append(.session(session, directory.appending(path: "session.json")))

        for tab in saved {
            if let state = tab.interactionStateForSaving, writtenStates[tab.id] != state {
                writes.append(.data(state, file(tab.id, "state")))
                writtenStates[tab.id] = state
            }
            if let image = tab.snapshot, writtenSnapshots[tab.id] != tab.snapshotRevision {
                writes.append(.jpeg(image, file(tab.id, "jpg")))
                writtenSnapshots[tab.id] = tab.snapshotRevision
            }
            if let icon = tab.favicon, writtenFavicons[tab.id] != tab.faviconRevision {
                writes.append(.png(icon, file(tab.id, "png")))
                writtenFavicons[tab.id] = tab.faviconRevision
            }
            if let peekTab = tab.peek?.tab {
                if let state = peekTab.interactionStateForSaving, writtenPeekStates[tab.id] != state {
                    writes.append(.data(state, file(tab.id, "peek.state")))
                    writtenPeekStates[tab.id] = state
                }
                if let image = peekTab.snapshot, writtenPeekSnapshots[tab.id] != peekTab.snapshotRevision {
                    writes.append(.jpeg(image, file(tab.id, "peek.jpg")))
                    writtenPeekSnapshots[tab.id] = peekTab.snapshotRevision
                }
            } else {
                // Its files are deleted below.
                writtenPeekStates[tab.id] = nil
                writtenPeekSnapshots[tab.id] = nil
            }

            // Pictures of tabs nobody is looking at needn't stay in memory
            // once they're saved. (Each one is ~5 MB decoded.)
            if !tab.isLoaded, tab.id != selectedID {
                if writtenSnapshots[tab.id] == tab.snapshotRevision { tab.releaseSnapshot() }
                if let peekTab = tab.peek?.tab, !peekTab.isLoaded,
                   writtenPeekSnapshots[tab.id] == peekTab.snapshotRevision {
                    peekTab.releaseSnapshot()
                }
            }
        }
        let keep = Set(saved.map(\.id))
        let peeks = Set(saved.filter { $0.peek != nil }.map(\.id))
        // Forget closed tabs; their files are deleted below.
        writtenSnapshots = writtenSnapshots.filter { keep.contains($0.key) }
        writtenPeekSnapshots = writtenPeekSnapshots.filter { keep.contains($0.key) }
        writtenFavicons = writtenFavicons.filter { keep.contains($0.key) }
        writtenStates = writtenStates.filter { keep.contains($0.key) }
        writtenPeekStates = writtenPeekStates.filter { keep.contains($0.key) }

        var pictures: [(URL, UIImage)] = []
        for case .jpeg(let image, let url) in writes {
            unwrittenPictures[url] = image
            pictures.append((url, image))
        }

        // iOS may suspend the app right after it leaves the foreground; ask
        // for a little time so the files get written.
        let application = UIApplication.shared
        let backgroundTask = application.beginBackgroundTask(withName: "Save tabs")
        let directory = directory
        queue.async {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            perform(writes)
            heldFiles.subtract(keep)
            removeFiles(in: directory, except: keep.union(heldFiles), peeks: peeks.union(heldFiles))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // On disk now, unless a newer picture took its place.
                    for (url, image) in pictures where unwrittenPictures[url] === image {
                        unwrittenPictures[url] = nil
                    }
                    application.endBackgroundTask(backgroundTask)
                }
            }
        }
    }

    nonisolated private static func perform(_ writes: [Write]) {
        for write in writes {
            switch write {
            case .session(let session, let url):
                sessionWriteFailed = (try? JSONEncoder().encode(session).write(to: url, options: .atomic)) == nil
            case .data(let data, let url):
                try? data.write(to: url, options: .atomic)
            case .jpeg(let image, let url):
                try? image.jpegData(compressionQuality: 0.8)?.write(to: url, options: .atomic)
            case .png(let image, let url):
                try? image.pngData()?.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Archived tabs

    /// "Close All", now gone, kept tabs in a folder of their own. They move
    /// to the archive, as closed tabs, and the folder goes once it's saved.
    nonisolated private static func migrateClosedTabs(into archived: [ArchivedTab]) -> [ArchivedTab] {
        let folder = URL.applicationSupportDirectory.appending(path: "ClosedTabs", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return archived }
        let listFile = folder.appending(path: "session.json")
        let stashed: [SavedTab]
        if FileManager.default.fileExists(atPath: listFile.path(percentEncoded: false)) {
            // An unreadable stash is left alone rather than thrown away.
            guard let data = try? Data(contentsOf: listFile),
                  let list = try? JSONDecoder().decode([SavedTab].self, from: data) else { return archived }
            stashed = list
        } else {
            stashed = []
        }
        let known = Set(archived.map(\.id))
        let moving = stashed.filter { !known.contains($0.id) }
        let now = Date.now
        let list = archived + moving.map { ArchivedTab(tab: $0, archivedAt: now, reason: .closed) }
        if !moving.isEmpty {
            let ids = Set(moving.map(\.id))
            do {
                try FileManager.default.createDirectory(at: TabArchive.shared.directory, withIntermediateDirectories: true)
                // Close All listed tabs before moving their files, so an
                // interrupted one left some in Tabs. Those first; the stash's
                // own copies win.
                if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
                    try copyFiles(of: ids, from: directory, to: TabArchive.shared.directory)
                }
                try copyFiles(of: ids, from: folder, to: TabArchive.shared.directory)
                try TabArchive.shared.save(list)
            } catch {
                return archived
            }
        }
        try? FileManager.default.removeItem(at: folder)
        return list
    }

    /// Writes the archive list on `queue`, after any list queued before it.
    static func saveArchiveListInBackground(_ list: [ArchivedTab]) {
        queue.async { try? TabArchive.shared.save(list) }
    }

    static func archivedEntry(for tab: Tab, at date: Date, reason: ArchivedTab.Reason) -> ArchivedTab {
        ArchivedTab(tab: savedTab(tab), archivedAt: date, reason: reason)
    }

    /// Files `archiving` in the archive, which is now `list`. They are copied
    /// only after the writes `save` just queued, so the copies are current.
    /// Throws, with nothing archived, if the list can't be written.
    static func archive(
        _ archiving: [Tab], among tabs: [Tab], selectedID: Tab.ID, splits: [TabSplit], list: [ArchivedTab]
    ) throws {
        let ids = Set(archiving.map(\.id))
        let (source, destination) = (directory, TabArchive.shared.directory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        save(tabs: tabs, selectedID: selectedID, splits: splits)
        try queue.sync { try copyFiles(of: ids, from: source, to: destination) }
        try TabArchive.shared.save(list)
    }

    /// The same without waiting for the disk, for closing a card, which must
    /// stay instant. Everything is ordered on `queue`, so restoring the tab
    /// straight away finds its files.
    /// If the archive can't be written, the tabs' files are kept and
    /// `failed` runs, so the tabs can be put back.
    static func archiveInBackground(
        _ archiving: [Tab], among tabs: [Tab], selectedID: Tab.ID, splits: [TabSplit], list: [ArchivedTab],
        failed: @escaping @MainActor () -> Void
    ) {
        let ids = Set(archiving.map(\.id))
        let (source, destination) = (directory, TabArchive.shared.directory)
        let application = UIApplication.shared
        let backgroundTask = application.beginBackgroundTask(withName: "Archive closed tabs")
        save(tabs: tabs, selectedID: selectedID, splits: splits)
        queue.async {
            var succeeded = true
            do {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try copyFiles(of: ids, from: source, to: destination)
                try TabArchive.shared.save(list)
            } catch {
                succeeded = false
                heldFiles.formUnion(ids)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !succeeded { failed() }
                    application.endBackgroundTask(backgroundTask)
                }
            }
        }
    }

    /// A tab whose archiving failed, back from its own (kept) files.
    static func reopen(_ saved: SavedTab, snapshotRevision: Int?) -> Tab {
        restoredTab(saved, snapshotRevision: snapshotRevision)
    }

    static func restoreArchived(_ entry: ArchivedTab) throws -> Tab {
        let (source, destination) = (TabArchive.shared.directory, directory)
        try queue.sync { try copyFiles(of: [entry.id], from: source, to: destination) }
        return restoredTab(entry.tab)
    }

    /// The same without holding up the main thread, for Undo: the tab is
    /// handed over once its files are back, after the archiving still
    /// queued. It keeps counting pictures from `snapshotRevision`, so its
    /// card shows the thumbnail it had, never an older one.
    static func restoreArchivedInBackground(
        _ entry: ArchivedTab, snapshotRevision: Int?,
        then finish: @escaping @MainActor (Tab?) -> Void
    ) {
        let (source, destination) = (TabArchive.shared.directory, directory)
        queue.async {
            let copied = (try? copyFiles(of: [entry.id], from: source, to: destination)) != nil
            // Until the tab is back in a save, no save may delete these.
            if copied { heldFiles.insert(entry.id) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    finish(copied ? restoredTab(entry.tab, snapshotRevision: snapshotRevision) : nil)
                }
            }
        }
    }

    /// Undo didn't take the tab back after all; its files can go.
    static func releaseFiles(of id: UUID) {
        queue.async { heldFiles.remove(id) }
    }

    /// Forgets an archived tab without waiting for the disk. The list is
    /// written on `queue`, after any list an archiving queued earlier.
    static func removeArchivedInBackground(_ id: UUID, list: [ArchivedTab]) {
        queue.async {
            // Undo's tab must be in a saved session before the archive lets
            // go of it. If that failed, the archive keeps it (startup prefers
            // the archive). If the list can't be written it still names the
            // tab, so its files must stay.
            guard !sessionWriteFailed else { return }
            if (try? TabArchive.shared.save(list)) != nil { removeArchivedFiles(of: id) }
        }
    }

    /// Forgets an archived tab, now that the archive is `list` without it.
    static func removeArchived(_ id: UUID, list: [ArchivedTab]) throws {
        queue.sync {}
        try TabArchive.shared.save(list)
        queue.async { removeArchivedFiles(of: id) }
    }

    nonisolated private static func removeArchivedFiles(of id: UUID) {
        let directory = TabArchive.shared.directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(id.uuidString + ".") {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    nonisolated private static func copyFiles(of ids: Set<UUID>, from source: URL, to destination: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: source.path(percentEncoded: false))
        for name in names {
            let stem = String(name.split(separator: ".", maxSplits: 1).first ?? "")
            guard let id = UUID(uuidString: stem), ids.contains(id) else { continue }
            let target = destination.appending(path: name)
            if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: source.appending(path: name), to: target)
        }
    }

    /// Reads the whole file up front. `UIImage(contentsOfFile:)` memory-maps it
    /// instead, which breaks ("mmapped file changed") when a later save
    /// replaces the file while the picture is still in use.
    nonisolated private static func image(_ url: URL) -> UIImage? {
        (try? Data(contentsOf: url)).flatMap(UIImage.init(data:))
    }

    /// Deletes files belonging to tabs that no longer exist, and held-link
    /// files of tabs whose held link has closed.
    nonisolated private static func removeFiles(in directory: URL, except keep: Set<UUID>, peeks: Set<UUID>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names where name != "session.json" {
            let parts = name.split(separator: ".", maxSplits: 1)
            guard let id = UUID(uuidString: String(parts.first ?? "")) else { continue }
            let isPeekFile = parts.count > 1 && parts[1].hasPrefix("peek.")
            if !keep.contains(id) || (isPeekFile && !peeks.contains(id)) {
                try? FileManager.default.removeItem(at: directory.appending(path: name))
            }
        }
    }
}
