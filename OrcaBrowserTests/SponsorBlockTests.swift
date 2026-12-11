import Foundation
import JavaScriptCore
import Testing
@testable import OrcaBrowser

struct SponsorBlockTests {
    @Test func asksByHashPrefixOnly() {
        // SHA-256 of "dQw4w9WgXcQ" starts with "5f6b".
        #expect(SponsorBlock.hashPrefix("dQw4w9WgXcQ") == "5f6b")
        let url = SponsorBlock.url(for: "dQw4w9WgXcQ")?.absoluteString ?? ""
        #expect(url.hasPrefix("https://sponsor.ajay.app/api/skipSegments/5f6b?"))
        #expect(!url.contains("dQw4w9WgXcQ"))
        #expect(url.contains("sponsor"))
    }

    @Test func keepsOnlyThisVideosSkippableSponsors() {
        let data = Data("""
        [{"videoID":"other","segments":[{"category":"sponsor","actionType":"skip","segment":[1,2]}]},
         {"videoID":"abc","segments":[
           {"category":"sponsor","actionType":"skip","segment":[300,325.5]},
           {"category":"sponsor","actionType":"mute","segment":[10,20]},
           {"category":"selfpromo","actionType":"skip","segment":[30,40]},
           {"category":"sponsor","actionType":"skip","segment":[60,90]},
           {"category":"sponsor","actionType":"skip","segment":[5]}]}]
        """.utf8)
        #expect(SponsorBlock.segments(in: data, for: "abc") == [.init(start: 60, end: 90), .init(start: 300, end: 325.5)])
        #expect(SponsorBlock.segments(in: data, for: "missing") == [])
        // Not SponsorBlock's list: a failed lookup, not "no sponsors".
        #expect(SponsorBlock.segments(in: Data("Not Found".utf8), for: "abc") == nil)
        #expect(SponsorBlock.isVideoID("XvT8FxRMUvo"))
        #expect(!SponsorBlock.isVideoID("x');alert(1)//"))
    }

    @Test func handsSegmentsToThePage() {
        #expect(SponsorBlock.setScript(videoID: "a-b_c", segments: [.init(start: 1, end: 2.5)])
                == "window.__orcaPlayback?.setSponsorSegments('a-b_c', [[1.0,2.5]])")
        // Nothing but ID characters reaches the script.
        #expect(SponsorBlock.setScript(videoID: "x');alert(1)//", segments: [])
                == "window.__orcaPlayback?.setSponsorSegments('xalert1', [])")
    }

    /// A watch page whose video is at `time` seconds.
    private func page(time: Double, player: String = "{ getVideoData: () => ({ video_id: 'abc' }) }") -> JSContext {
        let context = JSContext()!
        context.evaluateScript("""
        var window = this;
        var top = this;
        var reports = [];
        window.webkit = { messageHandlers: { orcaPlayback: { postMessage: s => reports.push(s) } } };
        var location = { hostname: 'm.youtube.com', pathname: '/watch', search: '?v=abc' };
        var navigator = { language: 'en-US' };
        var URLSearchParams = function (text) {
          this.get = key => ((text.match(new RegExp('[?&]' + key + '=([^&]*)')) || [])[1]) || null;
        };
        var video = { currentTime: \(time), duration: 600, paused: false, playbackRate: 1, addEventListener() {} };
        var document = { querySelector: s => s.includes('video') ? video : null, querySelectorAll: () => [],
                         getElementById: () => (\(player)) };
        var setInterval = () => 0;
        var setTimeout = () => 0;
        """)
        context.evaluateScript(PlaybackControl.source)
        return context
    }

    private func lastReport(_ context: JSContext) -> PlaybackControl.State? {
        context.evaluateScript("reports[reports.length - 1]")?.toObject().flatMap(PlaybackControl.State.init(message:))
    }

    @Test func countsDownWhileASponsorPlays() {
        let context = page(time: 64.2)
        context.evaluateScript("__orcaPlayback.setSponsorSegments('abc', [[60, 89.5]])")
        let state = lastReport(context)
        #expect(state?.videoID == "abc")
        #expect(state?.sponsorsVideoID == "abc")
        #expect(state?.sponsorSecondsLeft == 26)
    }

    @Test func skipJumpsToTheSegmentsEnd() {
        let context = page(time: 64.2)
        context.evaluateScript("__orcaPlayback.setSponsorSegments('abc', [[60, 89.5]])")
        context.evaluateScript("__orcaPlayback.skipSponsor()")
        #expect(context.evaluateScript("video.currentTime")?.toDouble() == 89.5)
        #expect(lastReport(context)?.sponsorSecondsLeft == nil)
    }

    @Test func noButtonDuringAnAdOrBeforeThePlayerSwitches() {
        let context = page(time: 64, player: """
        { classList: { contains: c => window.ad && c === 'ad-showing' }, getVideoData: () => ({ video_id: window.loaded }) }
        """)
        context.evaluateScript("window.loaded = 'abc'; __orcaPlayback.setSponsorSegments('abc', [[60, 90]])")
        #expect(lastReport(context)?.sponsorSecondsLeft == 26)
        context.evaluateScript("window.ad = true; __orcaPlayback.setSponsorSegments('abc', [[60, 90]])")
        #expect(lastReport(context)?.sponsorSecondsLeft == nil)
        // The address moved on to "abc", but the player still plays the last video.
        context.evaluateScript("window.ad = false; window.loaded = 'old'; __orcaPlayback.setSponsorSegments('abc', [[60, 90]])")
        #expect(lastReport(context)?.sponsorSecondsLeft == nil)
        context.evaluateScript("__orcaPlayback.skipSponsor()")
        #expect(context.evaluateScript("video.currentTime")?.toDouble() == 64)
    }

    @Test func ignoresImpossibleCountdowns() {
        let state = PlaybackControl.State(message: ["available": true, "sponsorSecondsLeft": 1e300])
        #expect(state?.sponsorSecondsLeft == nil)
    }

    @Test func noButtonOutsideSegmentsOrForAnotherVideo() {
        let context = page(time: 30)
        context.evaluateScript("__orcaPlayback.setSponsorSegments('abc', [[60, 90]])")
        #expect(lastReport(context)?.sponsorSecondsLeft == nil)
        context.evaluateScript("__orcaPlayback.setSponsorSegments('other', [[0, 90]])")
        #expect(lastReport(context)?.sponsorSecondsLeft == nil)
        context.evaluateScript("__orcaPlayback.skipSponsor()")
        #expect(context.evaluateScript("video.currentTime")?.toDouble() == 30)
    }
}
