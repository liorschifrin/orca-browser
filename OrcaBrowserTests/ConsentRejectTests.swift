import Foundation
import Testing
import WebKit
@testable import OrcaBrowser

/// Automatic consent rejection on fixture pages: what it presses, what it
/// leaves alone, and that the page's own scripts can't reach the app's answer.
@MainActor
@Suite(.serialized)
struct ConsentRejectTests {
    /// Serves fixture pages from memory, by path.
    final class Fixtures: NSObject, WKURLSchemeHandler {
        static let scheme = "orca-consent-test"
        let pages: [String: String]
        init(_ pages: [String: String]) { self.pages = pages }

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            let url = task.request.url!
            let body = Data((pages[url.path] ?? "").utf8)
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: body.count, textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
    }

    /// A web view with consent rejection installed and allowed everywhere, showing `pages["/"]`.
    private func load(_ pages: [String: String]) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(Fixtures(pages), forURLScheme: Fixtures.scheme)
        ConsentReject.install(on: configuration.userContentController) { _ in true }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: configuration)
        web.load(URLRequest(url: URL(string: "\(Fixtures.scheme)://news.test/")!))
        for _ in 0..<50 where web.isLoading || web.url == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        return web
    }

    /// Waits up to `seconds` for `script` (run in the page's world) to give a non-empty string.
    private func value(_ script: String, in web: WKWebView, within seconds: Double = 5) async throws -> String? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let text = try? await web.evaluateJavaScript(script) as? String, !text.isEmpty { return text }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private static let mark = #"onclick="document.body.dataset.clicked = this.id""#

    @Test func onlySourcepointMessagesHaveTheirNoPressed() async throws {
        let web = try await load([
            "/": """
                <iframe id="unrelated" src="/widget?message_id=1"></iframe>
                <iframe id="sourcepoint" src="/index.html?message_id=1"></iframe>
                """,
            // A frame that happens to have message_id=1 in its address, like a chat or mail widget.
            "/widget": """
                <body><p>Invitation</p><button id="decline" \(Self.mark)>Decline</button>
                <button id="accept" class="message-button" \(Self.mark)>Accept</button></body>
                """,
            // Sourcepoint's message markup: every button carries its choice type.
            "/index.html": """
                <body><div class="message-container"><div class="message type-modal">
                <button id="pay" class="message-component message-button no-children focusable sp_choice_type_9" \(Self.mark)>Reject all and subscribe</button>
                <button id="accept" class="message-component message-button no-children focusable sp_choice_type_11" \(Self.mark)>Accept all</button>
                <button id="reject" class="message-component message-button no-children focusable sp_choice_type_13" \(Self.mark)>Reject all</button>
                </div></div></body>
                """,
        ])
        let sourcepoint = "document.getElementById('sourcepoint').contentDocument.body.dataset.clicked || ''"
        let unrelated = "document.getElementById('unrelated').contentDocument.body.dataset.clicked || ''"
        #expect(try await value(sourcepoint, in: web, within: 10) == "reject")
        // Both frames were looked at on the same schedule; give the other a little longer.
        try await Task.sleep(for: .seconds(1))
        #expect(try await web.evaluateJavaScript(unrelated) as? String == "")
    }

    @Test func oneTrustIsRejectedThroughItsOwnFunction() async throws {
        // RejectAll exists only in the page's world, so the app has to call it there.
        let web = try await load(["/": """
            <body><div id="onetrust-banner-sdk"></div>
            <script>window.OneTrust = { RejectAll() { document.body.dataset.clicked = "api"; } };</script></body>
            """])
        #expect(try await value("document.body.dataset.clicked || ''", in: web) == "api")
    }

    @Test func oneTrustWaitsForItsRejectButton() async throws {
        // No RejectAll function, and the button is drawn after the banner.
        let web = try await load(["/": """
            <body><div id="onetrust-banner-sdk"></div>
            <script>setTimeout(() => {
              const button = document.createElement("button");
              button.id = "onetrust-reject-all-handler";
              button.onclick = () => { document.body.dataset.clicked = "button"; };
              document.getElementById("onetrust-banner-sdk").append(button);
            }, 1500);</script></body>
            """])
        #expect(try await value("document.body.dataset.clicked || ''", in: web, within: 8) == "button")
    }

    /// Asks the app whether to reject, from the given world.
    private static let ask = """
        const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(ConsentReject.handlerName);
        if (!handler) return "absent";
        try { return "answered " + String(await handler.postMessage("fides")); } catch (e) { return "refused"; }
        """

    @Test(arguments: [false, true])
    func pageScriptsCantAskWhetherConsentIsRejected(incognito: Bool) async throws {
        let tab = Tab(isIncognito: incognito)
        defer { tab.teardown() }
        tab.load(URL(string: "about:blank")!, input: "consent")
        let web = try #require(tab.webView)
        for _ in 0..<50 where web.isLoading {
            try await Task.sleep(for: .milliseconds(100))
        }
        let fromPage = try await web.callAsyncJavaScript(Self.ask, contentWorld: .page) as? String
        #expect(fromPage == "absent")
        // The app's own script still can.
        let fromScript = try await web.callAsyncJavaScript(Self.ask, contentWorld: ConsentReject.world) as? String
        #expect(fromScript?.hasPrefix("answered") == true)
    }
}
