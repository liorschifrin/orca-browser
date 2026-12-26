import Foundation
import Testing
@testable import OrcaBrowser

@MainActor
struct AudioMemoryTests {
    private let defaults: UserDefaults
    private let page = URL(string: "https://www.example.com/guide")!
    private let source = "https://www.example.com/guide.mp3"

    init() {
        let name = "AudioMemoryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    @Test func remembersYourPlaceAcrossLaunches() {
        let memory = AudioMemory(defaults: defaults)
        memory.record(.init(time: 95, duration: 300), on: page, source: source)
        memory.write()
        let later = AudioMemory(defaults: defaults)
        #expect(later.place(on: page, source: source) == 95)
        #expect(later.place(on: page, source: "https://www.example.com/other.mp3") == nil)
        #expect(later.place(on: URL(string: "https://www.example.com/other")!, source: source) == nil)
    }

    @Test func skipsShortTracksStreamsAndTheStart() {
        let memory = AudioMemory(defaults: defaults)
        memory.record(.init(time: 30, duration: 50), on: page, source: source)
        memory.record(.init(time: 300, duration: nil), on: page, source: source)
        memory.record(.init(time: 4, duration: 300), on: page, source: source)
        #expect(memory.place(on: page, source: source) == nil)
    }

    @Test func startsOverAfterTheEnd() {
        let memory = AudioMemory(defaults: defaults)
        memory.record(.init(time: 95, duration: 300), on: page, source: source)
        memory.record(.init(time: 295, duration: 300), on: page, source: source)
        #expect(memory.place(on: page, source: source) == nil)
    }

    @Test func remembersASpeedPerSite() {
        let memory = AudioMemory(defaults: defaults)
        memory.setRate(1.5, for: page)
        #expect(memory.rate(for: URL(string: "https://www.example.com/other")!) == 1.5)
        #expect(memory.rate(for: URL(string: "https://example.org")!) == nil)
        memory.setRate(1, for: page)
        #expect(memory.rate(for: page) == nil)
    }

    @Test func forgetsWithTheHistory() {
        let memory = AudioMemory(defaults: defaults)
        memory.record(.init(time: 95, duration: 300), on: page, source: source)
        memory.setRate(1.5, for: page)
        memory.forgetRates(exceptFor: ["example.com"])
        #expect(memory.rate(for: page) == 1.5)
        memory.forgetRates(exceptFor: [])
        #expect(memory.rate(for: page) == nil)
        memory.forget(since: .now.addingTimeInterval(60))
        #expect(memory.place(on: page, source: source) == 95)
        memory.forget(page: page)
        #expect(memory.place(on: page, source: source) == nil)
        memory.record(.init(time: 95, duration: 300), on: page, source: source)
        memory.forget(since: nil)
        #expect(AudioMemory(defaults: defaults).place(on: page, source: source) == nil)
    }
}
