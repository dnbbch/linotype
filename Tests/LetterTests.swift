import Foundation

@main
struct LetterTests {
    static func main() throws {
        let model = try Classifier()
        let word = "ghjntcnbhjdfk"
        let (lang, confidence) = try model.classify(word: word)
        print(lang.short, confidence)
        precondition(lang == .ru)
        let prefix = model.russianPrefix("Z", confidence: confidence)
        precondition(prefix == "Я")
        precondition(prefix! + " " + model.correct(word: word, targetLayout: lang) == "Я протестировал")
        for (key, letter) in zip("zdcrbfje", "явскиаоу") {
            precondition(model.russianPrefix(String(key), confidence: 1) == String(letter))
        }
        for key in ["q", "A", "1", "я", "zz"] {
            precondition(model.russianPrefix(key, confidence: 1) == nil)
        }
        precondition(model.russianPrefix("Z", confidence: 0.90) == "Я")
        precondition(model.russianPrefix("Z", confidence: 0.94) == "Я")
        precondition(model.russianPrefix("Z", confidence: 0.899) == nil)
        let pair = WordEdit.bufferedPhrase(prefix: ("Z", "Я"), word: word, corrected: "протестировал",
                                           selection: nil, value: nil)!
        let edit = WordEdit.strings(original: pair.source, corrected: pair.result, separator: " ", automatic: true)
        precondition(edit.expected == "Z ghjntcnbhjdfk" && edit.output == "Я протестировал ")
        let undo = WordEdit.strings(original: pair.result, corrected: pair.source, separator: " ", automatic: false)
        precondition(undo.expected == edit.output && undo.output == edit.expected + " ")
        for range in [NSRange(location: 13, length: 0), NSRange(location: 15, length: 1)] {
            precondition(WordEdit.bufferedPhrase(prefix: ("Z", "Я"), word: word, corrected: pair.result,
                                                 selection: range, value: nil) == nil)
        }
        precondition(WordEdit.bufferedPhrase(prefix: ("Z", "Я"), word: word, corrected: pair.result,
                                             selection: nil, value: "different") == nil)
        let buffer = TextBuffer()
        buffer.append(char: "Z")
        buffer.wordCompleted(separator: " ")
        buffer.append(char: "g")
        precondition(buffer.pendingLetter == "Z")
        buffer.clear()
        precondition(buffer.pendingLetter == nil)
        buffer.append(char: "z")
        buffer.wordCompleted(separator: ",")
        precondition(buffer.pendingLetter == nil)
        buffer.append(char: "z")
        buffer.wordCompleted(separator: " ")
        buffer.wordCompleted(separator: " ")
        precondition(buffer.pendingLetter == nil)
        buffer.append(char: "z")
        buffer.wordCompleted(separator: " ")
        buffer.append(char: "g")
        buffer.backspace()
        precondition(buffer.pendingLetter == nil)
        let phrase = "Z " + word
        for lead in ["", "👋 ", "«", "abc", "file/"] {
            let value = (lead + phrase) as NSString
            precondition(WordEdit.matchesPhrase(phrase, in: value, caret: value.length) == ["", "👋 ", "«"].contains(lead))
        }
        print("Letter context checks passed")
    }
}
