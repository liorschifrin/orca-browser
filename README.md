# Orca Browser

A fast, gesture-driven web browser for iPhone, built with SwiftUI and WebKit. Inspired by Arc Search

## Features

- **Arc Search style tab switcher** – tabs laid out as a swipeable deck with live thumbnails, ordered by recency.
- **Split screen** – two tabs at once, one above the other. Hold a link, a tab card or the tabs button to split; drag the divider to resize, or to an edge to end it. The pair keeps its place in the tab switcher.
- **Voice search** – swipe up from **+** and hold to dictate, then slide to a destination (Google, YouTube, ChatGPT, Maps, Reddit, Wikipedia and more) and release to search. Fully customizable.
- **Page-history back button** – tap to go back, hold or drag up to jump backward or forward in the tab's history.
- **Archive.ph** – on news and blog articles, a button opens the page in archive.ph, which often has a copy without the paywall. Any page can be opened there from the site menu.
- **Translate** – detects pages in another language and adds a one-tap open in Chrome button for translation.
- **Ad, tracker and cookie banner blocking** – native WebKit content rules built from AdGuard filters, with per-site controls and blocked counts in the site menu. Pages locked by a hidden banner are unlocked so they still scroll. Where a consent banner offers a plain reject (Fides, OneTrust, Sourcepoint and a few others), it is rejected for you.
- **Clipboard History** – built right into the app
- **Quick search** - One tap to search clipboard contents
- **Tab archive** – closed tabs and tabs archived for inactivity stay in one searchable archive, with a filter for each kind. Undo a recent close from the tab switcher. Blank and incognito tabs are never archived.
- **Find your tabs from search** – as you type, up to two of your own pages show above the search suggestions: open tabs (tap to switch), closed or archived tabs (tap to reopen) and pages from History you keep visiting. The suggestions stay where they are. When more match, tap **more in Tabs** for the full list. Hold a page to open it in split screen, copy its link, close it, or remove it from the archive or History. Type `tabs` and a space, or pick **Tabs** from the magnifying glass, to search only your pages.
- **Incognito tabs / window** - private tabs among your normal ones, or a separate window, each with its own throwaway storage.

### Site specific features
- **YouTube**
  - Playback controls above the bottom bar on watch pages, and on any site with a YouTube video in it: back/forward 10 seconds, play/pause, speed (0.25×–16×), quality, captions, picture in picture and fullscreen.
  - A scrubber above them that shows YouTube's preview pictures as you drag, loaded ahead of time so they're instant.
  - A top bar with the time (`1:23 / 12:34`) and a chapters list.
  - Picture in picture and background play work, even without YouTube premium.
  - Options to hide Shorts and to open them in the normal player.
- **Reddit** – blocks the "open in app" pop-up that prevents mobile site usage
- **X** – links and buttons never jump to the X app, and the app pop-up is dismissed (Keep X in Orca in Settings). Public posts and the replies X makes available can be read without signing in; X may limit the remaining replies. The home page ends after 50 posts a day (across For You, Following and lists, starting over at 6 AM); the number is in Settings, under X.
- **X and Reddit** – the playback controls below, plus a scrubber, sound and repeat. In their feeds they appear as soon as a video starts by itself, and follow whichever one is playing.
- **SoundCloud** – play/pause, back/forward 10 seconds, speed and a scrubber above the bottom bar while you listen.
- **Pages with an audio player** – play/pause, back/forward 10 seconds, speed and a scrubber above the bottom bar once it plays with sound. Orca remembers your speed on each site and your place in tracks over a minute long, except in incognito tabs. Audio keeps playing when you switch tabs or leave the app, and the lock screen controls stay after you pause.
- **Way back after a jump** – jump to another place in a video or track and a button offers the way back for 10 seconds, wherever you did it: Orca's scrubber, the page's own player or the lock screen. (On YouTube, only Orca's scrubber.)
- **Other sites with video** – play/pause, back/forward 10 seconds, speed, picture in picture and fullscreen above the bottom bar, once a video plays with sound or you tap it. A captions button appears when the video has subtitles (many of X's do). Switching tabs or leaving the app pauses the video, unless it's in picture in picture.


## First run

A new install opens on a setup screen (Shorts, slower YouTube, the reel limit, the X post limit, clipboard history), then offers a short tutorial: search, quick search, peeking at links, tabs and voice search, each done on the real app. It can be replayed from Settings, under Data. An install that was already in use keeps its settings and never sees it by itself.

## Building
Requires iOS 27

Open `OrcaBrowser.xcodeproj` in Xcode and run the `OrcaBrowser` scheme. Xcode will ask you to trust the SafariConverterLib build plugin the first time (command-line builds need `-skipPackagePluginValidation`).

Note: the ad-blocking rules use AdGuard's SafariConverterLib, which is GPL-3.0 licensed.

## Sharing a build

`scripts/share-appdrop.sh` packages the current checkout as an unsigned Release `.ipa`. Add `--upload` to publish it on [AppDrop](https://docs.appdrop.app), which gives you a link other people can install from with their own Apple Account (iOS 27 required). Later uploads update the newest link made from the same Mac.

### Without a Mac

The `AppDrop preview` GitHub Actions workflow does this for a pull request: add the `appdrop` label, and every push to it builds **Orca Preview** and uploads it. The link is in the run's summary. It's an app of its own, so it sits beside the regular Orca and the test slots. The label only works on branches in this repo, not on forks. Once the workflow is on `main` it can also be started from the Actions tab.

Anyone with the link can install the app, and runs are public. Without the setup below, each build makes a new link. To keep one link that updates, get a link's private update link (`.../manage#...`) from AppDrop and save it as the repository secret `APPDROP_UPDATE_LINK`. It must be a link to an Orca Preview build.

## Tests and CI

The `Tests` GitHub Actions workflow runs `OrcaBrowserTests` on an iOS simulator for every pull request and push to `main`. It can also be started manually from the Actions tab. It uses the standard `xcode-27` runner with Xcode 27.2; no Apple signing certificates or repository secrets are required. New pushes cancel older runs for the same PR or branch. Failed runs retain the build log and Xcode result bundle for three days.

To run the same tests locally with Xcode 27.2 selected and an iPhone 17 simulator installed:

```sh
xcodebuild test \
  -project OrcaBrowser.xcodeproj \
  -scheme OrcaBrowser \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -skipPackagePluginValidation \
  -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO
```

Once the workflow has run on GitHub, `iOS tests` can be added as a required status check in the `main` branch rules to prevent merging failing tests.
