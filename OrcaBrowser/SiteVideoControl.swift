import WebKit

/// Playback controls for videos on sites other than YouTube (which has its
/// own script, `PlaybackControl`), through the browser's own video element.
///
/// Runs in every frame, since many sites keep their player in one, and in a
/// script world of its own: the page can't see it or report a video in its
/// place. It speaks to the app as an embedded YouTube player does
/// (`PlaybackControl.Embed`), and answers the same commands.
///
/// Pages also play silent clips as decoration, and feeds start muted videos
/// as you scroll, so a video counts only once it plays with sound or you tap
/// it. On X and Reddit, the video of a post you've opened counts right away,
/// and so does whichever one their feeds are playing (but not X's GIFs,
/// which have no sound). Those two also get a
/// scrubber, and buttons for sound and repeat that carry over to the next
/// video.
///
/// Audio players in a page count too, once they play with sound, with a
/// scrubber but none of the buttons that need a picture. Short sounds don't.
/// So do SoundCloud's tracks, which aren't in its page. Audio carries on when
/// you switch tabs or leave the app. For a player in the page, the app
/// remembers your speed on the site and your place in the track
/// (`AudioMemory`), and the lock screen gets its title, picture and
/// 10-second skips, unless the page provides its own.
///
/// A jump to another place, whether from the app's scrubber, the page or the
/// lock screen, is reported so the app can offer the way back.
///
/// A video with subtitles, as many of X's have, gets a captions button, and
/// the choice carries over too. X loads a video's subtitles only once they're
/// turned on.
///
/// Switching to another tab or leaving the app pauses the videos, as YouTube's
/// do, except one in picture in picture or fullscreen (which the system may be
/// moving into picture in picture).
enum SiteVideoControl {
    static let world = WKContentWorld.world(name: "OrcaSiteVideo")

    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    /// SoundCloud plays tracks with an audio element it never puts in the page,
    /// so nothing outside its own scripts can find it. This runs among them and
    /// hands over each one that plays, as an event both script worlds see.
    static var detachedAudioUserScript: WKUserScript {
        WKUserScript(source: detachedAudioSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// In incognito tabs, before the script above: keeps the page's title and
    /// picture off the lock screen.
    static var privateUserScript: WKUserScript {
        WKUserScript(source: "window.__orcaPrivate = true;", injectionTime: .atDocumentStart,
                     forMainFrameOnly: false, in: world)
    }

    private static let detachedAudioEvent = "orca-audio"

    static let detachedAudioSource = """
    (() => {
      if (!/(^|\\.)soundcloud\\.com$/.test(location.hostname)) return;
      const play = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () {
        if (this instanceof HTMLAudioElement && !this.isConnected) {
          window.dispatchEvent(new MouseEvent('\(detachedAudioEvent)', { relatedTarget: this }));
        }
        return play.apply(this, arguments);
      };
    })();
    """

    static let source = """
    (() => {
      const host = location.hostname;
      if (/(^|\\.)youtube(-nocookie)?\\.com$/.test(host)) return;
      const isX = /(^|\\.)(x|twitter)\\.com$/.test(host);
      const isReddit = /(^|\\.)reddit\\.com$/.test(host);
      const isFeedSite = isX || isReddit;
      const isPost = () => isX ? /\\/status\\/\\d/.test(location.pathname)
        : isReddit && /\\/comments\\//.test(location.pathname);

      const post = message => window.webkit?.messageHandlers?.\(PlaybackControl.messageName)?.postMessage(message);
      const embedId = Math.random().toString(36).slice(2);

      // Some players keep their video in a shadow root, which searches of the
      // page and media events don't reach. Reddit's are known; others are
      // found when you tap them.
      const roots = new Set([document]);
      const REDDIT_PLAYERS = 'shreddit-player, shreddit-player-2';
      const addRoots = nodes => {
        for (const node of nodes) if (node instanceof ShadowRoot) roots.add(node);
      };
      const allMedia = kind => {
        if (isReddit) addRoots([...document.querySelectorAll(REDDIT_PLAYERS)].map(player => player.shadowRoot));
        const found = [];
        for (const root of roots) {
          if (root !== document && !root.host.isConnected) roots.delete(root);
          else found.push(...root.querySelectorAll(kind));
        }
        return found;
      };
      const allVideos = () => allMedia('video');
      // Audio you're listening to. It counts wherever the page is scrolled to.
      const tracks = new Set();
      // The ones that are players in the page, unlike SoundCloud's.
      const inPage = new WeakSet();
      const isTrack = video => tracks.has(video);
      const isInView = video => isTrack(video) || inView.has(video);

      // Videos you're watching, as opposed to decoration.
      const wanted = new WeakSet();
      const watched = new WeakSet();
      const inView = new WeakSet();
      const startedAt = new WeakMap();
      let starts = 0;
      let current = null;
      // Since when the current video has been paused and out of view.
      let goneSince = null;

      // What was picked in the app, kept for the page's next videos.
      let chosenRate = null;
      let wantsSound = null;
      let loops = null;
      let wantsCaptions = null;
      // How often each video was given sound: a page may mute it again while it
      // loads, but one that insists gets its way.
      const soundGiven = new WeakMap();
      // Videos the page itself plays again when they end.
      const replayed = new WeakSet();
      const endedAt = new WeakMap();

      let tap = { time: -Infinity, x: 0, y: 0 };
      const sinceTap = () => performance.now() - tap.time;
      const isTapped = video => {
        if (sinceTap() > 3000) return false;
        const box = video.getBoundingClientRect();
        return tap.x >= box.left && tap.x <= box.right && tap.y >= box.top && tap.y <= box.bottom;
      };

      const visibility = new IntersectionObserver(entries => {
        for (const entry of entries) {
          if (entry.intersectionRatio >= 0.3) inView.add(entry.target); else inView.delete(entry.target);
        }
        report();
      }, { threshold: [0, 0.3] });

      const canSound = video => video.audioTracks?.length !== 0;
      const captionTracks = video =>
        [...(video.textTracks || [])].filter(track => track.kind === 'subtitles' || track.kind === 'captions');
      const captionsShowing = video => captionTracks(video).some(track => track.mode === 'showing');
      // On, in your language where there's a choice.
      const showCaptions = (video, on) => {
        const tracks = captionTracks(video);
        if (on && tracks.length && !captionsShowing(video)) {
          const language = navigator.language.toLowerCase().split('-')[0];
          const mine = tracks.find(track => track.language.toLowerCase().split('-')[0] === language);
          (mine || tracks[0]).mode = 'showing';
        }
        if (!on) for (const track of tracks) if (track.mode === 'showing') track.mode = 'disabled';
      };
      const hasSound = video => !video.muted && video.volume > 0 && canSound(video);
      // Shorter than this is a chime or a spoken word, not something to control.
      const SHORTEST_TRACK = 10;
      const considerAudio = audio => {
        // The length isn't known (NaN) until it has loaded; a live stream's is Infinity.
        if (tracks.has(audio) || audio.paused || audio.muted || !audio.volume || !(audio.duration >= SHORTEST_TRACK)) return;
        inPage.add(audio);
        tracks.add(audio);
        pauseOthers(audio);
      };
      // Two of the browser's own players would talk over each other. Players a
      // page draws itself are left alone: some fade from one track to the next.
      const pauseOthers = audio => {
        if (!inPage.has(audio) || !audio.controls) return;
        for (const other of tracks) if (other !== audio && inPage.has(other) && other.controls && !other.paused) other.pause();
      };

      // Where each video was before a jump, to offer the way back.
      const lastTime = new WeakMap();
      const ownJump = new WeakMap();
      const jumps = new WeakMap();
      const jumpTo = (video, seconds) => {
        const end = isFinite(video.duration) ? video.duration : Infinity;
        const time = Math.max(0, Math.min(end, seconds));
        ownJump.set(video, time);
        video.currentTime = time;
      };
      const jumped = video => {
        const to = video.currentTime;
        const own = ownJump.get(video);
        ownJump.delete(video);
        // The app's own skips aren't accidents.
        if (own !== undefined && Math.abs(own - to) < 0.5) { lastTime.set(video, to); return; }
        // Nor is starting over from the end.
        if (to < 0.5 && lastTime.get(video) > video.duration - 1.5) { jumps.delete(video); return; }
        const now = performance.now();
        const last = jumps.get(video);
        // Dragging jumps many times; the way back is to before the first.
        const from = last && now - last.time < 2000 ? last.from : lastTime.get(video);
        // There's nothing to lose at the very start.
        if (from === undefined || from < 1) return;
        jumps.set(video, { from, time: now });
        if (video === current) post({ embedId, jumpedFrom: from, jumpedTo: to });
      };

      // The tracks that are past their start, or were put in their old place.
      const placed = new WeakMap();
      const isPlaced = audio => placed.get(audio) === audio.currentSrc;

      // Title, picture and skips for the lock screen, unless the page has its own.
      let lockScreen = null;
      const describe = audio => {
        const session = navigator.mediaSession;
        if (!session || !window.MediaMetadata || window.__orcaPrivate) return;
        if (session.metadata && session.metadata !== lockScreen?.metadata) return;
        if (!audio || !inPage.has(audio)) {
          if (!lockScreen) return;
          lockScreen = null;
          session.metadata = null;
          for (const action of ['play', 'pause', 'seekbackward', 'seekforward', 'seekto']) session.setActionHandler(action, null);
          return;
        }
        const title = document.title || host;
        if (lockScreen?.title === title && session.metadata) return;
        const picture = document.querySelector('meta[property="og:image"]')?.content
          || document.querySelector('link[rel="apple-touch-icon"]')?.href;
        const describing = { title, artist: host.replace(/^www\\./, '') };
        try { if (picture) describing.artwork = [{ src: new URL(picture, document.baseURI).href }]; } catch (e) {}
        const isNew = !lockScreen;
        session.metadata = new MediaMetadata(describing);
        lockScreen = { title, metadata: session.metadata };
        if (!isNew) return;
        const on = (action, run) => {
          try { session.setActionHandler(action, details => withVideo(video => run(video, details))); } catch (e) {}
        };
        on('play', video => video.play());
        on('pause', video => video.pause());
        on('seekbackward', (video, details) => jumpTo(video, video.currentTime - (details.seekOffset || 10)));
        on('seekforward', (video, details) => jumpTo(video, video.currentTime + (details.seekOffset || 10)));
        // Not the app's own jump: a slip on the lock screen gets a way back.
        on('seekto', (video, details) => { video.currentTime = details.seekTo; });
      };

      const started = video => { startedAt.set(video, ++starts); };
      const watch = video => {
        if (watched.has(video)) return;
        watched.add(video);
        visibility.observe(video);
        if (!video.paused) started(video);
        video.addEventListener('play', () => {
          started(video);
          pauseOthers(video);
          if (performance.now() - (endedAt.get(video) ?? -Infinity) < 1000 && sinceTap() > 1000) {
            replayed.add(video);
            if (loops === false) { video.pause(); return; }
          }
          report();
        });
        video.addEventListener('ended', () => { endedAt.set(video, performance.now()); report(); });
        // Players set the speed back when they load something else.
        video.addEventListener('loadedmetadata', () => {
          if (video === current) setTimeout(() => apply(video), 0);
        });
        video.addEventListener('volumechange', () => {
          // The page's own sound button counts as picking it too.
          if (video === current && sinceTap() < 1000 && wantsSound !== null) wantsSound = !video.muted;
          report();
        });
        if (!video.seeking) lastTime.set(video, video.currentTime);
        video.addEventListener('timeupdate', () => { if (!video.seeking) lastTime.set(video, video.currentTime); });
        video.addEventListener('seeking', () => jumped(video));
        video.addEventListener('seeked', () => lastTime.set(video, video.currentTime));
        // Something else is loading: its places are its own.
        video.addEventListener('emptied', () => { lastTime.delete(video); jumps.delete(video); });
        for (const type of ['pause', 'ratechange']) video.addEventListener(type, report);
        // A player adds its subtitles once the video starts.
        video.textTracks?.addEventListener('addtrack', report);
        video.textTracks?.addEventListener('change', () => {
          // The page's own captions button counts as picking them too.
          if (video === current && sinceTap() < 1000 && wantsCaptions !== null) wantsCaptions = captionsShowing(video);
          report();
        });
        for (const type of ['timeupdate', 'seeked', 'durationchange']) {
          video.addEventListener(type, () => { if (video === current) reportClock(); });
        }
      };

      const apply = video => {
        if (chosenRate !== null && video.playbackRate !== chosenRate) video.playbackRate = chosenRate;
        if (loops !== null) video.loop = loops;
        if (wantsCaptions !== null) showCaptions(video, wantsCaptions);
        // Muted stays muted. Sound comes back through the app (needsSound),
        // which skips a tab that isn't on screen.
        // Not one you just gave sound with the page's own button.
        if (wantsSound === false && !video.muted && !isTapped(video)) video.muted = true;
      };

      const findCurrent = () => {
        for (const audio of allMedia('audio')) considerAudio(audio);
        // The page took the player away.
        for (const track of tracks) if (inPage.has(track) && !track.isConnected && track.paused) tracks.delete(track);
        const candidates = [];
        for (const video of [...tracks, ...allVideos()]) {
          watch(video);
          const box = video.getBoundingClientRect();
          const isPlaying = !video.paused;
          if (isPlaying && (isTrack(video) || hasSound(video))) wanted.add(video);
          // The tap may be what paused it.
          if ((isPlaying || video.currentTime > 0) && isTapped(video)) wanted.add(video);
          if (isPost() && inView.has(video) && !(isX && !canSound(video))) wanted.add(video);
          // What a feed plays as you scroll, except X's GIFs, which have no sound.
          if (isFeedSite && isPlaying && inView.has(video) && !(isX && !canSound(video))) wanted.add(video);
          // With sound on, a feed's next video starts silent but is about to get sound too.
          if (isPlaying && isFeedSite && wantsSound === true && inView.has(video) && canSound(video)) wanted.add(video);
          // In picture in picture, or fullscreen, it may have no place in the page.
          if ((box.width >= 160 && box.height >= 90) || isTrack(video) || video === current) {
            if (wanted.has(video)) candidates.push(video);
          }
        }
        const latest = list => list.reduce((best, video) =>
          !best || (startedAt.get(video) || 0) > (startedAt.get(best) || 0) ? video : best, null);
        const found = latest(candidates.filter(video => !video.paused))
          || latest(candidates.filter(isInView));
        if (found) { goneSince = null; return found; }
        // Scrolled past. It stays a moment, so the bar doesn't come and go
        // between one video in a feed and the next.
        if (!current || !current.isConnected) return null;
        goneSince ??= performance.now();
        return performance.now() - goneSince < 1500 ? current : null;
      };

      let lastReport = '';
      let lastClock = '';
      const report = () => {
        const video = findCurrent();
        if (video !== current) {
          current = video;
          if (video) apply(video);
        } else if (video && wantsCaptions !== null && captionsShowing(video) !== wantsCaptions) {
          showCaptions(video, wantsCaptions);
        }
        const state = { available: !!video, embedId, isSite: true };
        if (video) {
          Object.assign(state, { paused: video.paused, rate: video.playbackRate, onScreen: isInView(video),
                                 hasCaptions: captionTracks(video).length > 0, captionsOn: captionsShowing(video) });
          if (isTrack(video)) Object.assign(state, { scrubs: true, isAudio: true, hasCaptions: false, ended: video.ended });
          if (inPage.has(video)) {
            if (video.currentTime >= 3) placed.set(video, video.currentSrc);
            // Made up anew at each load, a blob's address says nothing.
            const source = /^https?:/.test(video.currentSrc) ? video.currentSrc.split(/[?#]/)[0].slice(0, 1000) : null;
            Object.assign(state, { source, needsPlace: !!source && !isPlaced(video), needsRate: chosenRate === null });
          }
          if (isFeedSite) {
            const given = soundGiven.get(video) || { count: 0, time: -Infinity };
            // Counted where the app gives it, as it skips tabs that aren't on screen.
            const needsSound = wantsSound === true && video.muted && !video.paused
              && given.count < 3 && performance.now() - given.time > 500;
            Object.assign(state, { scrubs: true, muted: video.muted, needsSound,
                                   loops: loops ?? (video.loop || replayed.has(video)) });
          }
        }
        describe(video);
        const text = JSON.stringify(state);
        if (text !== lastReport) { lastReport = text; post(state); }
        // The app forgets the clock of a player with no video, so the next one
        // must be told again even if it's at the same place.
        if (!video) lastClock = '';
        reportClock();
      };
      const reportClock = () => {
        if (!current || !(isFeedSite || isTrack(current))) return;
        const duration = isFinite(current.duration) && current.duration > 0 ? current.duration : null;
        const clock = { embedId, clock: current.currentTime, duration };
        const text = JSON.stringify(clock);
        if (text !== lastClock) { lastClock = text; post(clock); }
      };

      // X keeps a sound setting of its own and puts it back on a video when it
      // hands the video to another player, so change that too, with X's own
      // button beside the video.
      const xSoundButton = (video, muted) => {
        const label = muted ? 'Mute' : 'Unmute';
        let box = video.parentElement;
        for (let depth = 0; box && depth < 3; depth += 1, box = box.parentElement) {
          const button = box.querySelector(`[aria-label="${label}"]`);
          if (button) return button;
        }
        return null;
      };

      const withVideo = action => {
        if (!current) return;
        try { action(current); } catch (e) {}
        report();
      };
      window.__orcaPlayback = {
        seek: seconds => withVideo(video => jumpTo(video, video.currentTime + seconds)),
        // Undoes a jump, so it isn't one to offer the way back from.
        returnTo: seconds => withVideo(video => { jumps.delete(video); jumpTo(video, seconds); }),
        // Back to where you were the last time, unless you've already moved on.
        resumeAt: (seconds, source) => withVideo(video => {
          if (isPlaced(video) || video.currentTime >= 3 || !video.currentSrc.startsWith(source)) return;
          placed.set(video, video.currentSrc);
          if (video.duration - seconds < 5) return;
          jumpTo(video, seconds);
          post({ embedId, jumpedFrom: 0, jumpedTo: seconds });
        }),
        play: () => withVideo(video => video.play()),
        seekTo: seconds => withVideo(video => { video.currentTime = Math.max(0, seconds); }),
        togglePlay: () => withVideo(video => { if (video.paused) video.play(); else video.pause(); }),
        setRate: rate => withVideo(video => { chosenRate = rate; apply(video); }),
        setMuted: muted => withVideo(video => {
          wantsSound = !muted;
          if (!muted) {
            const given = soundGiven.get(video) || { count: 0 };
            soundGiven.set(video, { count: given.count + 1, time: performance.now() });
          }
          if (isX && video.muted !== muted) xSoundButton(video, muted)?.click();
          video.muted = muted;
          if (!muted && video.volume === 0) video.volume = 1;
        }),
        setLooping: looping => withVideo(video => { loops = looping; apply(video); }),
        toggleCaptions: () => withVideo(video => {
          wantsCaptions = !captionsShowing(video);
          showCaptions(video, wantsCaptions);
        }),
        pictureInPicture: () => withVideo(video => {
          if (video.webkitSupportsPresentationMode?.('picture-in-picture')) {
            video.webkitSetPresentationMode('picture-in-picture');
          }
        }),
        fullscreen: () => withVideo(video => { video.webkitEnterFullscreen(); }),
      };
      const isFloating = video => video.webkitPresentationMode === 'picture-in-picture';
      // The app calls this when you come back to a tab whose video is floating.
      window.__orcaExitPictureInPicture = () => {
        for (const video of allVideos()) if (isFloating(video)) video.webkitSetPresentationMode('inline');
      };
      // The app calls this when you switch to another tab or leave the app.
      window.__orcaPauseVideos = () => {
        for (const video of allVideos()) {
          if (!video.paused && !isFloating(video) && !video.webkitDisplayingFullscreen) video.pause();
        }
      };

      // Most pages have no video, so the checks start with the first sign of one.
      // A tab in the background skips them, and catches up when it's back.
      let timer = null;
      const start = () => {
        if (timer === null) timer = setInterval(() => { if (!document.hidden) report(); }, 500);
        report();
      };
      document.addEventListener('visibilitychange', () => { if (timer !== null && !document.hidden) report(); });
      const onMedia = event => {
        if (event.target instanceof HTMLAudioElement) considerAudio(event.target);
        if (event.target instanceof HTMLVideoElement || tracks.has(event.target)) start();
      };
      for (const type of ['play', 'playing', 'volumechange']) window.addEventListener(type, onMedia, true);
      window.addEventListener('\(detachedAudioEvent)', event => {
        const audio = event.relatedTarget;
        if (!(audio instanceof HTMLAudioElement)) return;
        // It may use a new one for each track.
        for (const track of tracks) if (track !== audio && track.paused && !inPage.has(track)) tracks.delete(track);
        tracks.add(audio);
        start();
      });
      window.addEventListener('webkitpresentationmodechanged', event => {
        if (!(event.target instanceof HTMLVideoElement)) return;
        window.webkit?.messageHandlers?.\(BackgroundPlayback.pictureInPictureMessageName)
          ?.postMessage({ active: allVideos().some(isFloating) });
      }, true);
      window.addEventListener('click', event => {
        // Not the clicks this script makes itself.
        if (!event.isTrusted) return;
        tap = { time: performance.now(), x: event.clientX, y: event.clientY };
        addRoots(event.composedPath());
        // A tap often puts the player there; look again once it has.
        for (const delay of [300, 1200, 2500]) {
          setTimeout(() => {
            let root = document;
            for (let depth = 0; root && depth < 6; depth += 1) {
              const next = root.elementFromPoint(tap.x, tap.y)?.shadowRoot;
              if (!next || next === root) break;
              addRoots([next]);
              root = next;
            }
            if (allVideos().length || allMedia('audio').length) start();
          }, delay);
        }
      }, true);
      if (isFeedSite) document.addEventListener('DOMContentLoaded', start);

      // The page took the frame away, or is being left.
      window.addEventListener('pagehide', () => post({ available: false, embedId }));
      // Back to a page kept in memory: the app has forgotten the video.
      window.addEventListener('pageshow', event => {
        if (event.persisted) setTimeout(() => { lastReport = lastClock = ''; report(); }, 500);
      });
    })();
    """
}
