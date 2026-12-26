import Foundation

@main struct PlainPasteTests {
    static func main() {
        let range = NSRange(location: 2, length: 1)
        let retry = PasteContext(generation: 2, clipboard: 3, selection: range)
        precondition(retry.canRetry(sameField: true, generation: 2, clipboard: 3, selection: range))
        precondition(!retry.canRetry(sameField: false, generation: 2, clipboard: 3, selection: range))
        precondition(!retry.canRetry(sameField: true, generation: 4, clipboard: 3, selection: range))
        precondition(!retry.canRetry(sameField: true, generation: 2, clipboard: 4, selection: range))
        precondition(!retry.canRetry(sameField: true, generation: 2, clipboard: 3, selection: nil))
        precondition(!retry.canRetry(sameField: true, generation: 2, clipboard: 3, selection: NSRange(location: 3, length: 0)))
        // What a plain paste inserts: the clipboard's plain string, filtered to
        // nothing only when it is empty or whitespace-only — never rewritten.
        precondition(PlainPaste.payload(from: nil) == nil)
        precondition(PlainPaste.payload(from: "") == nil)
        precondition(PlainPaste.payload(from: "  \n\t ") == nil)
        precondition(PlainPaste.payload(from: "привет") == "привет")
        precondition(PlainPaste.payload(from: "a b\n") == "a b\n")
        precondition(PlainPaste.payload(from: " x ") == " x ")

        // Path 2 splice: UTF-16 arithmetic over the AX value.
        let value = "hello world" as NSString
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 5, length: 0), with: ",") == "hello, world")
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 6, length: 5), with: "мир") == "hello мир")
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 11, length: 0), with: "!") == "hello world!")
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 0, length: value.length), with: "") == "")
        // Untrusted ranges are rejected outright, never clamped.
        precondition(PlainPaste.spliced(value, selection: NSRange(location: -1, length: 0), with: "x") == nil)
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 0, length: 12), with: "x") == nil)
        precondition(PlainPaste.spliced(value, selection: NSRange(location: 12, length: 0), with: "x") == nil)
        // Surrogate pairs are 2 UTF-16 units: a range cutting through one is
        // refused instead of corrupting the field text.
        let emoji = "a👍b" as NSString  // length 4
        precondition(PlainPaste.spliced(emoji, selection: NSRange(location: 1, length: 2), with: "ок") == "aокb")
        precondition(PlainPaste.spliced(emoji, selection: NSRange(location: 2, length: 1), with: "x") == nil)
        precondition(PlainPaste.spliced(emoji, selection: NSRange(location: 2, length: 0), with: "x") == nil)

        // Ladder decision table.
        typealias P = PlainPastePlan
        precondition(P.route(afterSelectedText: .accepted) == .verify)
        precondition(P.route(afterSelectedText: .writeRejected) == .axValue)
        precondition(P.route(afterSelectedText: .readRejected) == .clipboard)
        precondition(P.route(afterSelectedText: .ineligible) == .clipboard)
        precondition(P.route(afterValueWrite: .accepted) == .verify)
        precondition(P.route(afterValueWrite: .writeRejected) == .clipboard)
        precondition(P.route(afterValueWrite: .readRejected) == .clipboard)
        precondition(P.route(afterValueWrite: .ineligible) == .clipboard)
        precondition(P.route(afterVerify: .changed) == .done)
        precondition(P.route(afterVerify: .unchanged) == .clipboard)
        precondition(P.route(afterVerify: .unavailable) == .done)

        // Clipboard restore guard: only when nobody wrote since our paste.
        precondition(PlainPaste.shouldRestore(saved: 41, current: 41))
        precondition(!PlainPaste.shouldRestore(saved: 41, current: 42))

        print("PlainPaste passed")
    }
}
