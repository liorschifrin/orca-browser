import Foundation
import Testing
@testable import OrcaBrowser

/// Saving the open tabs must never lose what is on disk when a write fails.
@MainActor
@Suite(.serialized)
struct TabSessionSafetyTests {
    private let tabsFolder = URL.applicationSupportDirectory.appending(path: "Tabs", directoryHint: .isDirectory)

    private func tab(_ path: String) -> Tab {
        Tab(restoring: SavedTab(id: UUID(), url: URL(string: "https://example.com/\(path)"), title: path, recency: 1),
            hasSnapshot: false, favicon: nil)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: tabsFolder.appending(path: name).path(percentEncoded: false))
    }

    @Test func anUnreadableSessionIsSetAsideWithItsFilesNotOverwritten() async throws {
        let support = URL.applicationSupportDirectory
        let fileManager = FileManager.default
        let asidesBefore = Set(try fileManager.contentsOfDirectory(atPath: support.path(percentEncoded: false)))
        // Keep the real session out of the way, and put it back afterwards.
        let backup = fileManager.temporaryDirectory.appending(path: "Tabs-\(UUID().uuidString)")
        let hadTabs = fileManager.fileExists(atPath: tabsFolder.path(percentEncoded: false))
        if hadTabs { try fileManager.moveItem(at: tabsFolder, to: backup) }
        var newAsides: [String] = []
        // Saves still pending from other tests mustn't replace it first.
        TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
        await TabPersistence.waitForDiskForTesting()
        defer {
            TabPersistence.failWritesForTesting(nil)
            for name in newAsides { try? fileManager.removeItem(at: support.appending(path: name)) }
            try? fileManager.removeItem(at: tabsFolder)
            if hadTabs { try? fileManager.moveItem(at: backup, to: tabsFolder) }
        }
        let listedID = UUID()
        try fileManager.createDirectory(at: tabsFolder, withIntermediateDirectories: true)
        try Data("not a session".utf8).write(to: tabsFolder.appending(path: "session.json"))
        try Data("history".utf8).write(to: tabsFolder.appending(path: "\(listedID.uuidString).state"))

        let startup = await TabPersistence.loadStartup()
        #expect(startup.tabs.isEmpty)
        TabPersistence.failWritesForTesting(nil)
        let fresh = tab("after-unreadable")
        TabPersistence.save(tabs: [fresh], selectedID: fresh.id)
        await TabPersistence.waitForDiskForTesting()
        fresh.teardown()

        newAsides = try fileManager.contentsOfDirectory(atPath: support.path(percentEncoded: false))
            .filter { $0.hasPrefix("Tabs.unreadable-") && !asidesBefore.contains($0) }
        let aside = support.appending(path: try #require(newAsides.first))
        #expect(newAsides.count == 1)
        #expect(try Data(contentsOf: aside.appending(path: "session.json")) == Data("not a session".utf8))
        #expect(try Data(contentsOf: aside.appending(path: "\(listedID.uuidString).state")) == Data("history".utf8))
        // A new, readable session starts afresh beside it.
        let newSession = try Data(contentsOf: tabsFolder.appending(path: "session.json"))
        #expect(newSession != Data("not a session".utf8))
        #expect((try? JSONSerialization.jsonObject(with: newSession)) != nil)
    }

    @Test func aMissingSessionJustStartsAfresh() async throws {
        let fileManager = FileManager.default
        let backup = fileManager.temporaryDirectory.appending(path: "Tabs-\(UUID().uuidString)")
        let hadTabs = fileManager.fileExists(atPath: tabsFolder.path(percentEncoded: false))
        if hadTabs { try fileManager.moveItem(at: tabsFolder, to: backup) }
        defer {
            try? fileManager.removeItem(at: tabsFolder)
            if hadTabs { try? fileManager.moveItem(at: backup, to: tabsFolder) }
        }
        let asidesBefore = try fileManager.contentsOfDirectory(atPath: URL.applicationSupportDirectory.path(percentEncoded: false))
            .filter { $0.hasPrefix("Tabs.unreadable-") }
        _ = await TabPersistence.loadStartup()
        let asidesAfter = try fileManager.contentsOfDirectory(atPath: URL.applicationSupportDirectory.path(percentEncoded: false))
            .filter { $0.hasPrefix("Tabs.unreadable-") }
        #expect(asidesAfter.count == asidesBefore.count)
    }

    @Test func aFailedSessionWriteKeepsFilesTheOldSessionListsUntilALaterSaveLands() async throws {
        let open = tab("still-open")
        let closedID = UUID()
        defer { TabPersistence.failWritesForTesting(nil) }
        // From here on no session write lands, the app's own included.
        TabPersistence.failWritesForTesting { $0.lastPathComponent == "session.json" }
        await TabPersistence.waitForDiskForTesting()
        try FileManager.default.createDirectory(at: tabsFolder, withIntermediateDirectories: true)
        // The old session's files: a tab since closed, and this tab's held link.
        try Data("closed".utf8).write(to: tabsFolder.appending(path: "\(closedID.uuidString).state"))
        try Data("peek".utf8).write(to: tabsFolder.appending(path: "\(open.id.uuidString).peek.state"))

        TabPersistence.save(tabs: [open], selectedID: open.id)
        await TabPersistence.waitForDiskForTesting()
        #expect(exists("\(closedID.uuidString).state"))
        #expect(exists("\(open.id.uuidString).peek.state"))

        TabPersistence.failWritesForTesting(nil)
        TabPersistence.save(tabs: [open], selectedID: open.id)
        await TabPersistence.waitForDiskForTesting()
        #expect(!exists("\(closedID.uuidString).state"))
        #expect(!exists("\(open.id.uuidString).peek.state"))
        open.teardown()
    }
}
