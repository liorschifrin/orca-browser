import Foundation
import Testing
import UIKit
import WebKit
@testable import OrcaBrowser

/// Bootstrap draws a modal's dark tint as its own element. When a filter list
/// hides a cookie banner made as a Bootstrap modal, the tint has to go too, but
/// only then: a modal the user opens keeps its tint.
@MainActor
struct CookieBannerCleanUpTests {
    /// A page laid out like sede.policia.gob.es, with a rule standing in for
    /// the filter list's `###cookieModal` when `hidden` is set.
    private func page(hidden: Bool) -> String {
        """
        <html><head><style>
        .modal { display: none; position: fixed; inset: 0; }
        .modal-backdrop { position: fixed; inset: 0; background: #000; opacity: .5; }
        \(hidden ? "#cookieModal { display: none !important; }" : "")
        </style></head><body class="modal-open" style="overflow: hidden">
        <div class="modal fade" id="cookieModal"><p>Cookies</p></div>
        <div class="modal fade" id="other"><p>Language</p></div>
        <div style="height: 5000px">page</div>
        </body></html>
        """
    }

    /// Opens the cookie modal the way Bootstrap does: tint first, modal once
    /// the tint has faded in.
    private let openModal = """
    { const tint = document.createElement("div");
    tint.className = "modal-backdrop fade show";
    document.body.appendChild(tint);
    setTimeout(() => {
      const modal = document.getElementById("cookieModal");
      modal.style.display = "block";
      modal.classList.add("show");
    }, 150); }
    """

    private func loadedWebView(_ html: String) async throws -> WKWebView {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = try #require(scene.windows.first { $0.isKeyWindow } ?? scene.windows.first)
        // On screen, so the page gets animation frames.
        let web = WKWebView(frame: host.bounds)
        host.addSubview(web)
        web.loadHTMLString(html, baseURL: URL(string: "https://example.com/"))
        for _ in 0..<50 {
            if (try? await web.evaluateJavaScript("!!document.getElementById('cookieModal')") as? Bool) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return web
    }

    private func tintDisplay(_ web: WKWebView) async throws -> String? {
        try await web.evaluateJavaScript(
            "(() => { const t = document.querySelector('.modal-backdrop'); return t ? getComputedStyle(t).display : 'missing'; })()"
        ) as? String
    }

    @Test func theTintOfAHiddenCookieModalIsRemoved() async throws {
        let web = try await loadedWebView(page(hidden: true))
        defer { web.removeFromSuperview() }
        _ = try await web.evaluateJavaScript(CookieBanners.cleanUpScript)
        _ = try await web.evaluateJavaScript(openModal + "; true")
        var display: String?
        for _ in 0..<30 {
            display = try await tintDisplay(web)
            if display == "none" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(display == "none")
        let bodyLocked = try await web.evaluateJavaScript("document.body.classList.contains('modal-open')") as? Bool
        #expect(bodyLocked == false)
    }

    @Test func theTintOfAShownModalStays() async throws {
        let web = try await loadedWebView(page(hidden: false))
        defer { web.removeFromSuperview() }
        _ = try await web.evaluateJavaScript(CookieBanners.cleanUpScript)
        _ = try await web.evaluateJavaScript(openModal + "; true")
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await tintDisplay(web) == "block")
    }

    /// The cookie modal stays "opened" while hidden, so a modal the user opens
    /// next, while it fades in, must not be taken for it.
    @Test func aModalOpenedAfterTheCleanUpKeepsItsTint() async throws {
        let web = try await loadedWebView(page(hidden: true))
        defer { web.removeFromSuperview() }
        _ = try await web.evaluateJavaScript(CookieBanners.cleanUpScript)
        _ = try await web.evaluateJavaScript(openModal + "; true")
        for _ in 0..<30 {
            if try await tintDisplay(web) == "none" { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await tintDisplay(web) == "none")
        _ = try await web.evaluateJavaScript("""
        { document.body.classList.add("modal-open");
        const tint = document.createElement("div");
        tint.id = "otherTint";
        tint.className = "modal-backdrop fade show";
        document.body.appendChild(tint);
        setTimeout(() => {
          const modal = document.getElementById("other");
          modal.style.display = "block";
          modal.classList.add("show");
        }, 150); }
        true
        """)
        try await Task.sleep(for: .seconds(1.5))
        let state = try await web.evaluateJavaScript(
            "getComputedStyle(document.getElementById('otherTint')).display + ' ' + document.body.classList.contains('modal-open')"
        ) as? String
        #expect(state == "block true")
    }
}
