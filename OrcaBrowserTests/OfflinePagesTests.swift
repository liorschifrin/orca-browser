import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
struct OfflinePagesTests {
    @Test func keyIgnoresFragmentOnly() {
        let page = URL(string: "https://example.com/article?id=1")!
        #expect(OfflinePages.key(for: page) == OfflinePages.key(for: URL(string: "https://example.com/article?id=1#comments")!))
        #expect(OfflinePages.key(for: page) != OfflinePages.key(for: URL(string: "https://example.com/article?id=2")!))
    }

    @Test func pruningDropsOldestBeyondBudget() {
        let files = [
            OfflinePages.StoredFile(name: "old", size: 40, date: Date(timeIntervalSince1970: 1)),
            OfflinePages.StoredFile(name: "new", size: 40, date: Date(timeIntervalSince1970: 3)),
            OfflinePages.StoredFile(name: "middle", size: 40, date: Date(timeIntervalSince1970: 2)),
        ]
        #expect(OfflinePages.filesToRemove(files, budget: 100) == ["old"])
        #expect(OfflinePages.filesToRemove(files, budget: 120).isEmpty)
        #expect(OfflinePages.filesToRemove(files, budget: 30) == ["new", "middle", "old"])
    }

    @Test func textPageEscapesAndSplitsParagraphs() {
        let html = OfflinePages.textPage(title: "A <b> & C", text: "First line\n\n  <script>x</script>\nLast")
        #expect(html.contains("<h1>A &lt;b&gt; &amp; C</h1>"))
        #expect(html.contains("<p>First line</p>"))
        #expect(html.contains("<p>&lt;script&gt;x&lt;/script&gt;</p>"))
        #expect(html.contains("<p>Last</p>"))
        #expect(!html.contains("<script>"))
    }

    @Test func onlyConnectionFailuresUseSavedCopies() {
        #expect(OfflinePages.isUnreachable(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
        #expect(OfflinePages.isUnreachable(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        #expect(!OfflinePages.isUnreachable(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)))
        #expect(!OfflinePages.isUnreachable(NSError(domain: "WebKitErrorDomain", code: NSURLErrorNotConnectedToInternet)))
    }

    @Test func onlyWebPagesAreSaved() {
        #expect(OfflinePages.isSaveable(URL(string: "https://example.com")!))
        #expect(!OfflinePages.isSaveable(URL(string: "about:blank")!))
        #expect(!OfflinePages.isSaveable(URL(string: "file:///tmp/a.html")!))
    }
}

extension OfflinePagesTests {
    @Test func aCheckScreenDoesNotReplaceAGoodCopy() {
        #expect(OfflinePages.isLikelyReplacement(old: 8_000, new: 200))
        #expect(!OfflinePages.isLikelyReplacement(old: 8_000, new: 6_000))
        // A short page may change freely.
        #expect(!OfflinePages.isLikelyReplacement(old: 500, new: 10))
    }

    /// A slow site isn't the phone being offline: its error, with Try Again,
    /// still shows.
    @Test func aTimeoutIsNotNoConnection() {
        #expect(OfflinePages.isOffline(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
        #expect(!OfflinePages.isOffline(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        #expect(OfflinePages.isUnreachable(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
    }
}
