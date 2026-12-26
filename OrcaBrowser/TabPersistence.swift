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
}

nonisolated struct SavedPeek: Codable, Sendable {
    var url: URL
    var currentURL: URL?
    var title: String?
}

/// Where open and archived tabs are kept: Application Support. Tests point
/// it at a folder of their own.
nonisolated enum StorageRoot {
    #if DEBUG
    nonisolated(unsafe) static var testing: URL?
    static var url: URL { testing ?? .applicationSupportDirectory }
    /// Disk operations tests make fail.
    nonisolated(unsafe) static var fault: (@Sendable (DiskOperation, URL) -> Bool)?
    #else
    static var url: URL { .applicationSupportDirectory }
    #endif

    nonisolated enum DiskOperation: Sendable { case read, write, move }

    static func fails(_ operation: DiskOperation, _ url: URL) -> Bool {
        #if DEBUG
        fault?(operation, url) == true
        #else
        false
        #endif
    }
}

/// A file read where only a file that is certainly not there counts as
/// missing. `fileExists` can say no when it merely can't tell (its data
/// protected, say), so it is never asked first.
nonisolated enum DiskRead {
    case missing
    case data(Data)
    case failed(any Error)

    init(_ url: URL) {
        do {
            if StorageRoot.fails(.read, url) { throw CocoaError(.fileReadUnknown) }
            self = .data(try Data(contentsOf: url))
        } catch {
            self = Self.isNotFound(error) ? .missing : .failed(error)
        }
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map {
            $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOENT)
        } ?? false
    }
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
///
/// Blank tabs aren't saved; there's nothing in them to keep.
/// A session.json that can't be read is moved aside with its folder, as
/// `Tabs.unreadable-…`, rather than replaced.
/// Closed and auto-archived tabs go to a second folder, ArchivedTabs, laid
/// out the same way, with `archive.json` holding the list.
@MainActor
enum TabPersistence {
    nonisolated private static var directory: URL { StorageRoot.url.appending(path: "Tabs", directoryHint: .isDirectory) }

    nonisolated struct Startup: Sendable {
        var tabs: [SavedTab] = []
        var selectedID: UUID?
        var splits: [TabSplit] = []
        var files: Set<String> = []
        var archived: [ArchivedTab] = []
        /// Something couldn't be read just now; see `retryUnreadable`.
        var retryNeeded = false
    }

    /// What a retry could read of what was unreadable at launch.
    nonisolated struct Recovery: Sendable {
        /// The session, its tabs and files; nil if it still can't be read.
        var session: Startup?
        /// The archive list; nil if it still can't be read.
        var archived: [ArchivedTab]?
        var stillUnreadable = false
    }

    static func loadStartup() async -> Startup {
        await withCheckedContinuation { continuation in
            queue.async {
                var result = Startup()
                let sessionFile = directory.appending(path: "session.json")
                // Each launch tries an unreadable session again.
                sessionBlock = nil
                archiveReadFailed = false
                archiveList = nil
                keptInArchive = []
                switch DiskRead(sessionFile) {
                case .missing:
                    break
                case .data(let data):
                    if let session = try? JSONDecoder().decode(SavedSession.self, from: data) {
                        result.tabs = session.tabs
                        result.selectedID = session.selectedID
                        result.splits = session.splits ?? []
                    } else {
                        setAsideUnreadableSession()
                    }
                case .failed:
                    // Not readable just now (its data protected, a disk
                    // error): left exactly as it is until a retry reads it.
                    sessionBlock = .readFailed
                    result.retryNeeded = true
                }
                result.files = Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? [])
                if let archived = try? TabArchive.shared.loadSettingAsideUnreadable() {
                    result.archived = migrateClosedTabs(into: archived)
                } else {
                    // Left as it is, and never written over, until a retry
                    // reads it.
                    archiveReadFailed = true
                    result.retryNeeded = true
                }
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
    /// A session on disk that mustn't be replaced (so nothing is pruned):
    /// one that couldn't be read, until a retry does, or a corrupt one that
    /// couldn't be moved aside, until the next launch tries again.
    /// Only touched on `queue`.
    nonisolated(unsafe) private static var sessionBlock: SessionBlock?
    nonisolated private enum SessionBlock { case readFailed, notMovedAside }
    /// An archive list that couldn't be read: none is written (so no
    /// archived files are removed) until a retry reads it. Only touched on
    /// `queue`.
    nonisolated(unsafe) private static var archiveReadFailed = false
    /// The archive list as the app last gave it. Only touched on `queue`.
    nonisolated(unsafe) private static var archiveList: [ArchivedTab]?
    /// Tabs reopened from the archive (by Undo or from the Archive) while
    /// no session listing them was on disk. Every archive list written
    /// keeps them until one is. Only touched on `queue`.
    nonisolated(unsafe) private static var keptInArchive: [ArchivedTab] = []

    /// One piece of disk work, prepared on the main thread and run on `queue`.
    nonisolated private enum Write: @unchecked Sendable {
        /// A tab's (or its held link's) history.
        case state(Data, URL, owner: UUID, isPeek: Bool)
        case session(SavedSession, URL)
        case jpeg(UIImage, URL)
        case png(UIImage, URL)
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
            lastOpenedAt: tab.lastOpenedAt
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
                writes.append(.state(state, file(tab.id, "state"), owner: tab.id, isPeek: false))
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
                    writes.append(.state(state, file(tab.id, "peek.state"), owner: tab.id, isPeek: true))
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
            let unwrittenStates = perform(writes)
            // Files are only let go once a session without them is on disk;
            // after a failed write the old one still lists them, and the next
            // save that lands prunes them instead.
            if !sessionWriteFailed {
                heldFiles.subtract(keep)
                removeFiles(in: directory, except: keep.union(heldFiles), peeks: peeks.union(heldFiles))
                releaseKeptInArchive(listed: keep)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // On disk now, unless a newer picture took its place.
                    for (url, image) in pictures where unwrittenPictures[url] === image {
                        unwrittenPictures[url] = nil
                    }
                    // Histories that didn't make it are written by the next
                    // save, unless a newer one is already on its way.
                    for (owner, isPeek, data) in unwrittenStates {
                        if isPeek {
                            if writtenPeekStates[owner] == data { writtenPeekStates[owner] = nil }
                        } else if writtenStates[owner] == data {
                            writtenStates[owner] = nil
                        }
                    }
                    application.endBackgroundTask(backgroundTask)
                }
            }
        }
    }

    /// Returns the histories that couldn't be written.
    nonisolated private static func perform(_ writes: [Write]) -> [(owner: UUID, isPeek: Bool, data: Data)] {
        var unwrittenStates: [(owner: UUID, isPeek: Bool, data: Data)] = []
        for write in writes {
            switch write {
            case .session(let session, let url):
                sessionWriteFailed = sessionBlock != nil || !writeFile(try? JSONEncoder().encode(session), to: url)
            case .state(let data, let url, let owner, let isPeek):
                if !writeFile(data, to: url) { unwrittenStates.append((owner, isPeek, data)) }
            case .jpeg(let image, let url):
                writeFile(image.jpegData(compressionQuality: 0.8), to: url)
            case .png(let image, let url):
                writeFile(image.pngData(), to: url)
            }
        }
        return unwrittenStates
    }

    /// Writes `data` to `url` atomically; false if it isn't there.
    @discardableResult
    nonisolated private static func writeFile(_ data: Data?, to url: URL) -> Bool {
        guard let data, !StorageRoot.fails(.write, url) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    #if DEBUG
    /// Tests make chosen disk operations fail. Set on `queue`.
    typealias DiskOperation = StorageRoot.DiskOperation

    static func injectFaultsForTesting(_ fails: (@Sendable (DiskOperation, URL) -> Bool)?) {
        queue.sync { StorageRoot.fault = fails }
    }

    static func failWritesForTesting(_ fails: (@Sendable (URL) -> Bool)?) {
        injectFaultsForTesting(fails.map { fails in { $0 == .write && fails($1) } })
    }

    /// Keeps tabs and the archive in `root` (nil: back to the real folder),
    /// once the disk work queued so far is done, starting with a clean slate.
    static func useStorageRootForTesting(_ root: URL?) {
        queue.sync {
            StorageRoot.testing = root
            sessionWriteFailed = false
            sessionBlock = nil
            archiveReadFailed = false
            heldFiles = []
            archiveList = nil
            keptInArchive = []
        }
    }

    /// Returns once the disk work queued so far, and what it hands back to
    /// the main thread, is done.
    static func waitForDiskForTesting() async {
        await withCheckedContinuation { continuation in
            queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }
    #endif

    /// A session that reads but can't be decoded starts the tabs afresh, but
    /// saving must not replace it or prune the files it lists. The whole folder is
    /// renamed out of the way (each time to a name of its own), so the next
    /// save starts a new one.
    nonisolated private static func setAsideUnreadableSession() {
        let stamp = Int(Date.now.timeIntervalSince1970)
        let aside = directory.deletingLastPathComponent()
            .appending(path: "Tabs.unreadable-\(stamp)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        if StorageRoot.fails(.move, directory) || (try? FileManager.default.moveItem(at: directory, to: aside)) == nil {
            sessionBlock = .notMovedAside
        }
    }

    /// Reads again what couldn't be read at launch. The session stays
    /// unwritten until `resumeSessionSaving`, once its tabs have joined the
    /// open ones.
    static func retryUnreadable() async -> Recovery {
        await withCheckedContinuation { continuation in
            queue.async {
                var recovery = Recovery()
                if sessionBlock == .readFailed {
                    switch DiskRead(directory.appending(path: "session.json")) {
                    case .missing:
                        recovery.session = Startup()
                    case .data(let data):
                        if let session = try? JSONDecoder().decode(SavedSession.self, from: data) {
                            var read = Startup()
                            read.tabs = session.tabs
                            read.selectedID = session.selectedID
                            read.splits = session.splits ?? []
                            recovery.session = read
                        } else {
                            // Corrupt after all. Its folder now holds the new
                            // tabs' files too, so it is left for the next
                            // launch to set aside.
                            sessionBlock = .notMovedAside
                        }
                    case .failed:
                        break
                    }
                    recovery.session?.files = Set((try? FileManager.default.contentsOfDirectory(
                        atPath: directory.path(percentEncoded: false))) ?? [])
                }
                if archiveReadFailed {
                    recovery.archived = try? TabArchive.shared.loadSettingAsideUnreadable()
                }
                recovery.stillUnreadable = (sessionBlock == .readFailed && recovery.session == nil)
                    || (archiveReadFailed && recovery.archived == nil)
                continuation.resume(returning: recovery)
            }
        }
    }

    /// The recovered archive is the app's list now, `list`. It is written,
    /// without entries for `dropping`, tabs open since, whose archived files go.
    static func resumeArchiveSaving(_ list: [ArchivedTab], dropping: [UUID]) {
        queue.async {
            archiveReadFailed = false
            guard (try? saveArchive(list)) != nil else { return }
            for id in dropping { removeArchivedFiles(of: id) }
        }
    }

    /// The recovered tabs are among the open ones: the next save may
    /// replace the session.
    static func resumeSessionSaving() {
        queue.async { if sessionBlock == .readFailed { sessionBlock = nil } }
    }

    // MARK: - Archived tabs

    /// "Close All", now gone, kept tabs in a folder of their own. They move
    /// to the archive, as closed tabs, and the folder goes once it's saved.
    nonisolated private static func migrateClosedTabs(into archived: [ArchivedTab]) -> [ArchivedTab] {
        let folder = StorageRoot.url.appending(path: "ClosedTabs", directoryHint: .isDirectory)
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
        queue.async { try? saveArchive(list) }
    }

    /// Writes the archive list, with any reopened tab it must still keep.
    /// Only on `queue`.
    nonisolated private static func saveArchive(_ list: [ArchivedTab]) throws {
        try ensureArchiveIsWritable()
        archiveList = list
        let listed = Set(list.map(\.id))
        try TabArchive.shared.save(list + keptInArchive.filter { !listed.contains($0.id) })
    }

    nonisolated private static func ensureArchiveIsWritable() throws {
        if archiveReadFailed { throw CocoaError(.fileWriteNoPermission) }
    }

    /// A session listing reopened tabs is on disk (`listed` are its tabs),
    /// so the archive can let go of them. Only on `queue`.
    nonisolated private static func releaseKeptInArchive(listed: Set<UUID>) {
        guard let list = archiveList, !keptInArchive.isEmpty else { return }
        let inList = Set(list.map(\.id))
        // A tab closed again since is in the list itself.
        let released = keptInArchive.filter { listed.contains($0.id) || inList.contains($0.id) }
        guard !released.isEmpty else { return }
        let releasedIDs = Set(released.map(\.id))
        keptInArchive.removeAll { releasedIDs.contains($0.id) }
        guard (try? saveArchive(list)) != nil else {
            keptInArchive += released
            return
        }
        for id in releasedIDs where !inList.contains(id) { removeArchivedFiles(of: id) }
    }

    /// The archive keeps a reopened tab until a session that lists it is
    /// saved. Only on `queue`.
    nonisolated private static func keepInArchive(_ entry: ArchivedTab, list: [ArchivedTab]) {
        archiveList = list
        keptInArchive.removeAll { $0.id == entry.id }
        keptInArchive.append(entry)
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
        let histories = histories(of: archiving, in: destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        save(tabs: tabs, selectedID: selectedID, splits: splits)
        try queue.sync {
            try ensureArchiveIsWritable()
            try copyFiles(of: ids, from: source, to: destination)
            try writeHistories(histories)
            try saveArchive(list)
        }
    }

    /// The current histories of tabs being archived (and of their held
    /// links). They go straight into the archive as well, so a failed write
    /// to Tabs can't leave it an older one.
    private static func histories(of archiving: [Tab], in destination: URL) -> [(Data, URL)] {
        archiving.flatMap { tab in
            [(tab.interactionStateForSaving, "state"), (tab.peek?.tab.interactionStateForSaving, "peek.state")]
                .compactMap { state, ext in state.map { ($0, destination.appending(path: "\(tab.id.uuidString).\(ext)")) } }
        }
    }

    nonisolated private static func writeHistories(_ histories: [(Data, URL)]) throws {
        for (data, url) in histories where !writeFile(data, to: url) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
        }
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
        let histories = histories(of: archiving, in: destination)
        let application = UIApplication.shared
        let backgroundTask = application.beginBackgroundTask(withName: "Archive closed tabs")
        save(tabs: tabs, selectedID: selectedID, splits: splits)
        queue.async {
            var succeeded = true
            do {
                try ensureArchiveIsWritable()
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                try copyFiles(of: ids, from: source, to: destination)
                try writeHistories(histories)
                try saveArchive(list)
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
    static func removeArchivedInBackground(_ entry: ArchivedTab, list: [ArchivedTab]) {
        queue.async {
            // Undo's tab must be in a saved session before the archive lets
            // go of it. If that failed, the archive keeps it until one is
            // (startup prefers the archive). If the list can't be written it
            // still names the tab, so its files must stay.
            if sessionWriteFailed {
                keepInArchive(entry, list: list)
            } else if (try? saveArchive(list)) != nil {
                removeArchivedFiles(of: entry.id)
            }
        }
    }

    /// Forgets an archived tab, now that the archive is `list` without it.
    /// A tab just reopened from it is only let go once the session that
    /// lists it is on disk; otherwise the archive keeps it, as for Undo.
    static func removeArchived(_ entry: ArchivedTab, list: [ArchivedTab], reopened: Bool = false) throws {
        try queue.sync {
            if reopened, sessionWriteFailed {
                keepInArchive(entry, list: list)
                return
            }
            try saveArchive(list)
            queue.async { removeArchivedFiles(of: entry.id) }
        }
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
