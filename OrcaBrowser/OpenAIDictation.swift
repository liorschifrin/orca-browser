import Foundation

/// How OpenAI dictation sends audio.
///
/// Standard records first, then uploads the file to `/v1/audio/transcriptions`.
/// Live streams the microphone over a Realtime transcription WebSocket while
/// you hold, so text appears as you speak.
enum OpenAIDictationMode: String, Codable, CaseIterable, Identifiable {
    case standard
    case live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .live: "Live"
        }
    }

    /// The model OpenAI is asked for. Both are billed by audio duration.
    var model: String {
        switch self {
        case .standard: "gpt-transcribe"
        case .live: "gpt-live-transcribe"
        }
    }

    /// US dollars per minute of audio, from OpenAI's pricing page.
    var pricePerMinute: Double {
        switch self {
        case .standard: 0.0045
        case .live: 0.017
        }
    }

    func cost(seconds: TimeInterval) -> Double {
        max(0, seconds) / 60 * pricePerMinute
    }
}

/// How long live transcription waits before it shows text. Longer waits give
/// the model more context, which can make the text more accurate.
enum OpenAIDictationDelay: String, Codable, CaseIterable, Identifiable {
    case minimal, low, medium, high, xhigh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .minimal: "Minimal"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .xhigh: "Maximum"
        }
    }
}

/// A language OpenAI can be told to expect. Both models take a list of them as
/// a hint, named by their ISO 639-1 codes.
enum OpenAIDictationLanguage: String, Codable, CaseIterable, Identifiable {
    case en, es, fr, de, it, pt, nl, ru, uk, pl, tr, ar, he, hi, ja, ko, zh

    var id: String { rawValue }

    var title: String {
        Locale(identifier: "en").localizedString(forLanguageCode: rawValue) ?? rawValue
    }

    /// "English, Spanish", or "Auto-detect" when none are chosen.
    static func summary(of languages: [OpenAIDictationLanguage]) -> String {
        languages.isEmpty ? "Auto-detect" : languages.map(\.title).joined(separator: ", ")
    }
}

/// What the user chose to test with OpenAI dictation.
struct OpenAIDictationOptions: Codable, Equatable {
    var mode = OpenAIDictationMode.standard
    /// The languages to expect, in `allCases` order. English unless changed, so a
    /// short search isn't guessed to be another language. Empty lets the model
    /// detect it.
    var languages = [OpenAIDictationLanguage.en]
    /// Free text about what's being said, to help the model.
    var prompt = ""
    /// Literal terms to listen for, separated by commas or new lines.
    var keywordsText = ""
    /// Live only. `nil` leaves the model's own default.
    var delay: OpenAIDictationDelay?
    /// Hand the recording to the on-device model when OpenAI fails or is too slow.
    var fallsBackToOnDevice = true

    private enum CodingKeys: String, CodingKey {
        case mode, languages, prompt, keywordsText, delay, fallsBackToOnDevice
    }

    /// Before several languages could be chosen, one was saved as `language`.
    private enum LegacyCodingKeys: String, CodingKey {
        case language
    }

    var promptText: String? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// OpenAI rejects a keyword with `<`, `>` or a line break in it, so those
    /// are removed rather than sent.
    var keywords: [String] {
        keywordsText
            .components(separatedBy: CharacterSet(charactersIn: ",\n\r"))
            .map { $0.filter { !"<>".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

extension OpenAIDictationOptions {
    /// Saved options from before a setting existed keep working: anything
    /// missing (or no longer understood) takes its default.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? container.decodeIfPresent(OpenAIDictationMode.self, forKey: .mode)) ?? .standard
        if let saved = try? container.decodeIfPresent([String].self, forKey: .languages) {
            languages = OpenAIDictationLanguage.allCases.filter { saved.contains($0.rawValue) }
        } else if let legacy = try? decoder.container(keyedBy: LegacyCodingKeys.self),
                  let saved = try? legacy.decodeIfPresent(String.self, forKey: .language) {
            // "auto" was a choice then; it is no languages now.
            languages = OpenAIDictationLanguage(rawValue: saved).map { [$0] } ?? []
        }
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        keywordsText = try container.decodeIfPresent(String.self, forKey: .keywordsText) ?? ""
        delay = try? container.decodeIfPresent(OpenAIDictationDelay.self, forKey: .delay)
        fallsBackToOnDevice = (try? container.decodeIfPresent(Bool.self, forKey: .fallsBackToOnDevice)) ?? true
    }

    /// How long OpenAI gets to answer a recording of this length before the
    /// on-device model takes over: quick for a short search, more room for a
    /// long upload.
    static func fallbackTimeout(forAudio seconds: TimeInterval) -> Duration {
        .seconds(min(45, 5 + max(0, seconds) * 0.4))
    }

    /// How long live dictation waits for the final text once you let go.
    static let liveFinishTimeout = Duration.seconds(6)
}

extension Double {
    /// A price like "$0.0045". Single requests cost fractions of a cent.
    var formattedAsDictationCost: String {
        formatted(.currency(code: "USD").precision(.fractionLength(4)))
    }
}
