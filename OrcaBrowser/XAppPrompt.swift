import WebKit

/// Dismiss X's app promotion through its own close button, so its focus and
/// scroll locks are cleaned up too. Hide the separate reply-list app promotion
/// without hiding articles or authentication dialogs.
enum XAppPrompt {
    static let source = """
    (() => {
      if (!["x.com", "www.x.com", "twitter.com", "www.twitter.com"].includes(location.hostname)) return;
      const hidden = new Map();
      const dismiss = () => {
        if (window.__keepXInBrowser !== true) {
          for (const [panel, display] of hidden) {
            if (display) panel.style.setProperty("display", display[0], display[1]);
            else panel.style.removeProperty("display");
          }
          hidden.clear();
          return;
        }
        for (const dialog of document.querySelectorAll('[role="dialog"]:not([data-state="closed"])')) {
          if (!dialog.querySelector('a[href*="launch_app_store"]')) continue;
          if (dialog.querySelector('article, [role="article"]')) continue;
          dialog.querySelector('button[aria-label="Dismiss"]')?.click();
        }
        for (const panel of document.querySelectorAll('aside, [role="complementary"]')) {
          const heading = panel.querySelector('h1, h2, h3, [role="heading"]');
          if (heading?.textContent.trim() !== "See all the replies") continue;
          if (panel.querySelector('article, [role="article"]')) continue;
          if (!panel.querySelector('a[href*="launch_app_store"]')) continue;
          if (hidden.has(panel)) continue;
          const value = panel.style.getPropertyValue("display");
          hidden.set(panel, value ? [value, panel.style.getPropertyPriority("display")] : null);
          panel.style.setProperty("display", "none", "important");
        }
      };
      let pending = false;
      new MutationObserver(() => {
        if (pending) return;
        pending = true;
        requestAnimationFrame(() => { pending = false; dismiss(); });
      }).observe(document.documentElement, { childList: true, subtree: true,
        attributes: true, attributeFilter: ["data-state"] });
      window.__dismissXAppPrompt = dismiss;
      dismiss();
    })();
    """

    /// Does nothing until `setScript` says the setting is on: the app sends
    /// it when each page arrives and when the setting changes, so a value
    /// baked in when the web view was made can't win over a newer one.
    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    static func setScript(enabled: Bool) -> String {
        "window.__keepXInBrowser = \(enabled); window.__dismissXAppPrompt && window.__dismissXAppPrompt();"
    }
}
