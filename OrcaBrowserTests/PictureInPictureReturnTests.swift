import Foundation
import Testing
import WebKit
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

    @Test func aCrashedPageLeavesPictureInPicture() {
        let (store, tabs) = store(pages: 3)
        let (crashed, video) = (tabs[0], tabs[1])
        defer { for tab in store.tabs { tab.teardown() } }
        crashed.pictureInPictureChanged(active: true)
        crashed.pageProcessDidTerminate()
        #expect(!crashed.isInPictureInPicture)

        crashed.lastViewed = .distantPast
        store.enforceMemoryPolicy()
        #expect(!crashed.isLoaded, "Unloaded like any page left alone")

        store.select(crashed)
        store.select(tabs[2])
        video.pictureInPictureChanged(active: true)
        tapRestore()
        #expect(store.selectedTabID == video.id)
    }

    @Test func aNewDocumentLeavesPictureInPicture() {
        let (store, tabs) = store(pages: 1)
        defer { for tab in store.tabs { tab.teardown() } }
        tabs[0].pictureInPictureChanged(active: true)
        tabs[0].pageDidCommit()
        #expect(!tabs[0].isInPictureInPicture)
    }

    @Test func onlyTheLatestVideoHoldsPictureInPicture() {
        let (store, tabs) = store(pages: 5)
        let (older, newer) = (tabs[0], tabs[1])
        defer { for tab in store.tabs { tab.teardown() } }
        store.select(older)
        older.pictureInPictureChanged(active: true)
        store.select(newer)
        newer.pictureInPictureChanged(active: true)
        #expect(!older.isInPictureInPicture && newer.isInPictureInPicture)

        for tab in tabs.dropFirst(2) { store.select(tab) }
        #expect(newer.isLoaded && !older.isLoaded, "Only the latest keeps its page")
    }

    @Test func onlyYouTubeFramesReportPictureInPicture() {
        for host in ["youtube.com", "www.youtube.com", "M.YouTube.com", "www.youtube-nocookie.com"] {
            #expect(PlaybackControl.isYouTube(host: host), "\(host)")
        }
        for host in ["example.com", "notyoutube.com", "youtube.com.example.com", "youtube-nocookie.co", ""] {
            #expect(!PlaybackControl.isYouTube(host: host), "\(host)")
        }
    }

    /// Loads an empty page as if from `site`, then has it claim picture in picture.
    private func claimPictureInPicture(from site: String, in tab: Tab) async throws {
        let view = try #require(tab.webView)
        view.loadHTMLString("<html><body></body></html>", baseURL: URL(string: site)!)
        for _ in 0..<50 where view.url?.host != URL(string: site)!.host || view.isLoading {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await postPictureInPicture(in: tab)
    }

    /// Posts from the page that's already loaded, so no late commit undoes it.
    private func postPictureInPicture(in tab: Tab, world: WKContentWorld = .page) async throws {
        let view = try #require(tab.webView)
        _ = try await view.evaluateJavaScript(
            "window.webkit.messageHandlers.\(BackgroundPlayback.pictureInPictureMessageName).postMessage({ active: true }); 0",
            in: nil, contentWorld: world
        )
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func anotherSiteCantClaimPictureInPicture() async throws {
        let (store, tabs) = store(pages: 1)
        defer { for tab in store.tabs { tab.teardown() } }
        try await claimPictureInPicture(from: "https://example.com/", in: tabs[0])
        #expect(!tabs[0].isInPictureInPicture)
        // The app's own script reports videos on any site.
        try await postPictureInPicture(in: tabs[0], world: SiteVideoControl.world)
        #expect(tabs[0].isInPictureInPicture)
        // The same claim from a YouTube player is heard.
        tabs[0].pageDidCommit()
        #expect(!tabs[0].isInPictureInPicture)
        try await claimPictureInPicture(from: "https://www.youtube-nocookie.com/", in: tabs[0])
        #expect(tabs[0].isInPictureInPicture)
    }
}
