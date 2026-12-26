import Cocoa
import Carbon

/// Switches the system keyboard layout and replaces text via synthetic CGEvents.
///
/// Keep actual TIS observations separate from optimistic key translation.
final class LayoutSwitcher: NSObject {

    /// The source the system reported last time we looked (source ID is the
    /// identity — compared as a string, never by pointer).
    private(set) var observedSourceID: String?
    /// UCKeyTranslate table for the observed source. Valid while `observedSource`
    /// lives, so both are retained (and adopted) together.
    private(set) var observedLayoutData: CFData?
    private var observedSource: TISInputSource?

    private struct Request {
        let id: String
        let source: TISInputSource
        let data: CFData?
    }
    private var pending: Request?
    var switchPending: Bool { pending != nil }

    var currentLayout: Language {
        guard let id = pending?.id ?? observedSourceID else { return .en }
        return id.lowercased().contains("russian") ? .ru : .en
    }

    // The user's actual source per language, learned as they type — so switchTo
    // restores Colemak/British/RussianWin instead of a hardcoded stock layout.
    private var knownSources: [Language: TISInputSource] = [:]

    private var confirmationWork: DispatchWorkItem?

    /// Where synthetic events are injected. Session level sits above the HID level
    /// where keyboard-sound apps (Klack) listen — so they stay silent — yet is low
    /// enough that picky fields (Finder search, Spotlight) still accept the input,
    /// unlike the annotated-session level. Word growth from out-of-order events is
    /// prevented separately by the buffer sync + manual-switch debounce.
    private let injectTap: CGEventTapLocation = .cgSessionEventTap

    // Gap inserted between synthetic keystrokes for slow fields. A single tunable
    // knob: bump it if a user's test still shows dropped backspaces.
    private let slowInjectionKeyDelay: useconds_t = 5000  // 5 ms

    private let readSource: () -> TISInputSource?
    private let selectSource: (TISInputSource) -> OSStatus

    init(readSource: @escaping () -> TISInputSource? = {
        TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
    }, selectSource: @escaping (TISInputSource) -> OSStatus = TISSelectInputSource) {
        self.readSource = readSource
        self.selectSource = selectSource
        super.init()
        // deliverImmediately keeps the notification working while Do Not Disturb
        // or other suspension reasons would otherwise queue it indefinitely. The
        // block-based addObserver here does not take a suspension behavior, so
        // this goes through the selector-based registration (main run loop).
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(inputSourceChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately)
    }

    // A notification or timeout can invalidate a word between two keystrokes.
    // Deliver that change exactly once to the next synchronous consumer.
    private var needsReset = false

    @objc private func inputSourceChanged() {
        if refreshSource() { needsReset = true }
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        confirmationWork?.cancel()
    }

    private func sourceID(of source: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private func layoutData(of source: TISInputSource) -> CFData? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
    }

    private func adopt(source: TISInputSource, id: String, layoutData: CFData?) {
        observedSource = source
        observedSourceID = id
        observedLayoutData = layoutData
    }

    /// UCKeyTranslate table for keycode→char translation. Returned together with
    /// the retained observed source, so the raw byte pointer stays valid.
    func translationLayoutData() -> CFData? {
        if let pending { return pending.data }
        return observedLayoutData
    }

    /// Raw UCKeyTranslate tables of the user's actual EN and RU sources — the
    /// data Classifier builds its letter-key table from. Both sides are
    /// enumerated directly: at startup knownSources is still empty, and the
    /// observed source alone covers only one of the two layouts.
    func letterKeyLayoutData() -> (en: CFData?, ru: CFData?) {
        var en: CFData?, ru: CFData?
        if let known = knownSources[.en] { en = layoutData(of: known) }
        if let known = knownSources[.ru] { ru = layoutData(of: known) }
        guard let sources = TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource] else {
            return (en, ru)
        }
        for source in sources {
            guard let id = sourceID(of: source), let data = layoutData(of: source) else { continue }
            if ru == nil, id.lowercased().contains("russian") { ru = data }
            if en == nil, id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" { en = data }
        }
        return (en, ru)
    }

    /// Adopts the system's actual input source into the observed state.
    /// Returns true when the state changed. One TIS IPC read plus an ID compare —
    /// cheap enough to call before translating every keystroke.
    @discardableResult
    func syncWithSystem() -> Bool {
        defer { needsReset = false }
        return refreshSource() || needsReset
    }

    @discardableResult
    private func refreshSource() -> Bool {
        guard let source = readSource(), let id = sourceID(of: source) else { return false }
        let previous = pending?.id ?? observedSourceID
        if id == pending?.id {
            pending = nil
            confirmationWork?.cancel()
            DiagnosticLog.log("LAYOUT confirmed")
        }
        guard id != observedSourceID else { return false }
        let from = observedSourceID ?? "nil"
        // Accept the source even without layout data: translation then returns
        // nil and the tap resets its context instead of mixing two tables.
        adopt(source: source, id: id, layoutData: layoutData(of: source))
        // Keep learning the user's actual source per language (heuristic-based).
        knownSources[id.lowercased().contains("russian") ? .ru : .en] = source
        DiagnosticLog.log("LAYOUT resync from=\(from) to=\(id) pending=\(switchPending)")
        return pending == nil && previous != id
    }

    func switchTo(_ language: Language) {
        refreshSource()
        guard language != currentLayout else { return }

        // Prefer the source the user actually types in over the stock IDs below —
        // selecting hardcoded ABC would silently replace a Colemak/British layout.
        // Fall through if the remembered source stopped selecting (e.g. it was
        // removed from the input menu).
        if let known = knownSources[language], selectSource(known) == noErr {
            beginSwitch(to: known, for: language)
            return
        }

        let targetID: String = language == .ru
            ? "com.apple.keylayout.Russian"
            : "com.apple.keylayout.ABC"

        // A malformed TIS response must not crash an event-tap app: no force-casts.
        guard let inputSources = TISCreateInputSourceList(nil, false)?
            .takeRetainedValue() as? [TISInputSource] else { return }

        for source in inputSources {
            guard let id = sourceID(of: source), id == targetID else { continue }
            if selectSource(source) == noErr {
                beginSwitch(to: source, for: language)
                return
            }
        }

        // Fallback: any source whose primary language matches.
        for source in inputSources {
            guard let langPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages),
                  let langs = Unmanaged<CFArray>.fromOpaque(langPtr).takeUnretainedValue() as? [String] else { continue }
            if langs.first == (language == .ru ? "ru" : "en"),
               selectSource(source) == noErr {
                beginSwitch(to: source, for: language)
                return
            }
        }
    }

    /// TISSelectInputSource already succeeded for `source`. Adopt it immediately
    /// (before the system and the async notification catch up), then confirm the
    /// switch by re-reading the actual source on the main queue.
    private func beginSwitch(to source: TISInputSource, for language: Language) {
        knownSources[language] = source
        guard let id = sourceID(of: source) else { return }
        pending = Request(id: id, source: source, data: layoutData(of: source))
        runConfirmation([5, 10, 25, 60, 100, 150])
    }

    /// Probe at approximately 5, 15, 40, 100, 200 and 350 ms. On timeout
    /// dropping the override exposes the last actual observation.
    private func runConfirmation(_ delays: ArraySlice<Int>) {
        confirmationWork?.cancel()
        guard let request = pending else { return }
        guard let delay = delays.first else {
            pending = nil
            needsReset = true
            DiagnosticLog.log("LAYOUT mismatch desired=\(request.id) actual=\(observedSourceID ?? "unknown")")
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pending != nil else { return }
            self.refreshSource()
            if self.pending != nil { self.runConfirmation(delays.dropFirst()) }
        }
        confirmationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    /// Delete only text already in the field. The caller includes the separator
    /// in the output and suppresses its physical key event for automatic edits.
    /// `slowInjection` spaces the backspace burst out with a few ms per key.
    /// Spotlight-class overlay/search fields coalesce or drop a zero-gap burst
    /// (leaving the first original char behind, e.g. "pзаметки"); a small gap lets
    /// the field's run loop keep up. The sleeps stay synchronous — this runs on
    /// the tap callback, so they add latency but reintroduce no async races.
    func replaceLastWord(original: String, corrected: String,
                         targetLayout: Language, slowInjection: Bool = false) {
        let deleteCount = original.count
        let text = corrected
        // Every injection explicit in the log, before any event is posted.
        for _ in 0..<deleteCount {
            postKey(keyCode: 0x33, tap: injectTap)
            if slowInjection { usleep(slowInjectionKeyDelay) }
        }
        switchTo(targetLayout)
        if slowInjection { usleep(slowInjectionKeyDelay) }
        postUnicodeString(text, tap: injectTap)
    }

    /// Sends ⌘+key for synthetic Copy/Paste.
    func sendCommand(keyCode: CGKeyCode) {
        postKey(keyCode: keyCode, flags: .maskCommand, tap: injectTap)
    }

    /// Selects the word to the left of the caret (⇧⌥←) — the fallback way to grab
    /// the just-typed word when a field doesn't expose its AX value.
    func selectWordLeft() {
        postKey(keyCode: 0x7B, flags: [.maskShift, .maskAlternate], tap: injectTap)
    }

    /// Deletes the last `deleteCount` chars and inserts `text` (smart dashes).
    func substitute(deleteCount: Int, with text: String) {
        for _ in 0..<deleteCount { postKey(keyCode: 0x33, tap: injectTap) }
        postUnicodeString(text, tap: injectTap)
    }

    // A fresh event source per call, exactly as field-tested for a week — sharing
    // one across a replacement coincided with corrupted on-screen output, and the
    // allocation is too cheap to risk it.
    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags = [], tap: CGEventTapLocation) {
        let src = CGEventSource(stateID: .combinedSessionState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.setIntegerValueField(.eventSourceUserData, value: linotypeInjectedEventMagic)
            down.post(tap: tap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.setIntegerValueField(.eventSourceUserData, value: linotypeInjectedEventMagic)
            up.post(tap: tap)
        }
    }

    /// Inserts a whole string in one Unicode event — independent of the active
    /// layout and a single "click" for sound apps instead of one per character.
    func replaceSelection(with text: String) {
        postUnicodeString(text, tap: injectTap)
    }

    private func postUnicodeString(_ string: String, tap: CGEventTapLocation) {
        let src = CGEventSource(stateID: .combinedSessionState)
        var chars = Array(string.utf16)
        guard !chars.isEmpty,
              let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
              let up   = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else { return }
        down.flags = []
        up.flags = []
        down.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: &chars)
        up.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: &chars)
        down.setIntegerValueField(.eventSourceUserData, value: linotypeInjectedEventMagic)
        up.setIntegerValueField(.eventSourceUserData, value: linotypeInjectedEventMagic)
        down.post(tap: tap)
        up.post(tap: tap)
    }
}
