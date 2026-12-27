import Carbon
import Foundation

@main
struct EngineTests {
    static func main() throws {
        let c = try Classifier()
        // Letter-key table from the real enabled EN/RU layouts: keycodes whose
        // EN rendering is punctuation and whose RU rendering is a letter.
        var enData: CFData?
        var ruData: CFData?
        if let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] {
            for source in list {
                guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
                      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
                let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
                if id.lowercased().contains("russian") { ruData = data }
                if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" { enData = data }
            }
        }
        precondition(enData != nil && ruData != nil, "needs EN and RU layouts enabled")
        let table = Classifier.buildLetterKeyTable(en: enData, ru: ruData)
        precondition(table["\""] == "Э" && table["'"] == "э", "kc39")
        precondition(table["["] == "х" && table["{"] == "Х", "kc33")
        precondition(table["]"] == "ъ" && table["}"] == "Ъ", "kc30")
        precondition(table[";"] == "ж" && table[":"] == "Ж", "kc41")
        precondition(table[","] == "б" && table["<"] == "Б", "kc43")
        precondition(table["."] == "ю" && table[">"] == "Ю", "kc47")
        precondition(table["\\"] == "ё" && table["|"] == "Ё", "kc42")
        precondition(table["n"] == nil && table["5"] == nil && table["-"] == nil, "letters, digits, dash stay out")
        c.letterKeyTable = table
        // Task 1.2a: whole-token RU readings of blind-typed leading-key tokens.
        precondition(c.leadingKeyWord("\"nj", current: .en) == "Это")
        precondition(c.leadingKeyWord("'nj", current: .en) == "это")
        precondition(c.leadingKeyWord(";t", current: .en) == "же")
        precondition(c.leadingKeyWord(",skj", current: .en) == "было")
        precondition(c.leadingKeyWord(".kz", current: .en) == "юля")
        precondition(c.leadingKeyWord("[jxe", current: .en) == "хочу")
        // Shift overlaps are allowed only with strong lexical support.
        precondition(c.leadingKeyWord("\"Nj", current: .en) == "Это")
        precondition(c.leadingKeyWord("\"Hello", current: .en) == nil)
        precondition(c.leadingKeyWord("\"NJ", current: .en) == nil)
        // Not a lexicon word / no letter-key lead / wrong current layout.
        precondition(c.leadingKeyWord(".ru", current: .en) == nil)
        precondition(c.leadingKeyWord(".lz", current: .en) == nil)  // юдя — not a word
        precondition(c.leadingKeyWord("nj", current: .en) == nil)
        precondition(c.leadingKeyWord("'nj", current: .ru) == nil)
        let id = "linotype.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        var date = Date()
        defaults.set(true, forKey: "verboseLogging")
        let settings = SettingsStore(defaults: defaults, now: { date })
        #if DEBUG
        settings.diagnosticLogging = true
        precondition(!settings.verboseLogging)
        settings.verboseLogging = true
        precondition(settings.verboseLogging && !SettingsStore(defaults: defaults).verboseLogging)
        date.addTimeInterval(600)
        precondition(!settings.verboseLogging)
        settings.verboseLogging = true
        settings.diagnosticLogging = false
        precondition(!settings.verboseLogging)
        #else
        defaults.set(true, forKey: "diagnosticLogging")
        precondition(!settings.diagnosticLogging)
        #endif
        let originalDate = date
        settings.keystrokesSaved = 236
        precondition(settings.lastSevenDays.allSatisfy { $0.count == nil })
        settings.recordSavings(4, target: .en)
        precondition(settings.estimatedSecondsSaved == 60)
        date = Calendar.current.date(byAdding: .day, value: 2, to: date)!
        settings.recordSavings(2, target: .ru)
        precondition(settings.lastSevenDays.compactMap(\.count) == [1, 0, 1])
        date = Calendar.current.date(byAdding: .day, value: 5, to: date)!
        settings.recordSavings(3, target: .ru)
        precondition(settings.lastSevenDays.compactMap(\.count) == [0, 1, 0, 0, 0, 0, 1])
        settings.resetStatistics()
        precondition(settings.estimatedSecondsSaved == 0 && settings.lastSevenDays.allSatisfy { $0.count == nil })
        let manual = settings.recordSavings(8, target: .ru)
        precondition(settings.estimatedSecondsSaved == 2 && settings.switchesEnToRu == 1)
        let cost = SettingsStore.formattingCost("Это еще один пример...", "Это ещё один пример…")
        precondition(cost == 4)
        let typography = settings.recordSavings(cost)
        precondition(settings.estimatedSecondsSaved == 3 && settings.typographyCount == 1)
        settings.reverse(typography)
        precondition(settings.lastSevenDays.last?.count == 1 && settings.keystrokesSaved == 8)
        settings.resetStatistics()
        settings.recordSavings(1)
        settings.reverse(manual)
        precondition(settings.keystrokesSaved == 1)
        settings.resetStatistics()
        settings.keystrokesSaved = 120
        for _ in 0..<39 { settings.sampleTypingInterval(0.5) }
        for invalid in [0.0, 0.01, 1.6, 60, Double.nan] { settings.sampleTypingInterval(invalid) }
        precondition(settings.charactersPerMinute == nil && settings.estimatedSecondsSaved == 30)
        settings.sampleTypingInterval(0.5)
        precondition(settings.charactersPerMinute == 120 && settings.estimatedSecondsSaved == 60)
        precondition(SettingsStore(defaults: defaults).charactersPerMinute == 120)
        settings.resetStatistics()
        precondition(settings.charactersPerMinute == nil && SettingsStore(defaults: defaults).charactersPerMinute == nil)
        date = originalDate
        let prefs = Personalization(defaults: defaults, now: { date })
        let alias = "vexlyn"
        let alt = c.correct(word: alias, targetLayout: .ru)
        precondition(c.latinKey(alt, current: .ru) == alias)
        for n in 1...2 {
            prefs.feedback(latin: alias, prefer: .en, previous: nil, app: "tests", undo: false)
            precondition((prefs.preference(alias, previous: nil) == .en) == (n == 2))
        }
        let reloaded = Personalization(defaults: defaults, now: { date })
        precondition(reloaded.preference(alias, previous: nil) == .en)
        precondition(reloaded.protectPrefix("vexl", current: .en))
        for _ in 1...2 {
            prefs.feedback(latin: alias, prefer: .ru, previous: "фраза", app: "tests", undo: true)
        }
        precondition(prefs.preference(alias, previous: "фраза") == .ru)
        precondition(prefs.preference(alias, previous: "другая") == .en)
        let stored = String(decoding: defaults.data(forKey: "preferencesV2")!, as: UTF8.self)
        precondition(!stored.contains(alias) && !stored.contains("фраза") && !stored.contains("tests"))
        date.addTimeInterval(91*86400)
        precondition(prefs.preference(alias, previous: nil) == nil)
        prefs.reset()
        precondition(defaults.data(forKey: "preferencesV2") == nil)
        let policy = TypingPolicy()
        for w in ["будет", "более", "также", "хорошо", "хочу", "жизнь", "любовь", "привет", "пожалуйста", "больше", "проект", "протестировал"] {
            let raw = c.correct(word: w, targetLayout: .en)
            for suffix in ["", ",", "."] {
                let d = c.decision(raw + suffix, current: .en, policy: policy, base: 0.85)
                precondition(d?.switchLayout == true && d?.output == w + suffix, w + suffix)
            }
        }
        for word in ["hello,", "don't", "it's", "example.com", "foo.bar", "hello...", "can't", "Mr.", "word;", "test@example.com"] {
            precondition(c.decision(word, current:.en, policy: policy, base:0.85)?.switchLayout != true, word)
        }
        for w in ["python", "github", "figma", "chatgpt", "codex", "swift", "javascript", "docker"] {
            let raw = c.correct(word:w, targetLayout:.ru)
            let d = c.decision(raw, current:.ru, policy:policy, base:0.85)
            precondition(d?.output == w && d?.switchLayout == true, w)
            precondition(c.decision(w, current:.en, policy:policy, base:0.85)?.switchLayout != true)
        }
        precondition(c.decision(alt, current:.ru, policy:policy, base:0.85, preference:.en)?.switchLayout == true)
        precondition(c.decision(alias, current:.en, policy:policy, base:0.85, preference:.en)?.switchLayout == false)
        // Task 4.2: the WORD log line reports the classifier's own verdict.
        let ghbdtn = c.decision("ghbdtn", current:.en, policy:policy, base:0.85)!
        precondition(ghbdtn.modelLanguage == .ru)
        precondition(ghbdtn.evidence == "supported" || ghbdtn.evidence == "model", ghbdtn.evidence)
        // A lexicon-native EN token keeps its layout and still reports what the
        // model voted (visible in the WORD log line).
        let native = c.decision("nj", current:.en, policy:policy, base:0.85)!
        precondition(!native.switchLayout)
        print("Personalization, technical terms and punctuation passed")
    }
}
