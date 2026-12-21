import Foundation
import Testing
import WebKit
@testable import OrcaBrowser

/// Bootstrap draws a modal's dark tint as its own element. When a filter list
/// hides a cookie banner made as a Bootstrap modal, the tint has to go too, but
/// only then: a modal the user opens keeps its tint and its scroll lock.
@MainActor
struct CookieBannerCleanUpTests {
    /// A page laid out like sede.policia.gob.es, with Bootstrap's scroll lock
    /// and a rule standing in for the filter list's `###cookieModal` when
    /// `hidden` is set.
    private func page(hidden: Bool) -> String {
        """
        <html><head><style>
        .modal { display: none; position: fixed; inset: 0; }
        .modal-backdrop { position: fixed; inset: 0; background: #000; opacity: .5; }
        .modal-open { overflow: hidden; }
        \(hidden ? "#cookieModal { display: none !important; }" : "")
        </style></head><body>
        <div class="modal fade" id="cookieModal"><p>Cookies</p></div>
        <div class="modal fade" id="other"><p>Language</p></div>
        <div style="height: 5000px">page</div>
        </body></html>
        """
    }

    /// Opens a modal the way Bootstrap does: the lock and the tint first, the
    /// modal once the tint has faded in. The tint gets the id `<modal>Tint`.
    private func open(_ id: String) -> String {
        """
        { document.body.classList.add("modal-open");
        const tint = document.createElement("div");
        tint.id = "\(id)Tint";
        tint.className = "modal-backdrop fade show";
        document.body.appendChild(tint);
        setTimeout(() => {
          const modal = document.getElementById("\(id)");
          modal.style.display = "block";
          modal.classList.add("show");
        }, 150); }
        true
        """
    }

    /// Not in a window: the clean-up runs on timers, so it works off screen,
    /// and the page stays clear of the window other tests type into.
    private func loadedWebView(_ html: String) async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        web.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('cookieModal')") as? Bool) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        _ = try await web.evaluateJavaScript(CookieBanners.cleanUpScript)
        return web
    }

    /// The tint's display, whether the body still has Bootstrap's lock class,
    /// and the body's overflow.
    private func state(_ web: WKWebView, tint: String) async throws -> String? {
        try await web.evaluateJavaScript("""
        (() => {
          const t = document.getElementById("\(tint)");
          return (t ? getComputedStyle(t).display : "missing") + " " +
            document.body.classList.contains("modal-open") + " " + getComputedStyle(document.body).overflowY;
        })()
        """) as? String
    }

    /// Waits for `state` to become `expected`, on slow machines too.
    private func state(_ web: WKWebView, tint: String, becoming expected: String) async throws -> String? {
        var value: String?
        for _ in 0..<80 {
            value = try await state(web, tint: tint)
            if value == expected { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return value
    }

    @Test func theTintOfAHiddenCookieModalIsRemoved() async throws {
        let web = try await loadedWebView(page(hidden: true))
        _ = try await web.evaluateJavaScript(open("cookieModal"))
        #expect(try await state(web, tint: "cookieModalTint", becoming: "none false visible") == "none false visible")
    }

    @Test func theTintOfAShownModalStays() async throws {
        let web = try await loadedWebView(page(hidden: false))
        _ = try await web.evaluateJavaScript(open("cookieModal"))
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await state(web, tint: "cookieModalTint") == "block true hidden")
    }

    /// The cookie modal stays "opened" while hidden, so a modal the user opens
    /// next, while it fades in, must not be taken for it.
    @Test func aModalOpenedAfterTheCleanUpKeepsItsTintAndLock() async throws {
        let web = try await loadedWebView(page(hidden: true))
        _ = try await web.evaluateJavaScript(open("cookieModal"))
        #expect(try await state(web, tint: "cookieModalTint", becoming: "none false visible") == "none false visible")
        _ = try await web.evaluateJavaScript(open("other"))
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await state(web, tint: "otherTint") == "block true hidden")
    }

    /// A modal that starts opening before the hidden one has finished fading
    /// in keeps its tint and lock; only the hidden modal's tint goes.
    @Test func aModalOpeningAlongsideTheHiddenOneKeepsItsTintAndLock() async throws {
        let web = try await loadedWebView(page(hidden: true))
        _ = try await web.evaluateJavaScript(open("cookieModal") + "; setTimeout(() => { \(open("other")) }, 50); true")
        #expect(try await state(web, tint: "cookieModalTint", becoming: "none true hidden") == "none true hidden")
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await state(web, tint: "otherTint") == "block true hidden")
    }
}
