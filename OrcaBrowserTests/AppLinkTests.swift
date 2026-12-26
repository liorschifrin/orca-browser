import Foundation
import Testing
import WebKit
@testable import OrcaBrowser

struct AppLinkTests {
    @Test(arguments: [
        ("https://apps.apple.com/app/id6753721487", "itms-appss://apps.apple.com/app/id6753721487"),
        (
            "https://apps.apple.com/app/apple-store/id6811986917?pt=129455565&ct=yt-ep99&mt=8",
            "itms-appss://apps.apple.com/app/apple-store/id6811986917?pt=129455565&ct=yt-ep99&mt=8"
        ),
        ("https://APPS.apple.com/us/app/x/id1", "itms-appss://APPS.apple.com/us/app/x/id1"),
        ("http://itunes.apple.com/app/id1", "itms-appss://itunes.apple.com/app/id1"),
        ("https://itunes.apple.com/us/app/x/id1", "itms-appss://itunes.apple.com/us/app/x/id1"),
        ("itms-appss://apps.apple.com/app/id1", "itms-appss://apps.apple.com/app/id1"),
        ("itms-apps://itunes.apple.com/app/id1", "itms-apps://itunes.apple.com/app/id1"),
        ("tel:+15551234567", "tel:+15551234567"),
        ("mailto:someone@example.com?subject=Hi", "mailto:someone@example.com?subject=Hi"),
        ("sms:+15551234567", "sms:+15551234567"),
        ("facetime:someone@example.com", "facetime:someone@example.com"),
        ("youtube://watch?v=5C_GbASnAZc", "youtube://watch?v=5C_GbASnAZc"),
    ])
    func opensInOtherApp(address: String, expected: String) {
        #expect(AppLink.appURL(for: URL(string: address)!)?.absoluteString == expected)
    }

    @Test(arguments: [
        "https://www.apple.com/app-store/",
        "https://apps.apple.com.evil.example/app/id1",
        "https://notapps.apple.com/app/id1",
        "https://m.youtube.com/watch?v=5C_GbASnAZc",
        "about:blank",
        "https://itunes.apple.com/lookup?id=284910350",
        "https://itunes.apple.com/search?term=clock",
        "data:text/html,hi",
        "blob:https://example.com/0f1e2d",
        "javascript:void(0)",
    ])
    func leavesOtherAddressesAlone(address: String) {
        #expect(AppLink.appURL(for: URL(string: address)!) == nil)
    }
}

/// A tap lets what it started open an app without asking, but only that.
struct LinkTapTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)

    @Test func tapLeadsToAppThroughRedirect() {
        var tap = LinkTap()
        tap.record(fromPage: true, at: start)
        // The tapped link redirects to the App Store a moment later.
        let opened1 = tap.use(at: start.addingTimeInterval(1))
        #expect(opened1)
        // A tap opens one app, once.
        let opened2 = tap.use(at: start.addingTimeInterval(2))
        #expect(!opened2)
    }

    @Test(arguments: [
        NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled),
        NSError(domain: "WebKitErrorDomain", code: 102),
    ])
    func replacedLoadKeepsTap(error: NSError) {
        var tap = LinkTap()
        tap.record(fromPage: true, at: start)
        // A rewritten redirect replaces the tapped load; the new one can still hand off.
        tap.loadFailed(error)
        let opened3 = tap.use(at: start.addingTimeInterval(1))
        #expect(opened3)
    }

    @Test(arguments: [
        NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost),
        NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet),
        NSError(domain: NSURLErrorDomain, code: NSURLErrorUnsupportedURL),
        NSError(domain: "WebKitErrorDomain", code: 101),
    ])
    func failedLoadMakesPageAsk(error: NSError) {
        var tap = LinkTap()
        tap.record(fromPage: true, at: start)
        tap.loadFailed(error)
        // The page's own script asks for an app right after: it must ask first.
        let opened4 = tap.use(at: start.addingTimeInterval(1))
        #expect(!opened4)
    }

    @Test func newTapAfterFailedLoadCounts() {
        var tap = LinkTap()
        tap.record(fromPage: true, at: start)
        tap.loadFailed(offline)
        tap.record(fromPage: true, at: start.addingTimeInterval(2))
        let opened5 = tap.use(at: start.addingTimeInterval(3))
        #expect(opened5)
    }

    @Test func tapInFrameOrOldTapDoesNotCount() {
        var tap = LinkTap()
        tap.record(fromPage: true, at: start)
        let opened6 = tap.use(at: start.addingTimeInterval(LinkTap.lifetime))
        #expect(!opened6)
        tap.record(fromPage: true, at: start)
        tap.record(fromPage: false, at: start)
        let opened7 = tap.use(at: start)
        #expect(!opened7)
        tap.record(fromPage: true, at: start)
        tap.clear()
        let opened8 = tap.use(at: start)
        #expect(!opened8)
    }
}

/// The browser can only tell a real tap from a page script clicking a link
/// through a flag WebKit leaves out of its public API. If WebKit drops it,
/// this says so before app links quietly start asking every time.
struct WebKitPrivateAPITests {
    @Test func navigationActionsSayWhetherTheUserTapped() {
        #expect(WKNavigationAction.instancesRespond(to: NSSelectorFromString("_isUserInitiated")))
    }
}
