import Foundation

@main
struct Stage2Tests {
    static func main() throws {
        let model = try Classifier()
        var policy = TypingPolicy()
        for word in ["API", "abc123", "some_name", "myClass", "www", "helloД", "C++", "https", "яZ", "GitHub"] {
            precondition(!policy.permits(word), word)
        }
        for word in ["Hello", "привет", "ghbdtn", "Ghbdtn", "руддщ"] {
            precondition(policy.permits(word), word)
        }
        for token in ["https://", "me@", "/tmp/", "12", "foo_", "www.", "x=", "#", "C:\\"] {
            for char in token {
                policy.observe(char)
                if char == "." { policy.finish(word: "www", separator: char) }
            }
            precondition(!policy.permits("ghbdtn"), token)
            policy.finish(word: "ghbdtn", separator: " ")
            precondition(policy.permits("ghbdtn"))
        }
        precondition(policy.threshold(base: 0.75, length: 2, target: .ru) == 0.90)
        precondition(policy.threshold(base: 0.85, length: 7, target: .ru) < 0.85)
        precondition(model.earlyCorrection("ghbd", current: .en, minimum: 0.85) == "прив")
        precondition(model.earlyCorrection("руддщ", current: .ru, minimum: 0.85) == "hello")
        for text in ["hello", "test", "code", "ghb", "qwer"] {
            precondition(model.earlyCorrection(text, current: .en, minimum: 0.85) == nil)
        }
        // A whole word can now be an eligible prefix of a longer one.
        precondition(model.earlyCorrection("ghbdtn", current: .en, minimum: 0.85) == "привет")
        policy.markEdited()
        precondition(!policy.canTryEarly && policy.permits("ghbdtn"))
        policy.finish(word: "", separator: " ")
        precondition(policy.canTryEarly)
        policy.lockWord()
        precondition(!policy.permits("привет"))
        policy.finish(word: "привет", separator: " ")
        precondition(policy.permits("ghbdtn"))
        for word in ["спасибо", "сегодня"] { policy.finish(word: word, separator: " ") }
        precondition(policy.threshold(base: 0.85, length: 5, target: .ru) < 0.85)
        precondition(policy.threshold(base: 0.85, length: 5, target: .en) > 0.85)
        for _ in 0..<5 { policy.finish(word: "hello", separator: " ") }
        precondition(policy.history == Array(repeating: .en, count: 5))
        policy.finish(word: "hello", separator: ".")
        precondition(policy.history.isEmpty)
        print("Stage 2 checks passed")
    }
}
