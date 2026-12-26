import Foundation

/// Tracks the word currently being typed.
final class TextBuffer {

    private(set) var currentWord = ""

    private(set) var pendingLetter: String?

    func forgetLetter() { pendingLetter = nil }

    /// Shortest word worth classifying.
    static let minWordLength = 2

    func append(char: Character) {
        currentWord.append(char)
    }

    /// Ends the current word, resets the buffer and returns the word.
    @discardableResult
    func wordCompleted(separator: Character) -> String {
        pendingLetter = separator == " " && currentWord.count == 1 && currentWord.first?.isLetter == true ? currentWord : nil
        let word = currentWord
        currentWord = ""
        return word
    }

    /// Replaces the current word so the buffer matches text already corrected
    /// on screen (used after an in-place early switch).
    func replaceCurrentWord(_ word: String) {
        forgetLetter()
        currentWord = word
    }

    func backspace() {
        forgetLetter()
        if !currentWord.isEmpty { currentWord.removeLast() }
    }

    func clear() {
        forgetLetter()
        currentWord = ""
    }
}

/// Accessibility uses UTF-16 offsets. Never trust a range from another process
/// until it has been checked against the corresponding value.
enum WordEdit {
    /// Only expand a keyboard edit when AX cannot verify the full range.
    /// A known selection or contradictory field value takes precedence.
    static func bufferedPhrase(prefix: (source: String, result: String), word: String,
                               corrected: String, selection: NSRange?, value: NSString?)
        -> (source: String, result: String)? {
        let source = prefix.source + " " + word
        if let selection {
            guard value == nil, selection.length == 0, selection.location != NSNotFound,
                  selection.location >= source.utf16.count else { return nil }
        }
        if let value, !matchesPhrase(source, in: value, caret: value.length) { return nil }
        return (source, prefix.result + " " + corrected)
    }

    static func matchesPhrase(_ phrase: String, in value: NSString, caret: Int) -> Bool {
        guard let span = range(in: value, selection: NSRange(location: caret, length: 0),
                               expected: phrase, allowCompletion: false) else { return false }
        if span.location == 0 { return true }
        let previous = value.character(at: span.location - 1)
        guard let scalar = Unicode.Scalar(previous) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar) || "«(“\"".unicodeScalars.contains(scalar)
    }

    static func strings(original: String, corrected: String, separator: Character?,
                        automatic: Bool) -> (expected: String, output: String) {
        let suffix = separator.map(String.init) ?? ""
        return (original + (automatic ? "" : suffix), corrected + suffix)
    }

    static func valid(_ selection: NSRange, in value: NSString) -> Bool {
        selection.location >= 0 && selection.location <= value.length &&
        selection.length >= 0 && selection.length <= value.length - selection.location
    }

    static func range(in value: NSString, selection: NSRange, expected: String,
                      allowCompletion: Bool, flexibleLeadingQuote: Bool = false) -> NSRange? {
        guard valid(selection, in: value), !expected.isEmpty,
              selection.length == 0 || (allowCompletion && NSMaxRange(selection) == value.length)
        else { return nil }
        let length = expected.utf16.count
        guard selection.location >= length else { return nil }
        let typed = NSRange(location: selection.location - length, length: length)
        let found = value.substring(with: typed)
        // The receiving app may have smart-quoted the leading keystroke itself
        // (" → «), so a whole-token replacement accepts any quote mark in that
        // slot; the rest of the span must still match exactly.
        guard found == expected || flexibleLeadingQuote && matchesQuoteVariant(found, expected)
        else { return nil }
        // A selected search suggestion is discarded along with the typed prefix.
        return NSRange(location: typed.location, length: length + selection.length)
    }

    /// Same token except the first char, where both sides are quote marks of
    /// either orientation (the app's own smart substitution may have replaced
    /// the typed one: " → «, ' → ’, and so on).
    private static func matchesQuoteVariant(_ found: String, _ expected: String) -> Bool {
        guard let f = found.first, let e = expected.first,
              "\"«“”„‘’".contains(f), "\"«“”„‘’".contains(e) else { return false }
        return found.dropFirst() == expected.dropFirst()
    }
}
