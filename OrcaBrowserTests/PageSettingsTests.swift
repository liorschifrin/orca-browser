import Foundation
import JavaScriptCore
import Testing
import WebKit
@testable import OrcaBrowser

/// A web view's user scripts keep the settings from when it was made. The
/// script sent when each page arrives must bring them up to date.
struct PageSettingsTests {
    private func makeSettings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "PageSettingsTests-\(UUID())")!)
    }

    /// A Reddit page with one app pop-up, after the user script that was
    /// baked into the web view has run.
    private func redditPage(bakedBlocking: Bool) -> (JSContext, errors: () -> [String]) {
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
        context.evaluateScript(RedditPrompt.userScript(enabled: bakedBlocking).source)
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
}
