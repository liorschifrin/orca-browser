import CoreGraphics
import Foundation
import Testing
@testable import OrcaBrowser

struct PlaybackControlTests {
    @Test func readsThePagesReport() {
        let state = PlaybackControl.State(message: [
            "available": true, "paused": false, "rate": 2.0, "hasCaptions": true, "captionsOn": true,
            "qualities": ["large", "hd720"], "quality": "hd720", "playingQuality": "large",
        ])
        #expect(state == {
            var s = PlaybackControl.State()
            s.isAvailable = true; s.isPaused = false; s.rate = 2; s.hasCaptions = true; s.captionsOn = true
            s.qualities = ["large", "hd720"]; s.quality = "hd720"; s.playingQuality = "large"
            return s
        }())
    }

    @Test func ignoresReportsWithoutAvailability() {
        #expect(PlaybackControl.State(message: ["paused": true]) == nil)
        #expect(PlaybackControl.State(message: "nope") == nil)
    }

    @Test func commandsCallThePagesControls() {
        #expect(PlaybackControl.Command.seek(seconds: -10).script == "window.__orcaPlayback?.seek(-10.0)")
        #expect(PlaybackControl.Command.setRate(3).script == "window.__orcaPlayback?.setRate(3.0)")
        #expect(PlaybackControl.Command.toggleCaptions.script == "window.__orcaPlayback?.toggleCaptions()")
        #expect(PlaybackControl.Command.setQuality("hd720").script == "window.__orcaPlayback?.setQuality(\"hd720\")")
        #expect(PlaybackControl.qualityName("hd1080") == "1080p")
        #expect(PlaybackControl.Command.togglePlay.script == "window.__orcaPlayback?.togglePlay()")
    }
}

@MainActor
struct SiteVideoReportTests {
    @Test func otherSitesGetOnlyTheirOwnButtons() {
        let plain = PlaybackControl.State(siteMessage: ["available": true, "paused": false, "rate": 2.0, "qualities": ["hd720"], "videoId": "abc"])!
        #expect(plain.isSite && plain.isAvailable && !plain.isPaused && plain.rate == 2)
        #expect(!plain.canScrub && plain.isMuted == nil && plain.isLooping == nil)
        // YouTube's fields aren't a site's to fill in.
        #expect(plain.qualities.isEmpty && plain.videoID == nil)
        let feed = PlaybackControl.State(siteMessage: ["available": true, "scrubs": true, "muted": true, "loops": false, "needsSound": true])!
        #expect(feed.canScrub && feed.isMuted == true && feed.isLooping == false && feed.needsSound)
        #expect(PlaybackBar.height(for: feed) > PlaybackBar.height(for: plain))
        #expect(!feed.isAudio)
        let track = PlaybackControl.State(siteMessage: ["available": true, "scrubs": true, "isAudio": true])!
        #expect(track.isAudio && track.canScrub && track.isMuted == nil)
    }

    @Test func readsAnAudioPlayersReport() {
        let track = PlaybackControl.State(siteMessage: [
            "available": true, "isAudio": true, "ended": true, "source": "https://a.com/b.mp3", "needsPlace": true, "needsRate": false,
        ])!
        #expect(track.hasEnded && track.source == "https://a.com/b.mp3" && track.needsPlace && track.needsRate == false)
        let soundCloud = PlaybackControl.State(siteMessage: ["available": true, "isAudio": true, "source": NSNull()])!
        #expect(soundCloud.source == nil && !soundCloud.needsPlace && soundCloud.needsRate == nil)
    }

    @Test func readsAJump() {
        let jump = PlaybackControl.jump(message: ["embedId": "a", "jumpedFrom": 90.0, "jumpedTo": 12.0])
        #expect(jump?.from == 90 && jump?.to == 12)
        #expect(PlaybackControl.jump(message: ["embedId": "a", "jumpedFrom": Double.nan, "jumpedTo": 12.0]) == nil)
        #expect(PlaybackControl.jump(message: ["embedId": "a", "clock": 12.0]) == nil)
    }

    /// The track's address comes from the page, so it can't be let out of its quotes.
    @Test func quotesTheTracksAddress() {
        let script = PlaybackControl.Command.resumeAt(5, source: "a\"); alert(1); (\"").script
        #expect(script.contains(#"a\"); alert(1); (\""#))
    }

    @Test func readsTheClock() {
        #expect(PlaybackControl.clock(message: ["clock": 12.5, "duration": 60.0]) == .init(time: 12.5, duration: 60))
        // A live stream, or nothing loaded.
        #expect(PlaybackControl.clock(message: ["clock": 12.5, "duration": NSNull()]) == .init(time: 12.5, duration: nil))
        #expect(PlaybackControl.clock(message: ["clock": Double.nan, "duration": 60.0]) == nil)
        #expect(PlaybackControl.clock(message: ["available": true]) == nil)
    }
}

@MainActor
struct StoryboardTests {
    /// From a 10:34 video, with the signature keys shortened.
    private let spec = "https://i.ytimg.com/sb/aqz-KE-bpKQ/storyboard3_L$L/$N.jpg?sqp=abc"
        + "|48#27#100#10#10#0#default#rs$K0|80#45#128#10#10#5000#M$M#rs$K1|320#180#128#3#3#5000#M$M#rs$K3"

    @Test func readsYouTubesDescription() throws {
        let board = try #require(Storyboard(spec: spec))
        #expect(board.levels.map(\.width) == [48, 80, 320])
        #expect(board.levels.map(\.sheetCount) == [1, 2, 15])
        #expect(board.url(board.levels[0], sheet: 0)?.absoluteString
                == "https://i.ytimg.com/sb/aqz-KE-bpKQ/storyboard3_L0/default.jpg?sqp=abc&sigh=rs$K0")
        #expect(board.url(board.levels[2], sheet: 14)?.absoluteString
                == "https://i.ytimg.com/sb/aqz-KE-bpKQ/storyboard3_L2/M14.jpg?sqp=abc&sigh=rs$K3")
    }

    @Test func findsThePictureNearestATime() throws {
        let board = try #require(Storyboard(spec: spec))
        let sharp = board.levels[2]
        #expect(sharp.place(at: 0, duration: 634.6) == (0, CGRect(x: 0, y: 0, width: 320, height: 180)))
        // 22 seconds is nearest picture 4 (20 s): second row, second column.
        #expect(sharp.place(at: 22, duration: 634.6) == (0, CGRect(x: 320, y: 180, width: 320, height: 180)))
        // 48 seconds is nearest picture 10 (50 s), on the next sheet.
        #expect(sharp.place(at: 48, duration: 634.6) == (1, CGRect(x: 320, y: 0, width: 320, height: 180)))
        #expect(sharp.place(at: 634.6, duration: 634.6).sheet == 14)
        // The tiny ones are spread evenly: halfway is picture 50 of 100.
        #expect(board.levels[0].place(at: 317.3, duration: 634.6) == (0, CGRect(x: 0, y: 135, width: 48, height: 27)))
        #expect(board.levels[0].place(at: 634.6, duration: 634.6).rect == CGRect(x: 432, y: 243, width: 48, height: 27))
    }

    @Test(arguments: ["", "https://example.com/$L/$N.jpg|48#27#100#10#10#0#default#k", "https://i.ytimg.com/sb/x",
                      "https://i.ytimg.com/sb/x|48#27#100#0#10#0#default#k", "https://i.ytimg.com/sb/x|48#27"])
    func refusesAnythingElse(spec: String) {
        #expect(Storyboard(spec: spec) == nil)
    }
}

struct EmbeddedPlayersTests {
    private func state(paused: Bool, rate: Double = 1) -> PlaybackControl.State {
        var state = PlaybackControl.State()
        state.isAvailable = true
        state.isPaused = paused
        state.rate = rate
        return state
    }

    private func embed(_ id: String, onScreen: Bool = false) -> PlaybackControl.Embed {
        PlaybackControl.Embed(message: ["embedId": id, "onScreen": onScreen])!
    }

    @Test func onlyEmbedsSayWhichPlayerTheyAre() {
        #expect(PlaybackControl.Embed(message: ["available": true]) == nil)
        #expect(embed("a", onScreen: true).isOnScreen)
    }

    @Test func onlyYouTubeMayReport() {
        for host in ["m.youtube.com", "www.youtube.com", "youtube.com", "www.youtube-nocookie.com"] {
            #expect(PlaybackControl.isYouTube(host: host))
        }
        for host in ["notyoutube.com", "youtube.com.evil.example", "example.com", ""] {
            #expect(!PlaybackControl.isYouTube(host: host))
        }
    }

    @Test func thePlayingOneIsControlledThenTheOneInView() {
        var players = EmbeddedPlayers<Int>()
        #expect(players.current == nil)
        players.report(state(paused: true), from: embed("a"), frame: 1)
        players.report(state(paused: true), from: embed("b"), frame: 2)
        #expect(players.current?.id == "a")
        // Scrolled to the second.
        players.report(state(paused: true), from: embed("b", onScreen: true), frame: 2)
        #expect(players.current?.frame == 2)
        // The first plays, even out of view.
        players.report(state(paused: false), from: embed("a"), frame: 1)
        #expect(players.current?.id == "a")
        // Both play: the one that started last. Other reports don't count as starts.
        players.report(state(paused: false), from: embed("b", onScreen: true), frame: 2)
        players.report(state(paused: false, rate: 2), from: embed("a"), frame: 1)
        #expect(players.current?.id == "b")
        // Paused, neither in view: still the one that played last.
        players.report(state(paused: true), from: embed("a"), frame: 1)
        players.report(state(paused: true), from: embed("b"), frame: 2)
        #expect(players.current?.id == "b")
    }

    @Test func aPlayerThatGoesAwayIsForgotten() {
        var players = EmbeddedPlayers<Int>()
        players.report(state(paused: false), from: embed("a"), frame: 1)
        players.report(PlaybackControl.State(), from: embed("a"), frame: 1)
        #expect(players.current == nil)
        players.remove("a")
        #expect(players.players.isEmpty)
    }
}
