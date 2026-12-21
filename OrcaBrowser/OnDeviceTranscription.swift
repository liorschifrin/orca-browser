import AVFoundation
import Speech

/// Transcribes a finished recording with Apple's on-device model. It's what
/// takes over when OpenAI fails or is too slow, so it must not need the network
/// (beyond a one-time model download).
enum OnDeviceTranscription {
    /// The model's version of the iPhone's language; nil where this device or
    /// language has none.
    static func locale() async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(
            equivalentTo: Locale(identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
        )
    }

    /// Gets the model ahead of time, if it isn't here yet.
    static func downloadModel() async throws {
        guard let locale = await locale() else { return }
        try await LiveSpeechSession(locale: locale).prepare {}
    }

    static func transcribe(_ url: URL) async throws -> String {
        guard let locale = await locale() else {
            throw VoiceSearchError.message("Apple's on-device speech model isn't available for this device or language.")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: url)
        // Same rule as live recognition: a later result for a stretch of audio
        // replaces an earlier one.
        let results = Task {
            var transcript = SpeechTranscript()
            for try await result in transcriber.results {
                transcript.replace(range: result.range, text: String(result.text.characters))
            }
            return transcript.text
        }
        return try await withTaskCancellationHandler {
            do {
                if let lastSample = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: lastSample)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await results.value
            } catch {
                results.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            results.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
