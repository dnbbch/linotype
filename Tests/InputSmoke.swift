import Cocoa
import Carbon

// Only synthetic key events are passed to this harness. No global tap is installed.
enum InputPrivacy { static var secure = false }

let suite = "Linotype.InputTests." + UUID().uuidString
let isolatedDefaults = UserDefaults(suiteName: suite)!

final class SwitchHUD {
    var suppressed = false
    func dismiss() {}
    weak var statusItem: NSStatusItem?
    func show(_ text: String) {}
}

// Physical US-QWERTY keycodes (Apple virtual key codes).
let keycodes: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8,
    "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
    "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45,
    "m": 46, "'": 39, "[": 33, "]": 30, ";": 41, ",": 43, ".": 47, "/": 44,
    "-": 27, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
    "8": 28, "9": 25, "0": 29, " ": 49,
]

// ЙЦУКЕН letter → QWERTY key identity. Fixture copy of the physical mapping
// (Classifier keeps its own private table for text conversion).
let ruKeys: [Character: Character] = [
    "й":"q","ц":"w","у":"e","к":"r","е":"t","н":"y","г":"u","ш":"i","щ":"o","з":"p",
    "х":"[","ъ":"]","ф":"a","ы":"s","в":"d","а":"f","п":"g","р":"h","о":"j","л":"k",
    "д":"l","ж":";","э":"'","я":"z","ч":"x","с":"c","м":"v","и":"b","т":"n","ь":"m",
    "Й":"Q","Ц":"W","У":"E","К":"R","Е":"T","Н":"Y","Г":"U","Ш":"I","Щ":"O","З":"P",
    "Х":"[","Ъ":"]","Ф":"A","Ы":"S","В":"D","А":"F","П":"G","Р":"H","О":"J","Л":"K",
    "Д":"L","Ж":";","Э":"'","Я":"Z","Ч":"X","С":"C","М":"V","И":"B","Т":"N","Ь":"M",
]

// Real UCKeyTranslate tables, read once from the enabled input sources.
var russianData: CFData?
var englishData: CFData?

func translate(_ data: CFData, event: CGEvent) -> Character? {
    let keyLayout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
    let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    var modifiers: UInt32 = 0
    if event.flags.contains(.maskShift) { modifiers |= 0x02 }
    if event.flags.contains(.maskAlphaShift) { modifiers |= 0x04 }
    var deadKeyState: UInt32 = 0
    var chars = [UniChar](repeating: 0, count: 4)
    var length = 0
    let status = UCKeyTranslate(keyLayout, keyCode, UInt16(kUCKeyActionDown), modifiers,
                                UInt32(LMGetKbdType()), UInt32(kUCKeyTranslateNoDeadKeysBit),
                                &deadKeyState, 4, &length, &chars)
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: chars, count: length).first
}

final class LayoutSwitcher {
    // The "system" input source: what the receiving field renders through and
    // what syncWithSystem reads. In this model switchTo changes it immediately
    // and the TIS change notification is never delivered — the environment
    // where the private cache went permanently stale.
    var systemLayout = Language.ru
    var observedSourceID = "ru"
    var switchPending = false
    private(set) var syncCalls = 0
    var buffer = ""

    var currentLayout: Language { observedSourceID == "ru" ? .ru : .en }

    @discardableResult
    func syncWithSystem() -> Bool {
        syncCalls += 1
        let system = systemLayout.short
        guard system != observedSourceID else { return false }
        observedSourceID = system
        return true
    }

    func switchTo(_ l: Language) {
        // No switch lag in the model: the system state and switchTo's own
        // override both land at once.
        systemLayout = l
        observedSourceID = l.short
        switchPending = false
    }

    func translationLayoutData() -> CFData? {
        currentLayout == .ru ? russianData : englishData
    }

    /// The letter-key table (э х ж б ю ъ ё behind punctuation keys) is built by
    /// setupComponents from the pair of real layout tables.
    func letterKeyLayoutData() -> (en: CFData?, ru: CFData?) {
        (englishData, russianData)
    }

    /// What the receiving field makes of the keystroke: the system table.
    func fieldChar(event: CGEvent) -> Character? {
        translate(systemLayout == .ru ? russianData! : englishData!, event: event)
    }

    func replaceLastWord(original: String, corrected: String, targetLayout: Language, slowInjection: Bool) {
        precondition(buffer.hasSuffix(original), "edit mismatch: "+original+" in "+buffer)
        buffer.removeLast(original.count)
        buffer += corrected
        switchTo(targetLayout)
    }

    func substitute(deleteCount: Int, with text: String) {
        buffer.removeLast(deleteCount)
        buffer += text
    }

    func replaceSelection(with text: String) { fatalError("selection path is outside this harness") }
    func selectWordLeft() { fatalError("selection path is outside this harness") }
    func sendCommand(keyCode: CGKeyCode) { fatalError("clipboard path is outside this harness") }
}

@main struct Smoke {
    static func main() {
        defer { isolatedDefaults.removePersistentDomain(forName: suite) }
        if let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] {
            for source in list {
                guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
                      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
                let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
                if id.lowercased().contains("russian") { russianData = data }
                if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" { englishData = data }
            }
        }
        precondition(russianData != nil && englishData != nil,
                     "this Mac needs both a Russian and an ABC (or US) layout enabled")
        let app = LinotypeApp()
        app.frontApp = { "test" }
        app.axFocusedElement = { nil }
        app.setupComponents()
        let tap = app.eventTap!, layout = app.layoutSwitcher!
        app.readQuoteTarget = { _ in
            let snapshot = layout.buffer
            return QuoteTarget(prefix: snapshot) { edit in
                guard layout.buffer == snapshot, snapshot.hasSuffix(edit.source) else { return false }
                layout.buffer.removeLast(edit.source.count)
                layout.buffer += edit.result
                return true
            }
        }
        func check(_ input: String, _ language: Language, _ expected: String, undo: String? = nil, switchAt: [Int: Language] = [:]) {
            tap.handleMouseDown()
            layout.buffer = ""
            layout.systemLayout = language
            layout.observedSourceID = language.short
            for (index, ch) in input.enumerated() {
                if let language = switchAt[index] {
                    layout.systemLayout = language
                    let flags = CGEvent(keyboardEventSource: nil, virtualKey: 0x3B, keyDown: false)!
                    flags.flags = []
                    tap.handleFlagsChanged(event: flags)
                }
                let event = CGEvent(keyboardEventSource:nil, virtualKey:0,keyDown:true)!
                event.flags = []
                // A freshly created event carries a string translated under the
                // CURRENT system layout; pin the field's delivery to the
                // intended char, then let the tap rewrite it if it decides to.
                var units0 = Array(String(ch).utf16)
                let count0 = units0.count
                event.keyboardSetUnicodeString(stringLength: count0, unicodeString: &units0)
                tap.handle(event: event, translated: ch)
                if !tap.consumedKey {
                    var units = [UniChar](repeating:0,count:4)
                    var length = 0
                    event.keyboardGetUnicodeString(maxStringLength:4,actualStringLength:&length,unicodeString:&units)
                    if length > 0 { layout.buffer += String(utf16CodeUnits:units,count:length) }
                    else { layout.buffer.append(ch) }
                }
            }
            print(input, "→", layout.buffer)
            precondition(layout.buffer == expected, "expected "+expected+" got "+layout.buffer)
            if let undo {
                Thread.sleep(forTimeInterval: 0.15)
                tap.fireManualSwitch()
                precondition(layout.buffer == undo, "undo failed "+layout.buffer)
            }
        }

        // Mixed phrase from the live incident (21.12 log): Russian typed through
        // the Russian key positions, English through QWERTY. The system layout
        // changes only through the app's own switchTo; the TIS notification is
        // never delivered. Every Russian word typed over the English layout must
        // come back; English words stay untouched. Real keycodes and tables: the
        // keystroke→char translation is production code.
        // Known pre-existing blind spot (not the layout-state bug): «Это» starts
        // with Э — the quote key of ЙЦУКЕН, which the English layout renders as
        // '"', a word boundary. The leftover fragment "nj" is itself a lexicon
        // token (freq 22), so the engine keeps it — same reason «Но» stayed raw
        // in the live log.
        func mixedCheck(_ phrase: String, _ expected: String) {
            tap.handleMouseDown()
            layout.buffer = ""
            layout.systemLayout = .ru
            layout.observedSourceID = "ru"
            for ch in phrase {
                let key: Character, shift: Bool
                if ch == " " { (key, shift) = (" ", false) }
                else if ch == "!" { (key, shift) = ("1", true) }
                else if ch == "?" { (key, shift) = ("/", true) }
                else if let latin = ruKeys[ch] { (key, shift) = (Character(latin.lowercased()), ch.isUppercase) }
                else if ch.isLetter { (key, shift) = (Character(ch.lowercased()), ch.isUppercase) }
                else { (key, shift) = (ch, false) }
                let event = CGEvent(keyboardEventSource: nil, virtualKey: keycodes[key] ?? 0, keyDown: true)!
                // Do not inherit modifiers held on the physical keyboard.
                event.flags = shift ? .maskShift : []
                // Freshly created events carry their ASCII default string; if the
                // tap rewrote it (smart quotes), the field receives that instead
                // of the layout translation.
                var before = [UniChar](repeating: 0, count: 4)
                var beforeLength = 0
                event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &beforeLength, unicodeString: &before)
                tap.handle(event: event)
                if !tap.consumedKey {
                    var units = [UniChar](repeating: 0, count: 4)
                    var length = 0
                    event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &units)
                    if length > 0, units != before {
                        layout.buffer += String(utf16CodeUnits: units, count: length)
                    } else if let field = layout.fieldChar(event: event) {
                        layout.buffer.append(field)
                    }
                }
            }
            print("mixed:", phrase)
            print("  got:", layout.buffer)
            precondition(layout.buffer == expected,
                "mixed phrase\n  expected: \(expected)\n  got:      \(layout.buffer)")
        }

        check("знерщт ",.ru,"python ",undo:"знерщт ")
        check("елка ",.ru,"ёлка ",undo:"елка ")
        check("ЕЛКА ",.ru,"ЁЛКА ")
        check("ghbd",.en,"прив",undo:"ghbd")
        check("cfvjлет ",.en,"самолёт ",undo:"cfvjktn ")
        check("Z ghjntcnbhjdfk ",.en,"Я протестировал ")
        check("Ну...",.ru,"Ну…",undo:"Ну...")
        check(" - ",.ru," — ",undo:" - ")
        check("5-9",.ru,"5–9")
        check(#""Слово "Тест"""#,.ru,"«Слово „Тест“»")
        check("https://example.org/a...",.en,"https://example.org/a...")
        mixedCheck("Привет! How are you? Это новая версия Linotype! Она называется Linotype 2.0!",
                   "Привет! How are you? Это новая версия Linotype! Она называется Linotype 2.0!")
        for phrase in ["Привет! Hello world! Привет!", "Привет! How are you? Это новая версия Linotype!"] {
            mixedCheck(phrase, phrase)
        }
        check(#"Он сказал: "Привет". He said "Hi"."#, .ru, #"Он сказал: «Привет». He said "Hi"."#,
              switchAt: [#"Он сказал: "Привет". "#.count: .en])
        let first = #""хотя тут вроде всё норм" "#
        check(first + #""Hello""#, .ru, #"«хотя тут вроде всё норм» "Hello""#, switchAt: [first.count: .en])
        check(#""Hello""#, .ru, #""Hello""#, switchAt: [1: .en])
        let title = #"Мне нравится ""#
        check(title + #"Linotype""#, .ru, "Мне нравится «Linotype»", switchAt: [title.count: .en])
        check(#""Привет""#, .en, "«Привет»", switchAt: [1: .ru])
        let greeting = #""Привет" "#
        let question = greeting + #""How are you?" "#
        let expected = #"«Привет» "How are you?" «Привет»"#
        check(question + #""Привет""#, .ru, expected, switchAt: [greeting.count: .en, question.count + 1: .ru])
        check(question + #""Ghbdtn""#, .ru, expected, switchAt: [greeting.count: .en])
        check(#""Как у тебя дела?""#, .en, "«Как у тебя дела?»", switchAt: [1: .ru])
        check(#""How are you?""#, .ru, #""How are you?""#, switchAt: [1: .en])
        let nested = #""Нажми ""#
        check(nested + #"Download"""#, .ru, "«Нажми „Download“»", switchAt: [nested.count: .en])
        check(#""ghbdtn мир""#, .en, "«привет мир»")
        for code in [#"print("Hello world")"#, #"print ("Hello world")"#, #"print("Привет, мир!")"#] {
            check(code, .ru, code)
        }
        check(#""ghbdtn""#, .en, "«привет»", undo: #""ghbdtn""#)
        check(#""руддщ""#, .ru, #""hello""#)
        check(#"Почта a@b.ru и "пример""#, .ru, "Почта a@b.ru и «пример»")
        check(#"Он сказал: "Я люблю "Маяк"""#, .ru, "Он сказал: «Я люблю „Маяк“»")
        precondition(layout.syncCalls > 0, "the tap must call syncWithSystem on keystrokes")

        // Who inserted the « in the live incident: at EN layout and depth 0
        // linotype leaves the raw quote keystroke untouched, so the « the user
        // saw (in «Nj) came from the app's own smart substitution.
        do {
            tap.handleMouseDown()
            layout.buffer = ""
            layout.systemLayout = .en
            layout.observedSourceID = "en"
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 39, keyDown: true)!
            event.flags = .maskShift
            var rawUnits = Array("\"".utf16)
            let rawCount = rawUnits.count
            event.keyboardSetUnicodeString(stringLength: rawCount, unicodeString: &rawUnits)
            var before = [UniChar](repeating: 0, count: 4)
            var beforeLength = 0
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &beforeLength, unicodeString: &before)
            tap.handle(event: event)
            var after = [UniChar](repeating: 0, count: 4)
            var afterLength = 0
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &afterLength, unicodeString: &after)
            precondition(!tap.consumedKey, "EN depth-0 quote must not be consumed")
            precondition(beforeLength == afterLength && before == after,
                "EN layout at depth 0 must pass the quote keystroke through unchanged")
        }

        // Task 1.2: words led by a letter-key. Quote-leading tokens go through
        // the leading-key handler ("nj → Это, "ghbdtn → «привет); tokens whose
        // leading char is not a boundary (,skj, ;t, .kz, [jxe) arrive as one
        // word and resolve inside didCompleteWord.
        check("\"nj ", .en, "Это ", undo: "\"nj ")
        check("'nj ", .en, "это ", undo: "'nj ")
        check("\"ghbdtn ", .en, "«привет ", undo: "\"ghbdtn ")
        check(";t ", .en, "же ", undo: ";t ")
        check(",skj ", .en, "было ")
        check(".kz ", .en, "юля ")
        check("[jxe ", .en, "хочу ")
        // A held Shift can overlap the first two keys of Это.
        check("\"Nj ", .en, "Это ", undo: "\"Nj ")
        check("\"Nj\"", .en, "\"Nj\"")
        check("\"Hello\"", .en, "\"Hello\"")
        check(".ru ", .en, ".ru ")
        check(".lz ", .en, ".lz ")
        // Task 2: closing quotes hold their level, repeated presses never
        // cascade into alternating openings.
        check("\"Это\"", .ru, "«Это»")
        check("\"Он сказал: \"Привет\"\"", .ru, "«Он сказал: „Привет“»")
        check("\"Это\"\"", .ru, "«Это»»")
        check(" \"", .ru, " «")
        check("15\"", .ru, "15″")
        // Task 3: a fast repeat right after a typographic quote reverts it to
        // the straight mark; further repeats keep typing straight marks.
        check("\"\"", .ru, "\"")
        check("\"\"\"", .ru, "\"\"")
        check(#"""Привет""#, .ru, #""Привет""#)
        // Without readable AX text the app may close a pair, never erase it.
        app.readQuoteTarget = { QuoteTarget(prefix: $0, replace: { _ in false }) }
        check(#""Привет""#, .en, #""Привет""#, switchAt: [1: .ru])
        let settings = SettingsStore.shared
        let beforeManual = settings.keystrokesSaved
        tap.handleMouseDown()
        layout.switchTo(.en)
        layout.buffer = "ghbdtn"
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(app.eventTap(tap, didReceiveDoubleShift: "ghbdtn", separator: nil) == "привет")
        precondition(settings.keystrokesSaved == beforeManual + 6)
        settings.typographyMode = .afterPause
        Personalization.shared.reset() // isolate this mode from earlier simulated user undos
        settings.excludedBundleIDs = []
        check("ghbd", .en, "прив")
        check("\"елка\" - 5-10...", .ru, "\"елка\" - 5-10...")
        var text = layout.buffer
        var hint: String?
        var writes = 0
        tap.review.display = { title in hint = title }
        tap.review.read = {
            let value = text
            let snapshot = ReviewParagraph(value as NSString, selection: NSRange(location: value.utf16.count, length: 0))!
            return ParagraphTarget(paragraph: snapshot, field: nil, isCurrent: { text == value }) { result, _ in
                writes += 1
                text = result
                return true
            }
        }
        func wait(_ delay: Double) { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
        tap.review.typed()
        wait(0.35)
        precondition(hint == nil && !tap.applyReview())
        func waitForHint() {
            let deadline = Date().addingTimeInterval(4)
            while hint == nil && Date() < deadline { wait(0.025) }
        }
        waitForHint()
        precondition(hint != nil, "no suggestion after pause")
        precondition(writes == 0, "unexpected edit before shortcut")
        let beforeReview = settings.keystrokesSaved
        precondition(tap.applyReview(), "shortcut rejected")
        wait(0.1)
        precondition(settings.keystrokesSaved > beforeReview)
        precondition(text == "«ёлка» — 5–10…" && writes == 1, text)
        precondition(tap.applyReview())
        wait(0.1)
        precondition(text == layout.buffer && writes == 2 && hint == nil)
        precondition(settings.keystrokesSaved == beforeReview)
        tap.review.typed()
        waitForHint()
        text = "different field"
        precondition(tap.applyReview())
        wait(0.1)
        precondition(writes == 2 && hint == nil)
        tap.review.typed()
        wait(1.1)
        precondition(hint == nil && !tap.applyReview())
        text = "елка..."
        tap.review.typed()
        tap.handleMouseDown()
        wait(1.1)
        precondition(hint == nil && writes == 2)
        settings.showReviewHint = false
        tap.review.typed()
        let deadline = Date().addingTimeInterval(4)
        while !tap.review.hasSuggestion && Date() < deadline { wait(0.025) }
        precondition(hint == nil && tap.applyReview())
        wait(0.1)
        precondition(hint == nil && text == "ёлка…" && tap.applyReview())
        wait(0.1)
        precondition(hint == nil && text == "елка...")
        settings.showReviewHint = true
        let writesBeforeCopy = writes
        let example = #"И так, сейчас я буду тестировать новую версию "Linotype", больше всего интересен новый режим  - который корректирует текст после  паузы ,"#
        var copied: String?
        tap.review.read = { [weak tap] in tap?.review.bufferedTarget() }
        tap.review.copyLocal = { copied = $0; return true }
        check(example, .ru, example)
        precondition(tap.reviewText == example)
        waitForHint()
        precondition(hint?.hasPrefix("Скопировать") == true && copied == nil)
        precondition(tap.applyReview())
        wait(0.1)
        precondition(copied?.contains("«Linotype»") == true && copied?.hasSuffix("режим — который корректирует текст после паузы,") == true)
        precondition(layout.buffer == example && writes == writesBeforeCopy)
        tap.handleMouseDown()
        precondition(tap.reviewText.isEmpty)
        check("ghbdет ", .en, "привет ") // remaining keys arrive in Russian after early correction
        precondition(tap.reviewText == layout.buffer)
        check("Z ghjntcnbhjdfk ", .en, "Я протестировал ")
        precondition(tap.reviewText == layout.buffer, tap.reviewText)
        let back = CGEvent(keyboardEventSource: nil, virtualKey: 0x33, keyDown: true)!
        back.flags = []
        tap.handle(event: back)
        precondition(tap.reviewText == "Я протестировал")
        tap.handleMouseDown()
        InputPrivacy.secure = true
        let protectedKey = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
        tap.handle(event: protectedKey, translated: "а")
        precondition(tap.reviewText.isEmpty && !tap.review.hasSuggestion)
        InputPrivacy.secure = false
        print("Unavailable AX, explicit copy, typed buffer corrections and deletion passed")
        settings.typographyMode = .live
        check("елка ", .ru, "ёлка ")
        print("Pause, apply, undo, stale field, clean text and cancellation passed")
        // Exercise the real segmented control without opening a window or
        // posting any events to another application.
        _ = NSApplication.shared
        let sortedApps = ExcludedApplication.sorted(["org.example.App10", "org.example.App2"])
        precondition(sortedApps.map(\.id) == ["org.example.App2", "org.example.App10"])
        let access = AccessStatus()
        var starts = 0
        func checkAccess(_ trusted: Bool, _ enabled: Bool, _ success: Bool) -> AccessStatus.Phase {
            AccessStatus.evaluate(trusted: trusted, enabled: enabled) {
                starts += 1
                return success
            }
        }
        precondition(checkAccess(false, true, true) == .missing)
        precondition(checkAccess(true, false, false) == .ready && starts == 0)
        precondition(checkAccess(true, true, false) == .startFailed)
        precondition(checkAccess(true, true, true) == .ready && starts == 2)
        precondition(checkAccess(false, true, true) == .missing && starts == 2)
        precondition(access.shouldPresent(firstLaunch: false, enabled: true))
        precondition(!access.shouldPresent(firstLaunch: false, enabled: false))
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let suite = "LinotypePanelTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(PanelMotion.animation(reduceMotion: true) == nil)
        precondition(PanelMotion.animation(reduceMotion: false) != nil)
        let controller = MenuPanel(access: access, retry: {}, pause: {}, checkUpdates: {}, defaults: defaults, openSettings: {})
        let content = controller.contentView
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        wait(0.1)
        // A fresh launch normally opens Home, with the header hidden.
        controller.show(.home, under: status.button)
        wait(0.35)
        controller.navigate(.settings(.general))
        wait(0.35)
        let firstSettingsFrame = content.frame
        let header = content.superview!.subviews.first { $0 !== content }!
        precondition(header.frame.height == ceil(header.fittingSize.height))
        precondition(firstSettingsFrame.minY == header.frame.maxY)
        controller.navigate(.settings(.switching))
        wait(0.25)
        precondition(content.frame.minY == firstSettingsFrame.minY && content.frame.height == content.documentView!.frame.height)
        print("First settings header and content", header.frame, firstSettingsFrame)
        controller.show(.welcome, under: status.button)
        wait(0.35)
        let initialSize = content.frame.size
        let originalWindow = content.window
        if let button = status.button, let window = button.window, window.isVisible,
           !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty, let screen = window.screen,
           screen.frame.contains(window.frame.origin) {
            precondition(controller.isAnchored, "Visible status item should use the native popover")
            let panelFrame = originalWindow!.frame
            print("Status item", window.frame, "popover", panelFrame)
            precondition(panelFrame.midY < window.frame.minY)
            precondition(panelFrame.minX <= window.frame.midX && panelFrame.maxX >= window.frame.midX)
        }
        precondition(controller.isVisible && originalWindow != nil && initialSize.width == 460)
        controller.requestAccess()
        access.phase = .ready
        wait(0.35)
        let grantedHeight = content.documentView!.frame.height
        precondition(access.shouldPresent(firstLaunch: true, enabled: true))
        precondition(!access.shouldPresent(firstLaunch: false, enabled: true))
        func panelKey(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: 0, windowNumber: originalWindow!.windowNumber,
                                        context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                        isARepeat: false, keyCode: code)!
            return controller.handleKey(event)
        }
        precondition(panelKey(53, "\u{1B}") && controller.route == .home)
        precondition(!panelKey(43, ","))
        precondition(panelKey(43, ",", .command) && controller.route == .settings(.switching))
        controller.navigate(.welcome)
        wait(0.35)
        precondition(grantedHeight > content.documentView!.frame.height)
        let welcomeFrame = content.frame
        access.phase = .missing
        wait(0.35)
        precondition(content.frame.size == initialSize)
        print("First launch, lost permission, retry and welcome transitions passed")
        access.phase = .ready
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        for destination in [PanelRoute.home, .about] + SettingsPage.allCases.map(PanelRoute.settings) {
            controller.navigate(destination)
            wait(0.25)
            content.layoutSubtreeIfNeeded()
            precondition(content.window === originalWindow && controller.route == destination)
            precondition(content.documentView!.frame.width == 460 && content.frame.height <= 680)
            print("Panel", destination.title, content.frame.size, content.documentView!.fittingSize)
        }
        let body = content.documentView
        let settingsTop = content.frame.minY
        for (index, page) in SettingsPage.allCases.enumerated() {
            NSApp.appearance = NSAppearance(named: index.isMultiple(of: 2) ? .aqua : .darkAqua)
            precondition(panelKey(18, String(index + 1), .command))
            precondition(controller.route == .settings(page))
            wait(0.05)
            precondition(content.documentView === body && content.window === originalWindow)
            precondition(content.frame.minY == settingsTop && content.contentView.bounds.minY == 0)
        }
        NSApp.appearance = nil
        precondition(!panelKey(22, "6", .command))
        controller.back()
        precondition(!panelKey(18, "1", .command))
        precondition(panelKey(43, ",", .command) && controller.route == .settings(.stats))
        precondition(panelKey(20, "3", .command))
        wait(0.25)
        precondition(controller.route == .settings(.text))
        let settingsFrame = content.frame
        func waitForControls(_ ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !ready() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                content.layoutSubtreeIfNeeded()
            }
            precondition(ready(), "Settings controls did not finish updating")
        }
        waitForControls { descendants(content).contains { ($0 as? NSSegmentedControl)?.segmentCount == 2 } }
        for mode in [1, 0] {
            content.layoutSubtreeIfNeeded()
            let toggle = descendants(content).compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 2 }!
            precondition(toggle.selectedSegment == 1 - mode)
            toggle.selectedSegment = mode
            precondition(toggle.sendAction(toggle.action, to: toggle.target))
            content.layoutSubtreeIfNeeded()
            waitForControls { descendants(content).filter { $0 is NSSwitch }.count == 5 + 2 * mode }
            precondition(settings.typographyMode == (mode == 1 ? .afterPause : .live))
        }
        let update = controller.update
        var replies = [String]()
        update.display(.available("2.5.0"), accept: { replies.append("download") },
                       decline: { replies.append("later") })
        controller.navigate(.update)
        wait(0.2)
        precondition(content.window === originalWindow && update.pending && !update.canAbortInstallation)
        controller.back()
        precondition(update.pending)
        update.confirm()
        update.confirm()
        precondition(replies == ["download"] && update.phase == .downloading)
        update.display(.downloading, decline: { replies.append("cancel") })
        update.cancel()
        update.cancel()
        precondition(!update.pending && replies == ["download", "cancel"])
        update.display(.ready, accept: { replies.append("install") }, decline: { replies.append("onQuit") })
        update.cancel()
        precondition(replies.last == "onQuit")
        update.display(.failed("Ошибка сети"))
        precondition(!update.pending && !update.canConfirm)
        controller.navigate(.update)
        wait(0.1)
        let failureHeight = content.frame.height
        update.display(.ready, abortInstallation: { replies.append("abort") })
        wait(0.1)
        precondition(content.frame.height == content.documentView!.frame.height && content.frame.height != failureHeight)
        update.cancel(abortingInstallation: true)
        precondition(replies.last == "abort")
        let testHint = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 20, height: 20),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let visibility = HintVisibility()
        visibility.set(true, on: testHint)
        wait(0.2)
        visibility.set(false, on: testHint)
        wait(0.05)
        visibility.set(true, on: testHint)
        wait(0.3)
        precondition(testHint.isVisible && testHint.alphaValue == 1)
        visibility.set(false, on: testHint, immediate: true)
        print("Update panel, interrupted hint fade and single-use replies passed")
        let prefs = controller.preferences
        let excluded = settings.excludedBundleIDs
        prefs.exclude("org.example.TestEditor", enabled: true)
        precondition(settings.excludedBundleIDs.contains("org.example.TestEditor"))
        prefs.exclude("org.example.TestEditor", enabled: false)
        precondition(settings.excludedBundleIDs == excluded)
        controller.close()
        waitForControls { !controller.isVisible }
        // Opening a different screen must use the destination's geometry even on the first frame.
        for (destination, expectedFrame) in [(PanelRoute.welcome, welcomeFrame), (.settings(.text), settingsFrame)] {
            controller.show(destination, under: status.button)
            precondition(content.frame == expectedFrame && content.documentView === body)
            let firstSize = content.window!.frame.size
            wait(0.35)
            precondition(content.window?.frame.size == firstSize && content.frame == expectedFrame)
            controller.close()
            waitForControls { !controller.isVisible }
        }
        print("Reduced motion policy, rapid tabs and first-frame geometry on reopen passed")
        NSStatusBar.system.removeStatusItem(status)
        controller.show(.home, under: nil)
        wait(0.25)
        precondition(content.window is NSPanel && controller.isVisible)
        controller.back()
        wait(0.25)
        precondition(!controller.isVisible)
        print("Panel navigation, fallback, settings mode selector and exclusions passed")
        if CommandLine.arguments.contains("--fields") {
            settings.typographyMode = .afterPause
            FieldTests.run(tap)
        }
        print("Input smoke passed")
    }
}
