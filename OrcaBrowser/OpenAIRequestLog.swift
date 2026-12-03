import Foundation

/// One call to OpenAI for dictation, with the settings it used so options can
/// be compared.
struct OpenAIRequest: Codable, Identifiable, Equatable {
    var id = UUID()
    var date: Date
    var mode: OpenAIDictationMode
    var model: String
    /// Seconds of audio that were billed or sent.
    var audioSeconds: Double
    /// Estimated, in US dollars. Zero when OpenAI refused the request.
    var cost: Double
    /// Seconds from letting go until the text (or the error) came back.
    var latency: Double
    var prompt: String
    var keywords: [String]
    var delay: OpenAIDictationDelay?
    /// `nil` for requests logged before the languages were recorded.
    var languages: [OpenAIDictationLanguage]?
    var transcript: String?
    var error: String?
    /// OpenAI failed or was too slow and the on-device model produced the text.
    /// `error` says what went wrong. `nil` for requests that never fell back.
    var fellBack: Bool?
}

extension OpenAIRequest {
    /// What is saved about a request.
    init(
        options: OpenAIDictationOptions, seconds: TimeInterval, latency: TimeInterval,
        transcript: String?, error: Error?, fellBack: Bool = false, date: Date = .now
    ) {
        let mode = options.mode
        self.init(
            date: date,
            mode: mode,
            model: mode.model,
            audioSeconds: seconds,
            // OpenAI doesn't charge for a request it refuses, but one it was
            // too slow to answer may still be billed, so it's counted.
            cost: error == nil || error.map(VoiceSearchError.mayHaveBeenBilled) == true ? mode.cost(seconds: seconds) : 0,
            latency: latency,
            prompt: options.promptText ?? "",
            keywords: options.keywords,
            delay: mode == .live ? options.delay : nil,
            languages: options.languages,
            transcript: transcript?.trimmingCharacters(in: .whitespacesAndNewlines),
            error: error?.localizedDescription,
            fellBack: fellBack ? true : nil
        )
    }
}

/// The dictation requests this device made, newest first, kept between launches.
@MainActor @Observable
final class OpenAIRequestLog {
    static let shared = OpenAIRequestLog()
    static let limit = 500

    private(set) var requests: [OpenAIRequest]
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = OpenAIRequestLog.defaultFileURL) {
        self.fileURL = fileURL
        requests = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode([OpenAIRequest].self, from: $0) } ?? []
    }

    var totalCost: Double { requests.reduce(0) { $0 + $1.cost } }

    func add(_ request: OpenAIRequest) {
        requests.insert(request, at: 0)
        if requests.count > Self.limit { requests.removeLast(requests.count - Self.limit) }
        save()
    }

    func remove(at offsets: IndexSet) {
        requests = requests.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        save()
    }

    func clear() {
        requests = []
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(requests) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    nonisolated static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "OpenAIRequests.json")
    }
}
