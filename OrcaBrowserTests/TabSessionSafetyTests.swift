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
