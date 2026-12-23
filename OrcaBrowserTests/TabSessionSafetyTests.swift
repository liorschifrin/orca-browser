import Foundation
import UIKit
import Testing
@testable import OrcaBrowser

/// Saving the open tabs must never lose what is on disk when a write fails.
/// Each test keeps its tabs and archive in a temporary folder of its own.
@MainActor
@Suite(.serialized)
struct TabSessionSafetyTests {
    private struct Storage {
        let root: URL
        var tabs: URL { root.appending(path: "Tabs", directoryHint: .isDirectory) }
        var archive: URL { root.appending(path: "ArchivedTabs", directoryHint: .isDirectory) }

        func exists(_ name: String, in folder: URL? = nil) -> Bool {
            FileManager.default.fileExists(atPath: (folder ?? tabs).appending(path: name).path(percentEncoded: false))
        }

        func read(_ name: String, in folder: URL? = nil) -> Data? {
            try? Data(contentsOf: (folder ?? tabs).appending(path: name))
        }
    }

    private func isolated(_ body: (Storage) async throws -> Void) async throws {
        let storage = Storage(root: FileManager.default.temporaryDirectory
            .appending(path: "TabSessionSafety-\(UUID().uuidString)", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: storage.tabs, withIntermediateDirectories: true)
        TabPersistence.useStorageRootForTesting(storage.root)
        defer {
            TabPersistence.failWritesForTesting(nil)
            TabPersistence.useStorageRootForTesting(nil)
            try? FileManager.default.removeItem(at: storage.root)
        }
        try await body(storage)
    }

    private func tab(_ path: String) -> Tab {
        Tab(restoring: SavedTab(id: UUID(), url: URL(string: "https://example.com/\(path)"), title: path, recency: 1),
            hasSnapshot: false, favicon: nil)
    }

    @Test func anUnreadableSessionIsSetAsideWithItsFilesNotOverwritten() async throws {
        try await isolated { storage in
            let listedID = UUID()
            // Saves still pending from other tests mustn't replace it first.
            TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
            await TabPersistence.waitForDiskForTesting()
            try Data("not a session".utf8).write(to: storage.tabs.appending(path: "session.json"))
            try Data("history".utf8).write(to: storage.tabs.appending(path: "\(listedID.uuidString).state"))

            let startup = await TabPersistence.loadStartup()
            #expect(startup.tabs.isEmpty)
            TabPersistence.failWritesForTesting(nil)
            let fresh = tab("after-unreadable")
            TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
            await TabPersistence.waitForDiskForTesting()
            fresh.teardown()

            let asides = try FileManager.default.contentsOfDirectory(atPath: storage.root.path(percentEncoded: false))
                .filter { $0.hasPrefix("Tabs.unreadable-") }
            #expect(asides.count == 1)
            let aside = storage.root.appending(path: try #require(asides.first))
            #expect(storage.read("session.json", in: aside) == Data("not a session".utf8))
            #expect(storage.read("\(listedID.uuidString).state", in: aside) == Data("history".utf8))
            // A new, readable session starts afresh beside it.
            let newSession = try #require(storage.read("session.json"))
            #expect((try? JSONSerialization.jsonObject(with: newSession)) != nil)
        }
    }

    @Test func aSessionThatCantBeReadJustNowIsLeftAloneAndNotReplaced() async throws {
        try await isolated { storage in
            let listed = tab("listed")
            defer { listed.teardown() }
            TabPersistence.save(tabs: [listed], selectedID: listed.id)
            await TabPersistence.waitForDiskForTesting()
            try Data("history".utf8).write(to: storage.tabs.appending(path: "\(listed.id.uuidString).state"))
            let original = try #require(storage.read("session.json"))

            TabPersistence.injectFaultsForTesting { $0 == .read && $1.lastPathComponent == "session.json" }
            #expect(await TabPersistence.loadStartup().tabs.isEmpty)
            TabPersistence.injectFaultsForTesting(nil)
            let fresh = tab("while-unreadable")
            defer { fresh.teardown() }
            TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
            await TabPersistence.waitForDiskForTesting()

            // Nothing moved, replaced or pruned, and the next launch reads it.
            #expect(storage.read("session.json") == original)
            #expect(storage.read("\(listed.id.uuidString).state") == Data("history".utf8))
            let asides = try FileManager.default.contentsOfDirectory(atPath: storage.root.path(percentEncoded: false))
                .filter { $0.hasPrefix("Tabs.unreadable-") }
            #expect(asides.isEmpty)
            #expect(await TabPersistence.loadStartup().tabs.map(\.id) == [listed.id])
        }
    }

    @Test func aCorruptSessionThatCantBeMovedAsideIsNotReplaced() async throws {
        try await isolated { storage in
            let listedID = UUID()
            TabPersistence.injectFaultsForTesting { operation, url in
                operation == .move || (operation == .write && url.lastPathComponent == "session.json")
            }
            await TabPersistence.waitForDiskForTesting()
            try Data("not a session".utf8).write(to: storage.tabs.appending(path: "session.json"))
            try Data("history".utf8).write(to: storage.tabs.appending(path: "\(listedID.uuidString).state"))

            #expect(await TabPersistence.loadStartup().tabs.isEmpty)
            TabPersistence.injectFaultsForTesting(nil)
            let fresh = tab("after-failed-move")
            defer { fresh.teardown() }
            TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
            await TabPersistence.waitForDiskForTesting()

            #expect(storage.read("session.json") == Data("not a session".utf8))
            #expect(storage.read("\(listedID.uuidString).state") == Data("history".utf8))
        }
    }

    @Test func aMissingSessionJustStartsAfresh() async throws {
        try await isolated { storage in
            _ = await TabPersistence.loadStartup()
            let asides = try FileManager.default.contentsOfDirectory(atPath: storage.root.path(percentEncoded: false))
                .filter { $0.hasPrefix("Tabs.unreadable-") }
            #expect(asides.isEmpty)
            // Saving works as usual.
            let fresh = tab("first-session")
            defer { fresh.teardown() }
            TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(await TabPersistence.loadStartup().tabs.map(\.id) == [fresh.id])
        }
    }

    @Test func onlyAFileThatIsCertainlyNotThereCountsAsMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard case .missing = DiskRead(folder.appending(path: "absent.json")) else {
            Issue.record("A missing file should read as missing")
            return
        }
        // A folder where the file should be is there, but can't be read.
        let blocking = folder.appending(path: "session.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: blocking, withIntermediateDirectories: true)
        guard case .failed = DiskRead(blocking) else {
            Issue.record("An unreadable file should read as failed")
            return
        }
    }

    @Test func aSessionThatExistsButWontReadIsNeverTreatedAsMissing() async throws {
        try await isolated { storage in
            // session.json is there but reading it fails (not "no such file").
            let blocking = storage.tabs.appending(path: "session.json", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: blocking, withIntermediateDirectories: true)
            try Data("history".utf8).write(to: storage.tabs.appending(path: "\(UUID().uuidString).state"))
            #expect(await TabPersistence.loadStartup().tabs.isEmpty)
            let fresh = tab("while-unreadable")
            defer { fresh.teardown() }
            TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
            await TabPersistence.waitForDiskForTesting()
            // Nothing pruned: the old tab's history is still there.
            let states = try FileManager.default.contentsOfDirectory(atPath: storage.tabs.path(percentEncoded: false))
                .filter { $0.hasSuffix(".state") }
            #expect(states.count == 1)
        }
    }

    @Test func aFailedSessionWriteKeepsFilesTheOldSessionListsUntilALaterSaveLands() async throws {
        try await isolated { storage in
            let open = tab("still-open")
            let closedID = UUID()
            defer { open.teardown() }
            // From here on no session write lands, the app's own included.
            TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
            await TabPersistence.waitForDiskForTesting()
            // The old session's files: a tab since closed, and this tab's held link.
            try Data("closed".utf8).write(to: storage.tabs.appending(path: "\(closedID.uuidString).state"))
            try Data("peek".utf8).write(to: storage.tabs.appending(path: "\(open.id.uuidString).peek.state"))

            TabPersistence.save(tabs: [open], selectedID: open.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(storage.exists("\(closedID.uuidString).state"))
            #expect(storage.exists("\(open.id.uuidString).peek.state"))

            TabPersistence.failWritesForTesting(nil)
            TabPersistence.save(tabs: [open], selectedID: open.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(!storage.exists("\(closedID.uuidString).state"))
            #expect(!storage.exists("\(open.id.uuidString).peek.state"))
        }
    }

    @Test func aFailedHistoryWriteIsRetriedByTheNextIdenticalSave() async throws {
        try await isolated { storage in
            let open = tab("history-retry")
            let stateName = "\(open.id.uuidString).state"
            defer { open.teardown() }
            open.setSavedInteractionStateForTesting(Data("history".utf8))
            TabPersistence.failWritesForTesting { $0.lastPathComponent == stateName }
            TabPersistence.save(tabs: [open], selectedID: open.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(!storage.exists(stateName))

            TabPersistence.failWritesForTesting(nil)
            TabPersistence.save(tabs: [open], selectedID: open.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(storage.read(stateName) == Data("history".utf8))
        }
    }

    @Test func aFailedHistoryWriteDoesNotUndoANewerQueuedOne() async throws {
        try await isolated { storage in
            let open = tab("history-newer")
            let stateName = "\(open.id.uuidString).state"
            defer { open.teardown() }
            // Only the first history fails; the newer one, queued behind it, lands.
            let failures = Countdown()
            TabPersistence.failWritesForTesting { url in
                guard url.lastPathComponent == stateName, failures.remaining > 0 else { return false }
                failures.remaining -= 1
                return true
            }
            open.setSavedInteractionStateForTesting(Data("old".utf8))
            TabPersistence.save(tabs: [open], selectedID: open.id)
            open.setSavedInteractionStateForTesting(Data("new".utf8))
            TabPersistence.save(tabs: [open], selectedID: open.id)
            await TabPersistence.waitForDiskForTesting()
            #expect(failures.remaining == 0)
            #expect(storage.read(stateName) == Data("new".utf8))
        }
    }

    @Test func reopeningAnArchivedTabKeepsItArchivedWhenTheSessionWriteFails() async throws {
        try await isolated { _ in
            let store = BrowserStore()
            await store.restoreSession()
            store.open("https://example.com/reopen-after-failed-save")
            let tab = try #require(store.selectedTab)
            store.open("https://example.com/reopen-other")
            defer {
                TabPersistence.failWritesForTesting(nil)
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            store.close(tab)
            let entry = try #require(store.archivedTabs.first { $0.id == tab.id })
            await TabPersistence.waitForDiskForTesting()

            TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
            try store.restoreArchived(entry, inBackground: true)
            #expect(store.tabs.contains { $0.id == tab.id })
            #expect(!store.archivedTabs.contains { $0.id == tab.id })
            // Not in the session on disk, so the archive on disk still has it.
            #expect(try TabArchive.shared.load().contains { $0.id == tab.id })
        }
    }

    /// Two closed tabs, in the archive on disk.
    private func storeWithTwoArchived() async throws -> (BrowserStore, ArchivedTab, ArchivedTab) {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/archived-a")
        let a = try #require(store.selectedTab)
        store.open("https://example.com/archived-b")
        let b = try #require(store.selectedTab)
        store.open("https://example.com/stays-open")
        store.close(a)
        store.close(b)
        await TabPersistence.waitForDiskForTesting()
        return (store,
                try #require(store.archivedTabs.first { $0.id == a.id }),
                try #require(store.archivedTabs.first { $0.id == b.id }))
    }

    @Test func aLaterArchiveWriteKeepsATabReopenedWhileSessionWritesFail() async throws {
        try await isolated { _ in
            let (store, a, b) = try await storeWithTwoArchived()
            defer { for tab in store.tabs { tab.teardown() } }

            TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
            try store.restoreArchived(a, inBackground: true)
            try store.deleteArchived(b)
            await TabPersistence.waitForDiskForTesting()
            let onDisk = try TabArchive.shared.load().map(\.id)
            #expect(onDisk.contains(a.id))
            #expect(!onDisk.contains(b.id))
            // Relaunching finds the reopened tab in the archive.
            #expect(await TabPersistence.loadStartup().archived.contains { $0.id == a.id })
        }
    }

    @Test func theArchiveLetsGoOfAReopenedTabOnceSessionWritesRecover() async throws {
        try await isolated { _ in
            let (store, a, _) = try await storeWithTwoArchived()
            defer { for tab in store.tabs { tab.teardown() } }

            TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
            try store.restoreArchived(a, inBackground: true)
            TabPersistence.failWritesForTesting(nil)
            store.save()
            await TabPersistence.waitForDiskForTesting()
            #expect(try !TabArchive.shared.load().contains { $0.id == a.id })
            // Relaunching restores it as an open tab, not an archived one.
            let startup = await TabPersistence.loadStartup()
            #expect(startup.tabs.contains { $0.id == a.id })
            #expect(!startup.archived.contains { $0.id == a.id })
        }
    }

    @Test func closingATabWhileRestoringArchivesItWithUndo() async throws {
        try await isolated { _ in
            let store = BrowserStore()
            store.open("https://example.com/closed-while-restoring")
            let tab = try #require(store.selectedTab)
            store.open("https://example.com/open-while-restoring")
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            store.close(tab)
            #expect(store.recentlyClosed == [tab.id])
            #expect(!store.tabs.contains { $0.id == tab.id })

            await store.restoreSession()
            #expect(store.archivedTabs.first { $0.id == tab.id }?.reason == .closed)
            await TabPersistence.waitForDiskForTesting()
            #expect(try TabArchive.shared.load().contains { $0.id == tab.id })
            await store.undoCloseAndWait()
            #expect(store.tabs.contains { $0.id == tab.id })
        }
    }

    @Test func undoWhileRestoringRunsOnceTheArchiveIsLoaded() async throws {
        try await isolated { _ in
            let store = BrowserStore()
            store.open("https://example.com/undone-while-restoring")
            let tab = try #require(store.selectedTab)
            store.open("https://example.com/kept-while-restoring")
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            store.close(tab)
            var undone = false
            store.undoClose { undone = true }
            #expect(!undone)

            await store.restoreSession()
            await TabPersistence.waitForDiskForTesting()
            #expect(undone)
            #expect(store.tabs.contains { $0.id == tab.id })
            #expect(!store.archivedTabs.contains { $0.id == tab.id })
            #expect(store.recentlyClosed.isEmpty)
        }
    }

    @Test func undoWhileRestoringBringsBackTheTabClosedBeforeTheTap() async throws {
        try await isolated { _ in
            let store = BrowserStore()
            store.open("https://example.com/closed-then-undone")
            let a = try #require(store.selectedTab)
            store.open("https://example.com/closed-after-undo")
            let b = try #require(store.selectedTab)
            store.open("https://example.com/stays-open-while-restoring")
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            store.close(a)
            var undone = false
            store.undoClose { undone = true }
            store.close(b)
            #expect(store.recentlyClosed == [b.id])

            await store.restoreSession()
            await TabPersistence.waitForDiskForTesting()
            #expect(undone)
            #expect(store.tabs.contains { $0.id == a.id })
            #expect(!store.tabs.contains { $0.id == b.id })
            #expect(store.archivedTabs.contains { $0.id == b.id })
            #expect(store.recentlyClosed == [b.id])
        }
    }

    @Test func aClosedTabKeepsItsCurrentHistoryWhenItsTabsWriteFails() async throws {
        try await isolated { storage in
            let store = BrowserStore()
            await store.restoreSession()
            store.open("https://example.com/history-when-closed")
            let tab = try #require(store.selectedTab)
            store.open("https://example.com/open-beside-it")
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            let stateName = "\(tab.id.uuidString).state"
            tab.unload()
            tab.setSavedInteractionStateForTesting(Data("current".utf8))
            // Only the copy in Tabs fails to write.
            TabPersistence.failWritesForTesting { url in
                url.lastPathComponent == stateName && url.deletingLastPathComponent().lastPathComponent == "Tabs"
            }
            store.close(tab)
            await TabPersistence.waitForDiskForTesting()
            TabPersistence.failWritesForTesting(nil)
            #expect(store.archivedTabs.contains { $0.id == tab.id })
            #expect(storage.read(stateName, in: storage.archive) == Data("current".utf8))

            await store.undoCloseAndWait()
            #expect(store.tabs.contains { $0.id == tab.id })
            #expect(storage.read(stateName) == Data("current".utf8))
        }
    }

    /// A saved session with one tab and its history, which the store about
    /// to launch can't read.
    private func unreadableSavedSession(_ storage: Storage) async throws -> UUID {
        let old = tab("saved-before-launch")
        TabPersistence.save(tabs: [old], selectedID: old.id)
        await TabPersistence.waitForDiskForTesting()
        old.teardown()
        try Data("old history".utf8).write(to: storage.tabs.appending(path: "\(old.id.uuidString).state"))
        TabPersistence.injectFaultsForTesting { $0 == .read && $1.lastPathComponent == "session.json" }
        return old.id
    }

    @Test func tabsUnreadableAtLaunchJoinTabsOpenedSinceOnceReadable() async throws {
        try await isolated { storage in
            let oldID = try await unreadableSavedSession(storage)
            let original = try #require(storage.read("session.json"))
            let store = BrowserStore()
            await store.restoreSession()
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            #expect(!store.tabs.contains { $0.id == oldID })
            store.open("https://example.com/opened-while-unreadable")
            let new = try #require(store.selectedTab)
            store.save()
            await TabPersistence.waitForDiskForTesting()
            // Untouched until it can be read.
            #expect(storage.read("session.json") == original)
            #expect(storage.read("\(oldID.uuidString).state") == Data("old history".utf8))

            // Still unreadable: nothing changes.
            await store.retryUnreadableStorage()
            #expect(!store.tabs.contains { $0.id == oldID })

            TabPersistence.injectFaultsForTesting(nil)
            await store.retryUnreadableStorage()
            await TabPersistence.waitForDiskForTesting()
            #expect(store.tabs.contains { $0.id == oldID })
            #expect(store.tabs.contains { $0.id == new.id })
            // The page in use stays current.
            #expect(store.selectedTabID == new.id)
            let saved = await TabPersistence.loadStartup()
            #expect(Set(saved.tabs.map(\.id)) == [oldID, new.id])
            #expect(storage.read("\(oldID.uuidString).state") == Data("old history".utf8))
        }
    }

    @Test func becomingReadableRetriesTheSessionByItself() async throws {
        try await isolated { storage in
            let oldID = try await unreadableSavedSession(storage)
            let store = BrowserStore()
            await store.restoreSession()
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            #expect(store.tabs.allSatisfy { $0.isBlank })

            TabPersistence.injectFaultsForTesting(nil)
            NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
            var waited = 0
            while waited < 100, !store.tabs.map(\.id).contains(oldID) {
                try await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            // Nothing was opened meanwhile, so it is the current tab again.
            #expect(store.tabs.map(\.id) == [oldID])
            #expect(store.selectedTabID == oldID)
        }
    }

    @Test func anArchiveUnreadableAtLaunchIsNeitherReplacedNorLostAndIsReadAgain() async throws {
        try await isolated { storage in
            let kept = ArchivedTab(
                tab: SavedTab(id: UUID(), url: URL(string: "https://example.com/archived-before"), title: "Before", recency: 1),
                archivedAt: .now, reason: .closed)
            try TabArchive.shared.save([kept])
            try Data("kept history".utf8).write(to: storage.archive.appending(path: "\(kept.id.uuidString).state"))
            let original = try #require(storage.read("archive.json", in: storage.archive))
            TabPersistence.injectFaultsForTesting { $0 == .read && $1.lastPathComponent == "archive.json" }

            let store = BrowserStore()
            await store.restoreSession()
            defer {
                store.save()
                for tab in store.tabs { tab.teardown() }
            }
            #expect(store.archivedTabs.isEmpty)
            store.open("https://example.com/closed-while-archive-unreadable")
            let closing = try #require(store.selectedTab)
            store.open("https://example.com/open-beside-it")
            store.close(closing)
            await TabPersistence.waitForDiskForTesting()
            await TabPersistence.waitForDiskForTesting()
            // It couldn't be archived, so it stayed open; the archive is
            // untouched and nothing was set aside.
            #expect(store.tabs.contains { $0.id == closing.id })
            #expect(storage.read("archive.json", in: storage.archive) == original)
            #expect(storage.read("\(kept.id.uuidString).state", in: storage.archive) == Data("kept history".utf8))
            let asides = try FileManager.default.contentsOfDirectory(atPath: storage.archive.path(percentEncoded: false))
                .filter { $0.hasPrefix("archive.unreadable") }
            #expect(asides.isEmpty)

            TabPersistence.injectFaultsForTesting(nil)
            await store.retryUnreadableStorage()
            #expect(store.archivedTabs.map(\.id) == [kept.id])
            store.close(closing)
            await TabPersistence.waitForDiskForTesting()
            #expect(Set(try TabArchive.shared.load().map(\.id)) == [kept.id, closing.id])
            #expect(storage.read("\(kept.id.uuidString).state", in: storage.archive) == Data("kept history".utf8))
        }
    }
}


/// Counts down on the disk queue only.
private nonisolated final class Countdown: @unchecked Sendable {
    var remaining = 1
}
