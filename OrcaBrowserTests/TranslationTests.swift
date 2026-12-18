import Foundation
import Testing
@testable import OrcaBrowser

struct TranslationTests {
    private let englishThenHebrew = ["en-US", "he-US"]

    private let french = """
    La ville de Paris est la capitale de la France. Elle est connue pour ses musées, \
    ses monuments et sa cuisine, et attire chaque année des millions de visiteurs.
    """

    private let english = """
    The city of London is the capital of England. It is known for its museums, its \
    landmarks and its theatre, and draws millions of visitors every year.
    """

    private let hebrew = """
    העיר ירושלים היא בירת ישראל. היא ידועה במוזיאונים, באתרים ההיסטוריים ובשווקים שלה, \
    ומושכת אליה מיליוני מבקרים מכל העולם בכל שנה.
    """

    private func isForeign(_ declared: String, _ text: String, languages: [String]? = nil) -> Bool {
        Translation.isForeign(declared: declared, text: text, preferredLanguages: languages ?? englishThenHebrew)
    }

    @Test func longTextIsJudgedByWhatItSays() {
        #expect(isForeign("", french))
        #expect(!isForeign("", english))
    }

    @Test func onlyTheFirstLanguageCountsAsRead() {
        #expect(isForeign("cs", hebrew))
        #expect(isForeign("he", "שלום"))
        #expect(!isForeign("cs", hebrew, languages: ["he-IL", "en-US"]))
        #expect(isForeign("", english, languages: ["he-IL", "en-US"]))
    }

    @Test func textOutweighsAWrongDeclaration() {
        #expect(isForeign("en", french))
        #expect(!isForeign("fr", english))
    }

    @Test func shortPagesFallBackToTheDeclaredLanguage() {
        #expect(isForeign("fr", "Bonjour"))
        #expect(!isForeign("en", "Hello"))
        #expect(!isForeign("", "Bonjour"))
    }

    @Test func noKnownLanguageMeansNotForeign() {
        #expect(!isForeign("fr", french, languages: []))
    }
}
