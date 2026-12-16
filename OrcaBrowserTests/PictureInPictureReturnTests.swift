import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
@Suite(.serialized)
struct PictureInPictureReturnTests {
    /// A store with this many pages open and loaded, the last one current.
    private func store(pages count: Int) -> (BrowserStore, [Tab]) {
        let store = BrowserStore()
        for _ in 0..<count { store.open("about:blank") }
        let tabs = store.tabs
        for tab in tabs { store.select(tab) }
        return (store, tabs)
    }

    /// The "return to app" button in the picture in picture window.
    private func tapRestore() {
        NotificationCenter.default.post(name: PictureInPictureRestoreHook.didTapRestore, object: nil)
    }

    @Test func returningToTheVideoSwitchesToItsTab() {
        let store = BrowserStore()
        let first = store.tabs.first!
        store.openInBackground(URL(string: "https://example.com")!)
        let other = store.tabs.last!
        // The first tab played the video, and we've since moved on.
        store.select(other)
        #expect(store.selectedTabID == other.id)

        first.onPictureInPictureReturn?()
        #expect(store.selectedTabID == first.id)
    }

    @Test func returningToTheTabAlreadyShowingDoesNothing() {
        let store = BrowserStore()
        let current = store.selectedTab!
        current.onPictureInPictureReturn?()
        #expect(store.selectedTabID == current.id)
    }

    @Test func aNormalVideoDoesntOpenInsideTheIncognitoWindow() throws {
        let (store, tabs) = store(pages: 2)
        let (video, other) = (tabs[0], tabs[1])
        defer {
            store.closeIncognito()
            for tab in store.tabs { tab.teardown() }
        }
        video.pictureInPictureChanged(active: true)
        #expect(store.enterIncognito() == .entered)
        store.open("about:blank")
        store.open("about:blank")
        let inside = try #require(store.selectedTab)

        tapRestore()
        video.onPictureInPictureReturn?()
        #expect(store.space == .incognito)
        #expect(store.selectedTab?.id == inside.id)

        store.leaveIncognito()
        #expect(store.selectedTab?.id == other.id)
    }

    @Test func anIncognitoVideoStaysLockedAwayAfterLeaving() throws {
        let (store, tabs) = store(pages: 1)
        let normal = tabs[0]
        defer {
            store.closeIncognito()
            for tab in store.tabs { tab.teardown() }
        }
        #expect(store.enterIncognito() == .entered)
        store.open("about:blank")
        store.open("about:blank")
        let video = try #require(store.selectedTab)
        video.pictureInPictureChanged(active: true)

        store.leaveIncognito()
        #expect(!video.isLoaded && !video.isInPictureInPicture)
        tapRestore()
        video.onPictureInPictureReturn?()
        #expect(store.space == .normal)
        #expect(store.selectedTab?.id == normal.id)
        #expect(store.enterIncognito() == .needsChoice, "The window is still locked")
    }

    @Test func returningFromPictureInPictureInTheSameSpaceStillWorks() {
        let (store, tabs) = store(pages: 2)
        let video = tabs[0]
        defer { for tab in store.tabs { tab.teardown() } }
        video.pictureInPictureChanged(active: true)
        tapRestore()
        #expect(store.selectedTabID == video.id)
    }

    @Test func aVideoInPictureInPictureKeepsItsPage() {
        let (store, tabs) = store(pages: 5)
        let (video, others) = (tabs[0], tabs.dropFirst())
        defer { for tab in store.tabs { tab.teardown() } }
        store.select(video)
        video.pictureInPictureChanged(active: true)
        for tab in others { store.select(tab) }
        #expect(video.isLoaded, "Not unloaded for a fourth page")
        #expect(store.tabs.filter(\.isLoaded).count == BrowserStore.liveTabLimit)

        video.lastViewed = .distantPast
        store.enforceMemoryPolicy()
        #expect(video.isLoaded, "Not unloaded for being left alone")

        tapRestore()
        #expect(store.selectedTabID == video.id)
    }

    @Test func aPageThrownAwayLeavesPictureInPicture() {
        let (store, tabs) = store(pages: 3)
        let (stale, video, other) = (tabs[0], tabs[1], tabs[2])
        defer { for tab in store.tabs { tab.teardown() } }
        stale.pictureInPictureChanged(active: true)
        store.unloadBackgroundTabs()
        #expect(!stale.isInPictureInPicture)

        store.select(video)
        store.select(other)
        video.pictureInPictureChanged(active: true)
        tapRestore()
        #expect(store.selectedTabID == video.id)
    }
}
