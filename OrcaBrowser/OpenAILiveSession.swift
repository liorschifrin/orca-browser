import AVFoundation
import Foundation

/// What `VoiceSearch` needs from a session that listens while you hold.
@MainActor
protocol LiveTranscribing: AnyObject {
    /// Seconds of audio captured so far.
    var duration: TimeInterval { get }
    func start(onPreview: @escaping (String) -> Void, onError: @escaping (Error) -> Void) async throws
    func stopInput()
    func finish() async throws -> String
    func cancel()
    /// A copy of the audio kept on the device, when the session makes one.
    var recordedAudioURL: URL? { get }
    func discardRecording()
}

extension LiveTranscribing {
    var recordedAudioURL: URL? { nil }
    func discardRecording() {}
}

extension LiveSpeechSession: LiveTranscribing {}

/// Streams the microphone to OpenAI's Realtime transcription endpoint.
///
/// The session has no server-side voice detection, so the whole hold is one
/// turn: audio is appended as it's captured and committed when you let go.
///
/// With the on-device fallback on, a copy of the audio is also written to a
/// temporary file as it streams, so if the connection fails or OpenAI is too
/// slow the same words can be transcribed on the phone. It's deleted afterward.
@MainActor
final class OpenAILiveSession: LiveTranscribing {
    private static let url = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    private static let patientTimeout = Duration.seconds(15)

    private let apiKey: String
    private let options: OpenAIDictationOptions
    private let engine = AVAudioEngine()
    private var socket: URLSessionWebSocketTask?
    private var results: Task<String, Error>?
    private var bridge: OpenAIAudioBridge?
    private var hasTap = false
    private var isCommitted = false
    private var timedOut = false

    var duration: TimeInterval { bridge?.seconds ?? 0 }
    var recordedAudioURL: URL? { bridge?.recordingURL }

    /// With a fallback ready, OpenAI doesn't get long to answer.
    private var finishTimeout: Duration {
        options.fallsBackToOnDevice ? OpenAIDictationOptions.liveFinishTimeout : Self.patientTimeout
    }

    init(apiKey: String, options: OpenAIDictationOptions) {
        self.apiKey = apiKey
        self.options = options
    }

    /// Opens the connection and sets the session up, without waiting for it.
    /// Call it as early as possible: connecting takes a moment, and audio
    /// captured meanwhile is held until the socket is open.
    func connect(onPreview: @escaping (String) -> Void, onError: @escaping (Error) -> Void) {
        guard socket == nil else { return }
        var request = URLRequest(url: Self.url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        // Messages sent before the socket opens are queued, in order, so the
        // session setup always reaches OpenAI ahead of the first audio.
        if let update = try? Self.sessionUpdate(for: options) {
            socket.send(.string(update)) { _ in }
        }
        results = Task {
            do {
                return try await Self.transcript(from: socket, onPreview: onPreview)
            } catch {
                let failure = Self.connectionError(error)
                // Nothing more will be read, so stop sending audio to it. A
                // fallback copy keeps being written on the device.
                socket.cancel(with: .goingAway, reason: nil)
                // After the commit, `finish` reports the error instead, and
                // with a fallback it keeps recording rather than giving up.
                if !Task.isCancelled, !isCommitted, !options.fallsBackToOnDevice { onError(failure) }
                throw failure
            }
        }
    }

    /// Starts the microphone. Connects first if `connect` wasn't called.
    func start(onPreview: @escaping (String) -> Void, onError: @escaping (Error) -> Void) async throws {
        connect(onPreview: onPreview, onError: onError)
        guard let socket else { return }
        let naturalFormat = engine.inputNode.outputFormat(forBus: 0)
        guard naturalFormat.sampleRate > 0, naturalFormat.channelCount > 0 else {
            throw VoiceSearchError.message("The microphone's audio format isn't supported.")
        }
        let copy = options.fallsBackToOnDevice
            ? FileManager.default.temporaryDirectory.appendingPathComponent("voice-live-\(UUID().uuidString).caf")
            : nil
        let bridge = try OpenAIAudioBridge(from: naturalFormat, socket: socket, recordingTo: copy)
        self.bridge = bridge
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: naturalFormat) { buffer, _ in
            bridge.append(buffer)
        }
        hasTap = true
        engine.prepare()
        try engine.start()
    }

    func stopInput() {
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        bridge?.closeRecording()
    }

    func discardRecording() {
        bridge?.deleteRecording()
    }

    func finish() async throws -> String {
        guard let socket, let results else {
            throw VoiceSearchError.message("The OpenAI connection wasn't ready.")
        }
        isCommitted = true
        let limit = Task {
            try await Task.sleep(for: finishTimeout)
            timedOut = true
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer {
            limit.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            self.socket = nil
        }
        do {
            try await socket.send(.string(#"{"type":"input_audio_buffer.commit"}"#))
            return try await results.value
        } catch {
            // The connection had already failed: that, not the commit that
            // couldn't be sent on it, is what went wrong.
            if !timedOut, case .failure(let failure) = await results.result, !(failure is CancellationError) {
                throw Self.connectionError(failure)
            }
            if timedOut { throw VoiceSearchError.timedOut("OpenAI didn't send the text back in time. It may still charge for the request.") }
            throw Self.connectionError(error)
        }
    }

    func cancel() {
        stopInput()
        discardRecording()
        results?.cancel()
        results = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    /// OpenAI's own errors already read well; anything else is the network.
    private static func connectionError(_ error: Error) -> Error {
        if (error as? URLError)?.code == .timedOut {
            return VoiceSearchError.timedOut("OpenAI didn't answer in time. It may still charge for the request.")
        }
        return error is VoiceSearchError || error is CancellationError
            ? error
            : VoiceSearchError.message("The connection to OpenAI failed. Check your API key and internet connection.")
    }

    /// Reads events until the turn's final text arrives.
    private static func transcript(
        from socket: URLSessionWebSocketTask, onPreview: (String) -> Void
    ) async throws -> String {
        var preview = ""
        while true {
            let message = try await socket.receive()
            let data: Data
            switch message {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "conversation.item.input_audio_transcription.delta":
                preview += event["delta"] as? String ?? ""
                onPreview(preview)
            case "conversation.item.input_audio_transcription.completed":
                return event["transcript"] as? String ?? preview
            case "conversation.item.input_audio_transcription.failed", "error":
                let detail = (event["error"] as? [String: Any])?["message"] as? String
                throw VoiceSearchError.message(
                    detail.map { "OpenAI said: \($0)" } ?? "OpenAI couldn't transcribe the recording."
                )
            default:
                continue
            }
        }
    }

    /// The `session.update` that turns the socket into a transcription session.
    static func sessionUpdate(for options: OpenAIDictationOptions) throws -> String {
        var transcription: [String: Any] = ["model": OpenAIDictationMode.live.model]
        // `languages`, never the singular `language`: OpenAI rejects both together.
        if !options.languages.isEmpty { transcription["languages"] = options.languages.map(\.rawValue) }
        if let prompt = options.promptText { transcription["prompt"] = prompt }
        if !options.keywords.isEmpty { transcription["keywords"] = options.keywords }
        if let delay = options.delay { transcription["delay"] = delay.rawValue }
        let event: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": 24_000],
                        "transcription": transcription,
                        // The model has no server-side voice detection; the
                        // commit on release ends the turn.
                        "turn_detection": NSNull()
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: event)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The audio tap owns the converter exclusively. It turns microphone buffers
/// into the 24 kHz mono 16-bit audio Realtime expects and sends them on.
nonisolated private final class OpenAIAudioBridge: @unchecked Sendable {
    private static let sampleRate = 24_000.0

    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let socket: URLSessionWebSocketTask
    private let lock = NSLock()
    private var bytes = 0
    private var file: AVAudioFile?
    /// Where the copy of the audio is being written, if one could be made.
    private(set) var recordingURL: URL?

    /// Seconds of audio sent, which is what OpenAI bills.
    var seconds: Double { lock.withLock { Double(bytes) / (Self.sampleRate * 2) } }

    init(from source: AVAudioFormat, socket: URLSessionWebSocketTask, recordingTo url: URL?) throws {
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate, channels: 1, interleaved: true
        ), let converter = AVAudioConverter(from: source, to: target) else {
            throw VoiceSearchError.message("Couldn't prepare microphone audio for OpenAI.")
        }
        self.converter = converter
        format = target
        self.socket = socket
        if let url {
            file = try? AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ], commonFormat: .pcmFormatInt16, interleaved: true)
            recordingURL = file == nil ? nil : url
        }
    }

    /// Finishes the file so it can be read.
    func closeRecording() {
        lock.withLock { file = nil }
    }

    func deleteRecording() {
        closeRecording()
        if let recordingURL { try? FileManager.default.removeItem(at: recordingURL) }
        recordingURL = nil
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if consumed {
                state.pointee = .noDataNow
                return nil
            }
            consumed = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, output.frameLength > 0,
              let samples = output.int16ChannelData?[0] else { return }
        let data = Data(bytes: samples, count: Int(output.frameLength) * 2)
        lock.withLock {
            bytes += data.count
            try? file?.write(from: output)
        }
        socket.send(.string(#"{"type":"input_audio_buffer.append","audio":"\#(data.base64EncodedString())"}"#)) { _ in }
    }
}
