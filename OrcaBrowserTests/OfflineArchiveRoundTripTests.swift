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
    /// A page whose script, run again from a saved copy, swaps the article
    /// for a check screen, the way anti-bot scripts do.
    private static let checkedPage = """
    <html><head><title>Story</title><style>p{color:red}</style>
    <script>
    addEventListener('DOMContentLoaded', function () {
      if (document.documentElement.dataset.saved) { document.body.innerText = 'Verifying device'; }
    });
    </script></head><body><article><p>Hello offline</p></article></body></html>
    """

    private func archive(_ html: String, at base: URL) async throws -> Data {
        let view = WKWebView()
        let waiter = Waiter()
        view.navigationDelegate = waiter
        view.loadHTMLString(html, baseURL: base)
        await waiter.wait()
        _ = try await view.evaluateJavaScript("document.documentElement.dataset.saved = '1'")
        return try await withCheckedThrowingContinuation { c in view.createWebArchiveData { c.resume(with: $0) } }
    }

    @Test func archiveLoadsBackWithOriginalAddress() async throws {
        let base = URL(string: "https://example.com/story")!
        let data = try await archive("<html><body><article><p>Hello offline</p></article></body></html>", at: base)
        let view = WKWebView()
        let waiter = Waiter()
        view.navigationDelegate = waiter
        let navigation = view.load(data, mimeType: "application/x-webarchive", characterEncodingName: "utf-8", baseURL: base)
        await waiter.wait()
        let text = try await view.evaluateJavaScript("document.body.innerText") as? String
        #expect(text?.contains("Hello offline") == true)
        #expect(view.url == base)
        #expect(waiter.committed.first === navigation)
    }

    /// An address that can't be reached shows its saved copy as it was saved:
    /// the page's own scripts don't run again.
    @Test func unreachablePageShowsSavedCopyWithoutItsScripts() async throws {
        let url = URL(string: "https://orca-offline-test.invalid/story")!
        let file = OfflinePages.shared.directory.appending(path: "\(OfflinePages.key(for: url)).webarchive")
        try FileManager.default.createDirectory(at: OfflinePages.shared.directory, withIntermediateDirectories: true)
        try await archive(Self.checkedPage, at: url).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let tab = Tab()
        tab.load(url)
        for _ in 0..<150 where tab.offlineCopy == nil || tab.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        #expect(tab.offlineCopy?.isTextOnly == false)
        #expect(tab.loadError == nil)
        #expect(tab.url == url)
        let text = try await tab.webView?.evaluateJavaScript("document.body.innerText") as? String
        #expect(text?.contains("Hello offline") == true)
        #expect(text?.contains("Verifying") == false)
        tab.teardown()
    }
}
