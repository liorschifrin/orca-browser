import Foundation
import Testing
@testable import OrcaBrowser

struct XPostTitleTests {
    @Test(arguments: [
        ("https://x.com/NASA/status/123/video/1", "https://x.com/NASA/status/123"),
        ("https://x.com/NASA/status/123/photo/2?s=46", "https://x.com/NASA/status/123"),
        ("https://mobile.twitter.com/NASA/status/123/photo/1", "https://x.com/NASA/status/123"),
        ("https://x.com/i/status/123/video/1", "https://x.com/i/status/123"),
    ])
    func mediaViewerBelongsToItsPost(viewer: String, post: String) {
        #expect(XPostTitle.post(forMediaViewer: URL(string: viewer)!) == URL(string: post)!)
    }

    @Test(arguments: [
        "https://x.com/NASA/status/123",
        "https://x.com/home",
        "https://x.com/NASA/media",
        "https://x.com/NASA/status/abc/video/1",
        "https://x.com/NASA/status/123/analytics/1",
        "https://example.com/NASA/status/123/video/1",
    ])
    func otherPagesAreNotMediaViewers(address: String) {
        #expect(XPostTitle.post(forMediaViewer: URL(string: address)!) == nil)
    }

    @Test func titleFollowsXsFormat() {
        let html = """
        <blockquote class="twitter-tweet"><p lang="en" dir="ltr">&gt;be Lauren<br>&gt;said &quot;hi&quot; &amp; left \
        <a href="https://t.co/abc">example.com/page</a> <a href="https://t.co/8c">pic.twitter.com/8crCV1Eqzv</a></p>\
        &mdash; Zach (@ZryMiller) <a href="https://x.com/ZryMiller/status/1">December 15, 2026</a></blockquote>
        """
        #expect(XPostTitle.title(author: "Zach", html: html)
            == "Zach on X: \">be Lauren >said \"hi\" & left example.com/page\" / X")
    }

    @Test func postWithOnlyMediaIsNamedForItsAuthor() {
        let html = #"<blockquote><p lang="zxx" dir="ltr"><a href="https://t.co/x">pic.x.com/abc</a></p>&mdash; NASA</blockquote>"#
        #expect(XPostTitle.title(author: "NASA", html: html) == "NASA on X")
    }

    @Test func longTextIsShortened() throws {
        let words = String(repeating: "word ", count: 100)
        let title = try #require(XPostTitle.title(author: "A", html: "<p>\(words)</p>"))
        #expect(title.hasSuffix("…\" / X"))
        #expect(title.count < XPostTitle.textLimit + 20)
    }

    @Test func titleOfPageUnderViewerIsLeftOver() {
        #expect(XPostTitle.isLeftOver("Home / X", from: "Home / X"))
        #expect(XPostTitle.isLeftOver("(2) Home / X", from: "Home / X"))
        #expect(XPostTitle.isLeftOver("Videos / X", from: "(9+) Videos / X"))
        #expect(!XPostTitle.isLeftOver("NASA on X: \"Liftoff\" / X", from: "Home / X"))
        // Opened directly: nothing was showing before.
        #expect(!XPostTitle.isLeftOver("NASA on X: \"Liftoff\" / X", from: nil))
    }

    @Test func entitiesAreDecoded() {
        #expect(XPostTitle.decodeEntities("&#39;&#x1F680;&unknown;&lt;") == "'🚀&unknown;<")
    }
}
