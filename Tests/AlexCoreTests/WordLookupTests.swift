import Foundation
import Testing
@testable import AlexCore

@Test func hoverFindsTheWholeWordUnderTheCursorOrNothing() {
    let text = "😀 The river bank was muddy."
    let bank = (text as NSString).range(of: "bank")
    #expect(HoverWord.word(at: bank.location + 2, in: text)?.word == "bank")
    #expect(HoverWord.word(at: bank.location + 2, in: text)?.range == bank)
    #expect(HoverWord.word(at: bank.location - 1, in: text) == nil)
    #expect(HoverWord.word(at: (text as NSString).length - 1, in: text) == nil)
    #expect(HoverWord.word(at: 999, in: text) == nil)
    #expect(HoverWord.word(at: 4, in: "我们在河岸散步")?.word == "河岸")
}

@Test func hoverOnlyLooksUpWordsInProseNotUrlsPathsOrCode() {
    func at(_ word: String, _ text: String) -> String? {
        HoverWord.word(at: (text as NSString).range(of: word).location + 1, in: text)?.word
    }
    #expect(at("localhost", "http://localhost:27319/artboard") == nil)
    #expect(at("http", "http://localhost:27319/artboard") == nil)
    #expect(at("Users", "open /Users/me/Devs") == nil)
    #expect(at("example", "write to me@example.com today") == nil)
    #expect(at("value", "let max_value = 3") == nil)
    #expect(at("Finance", "ZedFinance is new") == nil)
    #expect(at("Element", "call getElementById now") == nil)
    #expect(at("json", "save it as config.json") == nil)
    #expect(at("Phone", "on iPhone15 too") == nil)
    // Ordinary prose keeps its punctuation, hyphens, apostrophes and the CJK text around it.
    #expect(at("muddy", "The bank was \"muddy.\"") == "muddy")
    #expect(at("known", "a well-known fact") == "well-known" || at("known", "a well-known fact") == "known")
    #expect(at("bank", "我们去bank取钱") == "bank")
    #expect(at("Share", "(Share)") == "Share")
}

@Test func hoverSkipsWordsAlreadyInTheTargetLanguageAndNonWords() {
    #expect(HoverWord.eligible("bank", target: .chinese))
    #expect(!HoverWord.eligible("河岸", target: .chinese))
    #expect(HoverWord.eligible("河岸", target: .english))
    #expect(!HoverWord.eligible("a", target: .chinese))
    #expect(!HoverWord.eligible("2024", target: .chinese))
    #expect(!HoverWord.eligible(String(repeating: "x", count: 41), target: .chinese))
}

@Test func entryParsesFencedJSONAndKeepsEverySense() throws {
    let reply = """
    ```json
    {"show": true, "word": "banks", "lemma": "bank", "phonetic": "/bæŋk/",
     "senses": [{"pos": "n.", "meanings": ["银行", "河岸"]}, {"pos": "v.", "meanings": ["把钱存入银行"]}],
     "inContext": {"pos": "n.", "meaning": "河岸"}}
    ```
    """
    let entry = try #require(try WordEntry.parse(reply, hasContext: true))
    #expect(entry.lemma == "bank")
    #expect(entry.senses.map(\.pos) == ["n.", "v."])
    #expect(entry.senses[0].meanings == ["银行", "河岸"])
    #expect(entry.inContext == .init(pos: "n.", meaning: "河岸"))
}

@Test func entryWithoutReadContextNeverClaimsAContextSense() throws {
    let reply = #"{"word": "bank", "senses": [{"pos": "n.", "meanings": ["银行"]}], "inContext": {"pos": "n.", "meaning": "河岸"}}"#
    #expect(try WordEntry.parse(reply, hasContext: false)?.inContext == nil)
}

@Test func declinedOrBrokenRepliesAreNotEntries() throws {
    #expect(try WordEntry.parse(#"{"show": false}"#, hasContext: true) == nil)
    #expect(throws: TranslationError.self) { try WordEntry.parse("not json", hasContext: false) }
    #expect(throws: TranslationError.self) { try WordEntry.parse(#"{"word": "bank", "senses": []}"#, hasContext: false) }
}
