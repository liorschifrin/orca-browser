import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
@Suite(.serialized)
struct TabSplitTests {
    private func page(isIncognito: Bool = false) -> Tab {
        Tab(url: URL(string: "about:blank")!, isIncognito: isIncognito)
    }

    /// A store with these tabs open, the last one current.
    private func store(with tabs: [Tab]) -> BrowserStore {
        let store = BrowserStore()
        store.tabs = tabs
        store.selectedTabID = tabs[0].id
        for tab in tabs { store.select(tab) }
        return store
    }

    @Test func aTabOpensBelowTheCurrentOneAndBecomesCurrent() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        #expect(store.visibleSplit == TabSplit(top: c.id, bottom: a.id))
        #expect(store.selectedTabID == a.id)
        #expect(store.visibleTabs.map(\.id) == [a.id, c.id])
        #expect(store.splitPartner?.id == c.id)
    }

    @Test func splittingAgainReplacesTheOtherPage() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        store.resizeSplit(topShare: 0.3)
        store.focusSplitPage(c)
        store.openSplit(with: b)
        #expect(store.visibleSplit == TabSplit(top: c.id, bottom: b.id, topShare: 0.3))
        #expect(store.split(of: a.id) == nil)
        #expect(store.tabs.count == 3)
    }

    @Test func theSplitComesBackWhenEitherPageIsOpened() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: b)
        store.select(a)
        #expect(store.visibleSplit == nil)
        #expect(store.visibleTabs.map(\.id) == [a.id])
        store.select(c)
        #expect(store.visibleTabs.map(\.id) == [c.id, b.id])
    }

    @Test func aSplitHasOneCard() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        #expect(store.cardTabs.map(\.id) == [b.id, a.id])
        store.focusSplitPage(c)
        #expect(store.cardTabs.map(\.id) == [b.id, c.id])
        store.endSplit(keeping: c)
        #expect(store.cardTabs.count == 3)
    }

    @Test func blankAndPrivateTabsDontJoinANormalPage() {
        let (blank, secret, normal) = (Tab(), page(isIncognito: true), page())
        let store = store(with: [blank, secret, normal])
        defer { for tab in store.tabs { tab.teardown() } }
        #expect(!store.canSplit(with: blank))
        #expect(!store.canSplit(with: secret))
        #expect(!store.canSplit(with: normal))
        #expect(store.splitCandidate == nil)
        store.openSplit(with: secret)
        #expect(store.visibleSplit == nil)
        #expect(store.selectedTabID == normal.id)
    }

    @Test func endingKeepsTheChosenPageOnScreenAndBothOpen() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        store.endSplit(keeping: b)
        #expect(store.visibleSplit == nil)
        #expect(store.selectedTabID == b.id)
        #expect(store.tabs.count == 2)
    }

    @Test func swappingKeepsEachPagesHeight() {
        var split = TabSplit(top: UUID(), bottom: UUID(), topShare: 0.25)
        let before = split
        split.swap()
        #expect(split == TabSplit(top: before.bottom, bottom: before.top, topShare: 0.75))
    }

    @Test func bothPagesOnScreenStayLoaded() {
        let tabs = (0..<5).map { _ in page() }
        let store = store(with: tabs)
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: tabs[0])
        for tab in tabs { tab.lastViewed = .distantPast }
        store.enforceMemoryPolicy()
        #expect(tabs[0].isLoaded && tabs[4].isLoaded)
        store.unloadBackgroundTabs()
        #expect(tabs.map(\.isLoaded) == [true, false, false, false, true])
    }

    @Test func closingOnePageLeavesTheOther() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        store.select(b)
        store.select(a)
        store.close(a)
        #expect(store.selectedTabID == c.id)
        #expect(store.visibleSplit == nil)
    }

    /// An open menu can still offer a tab that has closed since.
    @Test func aClosedTabCantJoin() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        store.close(a)
        store.openSplit(with: a)
        #expect(store.selectedTab?.id == b.id)
        #expect(store.visibleSplit == nil)
    }

    /// Being left is what pauses its videos and cancels its dialog.
    @Test func openingAPageLeavesTheOtherHalfOfTheSplit() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        b.lastViewed = .distantPast
        store.open("about:blank#new")
        #expect(store.tabs.count == 3)
        #expect(b.lastViewed > .distantPast)

        store.select(a)
        b.lastViewed = .distantPast
        store.adoptPreview(page(), inBackground: false)
        #expect(b.lastViewed > .distantPast)
    }

    /// However the split is left, the other half counts as just seen, so
    /// auto-archive measures its inactivity from then.
    @Test func leavingASplitRefreshesTheOtherHalfsOpenedDate() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: a)
        b.lastOpenedAt = .distantPast
        store.open("about:blank#new")
        #expect(b.lastOpenedAt > .distantPast)

        store.select(a)
        b.lastOpenedAt = .distantPast
        store.endSplit(keeping: a)
        #expect(b.lastOpenedAt > .distantPast)
    }

    @Test func theOtherPagesHiddenPreviewGoesFirst() throws {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        let link = URL(string: "about:blank")!
        store.openSplit(with: a)
        a.openPeek(link)
        b.openPeek(link)
        let hidden = try #require(b.peek?.tab)
        let showing = try #require(a.peek?.tab)
        hidden.load(link)
        #expect(hidden.isLoaded)
        store.enforceMemoryPolicy()
        #expect(hidden.isLoaded, "There's room for it until this page has one too")

        showing.load(link)
        store.enforceMemoryPolicy()
        #expect(a.isLoaded && b.isLoaded && showing.isLoaded)
        #expect(!hidden.isLoaded)

        hidden.load(link)
        #expect(hidden.isLoaded)
        store.unloadBackgroundTabs()
        #expect(a.isLoaded && b.isLoaded && showing.isLoaded)
        #expect(!hidden.isLoaded)
    }

    // MARK: Layout

    @Test func thePagesAndDividerFillTheHeight() {
        for share in [0.0, 0.2, 0.5, 0.9, 1] {
            let layout = SplitLayout(height: 700, topShare: share)
            #expect(layout.topHeight >= SplitLayout.minimumPage)
            #expect(layout.bottomHeight >= SplitLayout.minimumPage)
            #expect(abs(layout.topHeight + layout.bottomHeight + SplitLayout.dividerHeight - 700) < 0.01)
        }
    }

    @Test func typingBelowLiftsTheBottomPageAboveTheKeyboard() {
        let layout = SplitLayout(height: 700, topShare: 0.5, covered: 300)
        #expect(layout.topHeight == SplitLayout.topWhileTyping)
        #expect(layout.bottom.y + layout.bottom.height == 400)
    }

    @Test func lettingGoOfTheDividerResizesSnapsOrCloses() {
        #expect(SplitLayout.release(topHeight: 40, in: 714) == .closeTop)
        #expect(SplitLayout.release(topHeight: 660, in: 714) == .closeBottom)
        #expect(SplitLayout.release(topHeight: 360, in: 714) == .resize(topShare: 0.5))
        #expect(SplitLayout.release(topHeight: 210, in: 714) == .resize(topShare: 0.3))
    }
}
