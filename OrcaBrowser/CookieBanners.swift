import Foundation

/// Help for pages whose cookie banner can't be hidden by AdGuard's list alone.
///
/// AdGuard's cookie list deals with the big consent platforms (Sourcepoint,
/// OneTrust, Fides) mostly by clicking "reject" from a script, which WebKit's
/// content rules can't do. So two things fill the gap here:
/// - `hideRulesJSON`: plain hide rules for those platforms, built in.
/// - `cleanUpScript`: banners that lock or dim the page leave it locked or
///   dimmed once hidden. This clears the lock and the dimmer.
enum CookieBanners {
    /// Hides the banner containers of common consent platforms. Selectors are
    /// ids and classes the platforms use on every site that embeds them.
    private static let hiddenSelectors = [
        // Sourcepoint: Guardian, Spiegel, BBC and many publishers.
        "div[id^=\"sp_message_container_\"]",
        // OneTrust: CNN and many others.
        "#onetrust-consent-sdk", "#onetrust-banner-sdk", ".onetrust-pc-dark-filter",
        // Fides: New York Times.
        "#fides-banner-container", ".fides-modal-overlay",
        // BBC's own banner.
        "#cookiePrompt", "#bbccookies",
        // Google.
        "div#xe7COe",
        // Others.
        "#didomi-host", ".didomi-popup-backdrop",
        "#CybotCookiebotDialog", "#CybotCookiebotDialogBodyUnderlay",
        ".qc-cmp2-container",
        "#truste-consent-track", "#consent_blackbar",
        "#usercentrics-root", "#uc-banner-modal",
        ".osano-cm-window", "#iubenda-cs-banner", "#BorlabsCookieBox",
        "#cmplz-cookiebanner-container", ".cky-consent-container", ".cky-overlay",
    ]

    /// The rules above in WebKit's content rule format.
    static let hideRulesJSON: String = {
        let rules: [[String: Any]] = [[
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": hiddenSelectors.joined(separator: ", ")],
        ]]
        let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }()

    /// Clears what a hidden banner leaves behind, whenever it shows up in the
    /// first ten seconds.
    ///
    /// The scroll lock: pages that fit the screen are left alone unless they
    /// carry a known lock class. Some lock the body on purpose and scroll
    /// something inside it, but the consent platforms lock pages that are taller
    /// than the screen too, and report the screen's height while locked.
    ///
    /// The dimmer: sites built on Bootstrap show their own cookie banner as a
    /// Bootstrap modal, which draws the dark tint as a separate element. The
    /// filter lists hide the modal (`#cookieModal` and the like) but not the
    /// tint. A modal Bootstrap has opened (it gets `show` or an inline display)
    /// that still isn't displayed was hidden by a rule, so its tint goes too.
    /// Bootstrap adds one tint per modal, in the order they open, so only as
    /// many tints as there are hidden modals go, oldest first, and Bootstrap's
    /// own lock (`modal-open`) stays while another modal is open or opening. This happens once per page: the hidden modal
    /// stays "opened", so a modal the user opens afterwards, still fading in,
    /// would otherwise look the same and lose its tint and scrolling.
    ///
    /// Timers, not animation frames: a tab opened in the background gets no
    /// frames, and would still be dimmed when shown after the ten seconds.
    static let cleanUpScript = """
    (() => {
      if (window.__orcaBannerCleanUp) return;
      window.__orcaBannerCleanUp = true;
      const root = document.documentElement;
      const lockClasses = ["sp-message-open", "fides-no-scroll", "ot-sdk-lock", "didomi-popup-open", "cmplz-blocked"];
      let queued = false;
      let finished = false;
      let dimmerCleared = false;
      let observedBody = null;
      // Returns whether it removed a dimmer (and Bootstrap's scroll lock with it).
      const clearDimmer = () => {
        if (dimmerCleared) return false;
        const dimmers = [...document.querySelectorAll(".modal-backdrop")];
        if (!dimmers.length) return false;
        const hiddenOpen = [...document.querySelectorAll(".modal")].filter(m =>
          (m.classList.contains("show") || (m.style.display && m.style.display !== "none")) &&
          getComputedStyle(m).display === "none").length;
        if (!hiddenOpen) {
          // Bootstrap draws the dimmer first and the modal once it has faded in.
          if (!finished) setTimeout(schedule, 300);
          return false;
        }
        dimmerCleared = true;
        for (const dimmer of dimmers.slice(0, hiddenOpen)) dimmer.style.setProperty("display", "none", "important");
        // Another modal is open or opening: its lock stays.
        if (dimmers.length > hiddenOpen) return false;
        document.body.classList.remove("modal-open");
        return true;
      };
      const cleanUp = () => {
        queued = false;
        const body = document.body;
        if (body && body !== observedBody) {
          observedBody = body;
          // childList: Bootstrap adds its dimmer to the end of <body>.
          observer.observe(body, { attributes: true, attributeFilter: ["style", "class"], childList: true });
        }
        let locked = body ? clearDimmer() : false;
        for (const element of [root, body]) {
          if (!element) continue;
          for (const name of lockClasses) {
            if (element.classList.contains(name)) { element.classList.remove(name); locked = true; }
          }
        }
        if (!locked && root.scrollHeight <= window.innerHeight + 1) return;
        for (const element of [root, body]) {
          // modal-open left on the body is a modal the user opened.
          if (!element || element.classList.contains("modal-open")) continue;
          const style = getComputedStyle(element);
          if (style.overflowY === "hidden" || style.overflow === "hidden") {
            element.style.setProperty("overflow", "auto", "important");
          }
        }
      };
      const schedule = () => {
        if (!queued && !finished) { queued = true; setTimeout(cleanUp, 50); }
      };
      const observer = new MutationObserver(schedule);
      // Also watches for <body> arriving, which can be later than this script.
      observer.observe(root, { attributes: true, attributeFilter: ["style", "class"], childList: true });
      schedule();
      setTimeout(() => { finished = true; observer.disconnect(); }, 10000);
    })();
    """
}
