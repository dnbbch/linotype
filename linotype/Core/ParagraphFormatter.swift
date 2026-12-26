import Foundation

/// AX positions are UTF-16 offsets, including when emoji precede the caret.
struct ReviewParagraph: Equatable {
    let text: String
    let range: NSRange
    let caret: Int

    init?(_ value: NSString, selection: NSRange) {
        guard selection.length == 0, WordEdit.valid(selection, in: value) else { return nil }
        var start = 0, end = 0
        value.getParagraphStart(&start, end: nil, contentsEnd: &end, for: selection)
        guard start <= selection.location, selection.location <= end, end > start,
              end - start <= 8192 else { return nil }
        range = NSRange(location: start, length: end - start)
        text = value.substring(with: range)
        caret = selection.location
    }

    /// Keep the caret after the same visible content when spaces or punctuation shrink.
    func mappedCaret(in result: String) -> Int {
        let local = caret - range.location
        if local == range.length { return range.location + result.utf16.count }
        let source = text as NSString
        let target = result as NSString
        var i = 0, j = 0
        while i < local && j < target.length {
            if source.character(at: i) == 32 && target.character(at: j) != 32 && target.character(at: j) != 160 {
                i += 1
                continue
            }
            if target.character(at: j) == 0x2026 && source.character(at: i) == 46 { i += 2 }
            i += 1
            j += 1
        }
        return range.location + j
    }
}

struct ParagraphFormatter {
    struct Rules {
        let quotes, dashes, ellipsis, yo, spacing: Bool
        init(_ settings: SettingsStore) {
            quotes = settings.smartQuotes
            dashes = settings.smartDashes
            ellipsis = settings.smartEllipsis
            yo = settings.smartYo
            spacing = settings.reviewSpacing
        }
    }

    private let yoficator = Yoficator()

    // Keep technical fragments opaque to all rules, including the ё dictionary.
    private static let protected = try! NSRegularExpression(pattern:
        #"\x60[^\x60]*\x60|(?:https?://|www\.)[^\s«»"]+|[\w.+-]+@[\w.-]+|\b[A-Za-z_]\w*\s*\([^()]*\)|(?:\d{2,4}-){2}\d{1,4}|(?<!\d)\+?\d{1,3}[- ]\d{3}[- ]\d{3}[- ]\d{2}[- ]\d{2}(?!\d)"#)
    private static let words = try! NSRegularExpression(pattern: #"(?<![\w])[А-Яа-яЁё]+(?![\w])"#)

    func format(_ text: String, rules: Rules) -> String {
        guard !text.contains("\u{FFFC}"), !text.hasPrefix("    "), !text.contains("\t"),
              !text.contains(where: { "{}=<>\\".contains($0) }),
              !text.contains("::"), !text.contains("\u{60}\u{60}\u{60}") else { return text }
        let input = text as NSString
        let range = NSRange(location: 0, length: input.length)
        let fragments = Self.protected.matches(in: text, range: range).map { input.substring(with: $0.range) }
        var result = Self.protected.stringByReplacingMatches(in: text, range: range, withTemplate: "\u{FFFC}")
        if rules.quotes {
            result = result.replacingOccurrences(of: #"“([^“”\n]+)”"#, with: "\"$1\"", options: .regularExpression)
            result = Typography.quoted(result)
        }
        if rules.yo {
            let buffer = NSMutableString(string: result)
            for match in Self.words.matches(in: result, range: NSRange(location: 0, length: buffer.length)).reversed() {
                if let corrected = yoficator.yoify(buffer.substring(with: match.range)) {
                    buffer.replaceCharacters(in: match.range, with: corrected)
                }
            }
            result = buffer as String
        }
        func replace(_ pattern: String, _ replacement: String) {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        if rules.ellipsis { replace(#"(?<!\.)\.{3}(?![.\d])"#, "…") }
        if rules.dashes {
            replace(#"(?<![\w.\-])(\d+)-(\d+)(?![\w\-]|\.\d)"#, "$1–$2")
            replace(#"(?<=\d) - (?=\d)"#, " − ")
            replace(#"(?<![\w./-])-(?=\d)"#, "−")
            replace(#"(?<= )-(?= )"#, "—")
        }
        if rules.spacing {
            replace(#"(?<=\S) {2,}(?=\S)"#, " ")
            replace(#"(?<=\S) +(?=[,!?;:…])"#, "")
            replace(#"(?<=\d) (?=(?:кг|км|мм|см|м|г|мл|руб|мин|°C|°С)\b)"#, "\u{00A0}")
            replace(#"(?i)(?<!\w)(в|к|с|у|о|и|а|на|по|за|из|от|до) (?=[а-яёА-ЯЁ])"#, "$1\u{00A0}")
        }
        if fragments.isEmpty { return result }
        let pieces = result.components(separatedBy: "\u{FFFC}")
        guard pieces.count == fragments.count + 1 else { return text }
        var restored = pieces[0]
        for (index, fragment) in fragments.enumerated() { restored += fragment + pieces[index + 1] }
        return restored
    }
}
