import Foundation
import Testing
import WebKit
@testable import OrcaBrowser

struct XPostLimitSettingsTests {
    private func makeDefaults() -> UserDefaults { UserDefaults(suiteName: "XPostLimitTests-\(UUID())")! }

    @Test func onByDefaultWithFiftyPosts() {
        let settings = AppSettings(defaults: makeDefaults())
        #expect(settings.limitsXPosts)
        #expect(settings.xPostLimit == 50)
    }

    @Test func pagesGetTheCountOrNothingWhenOff() {
        let settings = AppSettings(defaults: makeDefaults())
        let budget = DailyBudget(key: "test", defaults: makeDefaults())
        budget.record("1")
        #expect(XPostLimit.pageSettings(settings, budget: budget)?.seen == ["1"])
        settings.limitsXPosts = false
        #expect(XPostLimit.pageSettings(settings, budget: budget) == nil)
        #expect(XPostLimit.setScript(nil).contains("window.__orcaX = null;"))
    }
}

/// Runs the page script on a page laid out like X's home feed: rows of 300
/// points in a list as tall as all of them. Post IDs run from 1000.
@MainActor
struct XPostLimitPageTests {
    /// Stands in for the app: keeps the count and answers each post.
    private final class App: NSObject, WKScriptMessageHandler {
        var seen: [String]
        var limit: Int
        var answers = true
        weak var web: WKWebView?

        init(limit: Int, seen: [String]) {
            self.limit = limit
            self.seen = seen
        }

        var settings: XPostLimit.PageSettings {
            .init(limit: limit, seen: seen, resetsAt: 9_999_999_999_999, resetsAtLabel: "6:00 AM")
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let id = (message.body as? [String: Any])?["id"] as? String else { return }
            if !seen.contains(id), seen.count < limit { seen.append(id) }
            if answers {
                web?.evaluateJavaScript(XPostLimit.setScript(settings, answering: id), in: nil, in: XPostLimit.world)
            }
        }
    }

    private static let html = """
    <html><head><meta name="viewport" content="width=device-width"><style>body { margin: 0 }</style></head><body><main>
    <div><ul data-virtualized style="position: relative; margin: 0; padding: 0; height: 30000px"></ul></div></main><script>
    const list = document.querySelector("ul");
    const row = (id, y) => {
      const row = document.createElement("li");
      row.style.cssText = `position: absolute; top: 0; width: 100%; height: 300px; transform: translateY(${y}px)`;
      row.innerHTML = `<div role="article" style="height: 300px"><article>
        <div role="link" data-href="/b/status/5"><a href="/b/status/5">quoted</a></div>
        <a href="/a/status/${id}">time</a><a href="/a/status/${id}/photo/1">photo</a></article></div>`;
      return row;
    };
    for (let i = 0; i < 100; i++) list.append(row(1000 + i, i * 300));
    // What X does with new posts: puts them on top.
    window.addAbove = (ids) => {
      const shift = ids.length * 300;
      for (const old of list.children) {
        old.style.transform = `translateY(${Number(old.style.transform.match(/\\d+/)[0]) + shift}px)`;
      }
      ids.forEach((id, i) => list.prepend(row(id, (ids.length - 1 - i) * 300)));
      list.style.height = `${parseInt(list.style.height) + shift}px`;
    };
    </script></body></html>
    """

    /// A page 600 points tall, so two posts fit.
    private func open(
        _ address: String = "https://x.com/home", limit: Int, seen: [String] = [], onScreen: Bool = true
    ) async throws -> (WKWebView, App) {
        let app = App(limit: limit, seen: seen)
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(app, contentWorld: XPostLimit.world, name: XPostLimit.messageName)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: configuration)
        app.web = web
        web.loadHTMLString(Self.html, baseURL: URL(string: address))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("document.querySelectorAll('li').length") as? Int) == 100 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        // A page outside a window counts as hidden and draws no frames, so
        // `sweep` stands in for the frames.
        try await run(web, """
        Object.defineProperty(document, "visibilityState", { get: () => "visible" });
        window.__orcaOnScreen = \(onScreen);
        \(XPostLimit.setScript(app.settings))
        """)
        try await run(web, XPostLimit.source)
        try await settle()
        return (web, app)
    }

    private func run(_ web: WKWebView, _ script: String) async throws {
        _ = try await web.evaluateJavaScript(script + "; true", in: nil, contentWorld: XPostLimit.world)
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private func scroll(_ web: WKWebView, to y: Int) async throws {
        try await run(web, "window.scrollTo(0, \(y)); window.__applyOrcaX([])")
        try await settle()
    }

    private struct State: Equatable {
        var height: Int
        var card: String?
        var badge: String?
    }

    private func state(_ web: WKWebView) async throws -> State {
        let value = try await web.evaluateJavaScript("""
        [document.querySelector("ul").offsetHeight,
         document.querySelector("#orca-x-card strong")?.textContent ?? "",
         document.getElementById("orca-x-left")?.textContent ?? ""]
        """) as? [Any]
        let text = { (index: Int) in (value?[index] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return State(height: value?[0] as? Int ?? -1, card: text(1), badge: text(2))
    }

    @Test func countsThePostsOnScreenByTheirOwnIDs() async throws {
        let (web, app) = try await open(limit: 50)
        #expect(app.seen == ["1000", "1001"])
        try await scroll(web, to: 600)
        try await scroll(web, to: 0)
        #expect(app.seen == ["1000", "1001", "1002", "1003"])
        #expect(try await state(web).badge == nil)
    }

    @Test func countsPostsAFastScrollSkipped() async throws {
        let (web, app) = try await open(limit: 50)
        try await scroll(web, to: 1500)
        #expect(app.seen == (1000...1006).map(String.init))
    }

    @Test func aJumpDoesntCountWhatItSkipped() async throws {
        let (web, app) = try await open(limit: 50)
        try await scroll(web, to: 9000)
        #expect(app.seen == ["1000", "1001", "1030", "1031"])
    }

    @Test func endsTheFeedAtTheLimit() async throws {
        let (web, app) = try await open(limit: 5)
        // The end is in place before you get there.
        #expect(try await state(web) == State(height: 1500, card: "That's your 5 posts for today.", badge: "3 left"))
        try await scroll(web, to: 600)
        try await scroll(web, to: 900)
        #expect(app.seen == (1000...1004).map(String.init))
        #expect(try await state(web) == State(height: 1500, card: "That's your 5 posts for today.", badge: nil))
        // Everything seen stays, however far up you go.
        try await scroll(web, to: 0)
        #expect(try await state(web).height == 1500)
    }

    /// A post past the end is laid out there but hidden, so it doesn't count.
    @Test func aPostPastTheEndDoesntCount() async throws {
        let (web, app) = try await open(limit: 3)
        _ = try await web.evaluateJavaScript("document.body.append(Object.assign(document.createElement('div'), { style: 'height: 2000px' }))")
        // 1002 shows its last 30 points; 1003 below it is past the end.
        try await scroll(web, to: 870)
        #expect(app.seen == ["1000", "1001"])
        #expect(try await state(web) == State(height: 900, card: "That's your 3 posts for today.", badge: "1 left"))
    }

    /// New posts on top don't take away the ones seen below them.
    @Test func newPostsAboveTheSeenOnesAreBlanked() async throws {
        let (web, app) = try await open(limit: 5)
        try await scroll(web, to: 600)
        try await scroll(web, to: 900)
        #expect(app.seen == (1000...1004).map(String.init))
        _ = try await web.evaluateJavaScript("addAbove(['2000', '2001'])")
        try await settle()
        try await scroll(web, to: 300)
        #expect(app.seen == (1000...1004).map(String.init))
        #expect(try await state(web).height == 2100)
        let hidden = try await web.evaluateJavaScript("""
        [...document.querySelectorAll("[data-orca-x-hidden]")].map((post) => post.querySelector("article > a").pathname).sort().join()
        """) as? String
        #expect(hidden == "/a/status/2000,/a/status/2001")
    }

    @Test func aFeedOpenedPastTheLimitIsEmpty() async throws {
        let (web, app) = try await open(limit: 2, seen: ["1", "2"])
        #expect(app.seen == ["1", "2"])
        #expect(try await state(web) == State(height: 0, card: "That's your 2 posts for today.", badge: nil))
    }

    @Test func goesOnAfterAResetOrWhenSwitchedOff() async throws {
        let (web, app) = try await open(limit: 2, seen: ["1", "2"])
        app.seen = []
        app.limit = 50
        try await run(web, XPostLimit.setScript(app.settings))
        try await settle()
        #expect(app.seen == ["1000", "1001"])
        // Every post is in this page, so the new end is already in place.
        #expect(try await state(web) == State(height: 15000, card: "That's your 50 posts for today.", badge: nil))

        try await run(web, XPostLimit.setScript(.init(limit: 1, seen: ["1"], resetsAt: 9_999_999_999_999, resetsAtLabel: "")))
        #expect(try await state(web).height == 0)
        try await run(web, XPostLimit.setScript(nil))
        #expect(try await state(web) == State(height: 30000, card: nil, badge: nil))
    }

    /// The page keeps what it counted until the app says otherwise, then goes
    /// by the app's list.
    @Test func anAnswerSettlesOnlyItsOwnPost() async throws {
        let (web, app) = try await open(limit: 3)
        app.answers = false
        try await scroll(web, to: 600)
        // Another tab took the last one: the app turned 1002 down.
        app.seen = ["1000", "1001", "x"]
        #expect(try await state(web).height == 900)
        try await run(web, XPostLimit.setScript(app.settings, answering: "1002"))
        #expect(try await state(web).height == 600)
    }

    @Test func aTabInTheBackgroundDoesntCount() async throws {
        let (_, app) = try await open(limit: 50, onScreen: false)
        #expect(app.seen.isEmpty)
    }

    @Test(arguments: ["https://x.com/NASA", "https://x.com/explore", "https://example.com/home"])
    func leavesOtherPagesAlone(address: String) async throws {
        let (web, app) = try await open(address, limit: 2, seen: ["1", "2"])
        #expect(app.seen == ["1", "2"])
        #expect(try await state(web) == State(height: 30000, card: nil, badge: nil))
    }
}
