import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
struct AutoArchiveTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tab(lastOpenedAt: Date? = nil) -> Tab {
        Tab(restoring: SavedTab(
            id: UUID(), url: URL(string: "https://example.com"), title: "Example", recency: 1,
            lastOpenedAt: lastOpenedAt
        ), hasSnapshot: false, favicon: nil)
    }

    @Test func archivesAtTheInactivityThreshold() {
        let old = tab(lastOpenedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))
        #expect(BrowserStore.shouldAutoArchive(old, selectedID: UUID(), days: 7, now: now))
        #expect(!BrowserStore.shouldAutoArchive(old, selectedID: UUID(), days: 7, now: now.addingTimeInterval(-1)))
    }

    @Test func keepsCurrentAndRecentlyOpenedTabs() {
        let old = tab(lastOpenedAt: now.addingTimeInterval(-30 * 24 * 60 * 60))
        let recent = tab(lastOpenedAt: now.addingTimeInterval(-60))
        #expect(!BrowserStore.shouldAutoArchive(old, selectedID: old.id, days: 7, now: now))
        #expect(!BrowserStore.shouldAutoArchive(recent, selectedID: UUID(), days: 7, now: now))
        #expect(!BrowserStore.shouldAutoArchive(old, selectedID: UUID(), days: 0, now: now))
    }

    @Test func keepsBlankTabs() {
        let blank = Tab()
        blank.lastOpenedAt = now.addingTimeInterval(-30 * 24 * 60 * 60)
        #expect(!BrowserStore.shouldAutoArchive(blank, selectedID: UUID(), days: 7, now: now))
        blank.teardown()
    }

    @Test func keepsIncognitoTabs() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://incognito-test.invalid/old", isIncognito: true)
        let privateTab = try #require(store.selectedTab)
        defer {
            store.close(privateTab)
            for tab in store.tabs { tab.teardown() }
        }
        #expect(privateTab.isIncognito && !privateTab.isBlank)
        privateTab.lastOpenedAt = now.addingTimeInterval(-30 * 24 * 60 * 60)
        #expect(!BrowserStore.shouldAutoArchive(privateTab, selectedID: UUID(), days: 7, now: now))
    }

    @Test func memoryPolicyTimestampDoesNotResetInactivity() {
        let old = tab(lastOpenedAt: now.addingTimeInterval(-30 * 24 * 60 * 60))
        old.lastViewed = now
        #expect(BrowserStore.shouldAutoArchive(old, selectedID: UUID(), days: 7, now: now))
    }

    private var monthAgo: Date { now.addingTimeInterval(-30 * 24 * 60 * 60) }

    @Test func aSplitIsKeptWhileEitherHalfIsRecent() {
        let (recent, old, lone) = (tab(lastOpenedAt: now.addingTimeInterval(-60)), tab(lastOpenedAt: monthAgo), tab(lastOpenedAt: monthAgo))
        let split = TabSplit(top: recent.id, bottom: old.id)
        let closing = BrowserStore.inactiveTabs([recent, old, lone], splits: [split], selectedID: UUID(), days: 7, now: now)
        #expect(closing.map(\.id) == [lone.id])
    }

    @Test func anOldSplitIsArchivedWhole() {
        let (top, bottom) = (tab(lastOpenedAt: monthAgo), tab(lastOpenedAt: monthAgo))
        let split = TabSplit(top: top.id, bottom: bottom.id)
        let closing = BrowserStore.inactiveTabs([top, bottom], splits: [split], selectedID: UUID(), days: 7, now: now)
        #expect(closing.map(\.id) == [top.id, bottom.id])
        // The page beside the current one is in use too.
        #expect(BrowserStore.inactiveTabs([top, bottom], splits: [split], selectedID: top.id, days: 7, now: now).isEmpty)
    }

    /// A session saved while only the current half of a split had its date
    /// refreshed: after relaunch, the pair still goes together.
    @Test func aRelaunchedSplitWithAnOldHalfStaysTogether() throws {
        let records = [
            SavedTab(id: UUID(), url: URL(string: "https://example.com/a"), title: nil, recency: 2, lastOpenedAt: now.addingTimeInterval(-60)),
            SavedTab(id: UUID(), url: URL(string: "https://example.com/b"), title: nil, recency: 1, lastOpenedAt: monthAgo),
            SavedTab(id: UUID(), url: URL(string: "https://example.com/c"), title: nil, recency: 3, lastOpenedAt: now),
        ]
        let decoded = try JSONDecoder().decode([SavedTab].self, from: JSONEncoder().encode(records))
        let split = try JSONDecoder().decode(TabSplit.self, from: JSONEncoder().encode(TabSplit(top: records[0].id, bottom: records[1].id)))
        let tabs = decoded.map { Tab(restoring: $0, hasSnapshot: false, favicon: nil) }
        #expect(BrowserStore.inactiveTabs(tabs, splits: [split], selectedID: records[2].id, days: 7, now: now).isEmpty)
    }

    @Test func lastOpenedDateSurvivesEncoding() throws {
        let saved = SavedTab(id: UUID(), url: URL(string: "https://example.com"), title: nil,
                             recency: 1, lastOpenedAt: now)
        let decoded = try JSONDecoder().decode(SavedTab.self, from: JSONEncoder().encode(saved))
        let restored = Tab(restoring: decoded, hasSnapshot: false, favicon: nil)
        #expect(restored.lastOpenedAt == now)
    }

    @Test func olderSessionsStartWithAFreshInactivityPeriod() throws {
        let data = Data("""
        {"id":"00000000-0000-0000-0000-000000000001","url":"https://example.com","recency":1}
        """.utf8)
        let saved = try JSONDecoder().decode(SavedTab.self, from: data)
        #expect(saved.lastOpenedAt == nil)
        let before = Date.now
        let restored = Tab(restoring: saved, hasSnapshot: false, favicon: nil)
        #expect(restored.lastOpenedAt >= before)
        #expect(!BrowserStore.shouldAutoArchive(restored, selectedID: UUID(), days: 1, now: .now))
    }
}
