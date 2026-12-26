import Foundation
import Testing
import UIKit
@testable import OrcaBrowser

@MainActor
struct ClipboardHistoryTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    @Test func choosingHistoryInsertsAtTheSelectionAndKeepsTheFieldFocused() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        let field = UITextField(frame: CGRect(x: 20, y: 100, width: 280, height: 44))
        controller.view.addSubview(field)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }

        field.text = "before old after"
        #expect(field.becomeFirstResponder())
        let start = try #require(field.position(from: field.beginningOfDocument, offset: 7))
        let end = try #require(field.position(from: start, offset: 3))
        field.selectedTextRange = field.textRange(from: start, to: end)

        let directory = makeDirectory()
        let history = ClipboardHistory(directory: directory)
        defer {
            history.waitForWrites()
            try? FileManager.default.removeItem(at: directory)
        }
        history.record(text: "replacement")
        let item = try #require(history.items.first)
        history.record(text: "newer")

        #expect(history.insert(item))
        #expect(field.text == "before replacement after")
        #expect(field.isFirstResponder)
        #expect(UIPasteboard.general.string == "replacement")
        #expect(history.items.first?.id == item.id)
    }

    @Test func newTextIsAddedSilentlyAndARepeatOnlyMovesToTheTop() {
        let history = ClipboardHistory(directory: makeDirectory())
        #expect(history.record(text: "first"))
        #expect(history.record(text: "second"))
        #expect(history.items.map(\.text) == ["second", "first"])
        #expect(history.notice == nil)

        #expect(!history.record(text: "first"))
        #expect(history.items.map(\.text) == ["first", "second"])
        #expect(history.notice == nil)
    }

    @Test func withoutAddingNewOnlyKnownItemsMoveToTheTop() {
        let history = ClipboardHistory(directory: makeDirectory())
        history.record(text: "old")
        history.record(text: "newer")
        let announced = history.notice?.id
        #expect(!history.record(text: "old", addsNew: false))
        #expect(history.items.map(\.text) == ["old", "newer"])
        #expect(!history.record(text: "private", addsNew: false))
        #expect(!history.record(image: ClipboardImage(data: Data([4]), type: "public.png"), addsNew: false))
        #expect(history.items.map(\.text) == ["old", "newer"])
        #expect(history.notice?.id == announced)
    }

    @Test func hugeTextIsNotKept() {
        let history = ClipboardHistory(directory: makeDirectory())
        #expect(!history.record(text: String(repeating: "a", count: ClipboardHistory.maxTextBytes + 1)))
        #expect(history.items.isEmpty)
        #expect(history.record(text: String(repeating: "a", count: ClipboardHistory.maxTextBytes)))
    }

    @Test func blankTextIsIgnored() {
        let history = ClipboardHistory(directory: makeDirectory())
        #expect(!history.record(text: " \n\t "))
        #expect(history.items.isEmpty)
        #expect(history.notice == nil)
    }

    @Test func theOldestItemsGoWhenTheLimitIsReached() {
        let history = ClipboardHistory(directory: makeDirectory(), maxItems: 3)
        for number in 1...5 { history.record(text: "item \(number)") }
        #expect(history.items.map(\.text) == ["item 5", "item 4", "item 3"])
    }

    @Test func historySurvivesRelaunchWithTextAndImages() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory)
        history.record(text: "kept")
        let image = ClipboardImage(data: Data([1, 2, 3]), type: "public.png")
        history.record(image: image)
        history.save()
        history.waitForWrites()

        let reopened = ClipboardHistory(directory: directory)
        #expect(reopened.items == history.items)
        #expect(reopened.items.first?.kind == .image)
        let file = directory.appending(path: "\(reopened.items[0].id.uuidString).img")
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    }

    @Test func theSamePictureIsNotAddedTwice() {
        let history = ClipboardHistory(directory: makeDirectory())
        let image = ClipboardImage(data: Data([9, 9]), type: "public.png")
        #expect(history.record(image: image))
        history.record(text: "between")
        #expect(!history.record(image: ClipboardImage(data: Data([9, 9]), type: "public.png")))
        #expect(history.items.count == 2)
        #expect(history.items.first?.kind == .image)
    }

    @Test func deletingAndClearingRemoveItemsAndTheirFiles() {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory)
        history.record(text: "text")
        history.record(image: ClipboardImage(data: Data([7]), type: "public.png"))
        history.waitForWrites()
        let image = history.items[0]
        let file = directory.appending(path: "\(image.id.uuidString).img")
        #expect(FileManager.default.fileExists(atPath: file.path))

        history.delete(image)
        history.waitForWrites()
        #expect(history.items.map(\.text) == ["text"])
        #expect(!FileManager.default.fileExists(atPath: file.path))

        history.clear()
        #expect(history.items.isEmpty)
        #expect(history.notice == nil)
    }
}

struct ClipboardRecordingRulesTests {
    @Test func aReadThatTouchedIncognitoAddsNothingNew() {
        func adds(_ wasPrivate: Bool, _ isPrivate: Bool, count: Int = 5, privateCount: Int = -1) -> Bool {
            ClipboardCache.addsNew(
                wasPrivate: wasPrivate, isPrivate: isPrivate,
                changeCount: count, privateChangeCount: privateCount
            )
        }
        #expect(adds(false, false))
        #expect(!adds(true, false))
        #expect(!adds(false, true))
        #expect(!adds(true, true))
        // A copy made in Incognito stays private when it is read later.
        #expect(!adds(false, false, count: 7, privateCount: 7))
        #expect(adds(false, false, count: 8, privateCount: 7))
    }

    @Test func nothingIsKeptForSecretsOrWhenTurnedOff() {
        #expect(ClipboardCache.shouldRemember(isEnabled: true, isConcealed: false))
        #expect(!ClipboardCache.shouldRemember(isEnabled: true, isConcealed: true))
        #expect(!ClipboardCache.shouldRemember(isEnabled: false, isConcealed: false))
    }
}

struct SearchClipboardBehaviorTests {
    @Test func emptyOrUntouchedSearchNavigates() {
        #expect(SearchOverlay.shouldNavigateClipboard(text: "", hasEditedText: false, hasSite: false))
        #expect(SearchOverlay.shouldNavigateClipboard(text: "", hasEditedText: true, hasSite: false))
        #expect(SearchOverlay.shouldNavigateClipboard(text: "https://example.com", hasEditedText: false, hasSite: false))
    }

    @Test func editedSearchKeepsTypingInsteadOfNavigating() {
        #expect(!SearchOverlay.shouldNavigateClipboard(text: "my query ", hasEditedText: true, hasSite: false))
        #expect(!SearchOverlay.shouldNavigateClipboard(text: "https://example.com", hasEditedText: true, hasSite: false))
    }

    @Test func siteChipAloneTakesTheTextInsteadOfNavigating() {
        #expect(!SearchOverlay.shouldNavigateClipboard(text: "", hasEditedText: true, hasSite: true))
        #expect(!SearchOverlay.shouldNavigateClipboard(text: "", hasEditedText: false, hasSite: true))
    }

    @Test func untouchedSiteSearchNavigates() {
        #expect(SearchOverlay.shouldNavigateClipboard(text: "lofi", hasEditedText: false, hasSite: true))
    }
}

@MainActor
struct ClipboardHistoryRecoveryTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func anUnreadableListIsKeptAsideInsteadOfOverwritten() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let garbled = Data("not json".utf8)
        try garbled.write(to: directory.appending(path: "items.json"))

        let history = ClipboardHistory(directory: directory)
        #expect(history.items.isEmpty)
        #expect(try Data(contentsOf: directory.appending(path: "items.unreadable.json")) == garbled)

        history.record(text: "fresh")
        history.save()
        history.waitForWrites()
        #expect(ClipboardHistory(directory: directory).items.map(\.text) == ["fresh"])
        #expect(try Data(contentsOf: directory.appending(path: "items.unreadable.json")) == garbled)
    }

    @Test func anUnreadableListIsNotSavedOverWhenItCannotBeKeptAside() throws {
        let directory = try makeDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let garbled = Data("not json".utf8)
        let file = directory.appending(path: "items.json")
        try garbled.write(to: file)
        // A folder that can't be changed makes moving the file aside fail.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        let history = ClipboardHistory(directory: directory)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

        history.record(text: "fresh")
        history.save()
        history.waitForWrites()
        #expect(try Data(contentsOf: file) == garbled)
    }

    @Test func copyingAnImageWhoseFileIsMissingFailsAndLeavesTheOrderAlone() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(directory: directory)
        history.record(image: ClipboardImage(data: Data([5]), type: "public.png"))
        history.record(text: "newer")
        history.waitForWrites()
        let image = try #require(history.items.last)
        try FileManager.default.removeItem(at: directory.appending(path: "\(image.id.uuidString).img"))

        #expect(!history.copyToPasteboard(image, announces: false))
        #expect(!history.insert(image))
        #expect(history.items.map(\.id) == [history.items[0].id, image.id])
        #expect(history.items[0].text == "newer")
    }
}

/// A clipboard read that finishes after the history was cleared, or after
/// saving was switched, must not fill the history again.
@MainActor
struct ClipboardReadAfterClearingTests {
    /// Holds each clipboard read open until the test lets it finish.
    final class HeldReads {
        private var waiting: CheckedContinuation<ClipboardCache.Snapshot, Never>?

        func read() async -> ClipboardCache.Snapshot {
            await withCheckedContinuation { waiting = $0 }
        }

        /// Waits until the cache is inside a read.
        func waitForRead() async throws {
            for _ in 0..<500 where waiting == nil { try await Task.sleep(for: .milliseconds(10)) }
            try #require(waiting != nil)
        }

        /// Ends the read with `text` as the clipboard's contents at change
        /// `count`, by default the current one.
        func finish(with text: String, at count: Int = UIPasteboard.general.changeCount) {
            waiting?.resume(returning: ClipboardCache.Snapshot(
                before: count, after: count, hasText: true, text: text, duration: 1,
                wantsImage: false, image: nil, isConcealed: false, types: []
            ))
            waiting = nil
        }
    }

    private func makeSettings() throws -> AppSettings {
        AppSettings(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    }

    /// The cache only reads while the app is active, and gives up after a
    /// few seconds otherwise, so a busy machine still launching the test app
    /// must not make it skip the read.
    private func makeCache(_ history: ClipboardHistory, _ settings: AppSettings, _ reads: HeldReads) async throws -> ClipboardCache {
        for _ in 0..<600 where UIApplication.shared.applicationState != .active {
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(UIApplication.shared.applicationState == .active)
        return ClipboardCache(history: history, settings: settings, reader: { _ in await reads.read() })
    }

    /// Waits until the read has been taken in, which also ends the refresh.
    private func waitForSuggestion(_ text: String, in cache: ClipboardCache) async throws {
        for _ in 0..<500 where cache.text != text { try await Task.sleep(for: .milliseconds(10)) }
        try #require(cache.text == text)
    }

    @Test func aReadThatFinishesAfterClearAllPutsNothingBack() async throws {
        let history = ClipboardHistory(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let reads = HeldReads()
        let cache = try await makeCache(history, try makeSettings(), reads)
        history.record(text: "older")

        cache.refresh(userInitiated: true)
        try await reads.waitForRead()
        history.clear()
        reads.finish(with: "copied before clearing")

        try await waitForSuggestion("copied before clearing", in: cache)
        #expect(history.items.isEmpty)
    }

    @Test func aReadThatFinishesAfterSavingWasSwitchedOffAndOnPutsNothingIn() async throws {
        let history = ClipboardHistory(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let settings = try makeSettings()
        let reads = HeldReads()
        let cache = try await makeCache(history, settings, reads)

        cache.refresh(userInitiated: true)
        try await reads.waitForRead()
        settings.savesClipboardHistory = false
        settings.savesClipboardHistory = true
        reads.finish(with: "copied while saving was off")

        try await waitForSuggestion("copied while saving was off", in: cache)
        #expect(history.items.isEmpty)
    }

    @Test func aCopyMadeAfterClearAllDuringTheSameReadIsStillSaved() async throws {
        let history = ClipboardHistory(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let reads = HeldReads()
        let cache = try await makeCache(history, try makeSettings(), reads)

        cache.refresh(userInitiated: true)
        try await reads.waitForRead()
        history.clear()
        let countAtClear = UIPasteboard.general.changeCount
        UIPasteboard.general.string = "copied after clearing"
        for _ in 0..<100 where UIPasteboard.general.changeCount == countAtClear {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The held read saw the clipboard as it was at the clear. The
        // clipboard has moved on since, so the same refresh reads again.
        reads.finish(with: "copied before clearing", at: countAtClear)
        try await reads.waitForRead()
        reads.finish(with: "copied after clearing")

        try await waitForSuggestion("copied after clearing", in: cache)
        #expect(history.items.map(\.text) == ["copied after clearing"])
    }

    @Test func aCopyAfterClearAllIsStillSaved() async throws {
        let history = ClipboardHistory(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let reads = HeldReads()
        let cache = try await makeCache(history, try makeSettings(), reads)

        cache.refresh(userInitiated: true)
        try await reads.waitForRead()
        history.clear()
        reads.finish(with: "copied before clearing")
        try await waitForSuggestion("copied before clearing", in: cache)

        // A new copy changes the clipboard, which starts a fresh read.
        let countBefore = UIPasteboard.general.changeCount
        UIPasteboard.general.string = "copied after clearing"
        for _ in 0..<100 where UIPasteboard.general.changeCount == countBefore {
            try await Task.sleep(for: .milliseconds(10))
        }
        cache.refresh(userInitiated: true)
        try await reads.waitForRead()
        reads.finish(with: "copied after clearing")

        try await waitForSuggestion("copied after clearing", in: cache)
        #expect(history.items.map(\.text) == ["copied after clearing"])
    }
}
