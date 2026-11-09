import Foundation
import Testing
import UIKit
@testable import OrcaBrowser

@MainActor
struct OpenAIDictationTests {
    @Test func dictationTypesKeepIndependentSettingsAcrossLaunches() throws {
        let suite = "dictation-types-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        settings.openAIDictation.mode = .live
        settings.openAIDictation.delay = .minimal
        settings.textDictation.mode = .live
        settings.textDictation.delay = .high
        settings.textDictation.prompt = "Long-form writing"
        settings.textDictation.fallsBackToOnDevice = false
        let restored = AppSettings(defaults: defaults)
        #expect(restored.openAIDictation == settings.openAIDictation)
        #expect(restored.textDictation == settings.textDictation)
        #expect(restored.openAIDictation.delay == .minimal)
        #expect(restored.textDictation.delay == .high)
        restored.textDictation.mode = .standard
        #expect(restored.openAIDictation.mode == .live)
        #expect(restored.openAIDictation.prompt.isEmpty)
        #expect(restored.openAIDictation.fallsBackToOnDevice)
    }

    @Test func sharedSettingsMigrateOnceToBothDictationTypes() throws {
        let suite = "dictation-migration-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = OpenAIDictationOptions()
        legacy.mode = .live
        legacy.delay = .medium
        legacy.keywordsText = "Orca"
        defaults.set(try JSONEncoder().encode(legacy), forKey: "openAIDictation")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.openAIDictation == legacy)
        #expect(settings.textDictation == legacy)
        settings.openAIDictation.delay = .low
        let restored = AppSettings(defaults: defaults)
        #expect(restored.openAIDictation.delay == .low)
        #expect(restored.textDictation == legacy)
    }

    @Test func keywordsSplitOnCommasAndLinesAndDropForbiddenCharacters() {
        var options = OpenAIDictationOptions()
        options.keywordsText = " Orca, WebKit\nAC-42 \n\n<b>Ghostty</b>,,"
        #expect(options.keywords == ["Orca", "WebKit", "AC-42", "bGhostty/b"])
    }

    @Test func blankPromptIsNotSent() {
        var options = OpenAIDictationOptions()
        options.prompt = "  \n "
        #expect(options.promptText == nil)
        options.prompt = " A call about billing. "
        #expect(options.promptText == "A call about billing.")
    }

    @Test func costFollowsTheModelsPerMinutePrice() {
        #expect(abs(OpenAIDictationMode.standard.cost(seconds: 60) - 0.0045) < 1e-12)
        #expect(abs(OpenAIDictationMode.live.cost(seconds: 30) - 0.0085) < 1e-12)
        #expect(OpenAIDictationMode.live.cost(seconds: -3) == 0)
    }

    @Test func optionsSurviveARoundTrip() throws {
        var options = OpenAIDictationOptions()
        options.mode = .live
        options.delay = .high
        options.prompt = "Tech terms"
        options.keywordsText = "Orca"
        let decoded = try JSONDecoder().decode(OpenAIDictationOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded == options)
    }

    @Test func liveSessionUpdateMatchesOpenAIsTranscriptionShape() throws {
        var options = OpenAIDictationOptions()
        options.mode = .live
        options.prompt = "Support call"
        options.keywordsText = "premium plan, AC-42"
        options.delay = .low
        options.languages = [.en, .fr]
        let json = try JSONSerialization.jsonObject(
            with: Data(OpenAILiveSession.sessionUpdate(for: options).utf8)
        ) as? [String: Any]
        #expect(json?["type"] as? String == "session.update")
        let session = try #require(json?["session"] as? [String: Any])
        #expect(session["type"] as? String == "transcription")
        let input = try #require((session["audio"] as? [String: Any])?["input"] as? [String: Any])
        #expect((input["format"] as? [String: Any])?["rate"] as? Int == 24_000)
        #expect(input["turn_detection"] is NSNull)
        let transcription = try #require(input["transcription"] as? [String: Any])
        #expect(transcription["model"] as? String == "gpt-live-transcribe")
        #expect(transcription["prompt"] as? String == "Support call")
        #expect(transcription["keywords"] as? [String] == ["premium plan", "AC-42"])
        #expect(transcription["delay"] as? String == "low")
        #expect(transcription["languages"] as? [String] == ["en", "fr"])
        #expect(transcription["language"] == nil)
    }

    @Test func englishIsTheDefaultLanguage() throws {
        #expect(OpenAIDictationOptions().languages == [.en])
        #expect(OpenAIDictationLanguage.he.title == "Hebrew")
        #expect(OpenAIDictationLanguage.summary(of: []) == "Auto-detect")
        #expect(OpenAIDictationLanguage.summary(of: [.en, .es]) == "English, Spanish")
        let json = try JSONSerialization.jsonObject(
            with: Data(OpenAILiveSession.sessionUpdate(for: OpenAIDictationOptions()).utf8)
        ) as? [String: Any]
        let input = try #require(((json?["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any])
        #expect((input["transcription"] as? [String: Any])?["languages"] as? [String] == ["en"])
    }

    @Test func openAITextLosesSentencePeriodsLikeAppleText() {
        #expect(SpeechTranscript.searchQuery("Best pizza near me. Open apple.com in 3.5 seconds.")
                == "Best pizza near me Open apple.com in 3.5 seconds")
        #expect(SpeechTranscript.searchQuery("Wait... what?") == "Wait what?")
    }

    @Test func optionsSavedBeforeLanguageExistedDefaultToEnglish() throws {
        let old = Data(#"{"mode":"live","prompt":"Tech","keywordsText":"Orca"}"#.utf8)
        let options = try JSONDecoder().decode(OpenAIDictationOptions.self, from: old)
        #expect(options.mode == .live)
        #expect(options.prompt == "Tech")
        #expect(options.languages == [.en])
        #expect(options.delay == nil)
    }

    @Test func aSingleSavedLanguageBecomesAList() throws {
        func decode(_ json: String) throws -> OpenAIDictationOptions {
            try JSONDecoder().decode(OpenAIDictationOptions.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"language":"es"}"#).languages == [.es])
        #expect(try decode(#"{"language":"auto"}"#).languages.isEmpty)
        #expect(try decode(#"{"languages":["fr","xx","en"]}"#).languages == [.en, .fr])
        #expect(try decode(#"{"languages":[]}"#).languages.isEmpty)
    }

    @Test func noLanguagesSendsNoneAndRoundTrips() throws {
        var options = OpenAIDictationOptions()
        options.languages = []
        let decoded = try JSONDecoder().decode(OpenAIDictationOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded.languages.isEmpty)
    }

    @Test func liveSessionUpdateOmitsWhatWasNotChosen() throws {
        var options = OpenAIDictationOptions()
        options.languages = []
        let json = try JSONSerialization.jsonObject(
            with: Data(OpenAILiveSession.sessionUpdate(for: options).utf8)
        ) as? [String: Any]
        let input = try #require(((json?["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any])
        let transcription = try #require(input["transcription"] as? [String: Any])
        #expect(Set(transcription.keys) == ["model"])
    }

    @Test func incognitoAlwaysUsesOnDeviceDictation() {
        #expect(VoiceSearchProvider.openAI.used(inIncognito: true) == .apple)
        #expect(VoiceSearchProvider.openAI.used(inIncognito: false) == .openAI)
        #expect(VoiceSearchProvider.apple.used(inIncognito: true) == .apple)
    }

    @Test func dictationKeepsPunctuationAndSearchDropsSentencePeriods() {
        #expect(VoiceSearchPurpose.search.clean("Open apple.com. Now.") == "Open apple.com Now")
        #expect(VoiceSearchPurpose.dictation.clean("Open apple.com. Now.") == "Open apple.com. Now.")
        #expect(VoiceSearchPurpose.search.limit >= .seconds(120))
        #expect(VoiceSearchPurpose.dictation.limit >= .seconds(600))
    }

    @Test func logKeepsNewestFirstTrimsAndPersists() throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "openai-log-\(UUID().uuidString)/requests.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let log = OpenAIRequestLog(fileURL: file)
        func request(_ text: String, cost: Double) -> OpenAIRequest {
            OpenAIRequest(date: .now, mode: .standard, model: "gpt-transcribe", audioSeconds: 2, cost: cost,
                          latency: 0.5, prompt: "", keywords: [], transcript: text)
        }
        log.add(request("first", cost: 0.001))
        log.add(request("second", cost: 0.002))
        #expect(log.requests.map(\.transcript) == ["second", "first"])
        #expect(abs(log.totalCost - 0.003) < 1e-12)

        let reloaded = OpenAIRequestLog(fileURL: file)
        #expect(reloaded.requests.map(\.transcript) == ["second", "first"])

        for index in 0..<OpenAIRequestLog.limit + 5 { log.add(request("r\(index)", cost: 0)) }
        #expect(log.requests.count == OpenAIRequestLog.limit)
        #expect(log.requests.first?.transcript == "r\(OpenAIRequestLog.limit + 4)")
        log.clear()
        #expect(OpenAIRequestLog(fileURL: file).requests.isEmpty)
    }

    // MARK: Dictation into fields

    @Test func shortPressKeepsListeningAndLongPressStops() {
        #expect(Dictation.release(heldFor: 0.1) == .keepListening)
        #expect(Dictation.release(heldFor: Dictation.holdThreshold) == .stop)
        #expect(Dictation.release(heldFor: 3) == .stop)
    }

    @Test func dictatedWordsDontRunTogether() {
        let field = UITextField()
        field.text = "hello"
        field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
        #expect(Dictation.needsLeadingSpace(in: field))
        field.text = "hello "
        field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
        #expect(!Dictation.needsLeadingSpace(in: field))
        field.text = ""
        #expect(!Dictation.needsLeadingSpace(in: field))
    }

    @Test func passwordFieldsAreNeverDictatedInto() {
        let field = UITextField()
        #expect(Dictation.accepts(field))
        field.isSecureTextEntry = true
        #expect(!Dictation.accepts(field))
        #expect(!Dictation.accepts(UIView()))
        let box = UITextView()
        #expect(Dictation.accepts(box))
        box.isSecureTextEntry = true
        #expect(!Dictation.accepts(box))
    }

    @Test func savedDictationIsInsertedOnlyIntoAFieldThatTakesText() {
        let dictation = Dictation(settings: AppSettings(defaults: UserDefaults(suiteName: "saved-\(UUID().uuidString)")!))
        let field = UITextField()
        field.text = "hello"
        field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
        dictation.keep("what I said")

        let password = UITextField()
        password.isSecureTextEntry = true
        dictation.insertSaved(into: password)
        #expect(dictation.savedText == "what I said")
        dictation.insertSaved(into: nil)
        #expect(dictation.savedText == "what I said")
        #expect(dictation.speech.errorMessage != nil)

        dictation.insertSaved(into: field)
        #expect(field.text == "hello what I said")
        #expect(dictation.savedText == nil)
    }

    @Test func savedDictationIsDroppedWhenIncognitoChanges() {
        let dictation = Dictation(settings: AppSettings(defaults: UserDefaults(suiteName: "private-\(UUID().uuidString)")!))
        dictation.keep("private words")
        dictation.isPrivate = true
        #expect(dictation.savedText == nil)
        dictation.discardSaved()
    }

    @Test func fallbackWaitsLongerForLongerRecordings() {
        func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        #expect(abs(seconds(OpenAIDictationOptions.fallbackTimeout(forAudio: 5)) - 7) < 1e-6)
        #expect(OpenAIDictationOptions.fallbackTimeout(forAudio: 30) > OpenAIDictationOptions.fallbackTimeout(forAudio: 5))
        #expect(seconds(OpenAIDictationOptions.fallbackTimeout(forAudio: 600)) == 45)
        #expect(seconds(OpenAIDictationOptions.fallbackTimeout(forAudio: -3)) == 5)
    }

    @Test func onDeviceFallbackFailsCleanlyOnAnUnreadableRecording() async {
        let missing = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).m4a")
        await #expect(throws: (any Error).self) { try await OnDeviceTranscription.transcribe(missing) }
    }

    @Test func fallbackIsOnByDefaultAndSurvivesSavingOff() throws {
        #expect(OpenAIDictationOptions().fallsBackToOnDevice)
        var options = OpenAIDictationOptions()
        options.fallsBackToOnDevice = false
        let decoded = try JSONDecoder().decode(OpenAIDictationOptions.self, from: JSONEncoder().encode(options))
        #expect(!decoded.fallsBackToOnDevice)
        let old = try JSONDecoder().decode(OpenAIDictationOptions.self, from: Data(#"{"mode":"live"}"#.utf8))
        #expect(old.fallsBackToOnDevice)
    }

    @Test func aFallbackRequestKeepsBothTheTextAndWhatWentWrong() throws {
        struct Slow: LocalizedError { var errorDescription: String? { "OpenAI didn't answer in time." } }
        let request = OpenAIRequest(
            options: OpenAIDictationOptions(), seconds: 4, latency: 9, transcript: " best pizza ",
            error: Slow(), fellBack: true
        )
        #expect(request.transcript == "best pizza")
        #expect(request.error == "OpenAI didn't answer in time.")
        #expect(request.fellBack == true)
        #expect(request.cost == 0)
        let plain = OpenAIRequest(options: OpenAIDictationOptions(), seconds: 4, latency: 1, transcript: "hi", error: nil)
        #expect(plain.fellBack == nil)
        let decoded = try JSONDecoder().decode(OpenAIRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.fellBack == true)
    }

    @Test func dictationMicIsOnByDefaultAndRemembersBeingOff() throws {
        let suite = "dictation-mic-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.showsDictationMic)
        settings.showsDictationMic = false
        #expect(!AppSettings(defaults: defaults).showsDictationMic)
    }

    // MARK: Per-type speech recognition, and cancelling

    @Test func textFieldDictationChoosesItsSpeechRecognitionApartFromVoiceSearch() throws {
        let suite = "provider-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Someone who already chose OpenAI for voice search keeps it for both.
        defaults.set("openAI", forKey: "voiceSearchProvider")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.voiceSearchProvider == .openAI)
        #expect(settings.textDictationProvider == .openAI)
        // Then each is its own choice, and both are remembered.
        settings.textDictationProvider = .apple
        #expect(settings.voiceSearchProvider == .openAI)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.voiceSearchProvider == .openAI)
        #expect(reloaded.textDictationProvider == .apple)
        reloaded.voiceSearchProvider = .apple
        reloaded.textDictationProvider = .openAI
        let again = AppSettings(defaults: defaults)
        #expect(again.voiceSearchProvider == .apple)
        #expect(again.textDictationProvider == .openAI)
    }

    @Test func lettingGoCancelsOnlyOverTheTarget() {
        func cancels(_ x: CGFloat, _ y: CGFloat, right: Bool = true) -> Bool {
            Dictation.cancels(translation: CGSize(width: x, height: y), towardsRight: right)
        }
        // Wandering anywhere else, however far, still finishes.
        #expect(!cancels(0, 0))
        #expect(!cancels(90, 0))
        #expect(!cancels(40, -220))
        #expect(!cancels(-200, 30))
        #expect(!cancels(320, 0))
        // On the target, to the right of a mic at the left edge...
        #expect(cancels(Dictation.cancelTargetDistance, 0))
        #expect(cancels(Dictation.cancelTargetDistance + 30, 30))
        // ...and to the left of one near the right edge.
        #expect(cancels(-Dictation.cancelTargetDistance, 0, right: false))
        #expect(!cancels(Dictation.cancelTargetDistance, 0, right: false))
    }
}
