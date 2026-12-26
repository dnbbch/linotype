import Foundation

struct Typography {
    /// Code syntax protects its expression. Addresses and URLs protect only
    /// the current token so that prose following them still gets typography.
    private struct TechnicalContext {
        var token = ""
        var inCode = false
        var braces = 0
        var inTag = false
        var declaration = false
        var callDepth = 0
        var previousToken = ""
        var stringLiteral = false
        var escaped = false

        // Parentheses after an ASCII identifier can start a function call.
        // Keep the entire argument list protected, including spaces in strings.
        var followsIdentifier: Bool {
            let name = token.isEmpty ? previousToken : token
            guard let last = name.last, last.isASCII else { return false }
            return last.isLetter || last.isNumber || last == "_"
        }
        var isProtected: Bool {
            inCode || callDepth > 0 || braces > 0 || inTag || declaration ||
            token.contains("@") || token.contains("\\") || token.contains("=") ||
            token.contains("://")
        }

        mutating func consume(_ c: Character) {
            if c.isNewline { self = TechnicalContext(); return }
            if callDepth > 0 {
                if escaped { escaped = false; return }
                if c == "\\" { escaped = true; return }
                if c == "\"" { stringLiteral.toggle(); return }
                if stringLiteral { return }
                if c == "(" { callDepth += 1 }
                if c == ")" { callDepth -= 1 }
                return
            }
            if c == "`" { inCode.toggle() }
            guard !inCode else { return }
            switch c {
            case "(" where followsIdentifier:
                callDepth = 1
                token = ""
                previousToken = ""
                return
            case "{": braces += 1
            case "}": braces = max(0, braces - 1)
            case "<": inTag = true
            case ">": inTag = false
            case ";": declaration = false
            default: break
            }
            if c.isWhitespace || c == ";" {
                if c.isWhitespace && ["import", "func", "let", "var", "="].contains(token) {
                    declaration = true
                }
                if !token.isEmpty { previousToken = token }
                token = ""
            } else { token.append(c) }
        }
    }

    static func unsafe(_ text: String) -> Bool {
        var context = TechnicalContext()
        for c in text { context.consume(c) }
        return context.isProtected
    }

    /// The same state machine handles a single key and a whole selection.
    /// Live input uses the active layout. A selection has no layout history,
    /// so only that operation estimates the language from surrounding text.
    private struct QuoteContext {
        var technical = TechnicalContext()
        var depth = 0
        var straight = false
        var previous: Character?
        var balance = 0
        var token = ""

        mutating func finishWord() {
            defer { token = "" }
            guard !token.isEmpty, !token.contains("@"), !token.contains("://") else { return }
            for c in token {
                if c.isASCII && c.isLetter { balance -= 1 }
                else if c >= "А" && c <= "я" || c == "Ё" || c == "ё" { balance += 1 }
            }
        }

        mutating func consume(_ c: Character) {
            let protected = "\"«»„“".contains(c) && technical.isProtected
            technical.consume(c)
            if protected {
                previous = c
                return
            }
            if c.isWhitespace, depth == 0, !straight,
               let previous, ".!?".contains(previous) {
                token = ""
                balance = 0
            }
            if c.isWhitespace || "«»„“\"".contains(c) {
                finishWord()
            } else { token.append(c) }
            switch c {
            case "«", "„": depth += 1
            case "»", "“":
                depth = max(0, depth - 1)
                if depth == 0 { balance = 0; straight = false }
            case "\"":
                if depth == 0 {
                    straight.toggle()
                    if !straight { balance = 0 }
                } else if depth == 1, previous?.isWhitespace == false {
                    // A host editor may have closed a guillemet with a straight mark.
                    depth = 0
                    balance = 0
                }
            case "\n": self = QuoteContext()
            default: break
            }
            previous = c
        }

        mutating func mark(russian: Bool) -> Character {
            finishWord()
            guard !technical.isProtected, !straight else { return "\"" }
            guard russian || depth > 0 else { return "\"" }
            if depth == 0 && previous?.isNumber == true { return "″" }
            let opening = previous.map { $0.isWhitespace || "([{—–-:«„".contains($0) } ?? true
            if opening { return depth.isMultiple(of: 2) ? "«" : "„" }
            return depth > 0 && depth.isMultiple(of: 2) ? "“" : "»"
        }
    }

    static func quoteDepth(_ prefix: String) -> Int {
        var state = QuoteContext()
        for c in prefix { state.consume(c) }
        return state.depth
    }

    struct PairEdit {
        // The closing key has not reached the field yet.
        let source: String
        let result: String
    }

    struct QuoteDecision {
        let mark: Character
        var edit: PairEdit? = nil
    }

    /// Reconstruct only the currently open outer pair in this paragraph.
    /// This also works after a click or an edit invalidated the typing buffer.
    static func decision(after prefix: String, russian: Bool) -> QuoteDecision {
        var state = QuoteContext()
        var start: String.Index?
        var nested = false
        for index in prefix.indices {
            let wasOpen = state.depth > 0 || state.straight
            state.consume(prefix[index])
            if state.depth == 0 && !state.straight {
                start = nil
            } else if !wasOpen {
                start = index
                nested = false
            } else if state.depth > 1 { nested = true }
        }
        let mark = state.mark(russian: russian)
        let unchanged = QuoteDecision(mark: mark)
        guard let start, !nested, !state.technical.isProtected,
              (state.straight || mark == "»"), prefix.last?.isWhitespace == false else { return unchanged }
        let body = prefix[prefix.index(after: start)...]
        guard !body.isEmpty, !unsafe(String(body)),
              !body.contains(where: { "«»„“\"`".contains($0) }) else { return unchanged }
        let cyrillic = body.contains { ("А"..."я").contains($0) || $0 == "ё" || $0 == "Ё" }
        let latin = body.contains { $0.isASCII && $0.isLetter }
        guard cyrillic != latin, cyrillic == state.straight else { return unchanged }
        if latin && russianLead(in: prefix[..<start]) { return unchanged }
        let result = cyrillic ? "«" + body + "»" : "\"" + body + "\""
        return QuoteDecision(mark: mark, edit: PairEdit(source: String(prefix[start...]), result: String(result)))
    }

    // A title embedded in Russian prose keeps its guillemets. A prior
    // completed quotation or sentence is independent of the next title.
    static func russianLead(in prefix: Substring) -> Bool {
        for c in prefix.reversed() {
            if ".!?»“\"\n".contains(c) { break }
            if c.isLetter { return ("А"..."я").contains(c) || c == "ё" || c == "Ё" }
        }
        return false
    }

    static func quote(after prefix: String, russian: Bool) -> Character {
        decision(after: prefix, russian: russian).mark
    }

    static func quoted(_ text: String) -> String {
        var state = QuoteContext()
        var result = ""
        for index in text.indices {
            var c = text[index]
            if c == "\"", !state.technical.isProtected {
                // In selections we can also inspect the first quoted word.
                var lookahead = QuoteContext()
                for next in text[text.index(after: index)...].prefix(while: { !$0.isWhitespace && $0 != "\"" }) {
                    lookahead.consume(next)
                }
                lookahead.finishWord()
                state.finishWord()
                c = state.mark(russian: (state.balance == 0 ? lookahead.balance : state.balance) > 0)
            }
            state.consume(c)
            result.append(c)
        }
        return result
    }

    static func substitution(_ tail: String, dashes: Bool, ellipsis: Bool) -> (Int, String)? {
        let r = Array(tail.suffix(4))
        guard r.count >= 3 else { return nil }
        let a = r[r.count-3], b = r[r.count-2], c = r[r.count-1]
        if ellipsis && tail.hasSuffix("...") && (r.count == 3 || (!r[0].isNumber && r[0] != ".")) {
            return (2, "…")
        }
        if dashes && b == "-" {
            if a.isNumber && c.isNumber { return (1, "–" + String(c)) }
            if a == " " && c == " " { return (1, "— ") }
        }
        return nil
    }
}


extension Typography.PairEdit {
    func verifiedRange(in value: NSString, sameField: Bool, originalCaret: Int,
                       caret: Int, selectionLength: Int) -> NSRange? {
        guard sameField, selectionLength == 0, caret == originalCaret else { return nil }
        return WordEdit.range(in: value, selection: NSRange(location: caret, length: 0),
                              expected: source, allowCompletion: false)
    }
}
