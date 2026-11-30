import Foundation
import WebKit

/// Keeps Instagram from being an endless scroll. Two separate settings:
/// - A daily reel limit. Every reel you swipe to counts once, and so does a
///   video elsewhere (the home feed, a profile) once it has played for 20
///   seconds. Past the limit, reels are covered by a card until the day
///   starts over at `ReelBudget.resetHour`. A reel opened from your messages
///   is free, though swiping on from it counts.
/// - Following only. The home page opens on the feed of accounts you follow,
///   and ads and suggested posts are hidden.
///
/// The count is kept by the app (`ReelBudget`), not the page, so closing a
/// tab or reloading doesn't start it over. The page reports each reel it
/// counts (`messageName`) and the app sends the new count to every page.
///
/// The script runs in its own script world, like `YouTubeSpeedBumps`, so it
/// sees the page's real visibility. Only the top-level page, and only while
/// `window.__orcaInstagram` holds settings. Instagram scrambles its class
/// names, so posts are recognized by their links and visible text, which may
/// need updating when Instagram changes.
enum InstagramLimits {
    static let world = WKContentWorld.world(name: "OrcaInstagram")
    static let messageName = "orcaReelSeen"

    /// What a page is given.
    struct PageSettings: Codable, Equatable {
        /// The reel limit, or nil when switched off.
        var reels: Reels?
        var followingOnly: Bool
    }

    struct Reels: Codable, Equatable {
        var limit: Int
        /// The reels counted today, by their ID in the address.
        var seen: [String]
        /// When the count starts over, in milliseconds since 1970, so a page
        /// left open overnight notices without being told.
        var resetsAt: Double
        /// That time, for the card: "6:00 AM".
        var resetsAtLabel: String
    }

    static func pageSettings(_ settings: AppSettings, budget: ReelBudget, now: Date = .now) -> PageSettings? {
        guard settings.limitsReels || settings.instagramFollowingOnly else { return nil }
        let resetsAt = ReelBudget.nextReset(after: now)
        return PageSettings(
            reels: settings.limitsReels ? Reels(
                limit: settings.reelLimit,
                seen: budget.seen(at: now),
                resetsAt: (resetsAt.timeIntervalSince1970 * 1000).rounded(),
                resetsAtLabel: resetsAt.formatted(date: .omitted, time: .shortened)
            ) : nil,
            followingOnly: settings.instagramFollowingOnly
        )
    }

    static let source = """
    (() => {
      const host = location.hostname;
      if (host !== "instagram.com" && !host.endsWith(".instagram.com")) return;

      const style = document.createElement("style");
      style.textContent = `
        .orca-ig-hidden { display: none !important; }
        .orca-ig-card {
          display: flex; flex-direction: column; align-items: center; justify-content: center;
          gap: 10px; padding: 24px; box-sizing: border-box; text-align: center;
          font: 400 15px -apple-system, sans-serif; color: #f5f5f5; background: #000;
        }
        .orca-ig-card button[hidden] { display: none; }
        .orca-ig-card strong { font-size: 20px; font-weight: 600; }
        .orca-ig-card button {
          margin-top: 8px; font: 600 15px -apple-system, sans-serif; padding: 10px 22px;
          border: 0; border-radius: 10px; color: #fff; background: rgba(255, 255, 255, 0.18);
          -webkit-tap-highlight-color: transparent;
        }
        #orca-ig-wall { position: fixed; inset: 0; z-index: 2147483646; touch-action: none; }
        .orca-ig-cover { position: absolute; inset: 0; z-index: 1000; }
        #orca-ig-left {
          position: fixed; z-index: 2147483645; pointer-events: none;
          top: calc(env(safe-area-inset-top) + 10px); left: 50%; transform: translateX(-50%);
          padding: 4px 10px; border-radius: 12px; background: rgba(0, 0, 0, 0.55); color: #fff;
          font: 600 13px -apple-system, sans-serif; font-variant-numeric: tabular-nums;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      const settings = () => window.__orcaInstagram;
      // Off screen until the app says otherwise: it sets this as each page
      // starts, so a tab in the background never counts by default.
      const isOnScreen = () => window.__orcaOnScreen === true && document.visibilityState === "visible";

      // A reel's ID from an address: /reels/ID/ on the Reels tab, /reel/ID/
      // when one is opened on its own.
      const reelID = (path) => (path.match(/^\\/reels?\\/([^\\/?#]+)/) || [])[1] || null;
      const postPattern = /^\\/(?:[^\\/]+\\/)?(?:p|reels?)\\/([^\\/?#]+)/;
      // A post's ID from a link inside it, for videos outside the Reels tab,
      // or from the address on a post's own page.
      const postID = (element) => {
        const post = element.closest("article") || element.parentElement;
        for (const link of post ? post.querySelectorAll("a[href]") : []) {
          const match = new URL(link.href, location.href).pathname.match(postPattern);
          if (match) return match[1];
        }
        return (location.pathname.match(postPattern) || [])[1] || null;
      };

      // Counted here but not yet in the app's list, so a reel isn't sent
      // twice. The app answers each one with its list, which replaces these:
      // a reel it turned down (the limit was reached in another tab) is gone.
      const pending = new Set();
      const reels = () => {
        const value = settings()?.reels;
        if (!value) return null;
        const seen = Date.now() >= value.resetsAt ? [] : value.seen;
        return { ...value, seen: new Set([...seen, ...pending]) };
      };
      const left = () => {
        const value = reels();
        return value ? Math.max(0, value.limit - value.seen.size) : Infinity;
      };
      const count = (id) => {
        pending.add(id);
        window.webkit?.messageHandlers?.\(messageName)?.postMessage({ id });
      };

      // Videos that may not play: the reel behind the card, and feed videos
      // that reached 20 seconds with no reels left. Media events don't
      // bubble, so this listens on the way down.
      const held = new Set();
      const isHeld = (video) => held.has(video) || !!document.getElementById("orca-ig-wall");
      const hold = (event) => {
        if (event.target instanceof HTMLMediaElement && isHeld(event.target)) event.target.pause();
      };
      document.addEventListener("play", hold, true);
      document.addEventListener("playing", hold, true);

      // A card saying you're out of reels. The full-page one has a way back.
      const card = (id, title, detail, hasBack) => {
        let element = document.getElementById(id);
        if (!element) {
          element = document.createElement("div");
          element.id = id;
          element.className = "orca-ig-card";
          const heading = document.createElement("strong");
          const text = document.createElement("div");
          const back = document.createElement("button");
          back.type = "button";
          back.textContent = "Go back";
          back.hidden = !hasBack;
          back.addEventListener("click", (event) => {
            event.preventDefault();
            history.length > 1 ? history.back() : location.assign("/");
          });
          element.append(heading, text, back);
          for (const name of ["click", "touchstart", "touchmove", "wheel"]) {
            element.addEventListener(name, (event) => {
              event.stopPropagation();
              if (name !== "click" && event.target !== back) event.preventDefault();
            }, { passive: false });
          }
        }
        if (element.children[0].textContent !== title) element.children[0].textContent = title;
        if (element.children[1].textContent !== detail) element.children[1].textContent = detail;
        return element;
      };
      const remove = (id) => document.getElementById(id)?.remove();
      const outOfReels = () => {
        const value = reels();
        return [`That's your ${value.limit} reels for today.`, `More at ${value.resetsAtLabel}.`];
      };

      // The reel showing when this run of reels started, if it was free: one
      // opened from your messages. Swiping on from it counts. A page that
      // starts on a reel (a link, a reload) doesn't know where it came from,
      // so its reel counts.
      let lastPath = null;
      let freeReel = null;
      const notePath = () => {
        const path = location.pathname;
        if (path === lastPath) return;
        const id = reelID(path);
        if (id && !reelID(lastPath || "")) {
          freeReel = lastPath && lastPath.startsWith("/direct/") ? id : null;
        }
        if (!id) freeReel = null;
        lastPath = path;
      };

      // Following only: once per visit to the home page, open it on the
      // following feed. The page the redirect lands on clears the mark it
      // left, whatever its address, so if Instagram drops the address it
      // doesn't reload again, and a later visit still gets redirected.
      // Only with settings the app gave this page: the web view's own copy
      // may be from before the switch was turned off.
      let triedHome = false;
      const openFollowing = () => {
        try {
          if (location.pathname !== "/") {
            triedHome = false;
            sessionStorage.removeItem("orcaFollowingTried");
            return;
          }
          if (triedHome || !settings()?.followingOnly || !window.__orcaInstagramFromApp) return;
          triedHome = true;
          const landed = sessionStorage.getItem("orcaFollowingTried");
          sessionStorage.removeItem("orcaFollowingTried");
          if (landed || /[?&]variant=following/.test(location.search)) return;
          sessionStorage.setItem("orcaFollowingTried", "1");
        } catch (error) {
          return;
        }
        location.replace("/?variant=following");
      };
      // Ads and posts from accounts you don't follow, which show a Follow
      // button next to the name.
      const labels = new Set(["Sponsored", "Suggested for you", "Suggested posts", "Follow"]);
      const isUnwanted = (post) => {
        for (const node of post.querySelectorAll("span, a, div[role=button], button")) {
          if (node.childElementCount === 0 && labels.has(node.textContent.trim())) return true;
        }
        return false;
      };
      const filterFeed = () => {
        const on = settings()?.followingOnly && location.pathname === "/";
        for (const post of document.querySelectorAll("article")) {
          post.classList.toggle("orca-ig-hidden", !!on && isUnwanted(post));
        }
      };

      const sweep = () => {
        notePath();
        openFollowing();
        filterFeed();

        const value = reels();
        const id = reelID(location.pathname);
        if (!value || !id) {
          remove("orca-ig-wall");
          remove("orca-ig-left");
        } else if (value.seen.has(id) || id === freeReel) {
          remove("orca-ig-wall");
        } else if (left() > 0) {
          // Only while you can see it: a tab in the background would
          // otherwise spend a reel as soon as the count frees one up.
          if (isOnScreen()) count(id);
          remove("orca-ig-wall");
        } else {
          const [title, detail] = outOfReels();
          const wall = card("orca-ig-wall", title, detail, true);
          if (!wall.isConnected) document.body?.appendChild(wall);
          for (const video of document.querySelectorAll("video")) video.pause();
        }
        if (value && id) {
          let badge = document.getElementById("orca-ig-left");
          if (!badge) {
            badge = document.createElement("div");
            badge.id = "orca-ig-left";
            document.body?.appendChild(badge);
          }
          const text = id === freeReel && !value.seen.has(id) ? "Free reel" : `${left()} left`;
          if (badge.textContent !== text) badge.textContent = text;
        }

        // Switched off, or reels to spare again (6 AM, a reset, a higher
        // limit): let held videos go.
        if (held.size && left() > 0) {
          held.clear();
          for (const cover of document.querySelectorAll(".orca-ig-cover")) cover.remove();
        }
      };

      // Videos outside the Reels tab count after 20 seconds of playing on
      // screen. Messages and stories are left alone.
      const watched = new Map();
      // Where each video was at the last tick. Only the time it actually
      // played counts, so a video stuck loading doesn't use anything up. A
      // jump of more than a tick is a seek and a step back is a loop or a
      // rewind: neither adds anything.
      let positions = new WeakMap();
      const tickFeed = () => {
        const value = reels();
        const path = location.pathname;
        if (!value || reelID(path) || path.startsWith("/direct/") || path.startsWith("/stories/")) return;
        // Off screen, the positions start over, so nothing played meanwhile
        // counts once you're back.
        if (!isOnScreen()) {
          positions = new WeakMap();
          return;
        }
        for (const video of document.querySelectorAll("video")) {
          const box = video.getBoundingClientRect();
          const id = postID(video);
          if (video.paused || held.has(video) || box.bottom <= 0 || box.top >= innerHeight || box.height === 0
              || !id || value.seen.has(id)) {
            positions.delete(video);
            continue;
          }
          const last = positions.get(video);
          positions.set(video, video.currentTime);
          const played = last === undefined ? 0 : video.currentTime - last;
          if (played <= 0 || played > 1.5) continue;
          const seconds = (watched.get(id) || 0) + played;
          watched.set(id, seconds);
          if (seconds < 20) continue;
          if (left() > 0) {
            count(id);
          } else {
            held.add(video);
            video.pause();
            const [title, detail] = outOfReels();
            const cover = card("orca-ig-cover-" + id, title, detail, false);
            cover.classList.add("orca-ig-cover");
            if (cover.parentElement !== video.parentElement) video.parentElement?.appendChild(cover);
          }
        }
      };

      setInterval(() => { tickFeed(); sweep(); }, 1000);
      let scheduled = false;
      new MutationObserver(() => {
        if (scheduled) return;
        scheduled = true;
        requestAnimationFrame(() => { scheduled = false; sweep(); });
      }).observe(document.documentElement, { childList: true, subtree: true });
      // A new list from the app replaces what this page counted on its own.
      window.__applyOrcaInstagram = () => {
        pending.clear();
        sweep();
      };
      sweep();
    })();
    """

    /// The user script for a new web view. It starts with the current
    /// settings, or nil when switched off.
    static func userScript(_ settings: PageSettings?) -> WKUserScript {
        WKUserScript(
            source: "if (window.__orcaInstagram === undefined) { \(settingsScript(settings)) }" + source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: world
        )
    }

    /// JavaScript that changes the settings in a page that is already open.
    /// Run it in `world`.
    static func setScript(_ settings: PageSettings?) -> String {
        "window.__orcaInstagramFromApp = true; " + settingsScript(settings)
    }

    private static func settingsScript(_ settings: PageSettings?) -> String {
        let json = settings.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        return "window.__orcaInstagram = \(json ?? "null"); window.__applyOrcaInstagram && window.__applyOrcaInstagram();"
    }
}

/// The reels counted toward today's limit. A day runs from `resetHour` to
/// `resetHour` the next morning, in local time.
@Observable
final class ReelBudget {
    static let shared = ReelBudget()
    static let resetHour = 6
    private static let key = "reelBudget.v1"

    @ObservationIgnored private let defaults: UserDefaults
    /// The day the list belongs to, as `day(for:)` names it.
    private(set) var day: String
    private(set) var seen: [String]

    private struct Saved: Codable {
        var day: String
        var seen: [String]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        day = saved?.day ?? ""
        seen = saved?.seen ?? []
    }

    /// The reels counted on the day `now` falls in.
    func seen(at now: Date = .now) -> [String] {
        day == Self.day(for: now) ? seen : []
    }

    /// Counts a reel, unless `limit` reels are already counted today.
    func record(_ id: String, limit: Int = .max, at now: Date = .now) {
        let today = Self.day(for: now)
        if day != today {
            day = today
            seen = []
        }
        guard !seen.contains(id), seen.count < limit else { return }
        seen.append(id)
        save()
    }

    /// Starts today's count over.
    func reset() {
        seen = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(day: day, seen: seen)) {
            defaults.set(data, forKey: Self.key)
        }
    }

    /// The calendar date a reel day started on: before the reset hour, it's
    /// still yesterday.
    static func day(for date: Date, calendar: Calendar = .current) -> String {
        let early = calendar.component(.hour, from: date) < resetHour
        let start = early ? calendar.date(byAdding: .day, value: -1, to: date) ?? date : date
        let parts = calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The next time the count starts over.
    static func nextReset(after date: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(
            after: date, matching: DateComponents(hour: resetHour, minute: 0, second: 0),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(24 * 60 * 60)
    }
}
