import Carbon
import CoreML
import Foundation

enum Language: String, CaseIterable {
    case ru = "__label__ru"
    case en = "__label__en"

    var opposite: Language { self == .ru ? .en : .ru }

    /// Label shown in the HUD.
    var hudLabel: String { self == .ru ? "РУ" : "EN" }

    /// Short tag for logs.
    var short: String { self == .ru ? "ru" : "en" }
}

// QWERTY ↔ ЙЦУКЕН physical-key mapping.
private let ruToEn: [Character: Character] = [
    "й":"q","ц":"w","у":"e","к":"r","е":"t","н":"y","г":"u","ш":"i","щ":"o","з":"p",
    "х":"[","ъ":"]","ф":"a","ы":"s","в":"d","а":"f","п":"g","р":"h","о":"j","л":"k",
    "д":"l","ж":";","э":"'","я":"z","ч":"x","с":"c","м":"v","и":"b","т":"n","ь":"m",
    "б":",","ю":".","ё":"`",
    "Й":"Q","Ц":"W","У":"E","К":"R","Е":"T","Н":"Y","Г":"U","Ш":"I","Щ":"O","З":"P",
    "Х":"{","Ъ":"}","Ф":"A","Ы":"S","В":"D","А":"F","П":"G","Р":"H","О":"J","Л":"K",
    "Д":"L","Ж":":","Э":"\"","Я":"Z","Ч":"X","С":"C","М":"V","И":"B","Т":"N","Ь":"M",
    "Б":"<","Ю":">","Ё":"~",
]

private let enToRu: [Character: Character] = {
    var dict = [Character: Character]()
    for (ru, en) in ruToEn { dict[en] = ru }
    return dict
}()

/// CoreML wrapper that classifies a word as ru/en from character n-grams.
final class Classifier {

    private let model: LinotypeModel
    private let ngramIndex: [String: Int]
    private let featureCount: Int
    private let minN: Int
    private let maxN: Int

    // Reused across classifications: allocating and zero-filling the full vector
    // per word dwarfs the actual feature work, so only the indices set by the
    // previous word are cleared.
    private let features: MLMultiArray
    private var lastIndices: [Int] = []

    init() throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.model = try LinotypeModel(configuration: config)

        guard let vocabURL = Bundle.main.url(forResource: "vocab", withExtension: "json"),
              let data = try? Data(contentsOf: vocabURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ngrams = json["ngrams"] as? [String] else {
            throw ClassifierError.vocabularyNotFound
        }

        var index = [String: Int](minimumCapacity: ngrams.count)
        for (i, ng) in ngrams.enumerated() { index[ng] = i }
        self.ngramIndex = index
        self.featureCount = ngrams.count

        let range = (json["ngram_range"] as? [Int]) ?? [2, 4]
        self.minN = range.first ?? 2
        self.maxN = range.count > 1 ? range[1] : 4

        // MLMultiArray memory is not guaranteed zeroed — fill once here.
        let array = try MLMultiArray(shape: [NSNumber(value: ngrams.count)], dataType: .float32)
        let ptr = UnsafeMutablePointer<Float32>(OpaquePointer(array.dataPointer))
        for i in 0..<ngrams.count { ptr[i] = 0 }
        self.features = array
    }

    // Bound lifetime and memory of predictions on the main event loop.
    private var predictions: [String: (Language, Double)] = [:]

    /// Classifies a word, returning its language and confidence in 0...1.
    func classify(word: String) throws -> (Language, Double) {
        let key = word.lowercased()
        if let hit = predictions[key] { return hit }
        let features = buildFeatures(word: key)
        let output = try model.prediction(input: LinotypeModelInput(features: features))
        let label = output.classLabel
        let lang: Language = label == Language.ru.rawValue ? .ru : .en
        let confidence = output.labelProbabilities[label] ?? 0.5
        if predictions.count >= 256 { predictions.removeAll(keepingCapacity: true) }
        predictions[key] = (lang, confidence)
        return (lang, confidence)
    }

    /// Re-types a word through the opposite layout's key mapping.
    func correct(word: String, targetLayout: Language) -> String {
        let table: [Character: Character] = targetLayout == .en ? ruToEn : enToRu
        return String(word.map { table[$0] ?? $0 })
    }

    private let lexicon = LayoutLexicon.shared
    private static let terms: Set<String> = Set("""
    python javascript typescript kotlin swift rust ruby java php node react angular vue docker kubernetes git github gitlab bitbucket linux ubuntu android ios macos windows xcode vscode terminal sublime notion obsidian slack telegram figma sketch illustrator photoshop adobe spotify discord chrome safari firefox youtube instagram whatsapp gmail google apple microsoft openai chatgpt codex claude cursor copilot linotype blender aftereffects airtable postgresql sqlite mysql redis html json css sql markdown swiftui webkit firebase vercel supabase api backend frontend server client deploy commit branch pull request design layout render animation motion macbook iphone ipad icloud spotlight finder settings notes
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    private static let termPrefixes = Set(terms.flatMap { term in
        (4...7).map { String(term.prefix($0)) }
    })

    func latinKey(_ word: String, current: Language) -> String {
        current == .en ? word : correct(word: word, targetLayout: .en)
    }


    func earlyCorrection(_ word: String, current: Language, minimum: Double,
                         policy: TypingPolicy = TypingPolicy()) -> String? {
        guard (4...7).contains(word.count), policy.canTryEarly, policy.permits(word),
              TypingPolicy.script(word) == current else { return nil }
        let target = current.opposite
        let result = correct(word: word, targetLayout: target)
        // Do not race a plausible native word, even if its other interpretation is common.
        guard !Self.termPrefixes.contains(word.lowercased()), lexicon.support(word) == 0, lexicon.support(result) >= 15,
              !lexicon.contains(word), result.allSatisfy({ $0.isLetter }),
              lexicon.contains(result) || !lexicon.plausibleTransposition(word, prefix: true) else { return nil }
        let required = max(minimum, policy.earlyThreshold(target))
        for part in [String(word.dropLast()), word] {
            guard let (language, score) = try? classify(word: part),
                  language == target, score >= required else { return nil }
        }
        return result
    }

    struct Decision {
        let trusted: Bool
        let output: String
        let confidence: Double
        let threshold: Double
        let switchLayout: Bool
        let stem: String
        let suffix: String
        /// What the n-gram model itself voted — the classifier's language, as
        /// opposed to the target layout the decision would switch to.
        let modelLanguage: Language
        /// What made the call: preference | technical | supported | model |
        /// lexicon | none. Surfaced in the verbose WORD log.
        let evidence: String
    }

    // MARK: - Letter-key words (leading «клавиша-буква»)

    /// EN symbol → RU letter for the dual keys (э х ж б ю ъ ё): keycodes whose
    /// EN rendering is punctuation or a symbol while the RU rendering is a
    /// letter. Built from the real UCKeyTranslate tables of the user's enabled
    /// EN and RU sources; never hardcoded, because third-party layouts move
    /// these keys.
    static func buildLetterKeyTable(en: CFData?, ru: CFData?) -> [Character: Character] {
        guard let en, let ru else { return [:] }
        func row(_ data: CFData) -> [Character] {
            let layout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
            var chars: [Character] = []
            chars.reserveCapacity(256)
            for keyCode in 0...127 {
                for shift in [false, true] {
                    var deadKeyState: UInt32 = 0
                    var units = [UniChar](repeating: 0, count: 4)
                    var length = 0
                    let status = UCKeyTranslate(layout, CGKeyCode(keyCode), UInt16(kUCKeyActionDown),
                                                shift ? 2 : 0, UInt32(LMGetKbdType()),
                                                UInt32(kUCKeyTranslateNoDeadKeysBit),
                                                &deadKeyState, 4, &length, &units)
                    chars.append(status == noErr && length == 1
                        ? String(utf16CodeUnits: units, count: 1).first ?? "\0" : "\0")
                }
            }
            return chars
        }
        let enChars = row(en), ruChars = row(ru)
        var table = [Character: Character]()
        for i in 0..<min(enChars.count, ruChars.count) {
            let enChar = enChars[i], ruChar = ruChars[i]
            guard enChar != "\0", ruChar != "\0", !enChar.isLetter, !enChar.isNumber, ruChar.isLetter
            else { continue }
            table[enChar] = ruChar
        }
        return table
    }

    /// Wired by the app from the user's actual layouts; empty in environments
    /// that never installed it (then every leadingKeyWord query declines).
    var letterKeyTable: [Character: Character] = [:]

    /// Require lexical evidence for the entire dual-key word. Shift can
    /// overlap the next key after an uppercase Cyrillic opener. Only accept
    /// that overlap when the Russian reading strongly dominates.
    func leadingKeyWord(_ token: String, current: Language) -> String? {
        guard current == .en, token.count >= 2,
              let lead = token.first, let ruLetter = letterKeyTable[lead] else { return nil }
        let tail = token.dropFirst()
        guard tail.allSatisfy({ $0.isASCII && $0.isLetter }),
              !tail.dropFirst().contains(where: { $0.isUppercase }) else { return nil }
        let candidate = String(ruLetter) + correct(word: tail.lowercased(), targetLayout: .ru)
        if tail.first?.isUppercase == true {
            // Require two orders of magnitude of evidence before overriding
            // a capitalized (possibly quoted) English name.
            guard ruLetter.isUppercase,
                  lexicon.frequency(candidate) >= 100 * max(1, lexicon.frequency(String(tail))) else { return nil }
        }
        // Minimum corpus frequency or supporting prefix count for rare forms.
        guard lexicon.contains(candidate),
              lexicon.frequency(candidate) >= 7 || lexicon.support(String(candidate.prefix(4))) >= 15
        else { return nil }
        return candidate
    }

    /// Prefer a literal mark when both readings are known words.
    func splitToken(_ raw: String, current: Language) -> (word: String, suffix: String) {
        let target = current.opposite
        var token = raw
        var suffix = ""
        while let last = token.last, ".,;".contains(last) {
            let shorter = String(token.dropLast())
            if current == .en, lexicon.contains(correct(word: token, targetLayout: target)),
               !lexicon.contains(correct(word: shorter, targetLayout: target)),
               !lexicon.contains(shorter) { break }
            suffix.insert(token.removeLast(), at: suffix.startIndex)
        }
        return (token, suffix)
    }

    /// Embedded punctuation must have lexical evidence on the opposite layout.
    func decision(_ raw: String, current: Language, policy: TypingPolicy, base: Double, preference: Language? = nil, bias: Double = 0) -> Decision? {
        guard policy.permits(raw), TypingPolicy.script(raw) == current else { return nil }
        let target = current.opposite
        let (token, suffix) = splitToken(raw, current: current)
        guard token.count >= 2 else { return nil }
        let stem = correct(word: token, targetLayout: target)
        let ambiguous = token.contains { !$0.isLetter }
        if ambiguous && preference != target {
            guard current == .en, lexicon.contains(stem) ||
                    (token.count >= 5 && lexicon.support(String(stem.prefix(4))) >= 15) else { return nil }
        }
        guard let (lang, score) = try? classify(word: token) else { return nil }
        let threshold = policy.threshold(base: base + bias, length: token.count, target: target)
        let known = lexicon.contains(stem)
        let native = lexicon.contains(token) || Self.terms.contains(token.lowercased())
        let technical = target == .en && Self.terms.contains(stem.lowercased()) && token.count >= 3
        let modelVote = lang == target && score >= threshold
        let supported = known && token.count >= 5 && lang == target && score >= 0.72
        let inferred = !native && (technical || supported || modelVote || (ambiguous && known && token.count >= 4))
            && (technical || known || !lexicon.plausibleTransposition(token, prefix: false))
        let switchLayout = preference.map { $0 == target } ?? inferred
        let evidence: String
        if preference != nil { evidence = "preference" }
        else if technical { evidence = "technical" }
        else if supported { evidence = "supported" }
        else if modelVote { evidence = "model" }
        else if ambiguous && known && token.count >= 4 { evidence = "lexicon" }
        else { evidence = "none" }
        return Decision(trusted: technical || known || preference == target, output: stem + suffix, confidence: score, threshold: threshold,
                        switchLayout: switchLayout, stem: stem, suffix: suffix,
                        modelLanguage: lang, evidence: evidence)
    }

    func russianPrefix(_ letter: String, confidence: Double) -> String? {
        guard confidence >= 0.90, letter.count == 1, let key = letter.first,
              key.isASCII, key.isLetter else { return nil }
        let result = correct(word: letter, targetLayout: .ru)
        return ["я", "в", "с", "к", "и", "а", "о", "у"].contains(result.lowercased()) ? result : nil
    }

    /// Converts selected text to the opposite layout, picking the direction from
    /// the dominant script (Cyrillic → en, Latin → ru).
    func flip(_ text: String) -> String {
        var cyr = 0, lat = 0
        for u in text.unicodeScalars {
            if (0x0410...0x044F).contains(u.value) || u.value == 0x0401 || u.value == 0x0451 {
                cyr += 1
            } else if (0x41...0x5A).contains(u.value) || (0x61...0x7A).contains(u.value) {
                lat += 1
            }
        }
        guard cyr + lat > 0 else { return text }
        return correct(word: text, targetLayout: cyr >= lat ? .en : .ru)
    }

    /// Mirrors sklearn CountVectorizer's char_wb n-grams: pad the word with
    /// spaces, then slide windows of length minN...maxN. Must stay byte-identical
    /// to the training-time vectorizer.
    private func buildFeatures(word: String) -> MLMultiArray {
        let ptr = UnsafeMutablePointer<Float32>(OpaquePointer(features.dataPointer))
        for i in lastIndices { ptr[i] = 0 }
        lastIndices.removeAll(keepingCapacity: true)
        let padded = Array(" " + word + " ")
        for n in minN...maxN {
            let width = min(n, padded.count)
            for offset in 0...(padded.count - width) {
                let gram = String(padded[offset..<(offset + width)])
                guard let i = ngramIndex[gram], ptr[i] == 0 else { continue }
                ptr[i] = 1
                lastIndices.append(i)
            }
            if width == padded.count { break }
        }
        return features
    }
}

enum ClassifierError: LocalizedError {
    case vocabularyNotFound

    var errorDescription: String? {
        "vocab.json не найден в бандле приложения. Запустите train_model.py."
    }
}

/// Frequencies only. No sentences, accounts or diagnostic logs are used.
private final class LayoutLexicon {
    static let shared = LayoutLexicon()
    private var words = Set<String>()
    private var prefixes = [String: Int]()
    private var frequencies = [String: Int]()

    private init() {
        guard let url = Bundle.main.url(forResource: "lexicon", withExtension: "tsv"),
              let data = try? String(contentsOf: url, encoding: .utf8) else { return }
        words.reserveCapacity(140_000)
        frequencies.reserveCapacity(140_000)
        for line in data.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 2, let count = Int(fields[1]) else { continue }
            let word = String(fields[0])
            words.insert(word)
            frequencies[word] = count
            var prefix = ""
            for ch in word.prefix(7) {
                prefix.append(ch)
                if prefix.count >= 4 { prefixes[prefix, default: 0] += count }
            }
        }
    }

    // A common adjacent-key ordering mistake can look like a high-confidence
    // layout error. Only consider this veto when the target word is unfamiliar.
    func plausibleTransposition(_ word: String, prefix: Bool) -> Bool {
        guard (3...15).contains(word.count), word.allSatisfy({ $0.isLetter }) else { return false }
        var chars = Array(word.lowercased())
        for i in 1..<chars.count where chars[i] != chars[i-1] {
            chars.swapAt(i-1, i)
            let candidate = String(chars)
            if words.contains(candidate) || (prefix && (prefixes[candidate] ?? 0) >= 15) { return true }
            chars.swapAt(i-1, i)
        }
        return false
    }

    func contains(_ word: String) -> Bool { words.contains(word.lowercased()) }
    func support(_ prefix: String) -> Int { prefixes[prefix.lowercased()] ?? 0 }
    func frequency(_ word: String) -> Int { frequencies[word.lowercased()] ?? 0 }
}

/// Tracks a whitespace-delimited token independently of the shorter words
/// used for manual conversion. It never needs to retain URLs or paths.
struct TypingPolicy {
    private(set) var protectedToken = false
    private var locked = false
    private var edited = false
    var canTryEarly: Bool { !edited && !locked && !protectedToken }
    private(set) var earlySource: String?
    mutating func markEdited() {
        edited = true
        earlySource = nil
    }
    private(set) var history: [Language] = []

    // Physical keys for б ю ж э х ъ ё may occur anywhere in a Russian word.
    private static let dualKeys: Set<Character> = Set(",.;'[]`")
    private static let boundaries: Set<Character> = Set(" !?:(){}\"/\\-=+*&^%$#@")
    static func isBoundary(_ char: Character) -> Bool {
        char.isWhitespace || boundaries.contains(char)
    }

    mutating func observe(_ char: Character) {
        if "@/:\\_#=+*&%$<>{}|~".contains(char) || char.isNumber {
            protectedToken = true
        }
    }

    static func script(_ word: String) -> Language? {
        var result: Language?
        var body = word[...]
        if let first = word.first, !first.isASCII {
            while let last = body.last, ".,;".contains(last) { body.removeLast() }
        }
        for u in body.unicodeScalars {
            let next: Language
            switch u.value {
            case 65...90, 97...122: next = .en
            case 1040...1103, 1025, 1105: next = .ru
            default:
                guard dualKeys.contains(Character(String(u))) else { return nil }
                next = .en
            }
            if let result, result != next { return nil }
            result = next
        }
        return result
    }

    private static let techWords = ["http", "https", "www", "localhost", "ftp", "ssh", "git", "npm", "sudo",
                 "func", "var", "let", "const", "class", "import", "return"]

    func permits(_ word: String) -> Bool {
        guard !locked, !protectedToken, word.utf8.count <= 96,
              Self.script(word) != nil, !word.dropFirst().contains(where: { $0.isUppercase })
        else { return false }
        return !Self.techWords.contains(word.lowercased())
    }

    /// Why `permits` rejects a word, for the verbose skip log. Mirrors the
    /// `permits` checks in the same order, so the reported reason is the one
    /// that actually fired.
    func permitRejection(_ word: String) -> String? {
        if locked { return "locked" }
        if protectedToken { return "protectedToken" }
        if word.utf8.count > 96 { return "too-long" }
        if Self.script(word) == nil { return "mixed-script" }
        if word.dropFirst().contains(where: { $0.isUppercase }) { return "inner-uppercase" }
        if Self.techWords.contains(word.lowercased()) { return "tech-word" }
        return nil
    }

    mutating func lockWord(earlySource: String? = nil) {
        locked = true
        self.earlySource = earlySource
    }

    func threshold(base: Double, length: Int, target: Language) -> Double {
        let floor = length <= 2 ? 0.90 : length <= 4 ? 0.82 : 0.70
        let adjustment = length <= 2 ? 0.08 : length <= 4 ? 0.03 : length >= 7 ? -0.02 : 0
        return min(0.99, max(floor, base + adjustment + contextAdjustment(target)))
    }

    mutating func finish(word: String, separator: Character) {
        defer {
            locked = false
            edited = false
            earlySource = nil
        }
        if separator.isWhitespace {
            if word.last == "." { history.removeAll(); protectedToken = false; return }
            if protectedToken { history.removeAll() }
            else if word.count >= 2, let script = Self.script(word) {
                history.append(script)
                if history.count > 5 { history.removeFirst() }
            }
            protectedToken = false
        } else if ".!?;".contains(separator) {
            history.removeAll()
            if separator == "." { protectedToken = true }
        }
    }

    func earlyThreshold(_ target: Language) -> Double {
        min(0.999, max(0.99, 0.99 + contextAdjustment(target) / 5))
    }

    // Only a clear majority in a phrase influences the next decision.
    private func contextAdjustment(_ target: Language) -> Double {
        guard history.count >= 3 else { return 0 }
        let votes = history.filter { $0 == target }.count
        if votes * 4 >= history.count * 3 { return -0.04 }
        if (history.count - votes) * 4 >= history.count * 3 { return 0.04 }
        return 0
    }
}
