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

    /// Saves `html` as the copy of `url`, with `text` as its backup if given.
    private func saveCopy(_ html: String, text: String? = nil, of url: URL) async throws -> [URL] {
        let key = OfflinePages.key(for: url)
        let directory = OfflinePages.shared.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let archiveFile = directory.appending(path: "\(key).webarchive")
        try await archive(html, at: url).write(to: archiveFile)
        guard let text else { return [archiveFile] }
        let textFile = directory.appending(path: "\(key).json")
        let json = ["url": url.absoluteString, "title": "Story", "text": text]
        try JSONSerialization.data(withJSONObject: json).write(to: textFile)
        return [archiveFile, textFile]
    }

    private func showCopy(of url: URL) async throws -> Tab {
        let tab = Tab()
        tab.load(url)
        for _ in 0..<150 where tab.offlineCopy == nil || tab.isLoading { try await Task.sleep(for: .milliseconds(100)) }
        return tab
    }

    /// A page its scripts fill in shows its saved text instead, since its
    /// scripts are off in a copy.
    @Test func pageBuiltByScriptsFallsBackToText() async throws {
        let url = URL(string: "https://orca-offline-test.invalid/app")!
        let article = String(repeating: "Paragraph of the story. ", count: 100)
        let page = """
        <html><head><title>App</title><script>
        addEventListener('DOMContentLoaded', function () { document.body.innerText = 'Loaded by script'; });
        </script></head><body><div id="root">Loading…</div></body></html>
        """
        let files = try await saveCopy(page, text: article, of: url)
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }

        let tab = try await showCopy(of: url)
        for _ in 0..<50 where tab.offlineCopy?.isTextOnly != true { try await Task.sleep(for: .milliseconds(100)) }
        #expect(tab.offlineCopy?.isTextOnly == true)
        #expect(tab.loadError == nil)
        #expect(tab.url == url)
        let text = try await tab.webView?.evaluateJavaScript("document.body.innerText") as? String
        #expect(text?.contains("Paragraph of the story.") == true)
        tab.teardown()
    }

    /// A full copy that shows its text stays as it is.
    @Test func fullCopyWithItsTextStays() async throws {
        let url = URL(string: "https://orca-offline-test.invalid/full")!
        let files = try await saveCopy(Self.checkedPage, text: "Hello offline", of: url)
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }

        let tab = try await showCopy(of: url)
        try await Task.sleep(for: .milliseconds(500))
        #expect(tab.offlineCopy?.isTextOnly == false)
        tab.teardown()
    }

    /// With no connection, a link tapped or a reload leaves the page
    /// showing as it is, instead of covering it with an error.
    @Test func noConnectionKeepsThePageShowing() async throws {
        let url = URL(string: "https://orca-offline-test.invalid/stay")!
        let files = try await saveCopy(Self.checkedPage, of: url)
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        let tab = try await showCopy(of: url)
        #expect(tab.offlineCopy != nil)

        func offline(_ failed: URL) -> NSError {
            NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                    userInfo: [NSURLErrorFailingURLErrorKey: failed])
        }
        // Reloading the page itself: it stays, without loading the copy again.
        tab.pageDidFail(offline(url), navigation: nil, beforeCommit: true)
        #expect(tab.loadError == nil)
        #expect(tab.showsNoConnection)
        #expect(tab.offlineCopy != nil)
        #expect(tab.isLoading == false)
        // A link to a page with no copy.
        tab.pageDidFail(offline(URL(string: "https://orca-offline-test.invalid/other")!), navigation: nil, beforeCommit: true)
        #expect(tab.loadError == nil)
        #expect(tab.offlineCopy != nil)
        let text = try await tab.webView?.evaluateJavaScript("document.body.innerText") as? String
        #expect(text?.contains("Hello offline") == true)

        // A form that couldn't be sent says so, rather than leaving the page.
        tab.mainFrameRequestIsGET = false
        tab.pageDidFail(offline(URL(string: "https://orca-offline-test.invalid/form")!), navigation: nil, beforeCommit: true)
        #expect(tab.loadError?.failedURL?.lastPathComponent == "form")
        #expect(tab.loadError?.retriesSafely == false)
        tab.mainFrameRequestIsGET = true

        // A site that's down, with a connection, still says so.
        tab.pageDidFail(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost,
                                userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://orca-offline-test.invalid/down")!]),
                        navigation: nil, beforeCommit: true)
        #expect(tab.loadError?.coversPage == true)
        #expect(tab.loadError?.failedURL?.lastPathComponent == "down")
        tab.teardown()
    }
}
