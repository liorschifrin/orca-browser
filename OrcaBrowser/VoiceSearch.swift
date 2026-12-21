import AVFoundation
import Combine
import Foundation
import Speech
import SwiftUI

enum VoiceSearchProvider: String, CaseIterable, Identifiable {
    case apple
    case openAI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: "Apple (on device)"
        case .openAI: "OpenAI"
        }
    }

    /// Incognito never sends audio anywhere: it always uses the on-device model.
    func used(inIncognito isPrivate: Bool) -> VoiceSearchProvider {
        isPrivate ? .apple : self
    }
}

/// What the words will be used for.
enum VoiceSearchPurpose {
    /// A web search: sentence periods are dropped and it stops after 2 minutes.
    case search
    /// Text typed into a field: punctuation stays and it can run for 10 minutes.
    case dictation

    /// A safety net for a recording that was started and forgotten (it keeps
    /// the microphone on, and live OpenAI dictation bills by the minute).
    var limit: Duration {
        switch self {
        case .search: .seconds(120)
        case .dictation: .seconds(600)
        }
    }

    var limitMessage: String {
        switch self {
        case .search: "Voice searches are limited to 2 minutes. Start voice search again to try again."
        case .dictation: "Dictation is limited to 10 minutes. Start it again to carry on."
        }
    }

    func clean(_ text: String) -> String {
        self == .search ? SpeechTranscript.searchQuery(text) : text
    }
}

@MainActor
@Observable
final class VoiceSearch {
    enum State {
        case idle, preparing, recording, transcribing, downloading
    }

    private(set) var state = State.idle
    var errorMessage: String?
    /// Something worth saying that isn't an error, such as "used on-device".
    var notice: String?
    /// OpenAI failed or was too slow and the recording is being transcribed
    /// on this device instead.
    private(set) var isFallingBack = false
    private var recorder: AVAudioRecorder?
    private var liveSession: (any LiveTranscribing)?
    private(set) var transcript = ""
    private var recordingURL: URL?
    private var operation: Task<Void, Never>?
    private var recordingLimit: Task<Void, Never>?
    private var sessionID: UUID?
    private var isHolding = false
    private var provider = VoiceSearchProvider.apple
    private var dictation = OpenAIDictationOptions()
    private var isPrivate = false
    private var purpose = VoiceSearchPurpose.search
    /// The recording that holds the audio session, if this one does.
    private var audioHolder: UUID?
    /// Which recording last took the audio session. Voice search and field
    /// dictation share it: only the latest taker puts it back, so a recording
    /// that was cancelled while starting can't switch off the one after it.
    private static var audioOwner: UUID?
    /// How the audio session was before any recording took it. Only touched
    /// on `audioQueue`, where the session itself is changed, so it's always
    /// read in the order the changes happen.
    nonisolated(unsafe) private static var audioBeforeRecording: AudioConfiguration?

    nonisolated private struct AudioConfiguration: Sendable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    /// Switching the audio session on or off can take a noticeable moment, so
    /// it happens here rather than on the main thread, in order.
    nonisolated private static let audioQueue = BackgroundPlayback.audioQueue

    var isBusy: Bool { state != .idle }

    /// The words so far are in `transcript` while it listens (Apple's and live
    /// OpenAI), as opposed to a recording that is only transcribed afterwards.
    var hasLivePreview: Bool { liveSession != nil }
    /// The live session is also keeping the audio on the device, so the whole
    /// recording can still be transcribed if OpenAI stops answering.
    var hasFallbackRecording: Bool { liveSession?.recordedAudioURL != nil }

    var status: String? {
        switch state {
        case .idle: nil
        case .preparing: "Allow microphone access, then hold to talk."
        case .recording: purpose == .search ? "Listening… Release to search." : "Listening…"
        case .transcribing: isFallingBack ? "OpenAI didn't answer. Using on-device speech…" : "Transcribing…"
        case .downloading: "Downloading Apple's speech model…"
        }
    }

    /// Whether voice search can work here as it is set up now.
    static func isSupported() async -> Bool {
        if AppSettings.shared.voiceSearchProvider == .openAI, VoiceSearchCredentials.apiKey != nil { return true }
        return await OnDeviceTranscription.locale() != nil
    }

    func begin(
        provider chosen: VoiceSearchProvider, dictation: OpenAIDictationOptions, isPrivate: Bool,
        purpose: VoiceSearchPurpose = .search
    ) {
        guard !isBusy else { return }
        errorMessage = nil
        notice = nil
        transcript = ""
        let provider = chosen.used(inIncognito: isPrivate)
        if provider == .openAI, VoiceSearchCredentials.apiKey == nil {
            errorMessage = "Add your OpenAI API key in Settings, or choose Apple on-device dictation."
            return
        }
        self.provider = provider
        self.dictation = dictation
        self.isPrivate = isPrivate
        self.purpose = purpose
        isHolding = true
        state = .preparing
        let identifier = UUID()
        sessionID = identifier
        if AVAudioApplication.shared.recordPermission == .granted {
            startRecording(identifier)
            return
        }
        operation = Task {
            let granted = await AVAudioApplication.requestRecordPermission()
            guard !Task.isCancelled, sessionID == identifier, isHolding else { return }
            guard granted else {
                fail("Microphone access is off. Enable it for Browser in iPhone Settings.")
                return
            }
            startRecording(identifier)
        }
    }

    private func startRecording(_ identifier: UUID) {
        operation = Task {
            // Cancelled before the task even ran: open nothing.
            guard !Task.isCancelled, sessionID == identifier, isHolding else { return }
            let onPreview: (String) -> Void = { [weak owner = self] text in
                guard owner?.sessionID == identifier else { return }
                guard let owner else { return }
                owner.transcript = owner.purpose.clean(text)
            }
            let onError: (Error) -> Void = { [weak owner = self] error in
                guard owner?.sessionID == identifier else { return }
                owner?.fail(error.localizedDescription)
            }
            if provider == .openAI, dictation.mode == .live {
                guard let apiKey = VoiceSearchCredentials.apiKey else {
                    fail("Add your OpenAI API key in Settings first.")
                    return
                }
                // Connecting and starting the audio session each take a
                // moment, so they run side by side.
                let live = OpenAILiveSession(apiKey: apiKey, options: dictation)
                liveSession = live
                live.connect(onPreview: onPreview, onError: onError)
            }
            if provider == .apple {
                do {
                    guard SpeechTranscriber.isAvailable,
                          let locale = await SpeechTranscriber.supportedLocale(
                            equivalentTo: Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
                          ) else {
                        throw VoiceSearchError.message("Apple's on-device speech model isn't available for this device or language.\(isPrivate ? "" : " Try OpenAI in Settings.")")
                    }
                    try Task.checkCancellation()
                    guard sessionID == identifier, isHolding else { return }
                    let live = LiveSpeechSession(locale: locale, stripsSentencePeriods: purpose == .search)
                    liveSession = live
                    try await live.prepare {
                        if sessionID == identifier { state = .downloading }
                    }
                    guard !Task.isCancelled, sessionID == identifier, isHolding else { return }
                    state = .preparing
                } catch {
                    guard !Task.isCancelled, sessionID == identifier else { return }
                    fail(error.localizedDescription)
                    return
                }
            }
            Self.audioOwner = identifier
            do {
                try await Self.activateAudioSession()
            } catch {
                Self.releaseAudio(identifier)
                guard sessionID == identifier else { return }
                fail("Couldn't start recording. Check your microphone and try again.")
                return
            }
            // Let go (or cancelled) while the session was starting.
            guard !Task.isCancelled, sessionID == identifier, isHolding else {
                Self.releaseAudio(identifier)
                return
            }
            audioHolder = identifier
            do {
                if let liveSession {
                    try await liveSession.start(onPreview: onPreview, onError: onError)
                    guard !Task.isCancelled, sessionID == identifier, isHolding else {
                        liveSession.cancel()
                        return
                    }
                } else {
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent("voice-search-\(identifier).m4a")
                    recordingURL = url
                    let capture = try AVAudioRecorder(url: url, settings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
                    ])
                    recorder = capture
                    guard capture.record() else {
                        fail("The microphone couldn't start. Please try again.")
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled, sessionID == identifier else { return }
                if error is VoiceSearchError {
                    fail(error.localizedDescription)
                } else {
                    fail("Couldn't start recording. Check your microphone and try again.")
                }
                return
            }
            state = .recording
            // Recording really has started: say so.
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            operation = nil
            recordingLimit = Task {
                do {
                    try await Task.sleep(for: purpose.limit)
                    guard sessionID == identifier else { return }
                    fail(purpose.limitMessage)
                } catch {}
            }
        }
    }

    /// Sets the session up for recording, remembering how it was unless an
    /// earlier recording that hasn't put it back already did.
    nonisolated private static func activateAudioSession() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            audioQueue.async {
                let audioSession = AVAudioSession.sharedInstance()
                if audioBeforeRecording == nil {
                    audioBeforeRecording = AudioConfiguration(
                        category: audioSession.category,
                        mode: audioSession.mode,
                        options: audioSession.categoryOptions
                    )
                }
                do {
                    try audioSession.setCategory(.record, mode: .measurement)
                    // iOS mutes haptics while recording unless this is on.
                    try audioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)
                    try audioSession.setActive(true)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Puts the audio session back, unless a later recording has taken it.
    private static func releaseAudio(_ identifier: UUID) {
        guard audioOwner == identifier else { return }
        audioOwner = nil
        restoreAudioSession()
    }

    /// Hands the audio back (other apps' sound resumes) and puts the session
    /// back how it was.
    nonisolated private static func restoreAudioSession() {
        audioQueue.async {
            guard let previous = audioBeforeRecording else { return }
            audioBeforeRecording = nil
            let audioSession = AVAudioSession.sharedInstance()
            try? audioSession.setAllowHapticsAndSystemSoundsDuringRecording(false)
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            try? audioSession.setCategory(previous.category, mode: previous.mode, options: previous.options)
        }
    }

    func finish(onTranscript: @escaping (String) -> Void) {
        guard isHolding else { return }
        isHolding = false
        guard state == .recording, let identifier = sessionID else {
            cancel()
            return
        }
        let duration = liveSession?.duration ?? recorder?.currentTime ?? 0
        let live = liveSession
        let url = recordingURL
        stopRecording()
        guard duration >= 0.3 else {
            cancel()
            return
        }
        state = .transcribing
        let selectedProvider = provider
        let options = dictation
        let purpose = purpose
        operation = Task {
            defer {
                if let url { try? FileManager.default.removeItem(at: url) }
                live?.discardRecording()
                isFallingBack = false
                if sessionID == identifier {
                    // The words have been handed on (or failed): keep no copy.
                    transcript = ""
                    recordingURL = nil
                    liveSession = nil
                    operation = nil
                    sessionID = nil
                    state = .idle
                }
            }
            do {
                let transcript: String
                switch selectedProvider {
                case .apple:
                    guard let live else { throw VoiceSearchError.message("Speech recognition didn't start.") }
                    transcript = try await live.finish()
                case .openAI:
                    transcript = try await transcribeWithOpenAI(live: live, url: url, options: options, duration: duration)
                }
                try Task.checkCancellation()
                guard sessionID == identifier else { return }
                let query = purpose.clean(transcript.trimmingCharacters(in: .whitespacesAndNewlines))
                guard !query.isEmpty else { return }
                state = .idle
                onTranscript(query)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, sessionID == identifier else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Sends the recording to OpenAI (or commits the live stream) and writes
    /// the request, with what it cost, to the log. If OpenAI fails or is too
    /// slow, the same audio is transcribed on this device instead.
    private func transcribeWithOpenAI(
        live: (any LiveTranscribing)?, url: URL?, options: OpenAIDictationOptions, duration: TimeInterval
    ) async throws -> String {
        let released = Date()
        var seconds = duration
        do {
            let transcript: String
            if let live {
                transcript = try await live.finish()
                seconds = live.duration
            } else {
                guard let url else { throw VoiceSearchError.message("The recording couldn't be found.") }
                let limit = options.fallsBackToOnDevice ? OpenAIDictationOptions.fallbackTimeout(forAudio: duration) : nil
                let result = try await withinTime(limit) {
                    try await OpenAITranscription.transcribe(url, options: options)
                }
                transcript = result.text
                seconds = result.seconds ?? duration
            }
            logOpenAIRequest(options, seconds: seconds, since: released, transcript: transcript, error: nil)
            return transcript
        } catch {
            // A cancelled request never finished, so it isn't logged.
            if error is CancellationError || Task.isCancelled { throw error }
            if options.fallsBackToOnDevice, let audio = live?.recordedAudioURL ?? url {
                isFallingBack = true
                let text = try? await OnDeviceTranscription.transcribe(audio)
                try Task.checkCancellation()
                if let text {
                    logOpenAIRequest(options, seconds: seconds, since: released, transcript: text, error: error, fellBack: true)
                    notice = "OpenAI didn't answer, so this was transcribed on your iPhone instead."
                    return text
                }
            }
            logOpenAIRequest(options, seconds: seconds, since: released, transcript: nil, error: error)
            throw error
        }
    }

    private var timedOut = false

    /// Runs `operation`, cancelling it and throwing once `limit` has passed.
    /// With no limit it simply runs.
    private func withinTime<T>(_ limit: Duration?, _ operation: @escaping () async throws -> T) async throws -> T {
        guard let limit else { return try await operation() }
        timedOut = false
        let work = Task { try await operation() }
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled {
                timedOut = true
                work.cancel()
            }
        }
        defer { timer.cancel() }
        do {
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch {
            if timedOut { throw VoiceSearchError.timedOut("OpenAI didn't answer in time. It may still charge for the request.") }
            throw error
        }
    }

    private func logOpenAIRequest(
        _ options: OpenAIDictationOptions, seconds: TimeInterval, since released: Date,
        transcript: String?, error: Error?, fellBack: Bool = false
    ) {
        OpenAIRequestLog.shared.add(OpenAIRequest(
            options: options, seconds: seconds, latency: Date().timeIntervalSince(released),
            transcript: transcript, error: error, fellBack: fellBack
        ))
    }

    /// Deletes recordings a quit or crash left behind, once per launch, so a
    /// recording in progress later is never touched.
    static func removeLeftoverRecordingsOnce() { _ = leftoverSweep }
    private static let leftoverSweep: Void = removeLeftoverRecordings()

    nonisolated static func removeLeftoverRecordings() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("voice-search-") || name.hasPrefix("voice-live-") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func cancel() {
        sessionID = nil
        isHolding = false
        operation?.cancel()
        operation = nil
        stopRecording()
        liveSession?.cancel()
        liveSession = nil
        transcript = ""
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
        }
        recordingURL = nil
        state = .idle
    }

    private func stopRecording() {
        recordingLimit?.cancel()
        recordingLimit = nil
        liveSession?.stopInput()
        recorder?.stop()
        recorder = nil
        if let audioHolder {
            self.audioHolder = nil
            Self.releaseAudio(audioHolder)
        }
    }

    private func fail(_ message: String) {
        cancel()
        errorMessage = message
    }

}

enum VoiceSearchError: LocalizedError {
    case message(String)
    /// OpenAI took too long. It may have done the work and charged for it anyway.
    case timedOut(String)

    static func mayHaveBeenBilled(_ error: Error) -> Bool {
        if case .timedOut = error as? VoiceSearchError { return true }
        return (error as? URLError)?.code == .timedOut
    }

    var errorDescription: String? {
        switch self {
        case .message(let message), .timedOut(let message): message
        }
    }
}

private enum OpenAITranscription {
    struct Result {
        let text: String
        /// The audio length OpenAI reports, when it reports one.
        let seconds: Double?
    }

    static func transcribe(_ url: URL, options: OpenAIDictationOptions) async throws -> Result {
        guard let apiKey = VoiceSearchCredentials.apiKey else {
            throw VoiceSearchError.message("Add your OpenAI API key in Settings first.")
        }
        let boundary = "VoiceSearch-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", options.mode.model)
        for language in options.languages { field("languages[]", language.rawValue) }
        if let prompt = options.promptText { field("prompt", prompt) }
        for keyword in options.keywords { field("keywords[]", keyword) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"search.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(try Data(contentsOf: url))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        // Long recordings take OpenAI a while to transcribe.
        request.timeoutInterval = 120
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        guard let response = response as? HTTPURLResponse else {
            throw VoiceSearchError.message("The transcription service returned an invalid response.")
        }
        guard (200..<300).contains(response.statusCode) else {
            let message: String
            switch response.statusCode {
            case 401: message = "OpenAI rejected the API key. Update it in Settings."
            case 429: message = "OpenAI's quota or rate limit was reached. Check your API billing or try again later."
            default: message = "OpenAI transcription failed (\(response.statusCode)). Please try again or choose Apple in Settings."
            }
            throw VoiceSearchError.message(message)
        }
        struct Transcript: Decodable {
            struct Usage: Decodable { let seconds: Double? }
            let text: String
            let usage: Usage?
        }
        let transcript = try JSONDecoder().decode(Transcript.self, from: data)
        return Result(text: transcript.text, seconds: transcript.usage?.seconds)
    }
}

/// Cancels a voice search when the app leaves the foreground, the system
/// takes the audio session, or the microphone is unplugged.
private struct VoiceSearchLifecycle: ViewModifier {
    let voiceSearch: VoiceSearch
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) {
                if scenePhase != .active { voiceSearch.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.didBecomeInactiveNotification).receive(on: DispatchQueue.main)) { notification in
                if let context = notification.userInfo?[AVAudioSession.deactivationContextKey]
                    as? AVAudioSession.DeactivationContext, context.source == .system {
                    voiceSearch.cancel()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { notification in
                if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    voiceSearch.cancel()
                }
            }
            .onDisappear { voiceSearch.cancel() }
    }
}

extension View {
    func cancelsVoiceSearchWhenInterrupted(_ voiceSearch: VoiceSearch) -> some View {
        modifier(VoiceSearchLifecycle(voiceSearch: voiceSearch))
    }
}
