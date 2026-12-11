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
