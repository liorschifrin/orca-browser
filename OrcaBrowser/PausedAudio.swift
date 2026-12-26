import AVFoundation
import MediaPlayer
import UIKit

/// Keeps the lock screen, Control Center and Dynamic Island controls around
/// for page audio you've paused with the app in the background.
///
/// While a page plays, WebKit puts up those controls itself. Once it's paused,
/// iOS suspends the app about half a minute later, and WebKit's controls go
/// with the page's process. An app that played the sound itself keeps its
/// controls while suspended, and is woken when you press play. So on a pause
/// the app takes them over: it plays a moment of silence, which makes them its
/// own, and shows the track as paused. Once the page plays again they're
/// WebKit's again. Nothing keeps running meanwhile.
///
/// If iOS has thrown the page away to free memory, play does nothing; opening
/// the app reloads the page, at the same place (`AudioMemory`).
final class PausedAudio {
    static let shared = PausedAudio()

    /// The tab whose track the controls are for.
    private weak var tab: Tab?
    private weak var lastPausedTab: Tab?
    private var lastPausedAt = Date.distantPast
    private var takeover: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var hasCommands = false

    // MARK: - What the app tells it

    /// A tab's audio was playing and now it's paused.
    func paused(_ tab: Tab) {
        lastPausedTab = tab
        lastPausedAt = .now
        if UIApplication.shared.applicationState == .background { hold(tab) }
    }

    /// A tab's audio plays again, or it's gone.
    func ended(_ tab: Tab) {
        if lastPausedTab === tab { lastPausedTab = nil }
        if self.tab === tab { release() }
    }

    /// The track moved while paused.
    func moved(_ tab: Tab) {
        if self.tab === tab, player != nil { showTrack() }
    }

    /// Pausing in Control Center over the app, then leaving, counts as well.
    func appLeft() {
        if let lastPausedTab, Date.now.timeIntervalSince(lastPausedAt) < 60 { hold(lastPausedTab) }
    }

    func appReturned() { release() }

    // MARK: - Taking over

    private func hold(_ tab: Tab) {
        guard self.tab !== tab else { return }
        release()
        self.tab = tab
        stayAwake()
        takeover = Task { [weak self] in
            // Another app starting to play pauses the page too, and mustn't be
            // interrupted. Give it time to be heard.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            let isActive = await Self.activateSession()
            guard !Task.isCancelled, let self else {
                if isActive { Self.deactivateSession() }
                return
            }
            guard isActive, let player = try? AVAudioPlayer(data: Self.silence) else { return release() }
            self.player = player
            addCommands()
            player.play()
            showTrack()
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            player.pause()
            showTrack()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            allowSleep()
        }
    }

    private func release() {
        takeover?.cancel()
        takeover = nil
        tab = nil
        if player != nil {
            player?.stop()
            player = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            removeCommands()
            Self.deactivateSession()
        }
        allowSleep()
    }

    private func showTrack() {
        guard let tab else { return }
        let clock = tab.clock.reading
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: tab.title ?? tab.url?.host() ?? "",
            MPMediaItemPropertyArtist: tab.url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: tab.playback.rate,
        ]
        if let duration = clock.duration { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let image = tab.favicon {
            // Called on a thread of the system's choosing.
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .paused
    }

    // MARK: - The buttons

    private func addCommands() {
        guard !hasCommands else { return }
        hasCommands = true
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.togglePlayPauseCommand] {
            command.addTarget { @Sendable _ in
                Task { @MainActor in PausedAudio.shared.send(.play) }
                return .success
            }
        }
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { @Sendable _ in
            Task { @MainActor in PausedAudio.shared.send(.seek(seconds: -10)) }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.addTarget { @Sendable _ in
            Task { @MainActor in PausedAudio.shared.send(.seek(seconds: 10)) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in PausedAudio.shared.send(.seekTo(time)) }
            return .success
        }
    }

    private func removeCommands() {
        guard hasCommands else { return }
        hasCommands = false
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.togglePlayPauseCommand, center.skipBackwardCommand,
                        center.skipForwardCommand, center.changePlaybackPositionCommand] {
            command.removeTarget(nil)
        }
    }

    private func send(_ command: PlaybackControl.Command) {
        guard let tab else { return }
        // iOS may have just woken the app; the page needs a moment to wake too.
        stayAwake()
        tab.send(command)
        takeover = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.allowSleep() }
        }
    }

    // MARK: - Staying awake

    private func stayAwake() {
        takeover?.cancel()
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Paused audio") { [weak self] in
            self?.allowSleep()
        }
    }

    private func allowSleep() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Sound

    /// False if another app is playing, or a recording has the audio.
    nonisolated private static func activateSession() async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            BackgroundPlayback.audioQueue.async {
                let session = AVAudioSession.sharedInstance()
                guard session.category == .playback, !session.isOtherAudioPlaying else {
                    return continuation.resume(returning: false)
                }
                continuation.resume(returning: (try? session.setActive(true)) != nil)
            }
        }
    }

    nonisolated private static func deactivateSession() {
        BackgroundPlayback.audioQueue.async {
            let session = AVAudioSession.sharedInstance()
            // A recording may have taken it since.
            if session.category == .playback { try? session.setActive(false) }
        }
    }

    /// A second of it, as a WAV file.
    private static let silence: Data = {
        let rate: UInt32 = 8000
        var data = Data()
        func add(_ text: String) { data.append(contentsOf: text.utf8) }
        func add32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func add16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add("RIFF"); add32(36 + rate * 2); add("WAVE")
        // Uncompressed, one channel, 16 bits a sample.
        add("fmt "); add32(16); add16(1); add16(1); add32(rate); add32(rate * 2); add16(2); add16(16)
        add("data"); add32(rate * 2)
        data.append(Data(count: Int(rate) * 2))
        return data
    }()
}
