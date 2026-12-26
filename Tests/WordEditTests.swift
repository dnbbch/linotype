// swiftc linotype/Core/TextBuffer.swift Tests/WordEditTests.swift -o build/word-tests && build/word-tests
import Foundation

@main
struct WordEditTests {
    static func main() {
        let auto = WordEdit.strings(original: "ghbdtn", corrected: "привет", separator: " ", automatic: true)
        let manual = WordEdit.strings(original: "ghbdtn", corrected: "привет", separator: " ", automatic: false)
        let partial = WordEdit.strings(original: "ghbdtn", corrected: "привет", separator: nil, automatic: false)
        precondition(auto == ("ghbdtn", "привет "))
        precondition(manual == ("ghbdtn ", "привет "))
        precondition(partial == ("ghbdtn", "привет"))
        func edit(_ text: String, _ cursor: Int, _ length: Int = 0, completion: Bool = false,
                  plan: (expected: String, output: String) = ("ghbdtn", "привет")) -> String? {
            let value = text as NSString
            guard let range = WordEdit.range(in: value, selection: NSRange(location: cursor, length: length),
                                            expected: plan.expected, allowCompletion: completion) else { return nil }
            return value.replacingCharacters(in: range, with: plan.output)
        }
        precondition(edit("ghbdtn", 6) == "привет")
        precondition(edit("ghbdtn", 6, plan: auto) == "привет ")
        precondition(edit("ghbdtn ", 7, plan: manual) == "привет ")
        precondition(edit("ghbdtn!", 7, plan: manual) == nil)
        precondition(edit("👋 ghbdtn!", 9) == "👋 привет!")
        precondition(edit("ghbdtnxyz", 6, 3, completion: true) == "привет")
        precondition(edit("ghbdtnxyz", 6, 3) == nil)
        precondition(edit("ghbdtnxyz", 6, 2, completion: true) == nil)
        precondition(edit("changed", 6) == nil)
        precondition(edit("ghbdtn", 5) == nil)
        precondition(edit("ghbdtn", 7) == nil)
        precondition(edit("ghbdtn", -1) == nil)
        precondition(edit("ghbdtn", 6, -1) == nil)
        precondition(edit("ghbdtn", 6, Int.max) == nil)
        precondition(edit("", NSNotFound) == nil)
        // Leading-quote variants: the app may have smart-quoted the first key
        // itself (" → «), a whole-token replacement accepts any quote mark in
        // that slot — but only with the flag, and never a non-quote char.
        func raw(_ text: String, _ cursor: Int, expected: String, flexible: Bool) -> NSRange? {
            WordEdit.range(in: text as NSString, selection: NSRange(location: cursor, length: 0),
                           expected: expected, allowCompletion: false, flexibleLeadingQuote: flexible)
        }
        precondition(raw("\"nj", 3, expected: "\"nj", flexible: false) != nil)
        precondition(raw("«nj", 3, expected: "\"nj", flexible: false) == nil)
        precondition(raw("«nj", 3, expected: "\"nj", flexible: true) != nil)
        precondition(raw("“nj", 3, expected: "\"nj", flexible: true) != nil)
        precondition(raw("„nj", 3, expected: "\"nj", flexible: true) != nil)
        precondition(raw("”nj", 3, expected: "\"nj", flexible: true) != nil)
        precondition(raw("xnj", 3, expected: "\"nj", flexible: true) == nil)
        precondition(raw("«mj", 3, expected: "\"nj", flexible: true) == nil)
        precondition(raw("«n", 2, expected: "\"nj", flexible: true) == nil)
        print("26 word edit checks passed")
    }
}
