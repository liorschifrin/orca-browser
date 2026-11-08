import Foundation
import Testing
import WebKit
@testable import OrcaBrowser

@MainActor
private final class Waiter: NSObject, WKNavigationDelegate {
    var committed: [WKNavigation] = []
    var continuation: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { committed.append(navigation) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
}

@MainActor
struct OfflineArchiveRoundTripTests {
    @Test func archiveLoadsBackWithOriginalAddress() async throws {
        let base = URL(string: "https://example.com/story")!
        let first = WKWebView()
        let waiter = Waiter()
        first.navigationDelegate = waiter
        first.loadHTMLString("<html><head><title>Story</title><style>p{color:red}</style></head><body><article><p>Hello offline</p></article></body></html>", baseURL: base)
        await waiter.wait()
        let data = try await withCheckedThrowingContinuation { c in first.createWebArchiveData { c.resume(with: $0) } }
        #expect(data.count > 0)

        let second = WKWebView()
        let waiter2 = Waiter()
        second.navigationDelegate = waiter2
        let navigation = second.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: base)
        await waiter2.wait()
        let text = try await second.evaluateJavaScript("document.body.innerText") as? String
        let color = try await second.evaluateJavaScript("getComputedStyle(document.querySelector('p')).color") as? String
        #expect(text?.contains("Hello offline") == true)
        #expect(second.url == base)
        #expect(waiter2.committed.first === navigation)
    }
}
