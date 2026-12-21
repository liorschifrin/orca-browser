import Foundation
import WebKit

/// Keeps X's home page from being an endless scroll: a daily limit on the
/// posts you see there. For You, Following and pinned lists share one count.
/// Past the limit the feed ends with a card until the day starts over at
/// `DailyBudget.resetHour`; posts already counted stay readable above it.
/// Profiles, search, notifications and opened posts are left alone.
///
/// The count is kept by the app (`DailyBudget.xPosts`), not the page, so
/// closing a tab or reloading doesn't start it over. The page reports each
/// post it counts (`messageName`) and the app sends the new count to every
/// page.
///
/// The script runs in its own script world, like `InstagramLimits`, only in
/// the top-level page, and only while `window.__orcaX` holds settings. X's
/// feed is a `ul[data-virtualized]` as tall as all its posts, holding just the
/// rows near the screen, each placed at its own offset. Hiding a row would
/// make X load more to fill the gap, so the list is cut short instead: X still
/// thinks it's full length and stops loading once you can't scroll further.
enum XPostLimit {
    static let world = WKContentWorld.world(name: "OrcaX")
    static let messageName = "orcaPostSeen"

    /// What a page is given.
    struct PageSettings: Codable, Equatable {
        var limit: Int
        /// The posts counted today, by their ID in the address.
        var seen: [String]
        /// When the count starts over, in milliseconds since 1970, so a page
        /// left open overnight notices without being told.
        var resetsAt: Double
        /// That time, for the card: "6:00 AM".
        var resetsAtLabel: String
    }

    static func pageSettings(_ settings: AppSettings, budget: DailyBudget, now: Date = .now) -> PageSettings? {
        guard settings.limitsXPosts else { return nil }
        let resetsAt = DailyBudget.nextReset(after: now)
        return PageSettings(
            limit: settings.xPostLimit,
            seen: budget.seen(at: now),
            resetsAt: (resetsAt.timeIntervalSince1970 * 1000).rounded(),
            resetsAtLabel: resetsAt.formatted(date: .omitted, time: .shortened)
        )
    }

    static let source = """
    (() => {
      if (!["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"]
        .includes(location.hostname)) return;

      const style = document.createElement("style");
      style.textContent = `
        ul[data-orca-x-end] { height: var(--orca-x-end) !important; overflow: clip !important; }
        #orca-x-card {
          display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 8px;
          box-sizing: border-box; min-height: 45vh; padding: 40px 24px 120px; text-align: center;
          font: 400 15px -apple-system, sans-serif; color: inherit;
        }
        #orca-x-card strong { font-size: 20px; font-weight: 700; }
        #orca-x-card div { opacity: 0.6; }
        #orca-x-left {
          position: fixed; z-index: 2147483645; pointer-events: none; right: 12px;
          top: calc(max(env(safe-area-inset-top), var(--orca-x-top, 0px)) + 8px);
          padding: 4px 10px; border-radius: 12px; background: rgba(0, 0, 0, 0.65); color: #fff;
          font: 600 13px -apple-system, sans-serif; font-variant-numeric: tabular-nums;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      // Off screen until the app says otherwise: it sets this as each page
      // starts, so a tab in the background never counts by default.
      const isOnScreen = () => window.__orcaOnScreen === true && document.visibilityState === "visible";

      // Counted here but not yet answered by the app. Its answer names the
      // post, which is then in the app's list, or was turned down because
      // another tab reached the limit.
      const pending = new Set();
      const current = () => {
        const value = window.__orcaX;
        if (!value) return null;
        const seen = new Set([...(Date.now() >= value.resetsAt ? [] : value.seen), ...pending]);
        return { ...value, seen, left: Math.max(0, value.limit - seen.size) };
      };

      const quote = '[role="link"][data-href]';
      const postID = (post) => {
        for (const link of post.querySelectorAll('a[href*="/status/"]')) {
          if (link.closest(quote)) continue;
          const match = link.pathname.match(/\\/status\\/(\\d+)/);
          if (match) return match[1];
        }
        return null;
      };

      const feed = () => location.pathname === "/home" ? document.querySelector("main ul[data-virtualized]") : null;
      // The feed's posts near the screen, top to bottom. A row holds one post,
      // or a few when it's a conversation.
      const posts = (list) => [...list.querySelectorAll('li [role="article"]')]
        .map((post) => ({ id: postID(post), box: post.getBoundingClientRect() }))
        .filter((post) => post.id && post.box.height > 0)
        .sort((a, b) => a.box.top - b.box.top);

      // Where the feed was at the last look, to tell which posts went by in
      // between. Forgotten while off screen or on another page.
      let last = null;
      // Where each feed ends, kept while the post it ends before is too far
      // up or down to be in the page.
      const ends = new WeakMap();

      const countSeen = (value, list, shown) => {
        if (!isOnScreen()) { last = null; return; }
        const top = list.getBoundingClientRect().top;
        const scrolled = last?.list === list ? last.top - top : 0;
        last = { list, top };
        for (const { id, box } of shown) {
          if (value.left === 0) return;
          if (value.seen.has(id)) continue;
          const visible = Math.min(box.bottom, innerHeight) - Math.max(box.top, 0);
          const isSeen = visible >= Math.min(box.height / 2, innerHeight / 3);
          // Scrolled past too fast to be caught on screen. A longer jump is X
          // putting you back where you were.
          const wentBy = box.bottom <= 0 && box.bottom + scrolled > 0 && scrolled < innerHeight * 3;
          if (!isSeen && !wentBy) continue;
          value.seen.add(id);
          value.left -= 1;
          pending.add(id);
          window.webkit?.messageHandlers?.\(messageName)?.postMessage({ id });
        }
      };

      const uncut = (list) => {
        list.removeAttribute("data-orca-x-end");
        list.style.removeProperty("--orca-x-end");
        ends.delete(list);
      };

      // Ends the feed before the first post there's no room left for, which
      // is known a few posts ahead, so the card is there when you reach it.
      // New posts X added above the screen don't pull the page away; the feed
      // ends at them once you scroll up there.
      const cut = (value, list, shown) => {
        const top = list.getBoundingClientRect().top;
        const next = shown.filter(({ id, box }) => !value.seen.has(id) && box.bottom > 0)[value.left];
        let end = null;
        if (next) {
          end = next.box.top - top;
        } else if (value.left === 0 && ends.has(list)) {
          const lowest = shown.at(-1);
          end = Math.max(ends.get(list), lowest ? lowest.box.bottom - top : 0);
        }
        if (end === null) { uncut(list); return false; }
        ends.set(list, end);
        const height = `${Math.max(0, Math.round(end))}px`;
        if (list.style.getPropertyValue("--orca-x-end") !== height) list.style.setProperty("--orca-x-end", height);
        if (!list.hasAttribute("data-orca-x-end")) list.setAttribute("data-orca-x-end", "");
        return true;
      };

      const removeCard = () => document.getElementById("orca-x-card")?.remove();
      const showCard = (value, list) => {
        let card = document.getElementById("orca-x-card");
        if (!card) {
          card = document.createElement("section");
          card.id = "orca-x-card";
          card.append(document.createElement("strong"), document.createElement("div"));
        }
        const title = value.limit === 1 ? "That's your 1 post for today." : `That's your ${value.limit} posts for today.`;
        const detail = `More at ${value.resetsAtLabel}.`;
        if (card.children[0].textContent !== title) card.children[0].textContent = title;
        if (card.children[1].textContent !== detail) card.children[1].textContent = detail;
        if (list.nextElementSibling !== card) list.after(card);
      };

      // Only for the last few, so the end isn't a surprise.
      const showLeft = (value) => {
        let badge = document.getElementById("orca-x-left");
        if (!value || value.left === 0 || value.left > 10) { badge?.remove(); return; }
        if (!badge) {
          badge = document.createElement("div");
          badge.id = "orca-x-left";
          document.body?.appendChild(badge);
        }
        // Below X's own bar, which hides as you scroll.
        const bar = document.querySelector("header[data-page-header]")?.getBoundingClientRect().bottom || 0;
        const top = `${Math.max(0, Math.round(bar))}px`;
        if (badge.style.getPropertyValue("--orca-x-top") !== top) badge.style.setProperty("--orca-x-top", top);
        const text = `${value.left} left`;
        if (badge.textContent !== text) badge.textContent = text;
      };

      const sweep = () => {
        const value = current();
        const list = value && feed();
        if (!list) {
          last = null;
          for (const old of document.querySelectorAll("ul[data-orca-x-end]")) uncut(old);
          removeCard();
          showLeft(null);
          return;
        }
        const shown = posts(list);
        countSeen(value, list, shown);
        if (cut(value, list, shown)) showCard(value, list);
        else removeCard();
        showLeft(value);
      };

      let scheduled = false;
      const schedule = () => {
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(() => { scheduled = false; sweep(); });
      };
      document.addEventListener("scroll", schedule, { capture: true, passive: true });
      new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
      // Catches what neither says: the tab coming back, or the day starting over.
      setInterval(sweep, 1000);
      window.__applyOrcaX = (answered) => {
        for (const id of answered) pending.delete(id);
        sweep();
      };
      sweep();
    })();
    """

    /// The user script for a new web view. It starts with the current
    /// settings, or nil when switched off.
    static func userScript(_ settings: PageSettings?) -> WKUserScript {
        WKUserScript(
            source: "if (window.__orcaX === undefined) { \(setScript(settings)) }" + source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: world
        )
    }

    /// JavaScript that changes the settings in a page that is already open,
    /// `answering` the post it reported, if that's why. Run it in `world`.
    static func setScript(_ settings: PageSettings?, answering id: String? = nil) -> String {
        func json(_ value: some Encodable) -> String {
            (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        }
        return "window.__orcaX = \(settings.map { json($0) } ?? "null"); "
            + "window.__applyOrcaX && window.__applyOrcaX(\(json(id.map { [$0] } ?? [])));"
    }
}
