import Foundation
import Testing
@testable import OrcaBrowser

struct ArchivePageTests {
    private let story = URL(string: "https://www.example.com/2026/11/08/a-story")!

    @Test func opensTheNewestCopyWithoutTrackingOrFragment() {
        let page = URL(string: "https://www.example.com/story?id=4&utm_source=x&fbclid=y#comments")!
        #expect(ArchivePage.url(for: page)?.absoluteString == "https://archive.ph/newest/https://www.example.com/story?id=4")
        let tracked = URL(string: "https://example.com/story?utm_medium=email")!
        #expect(ArchivePage.url(for: tracked)?.absoluteString == "https://archive.ph/newest/https://example.com/story")
    }

    @Test func skipsPagesThatCantBeArchived() {
        #expect(ArchivePage.url(for: URL(string: "about:blank")!) == nil)
        #expect(ArchivePage.url(for: URL(string: "https://archive.ph/abc12")!) == nil)
        #expect(ArchivePage.url(for: URL(string: "https://www.archive.today/abc12")!) == nil)
    }

    @Test func articlesAreRecognizedByTheirMarks() {
        #expect(ArchivePage.isArticle(story, signals: .init(ogType: "article")))
        #expect(ArchivePage.isArticle(story, signals: .init(schemaTypes: ["WebPage", "NewsArticle"])))
        #expect(ArchivePage.isArticle(story, signals: .init(hasPublishedTime: true)))
        #expect(ArchivePage.isArticle(story, signals: .init(articleWords: 800)))
    }

    @Test func otherPagesAreNotArticles() {
        #expect(!ArchivePage.isArticle(story, signals: .init(ogType: "website", articleWords: 40)))
        #expect(!ArchivePage.isArticle(URL(string: "https://www.example.com/")!, signals: .init(ogType: "article")))
        #expect(!ArchivePage.isArticle(URL(string: "https://archive.ph/abc12")!, signals: .init(ogType: "article")))
    }

    @Test(arguments: [
        "https://www.instagram.com/p/abc123/", "https://x.com/someone/status/1", "https://mobile.twitter.com/someone/status/1",
        "https://www.facebook.com/someone/posts/1", "https://old.reddit.com/r/swift/comments/1/a_post/",
    ])
    func socialSitesAreNeverArticles(_ address: String) {
        let signals = ArchivePage.ArticleSignals(
            ogType: "article", schemaTypes: ["Article"], hasPublishedTime: true, articleWords: 800
        )
        #expect(!ArchivePage.isArticle(URL(string: address)!, signals: signals))
    }

    @Test func sitesThatOnlyEndLikeASocialSiteStillCount() {
        #expect(ArchivePage.isArticle(URL(string: "https://www.netflix.com/a-story")!, signals: .init(ogType: "article")))
    }

    @Test func forumPostsAreNotArticles() {
        #expect(!ArchivePage.isArticle(story, signals: .init(ogType: "article", schemaTypes: ["DiscussionForumPosting"])))
        #expect(ArchivePage.isArticle(story, signals: .init(schemaTypes: ["NewsArticle", "DiscussionForumPosting"])))
    }
}
