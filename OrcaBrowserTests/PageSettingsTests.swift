import Foundation
import JavaScriptCore
import Testing
import WebKit
@testable import OrcaBrowser

/// A web view's user scripts keep the settings from when it was made. The
/// script sent when each page arrives must bring them up to date.
@MainActor
@Suite(.serialized)
struct PageSettingsTests {
    private func makeSettings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "PageSettingsTests-\(UUID())")!)
    }

    /// A Reddit page with one app pop-up, after the user script that was
    /// baked into the web view has run.
    private func redditPage(bakedBlocking: Bool) -> (JSContext, errors: () -> [String]) {
        let (context, errors) = redditPageBeforeScripts()
        context.evaluateScript(RedditPrompt.userScript(enabled: bakedBlocking).source)
        return (context, errors)
    }

    /// The same page before any of the app's scripts have run.
    private func redditPageBeforeScripts() -> (JSContext, errors: () -> [String]) {
        let context = JSContext()!
        var problems: [String] = []
        context.exceptionHandler = { _, error in problems.append(error?.toString() ?? "unknown") }
        context.evaluateScript("""
        var window = this;
        var location = { hostname: 'www.reddit.com' };
        var removed = 0;
        var unlocked = 0;
        var sheet = { remove() { removed += 1; } };
        var classList = { remove() { unlocked += 1; } };
        var style = {};
        var document = {
          createElement: () => style,
          head: { appendChild() {} },
          documentElement: { classList },
          body: { classList },
          querySelectorAll: () => removed ? [] : [sheet],
        };
        var MutationObserver = function () { this.observe = () => {}; };
        var requestAnimationFrame = () => 0;
        """)
        return (context, { problems })
    }

    @Test func turningRedditBlockingOnReachesAPageMadeWithItOff() {
        let (context, errors) = redditPage(bakedBlocking: false)
        #expect(context.evaluateScript("removed").toInt32() == 0)
        #expect(context.evaluateScript("style.disabled").toBool())

        let settings = makeSettings()
        settings.blockRedditPrompt = true
        context.evaluateScript(TabWebController.pageSettingsScript(settings))

        #expect(context.evaluateScript("window.__blockRedditPrompt").toBool())
        #expect(!context.evaluateScript("style.disabled").toBool())
        #expect(context.evaluateScript("removed").toInt32() == 1)
        #expect(context.evaluateScript("unlocked").toInt32() == 2)
        #expect(errors().isEmpty, "\(errors())")
    }

    @Test func turningRedditBlockingOffReachesAPageMadeWithItOn() {
        let (context, errors) = redditPage(bakedBlocking: true)
        #expect(!context.evaluateScript("style.disabled").toBool())

        let settings = makeSettings()
        settings.blockRedditPrompt = false
        context.evaluateScript(TabWebController.pageSettingsScript(settings))

        #expect(!context.evaluateScript("window.__blockRedditPrompt").toBool())
        #expect(context.evaluateScript("style.disabled").toBool())
        #expect(errors().isEmpty, "\(errors())")
    }

    @Test(arguments: [(true, false), (false, true)])
    func youTubeTopBarFollowsTheCurrentSettings(hidesOpenApp: Bool, showsTools: Bool) {
        let context = JSContext()!
        context.evaluateScript("var window = this;")
        // What the web view was made with.
        context.evaluateScript(YouTubeHeader.settingsScript(hidesOpenApp: !hidesOpenApp, showsTools: !showsTools))

        let settings = makeSettings()
        settings.hidesOpenApp = hidesOpenApp
        settings.showsHeaderTools = showsTools
        context.evaluateScript(TabWebController.pageSettingsScript(settings))

        #expect(context.evaluateScript("window.__orcaHeader.hidesOpenApp").toBool() == hidesOpenApp)
        #expect(context.evaluateScript("window.__orcaHeader.showsTools").toBool() == showsTools)
    }

    /// WebKit doesn't promise the script sent at commit runs after the
    /// document-start user scripts, so a page made with the old settings
    /// must keep the current ones whichever runs first.
    @Test(arguments: [true, false])
    func currentRedditSettingWinsWhenItArrivesFirst(blocking: Bool) {
        let (context, errors) = redditPageBeforeScripts()
        let settings = makeSettings()
        settings.blockRedditPrompt = blocking
        context.evaluateScript(TabWebController.pageSettingsScript(settings))
        context.evaluateScript(RedditPrompt.userScript(enabled: !blocking).source)

        #expect(context.evaluateScript("window.__blockRedditPrompt").toBool() == blocking)
        #expect(context.evaluateScript("style.disabled").toBool() == !blocking)
        #expect(context.evaluateScript("removed").toInt32() == (blocking ? 1 : 0))
        #expect(errors().isEmpty, "\(errors())")
    }

    @Test(arguments: [(true, false), (false, true)])
    func currentYouTubeTopBarSettingsWinWhenTheyArriveFirst(hidesOpenApp: Bool, showsTools: Bool) {
        let context = JSContext()!
        var problems: [String] = []
        context.exceptionHandler = { _, error in problems.append(error?.toString() ?? "unknown") }
        context.evaluateScript("""
        var window = this;
        var top = this;
        var location = { hostname: 'm.youtube.com', pathname: '/watch', search: '?v=abc' };
        var navigator = { language: 'en-US' };
        var element = () => ({ style: { setProperty() {}, removeProperty() {} }, appendChild() {},
                               append() {}, addEventListener() {}, setAttribute() {} });
        var document = { querySelector: () => null, querySelectorAll: () => [], getElementById: () => null,
                         createElement: element, createElementNS: element,
                         head: { appendChild() {} }, documentElement: { appendChild() {} } };
        var setInterval = () => 0;
        var setTimeout = () => 0;
        """)
        let settings = makeSettings()
        settings.hidesOpenApp = hidesOpenApp
        settings.showsHeaderTools = showsTools
        context.evaluateScript(TabWebController.pageSettingsScript(settings))
        context.evaluateScript(YouTubeHeader.userScript(hidesOpenApp: !hidesOpenApp, showsTools: !showsTools).source)

        #expect(context.evaluateScript("window.__orcaHeader.hidesOpenApp").toBool() == hidesOpenApp)
        #expect(context.evaluateScript("window.__orcaHeader.showsTools").toBool() == showsTools)
        #expect(problems.isEmpty, "\(problems)")
    }

    /// Through a real tab: settings changed after its web view was made
    /// reach the next page it loads, without telling the open page.
    @Test func newPagesInAnExistingTabUseTheCurrentSettings() async throws {
        let shared = AppSettings.shared
        let saved = (shared.blockRedditPrompt, shared.hidesOpenApp, shared.showsHeaderTools)
        defer { (shared.blockRedditPrompt, shared.hidesOpenApp, shared.showsHeaderTools) = saved }
        shared.blockRedditPrompt = false
        shared.hidesOpenApp = false
        shared.showsHeaderTools = true

        let tab = Tab()
        defer { tab.teardown() }
        // Tabs create WebKit only once they navigate.
        tab.load(URL(string: "about:blank")!, input: "settings")
        let web = try #require(tab.webView)

        web.loadHTMLString("<html><body>one</body></html>", baseURL: URL(string: "https://www.reddit.com/")!)
        #expect(try await pageValues(web, becoming: "www.reddit.com false {\"hidesOpenApp\":false,\"showsTools\":true}")
            == "www.reddit.com false {\"hidesOpenApp\":false,\"showsTools\":true}")

        shared.blockRedditPrompt = true
        shared.hidesOpenApp = true
        shared.showsHeaderTools = false
        let current = "true {\"hidesOpenApp\":true,\"showsTools\":false}"

        web.loadHTMLString("<html><body>two</body></html>", baseURL: URL(string: "https://www.youtube.com/")!)
        #expect(try await pageValues(web, becoming: "www.youtube.com " + current) == "www.youtube.com " + current)

        web.loadHTMLString("<html><body>three</body></html>", baseURL: URL(string: "https://www.reddit.com/")!)
        #expect(try await pageValues(web, becoming: "www.reddit.com " + current) == "www.reddit.com " + current)
    }

    /// The page's host and the two settings as the page sees them, once they
    /// become `expected` or after ten seconds, on slow machines too.
    private func pageValues(_ web: WKWebView, becoming expected: String) async throws -> String? {
        var value: String?
        for _ in 0..<100 {
            value = try? await web.evaluateJavaScript(
                "location.hostname + ' ' + window.__blockRedditPrompt + ' ' + JSON.stringify(window.__orcaHeader)"
            ) as? String
            if value == expected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return value
    }
}
