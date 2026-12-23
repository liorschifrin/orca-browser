import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
@Suite(.serialized)
struct TabArchiveTests {
    private func entry(title: String? = "Example") -> ArchivedTab {
        ArchivedTab(tab: SavedTab(
            id: UUID(), url: URL(string: "https://example.com/article"), title: title, recency: 3,
            peek: SavedPeek(url: URL(string: "https://example.com/link")!, currentURL: nil, title: "Link"),
            lastOpenedAt: Date(timeIntervalSince1970: 1_800_000_000)
        ), archivedAt: Date(timeIntervalSince1970: 1_800_100_000))
    }

    @Test func archiveStoragePersistsTabMetadataAndRemovals() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = TabArchive(directory: directory)
        #expect(try storage.load().isEmpty)
        let first = entry()
        let second = entry(title: "Another page")
        try storage.save([first, second])
        let loaded = try storage.load()
        #expect(loaded.map(\.id) == [first.id, second.id])
        #expect(loaded.first?.tab.lastOpenedAt == first.tab.lastOpenedAt)
        #expect(loaded.first?.archivedAt == first.archivedAt)
        #expect(loaded.first?.tab.peek?.url == first.tab.peek?.url)
        try storage.save(loaded.filter { $0.id != first.id })
        #expect(try storage.load().map(\.id) == [second.id])
    }

    @Test func searchingMatchesTitleAndURL() {
        let archived = entry()
        #expect(archived.matches("  "))
        #expect(archived.matches("EXAMPLE"))
        #expect(archived.matches("article"))
        #expect(!archived.matches("unrelated"))
        #expect(entry(title: "").title == "example.com")
        #expect(entry(title: nil).title == "example.com")
    }

    @Test func invalidArchiveIsNotSilentlyTreatedAsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = TabArchive(directory: directory)
        try storage.save([entry()])
        try Data("invalid json".utf8).write(to: directory.appending(path: "archive.json"))
        #expect(throws: DecodingError.self) { try storage.load() }
    }

    @Test func entriesSavedBeforeClosingWasArchivedCountAsInactive() throws {
        let old = Data("""
        {"tab":{"id":"00000000-0000-0000-0000-000000000001","url":"https://example.com","recency":1},"archivedAt":0}
        """.utf8)
        #expect(try JSONDecoder().decode(ArchivedTab.self, from: old).reason == .inactive)
        var closed = entry()
        closed.reason = .closed
        let decoded = try JSONDecoder().decode(ArchivedTab.self, from: JSONEncoder().encode(closed))
        #expect(decoded.reason == .closed)
    }

    @Test func unreadableArchiveIsSetAsideAndTheArchiveStartsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = TabArchive(directory: directory)
        try storage.save([entry()])
        try Data("invalid json".utf8).write(to: directory.appending(path: "archive.json"))
        #expect(try storage.loadSettingAsideUnreadable().isEmpty)
        #expect(try storage.load().isEmpty)
        // A second unreadable list is set aside too, without replacing the first.
        try Data("also invalid".utf8).write(to: directory.appending(path: "archive.json"))
        #expect(try storage.loadSettingAsideUnreadable().isEmpty)
        let asides = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("archive.unreadable") }
            .map { try Data(contentsOf: directory.appending(path: $0)) }
        #expect(Set(asides) == [Data("invalid json".utf8), Data("also invalid".utf8)])
    }

    @Test func tabsStashedByCloseAllMoveToTheArchive() async throws {
        let folder = URL.applicationSupportDirectory.appending(path: "ClosedTabs")
        // Keep any real stash out of the way, and put it back afterwards.
        let backup = FileManager.default.temporaryDirectory.appending(path: "ClosedTabs-\(UUID().uuidString)")
        let hadStash = FileManager.default.fileExists(atPath: folder.path)
        if hadStash { try FileManager.default.moveItem(at: folder, to: backup) }
        defer {
            try? FileManager.default.removeItem(at: folder)
            if hadStash { try? FileManager.default.moveItem(at: backup, to: folder) }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stashed = SavedTab(id: UUID(), url: URL(string: "https://example.com/stashed"), title: "Stashed", recency: 1)
        try JSONEncoder().encode([stashed]).write(to: folder.appending(path: "session.json"))
        try Data("state".utf8).write(to: folder.appending(path: "\(stashed.id.uuidString).state"))
        defer {
            if let list = try? TabArchive.shared.load() {
                try? TabArchive.shared.save(list.filter { $0.id != stashed.id })
            }
            try? FileManager.default.removeItem(at: TabArchive.shared.directory.appending(path: "\(stashed.id.uuidString).state"))
        }

        let startup = await TabPersistence.loadStartup()
        let migrated = try #require(startup.archived.first { $0.id == stashed.id })
        #expect(migrated.reason == .closed)
        #expect(try TabArchive.shared.load().contains { $0.id == stashed.id })
        #expect(FileManager.default.fileExists(atPath: TabArchive.shared.directory.appending(path: "\(stashed.id.uuidString).state").path))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func closingATabArchivesItAndUndoBringsItBack() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/closed-tab-test")
        let tab = try #require(store.selectedTab)
        let id = tab.id
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
            if let left = store.archivedTabs.first(where: { $0.id == id }) { try? store.deleteArchived(left) }
        }

        store.open("https://example.com/another")
        store.close(tab)
        let archived = try #require(store.archivedTabs.first { $0.id == id })
        #expect(archived.reason == .closed)
        #expect(store.recentlyClosed == [id])
        #expect(!store.tabs.contains { $0.id == id })

        await store.undoCloseAndWait()
        #expect(store.tabs.contains { $0.id == id })
        #expect(!store.archivedTabs.contains { $0.id == id })
        #expect(store.recentlyClosed.isEmpty)
    }

    @Test func undoStepsBackThroughSeveralClosedTabs() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/first")
        let first = try #require(store.selectedTab)
        store.open("https://example.com/second")
        let second = try #require(store.selectedTab)
        store.open("https://example.com/third")
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
            for id in [first.id, second.id] {
                if let left = store.archivedTabs.first(where: { $0.id == id }) { try? store.deleteArchived(left) }
            }
        }

        store.close(first)
        store.close(second)
        #expect(store.recentlyClosed == [first.id, second.id])
        await store.undoCloseAndWait()
        #expect(store.tabs.contains { $0.id == second.id } && !store.tabs.contains { $0.id == first.id })
        await store.undoCloseAndWait()
        #expect(store.tabs.contains { $0.id == first.id })
    }

    @Test func undoLastTabReplacesTheBlankAndPersistsSelection() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        for tab in store.tabs { tab.teardown() }
        let blank = Tab()
        store.tabs = [blank]
        store.selectedTabID = blank.id
        store.open("https://example.com/last-tab")
        let tab = try #require(store.selectedTab)
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
        }

        #expect(store.close(tab))
        #expect(store.tabs.count == 1)
        #expect(store.selectedTab?.isBlank == true)
        await store.undoCloseAndWait()
        #expect(store.tabs.map(\.id) == [tab.id])
        #expect(store.selectedTabID == tab.id)
        #expect(store.recentlyClosed.isEmpty)
        let saved = await TabPersistence.loadStartup()
        #expect(saved.tabs.map(\.id) == [tab.id])
        #expect(saved.selectedID == tab.id)
        #expect(!saved.archived.contains { $0.id == tab.id })
    }

    @Test func aClosedSplitComesBackWithOneUndoAndIsSaved() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/split-top")
        let top = try #require(store.selectedTab)
        store.open("https://example.com/split-bottom")
        let bottom = try #require(store.selectedTab)
        store.open("https://example.com/split-other")
        store.select(top)
        store.openSplit(with: bottom)
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
            for id in [top.id, bottom.id] {
                if let left = store.archivedTabs.first(where: { $0.id == id }) { try? store.deleteArchived(left) }
            }
        }

        store.closeCard(of: bottom)
        #expect(!store.tabs.contains { $0.id == top.id || $0.id == bottom.id })
        await store.undoCloseAndWait()
        #expect(store.split(of: top.id) == TabSplit(top: top.id, bottom: bottom.id))
        #expect(store.recentlyClosed.isEmpty)
        store.save()
        let saved = await TabPersistence.loadStartup()
        #expect(saved.splits.contains(TabSplit(top: top.id, bottom: bottom.id)))
    }

    /// Closing one page from the divider's menu: Undo puts it back beside the other.
    @Test func oneClosedPageOfASplitComesBackIntoIt() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/half-top")
        let top = try #require(store.selectedTab)
        store.open("https://example.com/half-bottom")
        let bottom = try #require(store.selectedTab)
        store.select(top)
        store.openSplit(with: bottom)
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
            for id in [top.id, bottom.id] {
                if let left = store.archivedTabs.first(where: { $0.id == id }) { try? store.deleteArchived(left) }
            }
        }

        store.close(bottom)
        #expect(store.selectedTabID == top.id)
        #expect(store.visibleSplit == nil)
        #expect(store.archivedTabs.contains { $0.id == bottom.id })
        await store.undoCloseAndWait()
        #expect(store.split(of: top.id) == TabSplit(top: top.id, bottom: bottom.id))
    }

    @Test func pagesPutTogetherWhileRestoringStayTogether() async throws {
        let first = BrowserStore()
        await first.restoreSession()
        first.open("https://example.com/saved-top")
        let top = try #require(first.selectedTab)
        first.open("https://example.com/saved-bottom")
        let bottom = try #require(first.selectedTab)
        first.pairWithCurrent(top)
        first.save()
        for tab in first.tabs { tab.teardown() }

        let store = BrowserStore()
        store.open("https://example.com/early-top")
        let earlyTop = try #require(store.selectedTab)
        store.open("https://example.com/early-bottom")
        let earlyBottom = try #require(store.selectedTab)
        store.pairWithCurrent(earlyTop)
        defer {
            for tab in store.tabs { tab.teardown() }
        }
        await store.restoreSession()
        #expect(store.split(of: earlyTop.id)?.contains(earlyBottom.id) == true)
        #expect(store.split(of: top.id)?.contains(bottom.id) == true)
    }

    @Test func deletingAnArchivedCloseAlsoRemovesUndo() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/delete-closed-tab")
        let tab = try #require(store.selectedTab)
        defer {
            store.save()
            for tab in store.tabs { tab.teardown() }
        }
        store.close(tab)
        let entry = try #require(store.archivedTabs.first { $0.id == tab.id })
        try store.deleteArchived(entry)
        #expect(!store.recentlyClosed.contains(tab.id))
        await store.undoCloseAndWait()
        #expect(!store.tabs.contains { $0.id == tab.id })
    }
}

extension BrowserStore {
    /// Undo, waiting until the tab is back from disk.
    func undoCloseAndWait() async {
        await withCheckedContinuation { continuation in undoClose { continuation.resume() } }
    }
}
