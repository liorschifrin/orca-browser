import CoreGraphics
import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
@Suite(.serialized)
struct FloatingTabTests {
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

    @Test func aTabFloatsOverTheCurrentOneAndStaysWhenSwitching() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.startFloating(a)
        #expect(store.floatingTab?.id == a.id)
        #expect(store.selectedTabID == c.id)
        store.select(b)
        #expect(store.floatingTab?.id == a.id)
        #expect(store.tabsInSight.map(\.id) == [b.id, a.id])
        // Opening it makes it an ordinary tab again, for good.
        store.select(a)
        #expect(store.floatingTab == nil)
        store.select(b)
        #expect(store.floatingTab == nil)
    }

    @Test func floatingTheCurrentPageShowsTheOneBefore() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        #expect(!store.floatCurrent())
        #expect(store.selectedTabID == a.id)
        #expect(store.floatingTab?.id == b.id)
    }

    @Test func floatingTheOnlyPageOpensABlankTab() {
        let a = page()
        let store = store(with: [a])
        defer { for tab in store.tabs { tab.teardown() } }
        #expect(store.floatCurrent())
        #expect(store.selectedTab?.isBlank == true)
        #expect(store.floatingTab?.id == a.id)
        // Nothing to see in a blank tab, so going back just opens the page.
        store.swapFloating()
        #expect(store.selectedTabID == a.id)
        #expect(store.floatingTab == nil)
    }

    @Test func swappingTradesPlacesAndKeepsTheCorner() {
        let (a, b) = (page(), page())
        let store = store(with: [a, b])
        defer { for tab in store.tabs { tab.teardown() } }
        store.startFloating(a)
        let corner = TabFloat.Place(isLeading: true, isTop: true)
        store.placeFloating(corner)
        store.swapFloating()
        #expect(store.selectedTabID == a.id)
        #expect(store.float == TabFloat(id: b.id, place: corner))
        store.swapFloating()
        #expect(store.selectedTabID == b.id)
        #expect(store.floatingTab?.id == a.id)
    }

    @Test func splitPagesAndTheFloatingOneMoveBetweenPlaces() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.openSplit(with: b)
        store.startFloating(c)
        #expect(store.visibleSplit == nil)
        #expect(store.selectedTabID == b.id)
        #expect(store.floatingTab?.id == c.id)
        store.openSplit(with: c)
        #expect(store.float == nil)
        #expect(store.visibleSplit?.contains(c.id) == true)
        // Over a split, swapping comes back to the split.
        store.startFloating(a)
        store.swapFloating()
        #expect(store.visibleTabs.map(\.id) == [a.id])
        store.swapFloating()
        #expect(store.visibleTabs.map(\.id) == [c.id, b.id])
        #expect(store.floatingTab?.id == a.id)
    }

    @Test func theFloatingPageStaysLoaded() {
        let tabs = (0..<5).map { _ in page() }
        let store = store(with: tabs)
        defer { for tab in store.tabs { tab.teardown() } }
        store.startFloating(tabs[0])
        for tab in tabs { tab.lastViewed = .distantPast }
        store.enforceMemoryPolicy()
        store.unloadBackgroundTabs()
        #expect(tabs.map(\.isLoaded) == [true, false, false, false, true])
        store.stopFloating()
        store.unloadBackgroundTabs()
        #expect(!tabs[0].isLoaded)
        #expect(store.tabs.count == 5)
    }

    @Test func closingTheCurrentTabDoesntPickTheFloatingOne() {
        let (a, b, c) = (page(), page(), page())
        let store = store(with: [a, b, c])
        defer { for tab in store.tabs { tab.teardown() } }
        store.startFloating(b)
        store.close(c)
        #expect(store.selectedTabID == a.id)
        #expect(store.floatingTab?.id == b.id)
        store.close(a)
        #expect(store.selectedTabID == b.id)
        #expect(store.float == nil)
    }

    @Test func blankAndCurrentTabsDontFloat() {
        let (blank, a) = (Tab(), page())
        let store = store(with: [blank, a])
        defer { for tab in store.tabs { tab.teardown() } }
        #expect(!store.canFloat(blank))
        #expect(!store.canFloat(a))
    }

    @Test func theFloatingTabIsSavedUnlessPrivate() async throws {
        let store = BrowserStore()
        await store.restoreSession()
        store.open("https://example.com/floating")
        let floating = try #require(store.selectedTab)
        store.open("https://example.com/main")
        store.startFloating(floating)
        store.save()
        #expect(await TabPersistence.loadStartup().float == store.float)
        store.open("https://example.com/secret", isIncognito: true)
        let secret = try #require(store.selectedTab)
        store.open("https://example.com/main", isIncognito: false)
        store.startFloating(secret)
        store.save()
        #expect(await TabPersistence.loadStartup().float == nil)
        for tab in store.tabs { tab.teardown() }
    }

    // MARK: Layout

    private let layout = FloatingLayout(area: CGSize(width: 400, height: 700))

    @Test func theWindowKeepsThePagesFullWidth() {
        #expect(layout.width == 180)
        #expect(layout.pageSize.width == 400)
        let window = layout.frame(at: .init())
        #expect(window.maxX == 390 && window.maxY == 690)
        #expect(abs(layout.pageFrame(in: window).height - layout.pageSize.height * layout.scale) < 0.01)
    }

    @Test func itKeepsToTheTopWhileTyping() {
        let typing = FloatingLayout(area: CGSize(width: 400, height: 700), covered: 300)
        #expect(typing.frame(at: .init()) == layout.frame(at: .init(isTop: true)))
        #expect(typing.size == layout.size)
    }

    @Test func lettingGoPicksACornerOrTucks() {
        func place(_ x: CGFloat, _ y: CGFloat, to predicted: CGPoint? = nil) -> TabFloat.Place {
            layout.release(center: CGPoint(x: x, y: y), predicted: predicted ?? CGPoint(x: x, y: y))
        }
        #expect(place(120, 100) == .init(isLeading: true, isTop: true))
        #expect(place(300, 600) == .init())
        // A flick across goes to the other corner, not into its side.
        #expect(place(150, 600, to: CGPoint(x: 900, y: 600)) == .init())
        #expect(place(330, 600, to: CGPoint(x: 900, y: 600)) == .init(isTucked: true))
        #expect(place(385, 100) == .init(isTop: true, isTucked: true))
        #expect(place(10, 600) == .init(isLeading: true, isTucked: true))
    }

    @Test func theHoldMenuFitsTheScreenAndReadsTopDown() {
        let screen = CGRect(x: 0, y: 60, width: 400, height: 750)
        let above = HoldMenu.frame(rows: 3, anchor: CGRect(x: 20, y: 700, width: 44, height: 44), in: screen)
        #expect(above.minX == 20 && above.maxY == 692)
        let below = HoldMenu.frame(rows: 3, anchor: CGRect(x: 0, y: 150, width: 400, height: 14), in: screen)
        #expect(below.minY == 172 && below.midX == 200)
        for frame in [above, below] {
            #expect(screen.contains(frame))
            #expect(HoldMenu.row(at: CGPoint(x: frame.midX, y: frame.minY + 5), in: frame, rows: 3) == 0)
            #expect(HoldMenu.row(at: CGPoint(x: frame.midX, y: frame.maxY - 5), in: frame, rows: 3) == 2)
        }
    }
}
