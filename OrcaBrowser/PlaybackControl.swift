import WebKit

/// Playback controls for YouTube videos: the one on a watch page, and the
/// ones other sites embed.
///
/// A user script in the page reports whether there's a video and whether
/// it's playing, and at what speed (`State`), and offers the controls
/// the native `PlaybackBar` calls (`Command`). The bar is native, above the
/// bottom bar, and the page is made shorter to leave room for it.
///
/// The controls run when you tap the native bar. WebKit starts picture in
/// picture and fullscreen only for a tap, and calls the app makes with no tap
/// (leaving the app, say) are refused.
///
/// An embedded player is a frame of its own inside the site's page, so the
/// script runs in that frame, and commands are sent to it there. A page can
/// hold several: `EmbeddedPlayers` picks the one the bar controls.
///
/// Videos on other sites are `SiteVideoControl`'s, which reports the same way.
///
/// Shorts don't get a bar. YouTube changes its markup often, so the video
/// lookup may need updating.
enum PlaybackControl {
    /// The page reports here.
    nonisolated static let messageName = "orcaPlayback"

    /// The quality choice that leaves it to the player.
    nonisolated static let autoQuality = "auto"

    /// What YouTube calls a quality level, as people write it.
    static func qualityName(_ level: String) -> String {
        switch level {
        case "tiny": "144p"
        case "small": "240p"
        case "medium": "360p"
        case "large": "480p"
        case "hd720": "720p"
        case "hd1080": "1080p"
        case "hd1440": "1440p"
        case "hd2160": "4K"
        case "hd2880": "5K"
        case "highres": "8K"
        default: level
        }
    }

    struct Chapter: Equatable, Identifiable {
        let start: Double
        let title: String
        var id: Double { start }
    }

    struct State: Equatable {
        /// There's a video to control.
        var isAvailable = false
        var isPaused = true
        var rate = 1.0
        /// The video has captions to turn on.
        var hasCaptions = false
        var captionsOn = false
        /// The quality levels the video has, lowest first, and the one
        /// chosen (`autoQuality` when the player decides).
        var qualities: [String] = []
        var quality = PlaybackControl.autoQuality
        /// The quality actually playing, which is what Auto has picked.
        var playingQuality: String?
        /// The video's chapters, in order.
        var chapters: [Chapter] = []
        /// The watch page's video ID, and the video the page has sponsor
        /// segments for (nil until the app gives it some).
        var videoID: String?
        var sponsorsVideoID: String?
        /// A sponsored segment is playing, and skipping it jumps this many
        /// seconds ahead.
        var sponsorSecondsLeft: Int?
        /// Describes YouTube's preview pictures for the video (`Storyboard`).
        var storyboard: String?

        /// The video is on a site other than YouTube (`SiteVideoControl`).
        var isSite = false
        /// It's a track, with no picture to float or fill the screen.
        var isAudio = false
        /// The site's videos get a scrubber too.
        var canScrub = true
        /// Nil where there's no button for them.
        var isMuted: Bool?
        var isLooping: Bool?
        /// The next video started muted after you turned sound on. The page
        /// can't turn it on by itself: that takes a call from the app.
        var needsSound = false
        /// The track ran to its end, rather than being paused.
        var hasEnded = false
        /// The address of an audio player's track, where it has a lasting one.
        var source: String?
        /// It's at its start, so your place from last time can be put back.
        var needsPlace = false
        /// No speed has been picked yet on this page. Nil where the app
        /// doesn't remember one for the site.
        var needsRate: Bool?

        init() {}

        init?(message body: Any) {
            guard let body = body as? [String: Any], let available = body["available"] as? Bool else { return nil }
            isAvailable = available
            isPaused = body["paused"] as? Bool ?? true
            rate = body["rate"] as? Double ?? 1
            hasCaptions = body["hasCaptions"] as? Bool ?? false
            captionsOn = body["captionsOn"] as? Bool ?? false
            qualities = body["qualities"] as? [String] ?? []
            quality = body["quality"] as? String ?? PlaybackControl.autoQuality
            playingQuality = body["playingQuality"] as? String
            chapters = (body["chapters"] as? [[String: Any]] ?? []).compactMap { entry in
                guard let start = entry["start"] as? Double, let title = entry["title"] as? String else { return nil }
                return Chapter(start: start, title: title)
            }
            videoID = body["videoId"] as? String
            sponsorsVideoID = body["sponsorsFor"] as? String
            // A day at most: anything else is a bad report, not a countdown.
            sponsorSecondsLeft = (body["sponsorSecondsLeft"] as? Double)
                .flatMap { $0.isFinite && $0 >= 1 && $0 <= 86_400 ? Int($0) : nil }
            storyboard = body["storyboard"] as? String
        }

        /// A report from `SiteVideoControl`.
        init?(siteMessage body: Any) {
            guard let body = body as? [String: Any], let available = body["available"] as? Bool else { return nil }
            isSite = true
            isAvailable = available
            isPaused = body["paused"] as? Bool ?? true
            rate = body["rate"] as? Double ?? 1
            isAudio = body["isAudio"] as? Bool ?? false
            canScrub = body["scrubs"] as? Bool ?? false
            hasCaptions = body["hasCaptions"] as? Bool ?? false
            captionsOn = body["captionsOn"] as? Bool ?? false
            isMuted = body["muted"] as? Bool
            isLooping = body["loops"] as? Bool
            needsSound = body["needsSound"] as? Bool ?? false
            hasEnded = body["ended"] as? Bool ?? false
            source = body["source"] as? String
            needsPlace = body["needsPlace"] as? Bool ?? false
            needsRate = body["needsRate"] as? Bool
        }
    }

    enum Command {
        case seek(seconds: Double)
        case seekTo(Double)
        /// Undoes a jump.
        case returnTo(Double)
        /// Your place from last time, in the track at this address.
        case resumeAt(Double, source: String)
        case togglePlay
        case play
        case setRate(Double)
        case setMuted(Bool)
        case setLooping(Bool)
        case toggleCaptions
        case setQuality(String)
        case pictureInPicture
        case fullscreen
        case skipSponsor

        var script: String {
            switch self {
            case .seek(let seconds): "window.__orcaPlayback?.seek(\(seconds))"
            case .seekTo(let seconds): "window.__orcaPlayback?.seekTo(\(seconds))"
            // YouTube's script has only the plain one.
            case .returnTo(let seconds): "(window.__orcaPlayback?.returnTo ?? window.__orcaPlayback?.seekTo)?.(\(seconds))"
            case .resumeAt(let seconds, let source): "window.__orcaPlayback?.resumeAt(\(seconds), \(Self.quoted(source)))"
            case .play: "window.__orcaPlayback?.play()"
            case .togglePlay: "window.__orcaPlayback?.togglePlay()"
            case .setRate(let rate): "window.__orcaPlayback?.setRate(\(rate))"
            case .setMuted(let muted): "window.__orcaPlayback?.setMuted(\(muted))"
            case .setLooping(let looping): "window.__orcaPlayback?.setLooping(\(looping))"
            case .toggleCaptions: "window.__orcaPlayback?.toggleCaptions()"
            case .setQuality(let quality): "window.__orcaPlayback?.setQuality(\"\(quality)\")"
            case .pictureInPicture: "window.__orcaPlayback?.pictureInPicture()"
            case .fullscreen: "window.__orcaPlayback?.fullscreen()"
            case .skipSponsor: "window.__orcaPlayback?.skipSponsor()"
            }
        }

        /// Text from a page, as a JavaScript string.
        private static func quoted(_ text: String) -> String {
            (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }
    }

    /// The page's report of a jump to another place in the video.
    static func jump(message body: Any) -> (from: Double, to: Double)? {
        guard let body = body as? [String: Any], let from = body["jumpedFrom"] as? Double, let to = body["jumpedTo"] as? Double,
              from.isFinite, to.isFinite, (0..<1_000_000).contains(from), (0..<1_000_000).contains(to) else { return nil }
        return (from, to)
    }

    /// The page's report of where the video is, sent apart from its state.
    static func clock(message body: Any) -> PlaybackClock.Reading? {
        guard let body = body as? [String: Any], let time = body["clock"] as? Double, time.isFinite, time >= 0 else { return nil }
        let duration = (body["duration"] as? Double).flatMap { $0.isFinite && $0 > 0 && $0 < 1_000_000 ? $0 : nil }
        return PlaybackClock.Reading(time: min(time, 1_000_000), duration: duration)
    }

    /// Which player in the page a report is from; nil for a watch page's.
    struct Embed {
        let id: String
        /// At least half of it is in view.
        let isOnScreen: Bool

        init?(message body: Any) {
            guard let body = body as? [String: Any], let id = body["embedId"] as? String else { return nil }
            self.id = id
            isOnScreen = body["onScreen"] as? Bool ?? false
        }
    }

    /// The hosts YouTube's pages and embedded players come from.
    static func isYouTube(host: String) -> Bool {
        let host = host.lowercased()
        return ["youtube.com", "youtube-nocookie.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart,
                     forMainFrameOnly: false, in: .page)
    }

    static let source = """
    (() => {
      if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname)) return;
      // A player in another site's page (or opened by itself).
      const isEmbed = /^\\/embed(\\/|$)/.test(location.pathname);
      if (!isEmbed && window.top !== window) return;

      const isWatchPage = () => location.pathname === '/watch';
      const mainVideo = () => isEmbed
        ? document.querySelector('video.html5-main-video') || document.querySelector('video')
        : document.querySelector('.player-container video.html5-main-video') ||
          document.querySelector('.player-container video');
      // Pages also hide tiny players, for sound or tracking; leave those be.
      const isEmbedShown = () => window.innerWidth >= 160 && window.innerHeight >= 90 &&
        !document.querySelector('.ytp-error');
      const currentVideo = () => (isEmbed ? isEmbedShown() : isWatchPage()) ? mainVideo() : null;

      // Which player this is among the page's, and whether it's in view.
      const embedId = isEmbed ? Math.random().toString(36).slice(2) : null;
      let isOnScreen = false;

      // The speed picked in the app, kept for the next video: YouTube resets
      // it whenever a video loads.
      let chosenRate = null;
      let lastReport = '';
      const watched = new WeakSet();

      // YouTube's player object has methods for captions. The mobile site
      // is the same player as the desktop one.
      const ytPlayer = () =>
        document.getElementById('movie_player') || document.querySelector('.html5-video-player');
      // Chapters. YouTube sends them with the page and again, as JSON, each
      // time you move to another video without a reload. An embedded player
      // fetches them the same way once it starts. All are kept by video, and
      // the description's timestamps are the fallback.
      const chaptersByVideo = {};
      let readInitialData = false;
      const currentVideoId = () => new URLSearchParams(location.search).get('v');
      // An embed has its video in the path, and a playlist embed moves on to
      // others, so ask its player.
      const playingVideoId = () => {
        if (!isEmbed) return currentVideoId();
        try { return ytPlayer()?.getVideoData?.()?.video_id || null; } catch (e) { return null; }
      };
      const chaptersFrom = data => {
        try {
          const map = data?.playerOverlays?.playerOverlayRenderer?.decoratedPlayerBarRenderer
            ?.decoratedPlayerBarRenderer?.playerBar?.multiMarkersPlayerBarRenderer?.markersMap;
          if (!Array.isArray(map)) return null;
          const entries = map.filter(entry => Array.isArray(entry?.value?.chapters));
          const entry = entries.find(e => e.key === 'DESCRIPTION_CHAPTERS') || entries[0];
          if (!entry) return null;
          const list = entry.value.chapters
            .map(item => item.chapterRenderer)
            .filter(Boolean)
            .map(chapter => ({
              start: (chapter.timeRangeStartMillis || 0) / 1000,
              title: chapter.title?.simpleText || (chapter.title?.runs || []).map(run => run.text).join(''),
            }))
            .filter(chapter => chapter.title);
          return list.length ? list : null;
        } catch (e) { return null; }
      };
      const rememberChapters = data => {
        const list = chaptersFrom(data);
        const id = data?.currentVideoEndpoint?.watchEndpoint?.videoId || playingVideoId();
        if (list && id) chaptersByVideo[id] = list;
      };
      const parseTime = text => text.split(':').reduce((total, part) => total * 60 + Number(part), 0);
      // Timestamps at the start of description lines, as YouTube reads them:
      // at least three, the first at 0:00.
      const chaptersFromDescription = () => {
        try {
          const text = ytPlayer()?.getPlayerResponse?.()?.videoDetails?.shortDescription || '';
          const list = [];
          for (const line of text.split('\\n')) {
            const match = line.match(/^\\s*[(\\[]?((?:\\d{1,2}:)?\\d{1,2}:\\d{2})[)\\]]?[\\s\\-\\u2013\\u2014:|.\\u2022]*(.+?)\\s*$/);
            if (match) list.push({ start: parseTime(match[1]), title: match[2] });
          }
          return list.length >= 3 && list[0].start === 0 ? list : null;
        } catch (e) { return null; }
      };
      const chapters = () => {
        // The page first holds this as a JSON string, and turns it into the
        // object only once it has all arrived, so wait for the object.
        if (!readInitialData && window.ytInitialData && typeof window.ytInitialData === 'object') {
          readInitialData = true;
          rememberChapters(window.ytInitialData);
        }
        return chaptersByVideo[playingVideoId()] || chaptersFromDescription() || [];
      };
      window.__orcaChapters = chapters;

      const originalFetch = window.fetch;
      if (originalFetch) {
        window.fetch = function (...args) {
          const result = originalFetch.apply(this, args);
          try {
            if (String(args[0]?.url || args[0] || '').includes('/youtubei/v1/next')) {
              result.then(response => response.clone().json()).then(rememberChapters).catch(() => {});
            }
          } catch (e) {}
          return result;
        };
      }

      // Lowest first.
      const QUALITY_ORDER = ['tiny', 'small', 'medium', 'large', 'hd720', 'hd1080',
                             'hd1440', 'hd2160', 'hd2880', 'highres'];
      let chosenQuality = null;
      const qualityState = () => {
        try {
          const levels = (ytPlayer()?.getAvailableQualityLevels?.() || [])
            .filter(level => QUALITY_ORDER.includes(level))
            .sort((a, b) => QUALITY_ORDER.indexOf(a) - QUALITY_ORDER.indexOf(b));
          const playing = ytPlayer()?.getPlaybackQuality?.();
          return { qualities: levels, quality: chosenQuality || 'auto',
                   playingQuality: QUALITY_ORDER.includes(playing) ? playing : null };
        } catch (e) { return { qualities: [], quality: 'auto', playingQuality: null }; }
      };
      // YouTube loads too little ahead to keep up with these speeds in HD, and
      // the video keeps stopping, so Auto stays at 360p or below for them.
      const isVeryFast = () => chosenRate >= 8;
      const applyQuality = quality => {
        const player = ytPlayer();
        if (!player) return;
        try {
          if (quality) {
            player.setPlaybackQualityRange?.(quality, quality);
            player.setPlaybackQuality?.(quality);
          } else {
            // Any quality, so the player picks as it does by default.
            player.setPlaybackQualityRange?.('tiny', isVeryFast() ? 'medium' : 'highres');
          }
        } catch (e) {}
      };
      const captionState = () => {
        const player = ytPlayer();
        if (!player) return { hasCaptions: false, captionsOn: false };
        try {
          const tracks = player.getOption?.('captions', 'tracklist');
          const track = player.getOption?.('captions', 'track');
          return {
            // Until the captions module answers, assume there are some.
            hasCaptions: Array.isArray(tracks) ? tracks.length > 0 : true,
            captionsOn: !!player.isSubtitlesOn?.() || !!(track && track.languageCode),
          };
        } catch (e) { return { hasCaptions: false, captionsOn: false }; }
      };

      // Sponsored segments ([start, end] in seconds) for one video, from
      // the app (SponsorBlock).
      let sponsors = { id: null, segments: [] };
      // The video the player has loaded, which lags the address while
      // the next video loads.
      const loadedVideoId = () => {
        try { return ytPlayer()?.getVideoData?.()?.video_id || null; } catch (e) { return null; }
      };
      const isShowingAd = () => !!ytPlayer()?.classList?.contains('ad-showing');
      // The segment playing now, unless it's about to end anyway. Never
      // during an ad, or unless the player says it has that video loaded
      // (the address changes first, while the last video still plays).
      const activeSponsor = video => {
        if (!video || !isWatchPage() || sponsors.id !== currentVideoId() || isShowingAd()) return null;
        if (loadedVideoId() !== sponsors.id) return null;
        const time = video.currentTime;
        return sponsors.segments.find(([start, end]) => start <= time && time < end - 0.5) || null;
      };

      // What describes the video's preview pictures. Not while the video is
      // covered ("Slow down YouTube"), since they would give it away.
      let storyboard = { id: null, spec: null };
      const storyboardSpec = () => {
        if (document.getElementById('orca-bump-player')) return null;
        const id = loadedVideoId();
        if (!id) return null;
        if (storyboard.id !== id || !storyboard.spec) {
          try {
            const response = ytPlayer()?.getPlayerResponse?.();
            storyboard = { id, spec: response?.videoDetails?.videoId === id
              ? response.storyboards?.playerStoryboardSpecRenderer?.spec || null : null };
          } catch (e) { return null; }
        }
        return storyboard.spec;
      };

      // The clock goes on its own, several times a second. With no length
      // there's nothing to drag along: a live stream, an ad, or an embedded
      // player that hasn't played.
      let lastClock = '';
      const reportClock = video => {
        let isLive = false;
        try { isLive = !!ytPlayer()?.getVideoData?.()?.isLive; } catch (e) {}
        const hasLength = isFinite(video.duration) && video.duration > 0 && !isLive && !isShowingAd();
        const clock = { clock: video.currentTime, duration: hasLength ? video.duration : null };
        if (isEmbed) clock.embedId = embedId;
        const text = JSON.stringify(clock);
        if (text === lastClock) return;
        lastClock = text;
        window.webkit?.messageHandlers?.\(messageName)?.postMessage(clock);
      };

      const report = () => {
        const video = currentVideo();
        if (video && !watched.has(video)) {
          watched.add(video);
          const reapply = () => setTimeout(() => {
            if (chosenRate !== null && video.playbackRate !== chosenRate) video.playbackRate = chosenRate;
            if (chosenQuality || isVeryFast()) applyQuality(chosenQuality);
          }, 0);
          video.addEventListener('loadstart', reapply);
          video.addEventListener('loadedmetadata', reapply);
          for (const type of ['play', 'pause', 'ratechange']) video.addEventListener(type, report);
          // The whole report is only needed for the skip button's countdown.
          video.addEventListener('timeupdate', () => {
            if (video !== currentVideo()) return;
            if (sponsors.segments.length) report(); else reportClock(video);
          });
          try { ytPlayer()?.loadModule?.('captions'); } catch (e) {}
        }
        const sponsor = activeSponsor(video);
        const state = video
          ? { available: true, paused: video.paused, rate: video.playbackRate, ...captionState(), ...qualityState(),
              chapters: chapters(), videoId: isEmbed ? null : currentVideoId(), sponsorsFor: sponsors.id,
              sponsorSecondsLeft: sponsor ? Math.ceil(sponsor[1] - video.currentTime) : null,
              storyboard: storyboardSpec() }
          : { available: false, paused: true, rate: 1, hasCaptions: false, captionsOn: false,
              qualities: [], quality: 'auto', playingQuality: null, chapters: [],
              videoId: null, sponsorsFor: null, sponsorSecondsLeft: null, storyboard: null };
        if (isEmbed) Object.assign(state, { embedId, onScreen: isOnScreen });
        if (video) reportClock(video); else lastClock = '';
        const text = JSON.stringify(state);
        if (text === lastReport) return;
        lastReport = text;
        window.webkit?.messageHandlers?.\(messageName)?.postMessage(state);
      };

      const withVideo = action => {
        const video = mainVideo();
        if (!video) return;
        try { action(video); } catch (e) {}
        report();
      };
      // An embedded player has no video loaded until you first play it.
      const isLoaded = video => !isEmbed || !!video.currentSrc;

      window.__orcaPlayback = {
        seek: seconds => withVideo(video => {
          if (!isLoaded(video)) return;
          const end = isFinite(video.duration) ? video.duration : Infinity;
          video.currentTime = Math.max(0, Math.min(end, video.currentTime + seconds));
        }),
        seekTo: seconds => withVideo(video => { video.currentTime = Math.max(0, seconds); }),
        time: () => mainVideo()?.currentTime ?? 0,
        togglePlay: () => withVideo(video => {
          if (!isLoaded(video)) ytPlayer()?.playVideo?.();
          else if (video.paused) video.play();
          else video.pause();
        }),
        setRate: rate => withVideo(video => {
          const wasVeryFast = isVeryFast();
          chosenRate = rate;
          video.playbackRate = rate;
          if (!chosenQuality && isVeryFast() !== wasVeryFast) applyQuality(null);
        }),
        // Tries YouTube's toggle, then choosing a caption track directly, then
        // pressing its own CC button, stopping as soon as captions change.
        toggleCaptions: () => withVideo(() => {
          const player = ytPlayer();
          if (!player) return;
          const isOn = () => captionState().captionsOn;
          const wasOn = isOn();
          const attempts = [
            // Pick a caption track directly (or an empty one to turn captions off).
            () => {
              player.loadModule?.('captions');
              if (wasOn) { player.setOption?.('captions', 'track', {}); return; }
              const tracks = player.getOption?.('captions', 'tracklist') || [];
              const language = (navigator.language || 'en').split('-')[0];
              const track = tracks.find(t => t.languageCode === language) || tracks[0];
              if (track) player.setOption?.('captions', 'track', track);
            },
            () => wasOn ? player.toggleSubtitles?.() : (player.toggleSubtitlesOn || player.toggleSubtitles)?.call(player),
            () => document.querySelector('.ytp-subtitles-button, button[aria-label*="aption"], button[aria-label*="ubtitle"]')?.click(),
          ];
          let next = 0;
          const step = () => {
            if (isOn() !== wasOn || next >= attempts.length) { report(); return; }
            try { attempts[next]?.(); } catch (e) {}
            next += 1;
            setTimeout(step, 400);
          };
          step();
        }),
        setQuality: quality => withVideo(() => {
          chosenQuality = quality === 'auto' ? null : quality;
          applyQuality(chosenQuality);
        }),
        pictureInPicture: () => withVideo(video => {
          if (video.webkitSupportsPresentationMode?.('picture-in-picture')) {
            video.webkitSetPresentationMode('picture-in-picture');
          }
        }),
        fullscreen: () => withVideo(video => { video.webkitEnterFullscreen(); }),
        setSponsorSegments: (id, segments) => { sponsors = { id, segments }; report(); },
        // Looks again at tap time, so it never jumps by a stale amount.
        skipSponsor: () => withVideo(video => {
          const sponsor = activeSponsor(video);
          if (sponsor) video.currentTime = sponsor[1];
        }),
      };

      if (isEmbed) {
        // Compares with the whole page's view, not just this frame's. The body,
        // since the player leaves the root element with no height.
        const visibility = new IntersectionObserver(entries => {
          isOnScreen = entries[entries.length - 1].intersectionRatio >= 0.5;
          report();
        }, { threshold: [0, 0.5] });
        document.addEventListener('DOMContentLoaded', () => visibility.observe(document.body));
        // The page took the player away, or is being left.
        window.addEventListener('pagehide', () => {
          window.webkit?.messageHandlers?.\(messageName)?.postMessage({ available: false, embedId });
        });
        // Back to a page kept in memory: the app has forgotten the player.
        window.addEventListener('pageshow', event => {
          if (event.persisted) setTimeout(() => { lastReport = lastClock = ''; report(); }, 500);
        });
      }

      // The site changes pages without reloading, so check on a timer too.
      setInterval(report, 500);
    })();
    """
}

/// The players inside a page (embedded YouTube ones, and other sites' videos),
/// and which one the playback bar controls. `Frame` is how to reach one.
struct EmbeddedPlayers<Frame> {
    struct Player {
        let id: String
        var frame: Frame
        var state: PlaybackControl.State
        var isOnScreen: Bool
        /// Counts up with each start, so the highest started last; 0 when it
        /// hasn't played.
        var lastStart = 0
    }

    private(set) var players: [Player] = []
    private var starts = 0

    mutating func report(_ state: PlaybackControl.State, from embed: PlaybackControl.Embed, frame: Frame) {
        guard state.isAvailable else { return remove(embed.id) }
        let index = players.firstIndex { $0.id == embed.id } ?? players.endIndex
        let wasPaused = index == players.endIndex || players[index].state.isPaused
        if index == players.endIndex {
            players.append(Player(id: embed.id, frame: frame, state: state, isOnScreen: embed.isOnScreen))
        } else {
            players[index].frame = frame
            players[index].state = state
            players[index].isOnScreen = embed.isOnScreen
        }
        if wasPaused, !state.isPaused {
            starts += 1
            players[index].lastStart = starts
        }
    }

    mutating func remove(_ id: String) {
        players.removeAll { $0.id == id }
    }

    /// The one that's playing; with none playing, the one in view; otherwise
    /// any. Of several, the one that started last, or the first in the page.
    var current: Player? {
        for candidates in [players.filter { !$0.state.isPaused }, players.filter(\.isOnScreen), players] {
            if let last = candidates.map(\.lastStart).max() {
                return candidates.first { $0.lastStart == last }
            }
        }
        return nil
    }
}
