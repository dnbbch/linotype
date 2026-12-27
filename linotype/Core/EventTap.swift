import Cocoa
import Carbon

#if !INPUT_TESTS
enum InputPrivacy {
    static var secure: Bool { IsSecureEventInputEnabled() }
}
#endif

/// A single snapshot of the field before the closing keystroke. A writer
/// must verify the snapshot again after word correction has had its turn.
struct QuoteTarget {
    let prefix: String
    let replace: (Typography.PairEdit) -> Bool
}

protocol EventTapDelegate: AnyObject {
    /// A word was finished by typing `separator` (still held by the tap).
    func eventTap(_ tap: EventTap, didCompleteWord word: String, separator: Character)
    func eventTap(_ tap: EventTap, finishedEarly word: String, source: String, separator: Character)
    func eventTap(_ tap: EventTap, earlyWord word: String) -> String?
    func quoteTarget(tail: String) -> QuoteTarget?
    /// A word whose first physical key is a letter on the opposite layout
    /// ("nj → Это). `leading` is the raw boundary char recorded right before
    /// the word, `context` the keystroke tail that preceded it (nil outside a
    /// quote keystroke). Returns true when the delegate replaced the token, so
    /// the tap skips its own word-completion path.
    func eventTap(_ tap: EventTap, leadingKeyWord word: String, leading: Character,
                  context: String?, separator: Character) -> Bool
    /// Manual switch trigger. `separator == nil` means the word is unfinished;
    /// otherwise it was just completed by that separator. Returns the word now on
    /// screen so the buffer can be kept in sync (nil if nothing changed).
    func eventTap(_ tap: EventTap, didReceiveDoubleShift word: String, separator: Character?) -> String?
    /// Convert-selection hotkey (⌘⌥L).
    func eventTapDidRequestConvertSelection(_ tap: EventTap)
    /// Smart-quotes hotkey (⌘⌥').
    func eventTapDidRequestSmartQuotes(_ tap: EventTap)
    /// Plain-paste hotkey (⌘⇧V): insert the clipboard's plain text.
    func eventTapDidRequestPlainPaste(_ tap: EventTap)
    /// Smart substitution: delete `deleteCount` chars and insert `text`.
    func eventTap(_ tap: EventTap, substituteDeletingLast deleteCount: Int, with text: String)
}

/// Intercepts keystrokes via a CGEventTap on the main run loop.
final class EventTap {

    private(set) var consumedKey = false

    func didReplaceCompletedWord(_ word: String, includingSeparator: Bool) {
        lastCompletedWord = word
        consumedKey = includingSeparator
    }

    weak var delegate: EventTapDelegate?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private let textBuffer = TextBuffer()
    private(set) var policy = TypingPolicy()
    private(set) var precedingLetter: String?
    private var lastModTapTime: TimeInterval = 0
    private let doubleTapInterval: TimeInterval = 0.4
    // Clean single-Option taps observed in the field held 0.4-0.7s — longer than
    // the double-tap window — so give the solo trigger its own, looser budget.
    private let optionHoldMax: TimeInterval = 0.6

    // Single-Option trigger: track a "clean" tap with no other keys.
    private var optionDownTime: TimeInterval = 0
    private var optionSolo = false

    // Last completed word and its separator, for a manual switch after the space.
    // justCompletedWord stays true only while the cursor sits right after it.
    private var lastCompletedWord: String = ""
    private var lastSeparator: Character?
    private var justCompletedWord = false

    // Race guard: bumped on every text-affecting keystroke so a queued async
    // replacement can detect that the cursor has since moved.
    private(set) var inputGeneration = 0

    // Bounded, in-memory tail of uninterrupted typing. A cursor movement,
    // app switch, shortcut or secure input invalidates the entire context.
    var reviewText: String { String(recentChars) }

    func reflectReviewEdit(source: String, result: String, separator: Character?) {
        guard SettingsStore.shared.typographyMode == .afterPause else { return }
        let suffix = source + (separator.map(String.init) ?? "")
        guard recentChars.suffix(suffix.count).elementsEqual(suffix) else {
            recentChars.removeAll()
            return
        }
        recentChars.removeLast(suffix.count)
        recentChars.append(contentsOf: result)
        if let separator { recentChars.append(separator) }
    }

    private var recentChars: [Character] = []
    private(set) var previousWord: String?
    private(set) var feedbackContext: String?
    private var previousPrintableKey: CGEventTimestamp?
    private var lastKeyTime: TimeInterval = 0
    private(set) var quickTyping = false
    var activeApp: String { frontmostBundleID ?? "?" }
    private var typographyUndo: (rendered: String, raw: String, generation: Int, credit: SettingsStore.Credit?)?

    // Quote keystroke immediately after linotype inserted a typographic
    // quote — within this window the repeat reverts it to a straight ".
    // Openings and the inch mark revert (that's the "" → " escape hatch);
    // closings deliberately do not, so mash-typing keeps closing at the same
    // level instead of fighting the revert.
    private var literalPair = false
    private var quoteRevert: (rendered: String, generation: Int, time: TimeInterval)?
    private let quoteRevertInterval: TimeInterval = 1.0

    // The raw boundary char sitting immediately before the word being typed —
    // a quote/dual key that a leading-letter word ("nj) attaches to. Set when
    // a boundary lands on an empty buffer, cleared once a word completes there.
    private var leadingKeyChar: Character?
    private var leadingKeyContext: String?

    // A word correction may include the opener before the first word.
    private(set) var outerOpener: Character?

    func updateQuoteEdit(original: String, replacement: String, separator: Character?) {
        let suffix = original + (lastSeparator.map(String.init) ?? "")
        if recentChars.suffix(suffix.count).elementsEqual(suffix) {
            recentChars.removeLast(suffix.count)
            recentChars.append(contentsOf: replacement)
            if let separator { recentChars.append(separator) }
        }
        lastSeparator = separator
        typographyUndo = nil
        quoteRevert = nil
    }


    // Refreshed via notifications instead of per event: rebuilding the exclusion
    // set from UserDefaults and querying NSWorkspace are both too expensive for
    // a path that runs on every keystroke.
    // Keep Linotype’s own windows out of corrections, learning and typing statistics.
    private static var excludedApps: Set<String> {
        var ids = SettingsStore.shared.excludedBundleIDs
        if let ownID = Bundle.main.bundleIdentifier { ids.insert(ownID) }
        return ids
    }
    private var excludedBundleIDs = EventTap.excludedApps
    private var frontmostBundleID: String?

    // Last logged secure-input state, so only the on/off transitions hit the log
    // (the check itself runs on every event).
    private var lastSecureInput = false

    // Single layout authority: keycode→char translation reads its observed state,
    // and every keydown calls syncWithSystem() so a system-side switch is picked
    // up even when the distributed notification is late or coalesced away.
    private let layoutSwitcher: LayoutSwitcher
    let review = ParagraphReview()

    #if DEBUG
    // Rolling cost sample of syncWithSystem(). Batched into the stats and the
    // verbose log every 200 keystrokes — a per-keystroke UserDefaults write or
    // log line would cost more than the call being measured.
    private var syncSamples = 0
    private var syncTotalMicros = 0
    private var syncMaxMicros = 0
    #endif

    private var settingsObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var layoutChangeObserver: NSObjectProtocol?

    var isRunning: Bool { tap != nil }

    init(layoutSwitcher: LayoutSwitcher) {
        self.layoutSwitcher = layoutSwitcher
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .linotypeSettingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            self?.resetContext()
            self?.excludedBundleIDs = Self.excludedApps
        }
        layoutChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            // Buffer bookkeeping only. Layout state belongs to LayoutSwitcher —
            // clearing the cache here races with source confirmation.
            self?.textBuffer.forgetLetter()
        }
    }

    deinit {
        if let o = settingsObserver { NotificationCenter.default.removeObserver(o) }
        if let o = appActivationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let o = layoutChangeObserver { DistributedNotificationCenter.default().removeObserver(o) }
    }

    /// Creates the tap. Throws if Accessibility permission is missing
    /// (tapCreate returns nil). A no-op if the tap is already active.
    func start() throws {
        guard tap == nil else { return }

        // Seed the cache; kept fresh by the app-activation observer afterwards.
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        // keyDown for characters; flagsChanged for Shift (modifiers send no keyDown);
        // mouse-downs to resync the buffer when a click moves the caret elsewhere.
        let eventMask = CGEventMask(
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue)
        )

        guard let port = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            throw EventTapError.tapCreationFailed
        }

        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let bundleID =
                (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            self.resetContext()
            self.frontmostBundleID = bundleID

        }
        self.tap = port
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    fileprivate func requestConvertSelection() {
        guard !secureInputActive() else { resetContext(); return }
        resetContext()
        delegate?.eventTapDidRequestConvertSelection(self)
    }

    fileprivate func requestSmartQuotes() {
        guard !secureInputActive() else { resetContext(); return }
        resetContext()
        delegate?.eventTapDidRequestSmartQuotes(self)
    }

    /// Plain-paste hotkey. Unlike the two hotkeys above it must NOT be absorbed
    /// when it declines the job (secure field, excluded app): ⌘⇧V already means
    /// something there, so the event has to keep flowing to the app. Returns
    /// whether the tap consumed it.
    @discardableResult
    fileprivate func requestPlainPaste() -> Bool {
        guard !secureInputActive() else { resetContext(); return false }
        if let bundleID = frontmostBundleID, excludedBundleIDs.contains(bundleID) { return false }
        // A paste rewrites the document behind the word buffer — same reason a
        // plain ⌘V resets the context in handle().
        resetContext()
        delegate?.eventTapDidRequestPlainPaste(self)
        return true
    }

    /// Re-enable the tap after the system disabled it
    /// (.tapDisabledByTimeout / .tapDisabledByUserInput).
    fileprivate func reEnable() {
        resetContext()
        if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
    }

    func stop() {
        // stop() is also called when already stopped (settings changes) —
        // only log an actual teardown.
        let wasRunning = tap != nil
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
        }
        if let port = tap { CGEvent.tapEnable(tap: port, enable: false) }
        tap = nil
        runLoopSource = nil
        resetContext()
        if wasRunning { DiagnosticLog.log("TAP stopped") }
    }

    /// Wraps IsSecureEventInputEnabled(), logging only the on/off transitions —
    /// a stuck secure-input session is a classic "stopped switching" cause.
    private func secureInputActive() -> Bool {
        let secure = InputPrivacy.secure
        if secure != lastSecureInput {
            lastSecureInput = secure
            DiagnosticLog.log("REVIEW secure-input=\(secure)")
        }
        return secure
    }

    func handle(event: CGEvent, translated: Character? = nil) {
        consumedKey = false
        // Ignore our own injected events, or the tap would catch the correction
        // keystrokes as user input and cascade.
        if event.getIntegerValueField(.eventSourceUserData) == linotypeInjectedEventMagic {
            return
        }

        review.cancel()

        // Secure input (password fields): don't intercept, clear the buffer.
        if secureInputActive() {
            resetContext()
            return
        }

        if let bundleID = frontmostBundleID, excludedBundleIDs.contains(bundleID) {
            return
        }

        // Any ordinary key breaks a double-tap and an Option "solo".
        lastModTapTime = 0
        optionSolo = false

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        // Option characters and dead keys may differ from the physical key.
        if event.flags.contains(.maskAlternate), keyCode != 0x33 {
            resetContext()
            return
        }

        // Cmd/Ctrl combos are shortcuts, not text — and may have changed the
        // document (⌘V/⌘A/⌘Z etc.), so the buffer can no longer be trusted.
        if event.flags.contains(.maskCommand) || event.flags.contains(.maskControl) {
            resetContext()
            return
        }

        if keyCode == 0x33 {  // Backspace
            previousPrintableKey = nil
            review.typed()
            previousWord = nil
            feedbackContext = nil
            if event.flags.contains(.maskAlternate) {
                // ⌥⌫ deletes the whole word on screen, not just one char.
                policy = TypingPolicy()
                textBuffer.clear()
            } else {
                textBuffer.backspace()
                policy.markEdited()
                if textBuffer.currentWord.isEmpty {
                    // Deleting the last word letter re-exposes the boundary
                    // before it; deleting past it removes that key entirely.
                    leadingKeyChar = nil
                    leadingKeyContext = nil
                }
            }
            justCompletedWord = false
            if !event.flags.contains(.maskAlternate), !recentChars.isEmpty { recentChars.removeLast() }
            else { recentChars.removeAll() }
            inputGeneration &+= 1
            return
        }

        if keyCode == 0x35 {  // Escape
            resetContext()
            return
        }

        // Return/Enter: finish the word but never auto-correct — the newline may
        // have already submitted a form/message, so deleting would be dangerous.
        if keyCode == 0x24 || keyCode == 0x4C {
            resetContext()
            return
        }

        // Tab usually moves focus to another field, so a correction here would
        // type into the wrong place — finish the word silently, like Return.
        if keyCode == 0x30 {
            resetContext()
            return
        }

        // Re-read the actual input source before translating: the system layout
        // may have changed without the distributed notification having arrived
        // (it is async and can be coalesced away entirely). If it changed, the
        // buffered word was assembled under the previous table — discard it and
        // continue with the new one instead of mixing two tables.
        #if DEBUG
        let syncStart = DispatchTime.now()
        #endif
        if layoutSwitcher.syncWithSystem() {
            resetContext(keepParagraph: true)
        }
        #if DEBUG
        noteSyncCost(micros: Int(Double(DispatchTime.now().uptimeNanoseconds - syncStart.uptimeNanoseconds) / 1000))
        #endif

        guard var char = translated ?? keyCodeToChar(event: event) else {
            resetContext()
            return
        }
        inputGeneration &+= 1
        // Kept next to the possibly rewritten `char`: a leading-letter word is
        // keyed by the physical key, not by what the quote rules turned it into.
        let rawChar = char

        // Arrows/Home/End/PageUp/etc. translate to invisible control chars that
        // would otherwise get appended to the buffer as garbage.
        if let scalar = char.unicodeScalars.first,
           scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value) {
            resetContext()
            return
        }

        // Use the physical event clock so time spent processing a correction
        // does not change the estimate. The privacy and shortcut guards run first.
        let stamp = event.timestamp
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 || stamp == 0 {
            previousPrintableKey = nil
        } else {
            if let previous = previousPrintableKey, stamp > previous {
                SettingsStore.shared.sampleTypingInterval(Double(stamp - previous) / 1_000_000_000)
            }
            previousPrintableKey = stamp
        }

        // Verbose keystroke trace: the char before smart-quote/typography edits,
        // so the log reflects what the layout table actually produced.
        DiagnosticLog.verbose("KEY '\(char)' kc=\(keyCode) shift=\(event.flags.contains(.maskShift)) word=\"\(textBuffer.currentWord)\"")

        let now = ProcessInfo.processInfo.systemUptime
        quickTyping = now - lastKeyTime < 0.18
        lastKeyTime = now
        let options = SettingsStore.shared
        let live = options.typographyMode == .live
        if !live { review.typed() }
        let quoteKey = char == "\""
        let checkTypography = live && (quoteKey || char == "." || char == " " || char.isNumber)
        let tail = checkTypography ? String(recentChars) : ""
        let technical = checkTypography && Typography.unsafe(tail)
        var quoteTail: String?
        var pairEdit: (QuoteTarget, Typography.PairEdit)?
        if live, quoteKey, options.smartQuotes, !technical,
           // protectedToken normally vetoes quotes (URLs, code), but a digit is
           // protection against words, not against the inch mark after "15".
           !policy.protectedToken || tail.last?.isNumber == true {
            quoteTail = tail
            if let revert = quoteRevert, revert.generation == inputGeneration - 1,
               now - revert.time <= quoteRevertInterval {
                if let inserted = revert.rendered.first, "«„″".contains(inserted) {
                    // Repeat right over a typographic opening: delete it and
                    // insert the straight mark. The event is absorbed so the
                    // field never sees a second smart quote.
                    DiagnosticLog.verbose("QUOTE revert → '\"'")
                    delegate?.eventTap(self, substituteDeletingLast: revert.rendered.count, with: "\"")
                    SettingsStore.shared.reverse(typographyUndo?.credit)
                    recentChars.removeLast()
                    recentChars.append("\"")
                    literalPair = true
                    quoteRevert = ("\"", inputGeneration, now)
                    typographyUndo = nil
                    leadingKeyChar = nil
                    leadingKeyContext = nil
                    consumedKey = true
                    return
                }
                // Repeat over an already straight mark: no revert, no new smart
                // quote — the raw key passes through and stays straight.
                quoteRevert = ("\"", inputGeneration, now)
                typographyUndo = nil
            } else {
                let target = delegate?.quoteTarget(tail: tail)
                let decision = target.map { Typography.decision(after: $0.prefix, russian: layoutSwitcher.currentLayout == .ru) }
                let quote = decision?.mark ?? char
                if let target, let edit = decision?.edit, !literalPair {
                    pairEdit = (target, edit)
                }
                literalPair = false
                DiagnosticLog.log("QUOTE layout=\(layoutSwitcher.currentLayout.short) pairChange=\(pairEdit != nil)")
                if quote != char {
                    char = quote
                    var unit = String(quote).utf16.first!
                    event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
                    typographyUndo = (String(quote), "\"", inputGeneration, options.recordSavings(1))
                    // Only openings and the inch mark arm the straight-revert;
                    // repeats over closings must keep closing.
                    if "«„″".contains(quote) {
                        quoteRevert = (String(quote), inputGeneration, now)
                    }
                }
            }
        }
        policy.observe(char)
        recentChars.append(char)
        let limit = live ? 256 : 8192
        if recentChars.count > limit {
            if live { recentChars.removeFirst(64) }
            else { recentChars.removeAll() } // never present a truncated word as a paragraph
        }
        if checkTypography, !technical, let (count, output) = Typography.substitution(String(recentChars.suffix(4)),
                dashes: options.smartDashes, ellipsis: options.smartEllipsis) {
            let raw = String(recentChars.suffix(count + 1))
            delegate?.eventTap(self, substituteDeletingLast: count, with: output)
            recentChars.removeLast(count + 1)
            recentChars.append(contentsOf: output)
            typographyUndo = (output, raw, inputGeneration, options.recordSavings(SettingsStore.formattingCost(raw, output)))
            quoteRevert = nil
            consumedKey = true
            textBuffer.clear()
            leadingKeyChar = nil
            leadingKeyContext = nil
            justCompletedWord = false
            policy.finish(word: "", separator: char)
            return
        }

        if quoteKey || TypingPolicy.isBoundary(char) {
            feedbackContext = previousWord
            precedingLetter = textBuffer.pendingLetter
            defer { precedingLetter = nil }
            let word = textBuffer.wordCompleted(separator: char)
            if !word.isEmpty {
                lastCompletedWord = word
                lastSeparator = char
                justCompletedWord = true
            } else {
                justCompletedWord = false
            }
            if word.isEmpty {
                // This boundary may be the key a next word blindly attaches to
                // ("nj → Это): remember it together with the tail that preceded
                // it (quote depth for branch b). Every boundary overwrites, so
                // the state can never go stale past one keystroke.
                leadingKeyChar = rawChar.isWhitespace || (live && quoteKey && quoteTail == nil) ? nil : rawChar
                leadingKeyContext = quoteTail
            } else {
                let lead = leadingKeyChar
                let leadContext = leadingKeyContext
                leadingKeyChar = nil
                leadingKeyContext = nil
                defer { outerOpener = nil }
                if lead == "\"", let leadContext, Typography.quoteDepth(leadContext) == 0,
                   recentChars.count >= word.count + 2 {
                    let rendered = recentChars[recentChars.count - word.count - 2]
                    if rendered == "«" && !Typography.russianLead(in: leadContext[...]) || rendered == "\"" {
                        outerOpener = rendered
                    }
                }
                var leadingKeyHandled = false
                if layoutSwitcher.currentLayout == .en, word.count >= 2,
                   word.allSatisfy({ $0.isASCII && $0.isLetter }), let lead {
                    leadingKeyHandled = delegate?.eventTap(self, leadingKeyWord: word, leading: lead,
                                                           context: leadContext, separator: char) ?? false
                }
                if !leadingKeyHandled {
                    if let source = policy.earlySource, !policy.protectedToken {
                        delegate?.eventTap(self, finishedEarly: word, source: source, separator: char)
                    } else if word.count >= TextBuffer.minWordLength {
                        if policy.permits(word) || (!policy.protectedToken && word == word.uppercased()
                                && TypingPolicy.script(word) == .ru && word.count < 48) {
                            delegate?.eventTap(self, didCompleteWord: word, separator: char)
                        } else if let reason = policy.permitRejection(word) {
                            // The exact reason a word never reached a decision — the
                            // "silent skip" that made real-world logs impossible to read.
                            DiagnosticLog.verbose("WORD skip \"\(word)\" reason=permits:\(reason)")
                        }
                    }
                }
            }
            // Never apply a stale pair edit after a word correction took
            // ownership of the same closing event.
            if let (target, edit) = pairEdit, !consumedKey, target.replace(edit) {
                updateQuoteEdit(original: edit.source, replacement: edit.result, separator: nil)
                consumedKey = true
                justCompletedWord = false
                leadingKeyChar = nil
                leadingKeyContext = nil
                DiagnosticLog.log("QUOTE pair updated")
            }
            policy.finish(word: word.isEmpty ? "" : lastCompletedWord, separator: char)
            if char == " ", !word.isEmpty, word.count <= 40, word.allSatisfy({ $0.isLetter }) {
                previousWord = lastCompletedWord
            } else { previousWord = nil }
        } else {
            feedbackContext = previousWord
            textBuffer.append(char: char)
            justCompletedWord = false
            let word = textBuffer.currentWord
            // A word following a letter-key boundary ("nj, "ghbdtn) is decided
            // whole at its completion — an early tail correction would rewrite
            // only part of the token and strand the rest (ghbdt → приве, + n).
            if policy.canTryEarly, leadingKeyChar == nil,
               (4...14).contains(word.utf8.count), (4...7).contains(word.count) {
                if textBuffer.pendingLetter == nil, policy.permits(word),
                   let result = delegate?.eventTap(self, earlyWord: word) {
                    textBuffer.replaceCurrentWord(result)
                    policy.lockWord(earlySource: word)
                    if recentChars.count >= word.count {
                        recentChars.removeLast(word.count)
                        recentChars.append(contentsOf: result)
                    }
                    // The replacement already includes the key held by the tap.
                    consumedKey = true
                }
            }
        }
    }

    /// A mouse click likely moves the caret, so the buffer no longer reflects what's
    /// under it (e.g. clicking mid-word merges the next keystrokes into it on screen
    /// but not in our buffer). Resync by dropping whatever we were tracking.
    func handleMouseDown() {
        resetContext()
    }

    // The chord belongs to the foreground app whenever the hint is absent.
    func handleReviewShortcut(_ event: CGEvent) -> Bool {
        let flags = event.flags
        guard event.getIntegerValueField(.keyboardEventKeycode) == 0x11,
              event.getIntegerValueField(.eventSourceUserData) != linotypeInjectedEventMagic,
              flags.contains([.maskCommand, .maskAlternate]),
              !flags.contains(.maskControl), !flags.contains(.maskShift), review.hasSuggestion else { return false }
        return event.getIntegerValueField(.keyboardEventAutorepeat) != 0 || applyReview()
    }

    func applyReview() -> Bool {
        guard review.hasSuggestion, !secureInputActive(),
              !excludedBundleIDs.contains(frontmostBundleID ?? "") else { return false }
        guard let action = review.takeAction() else { return false }
        resetContext(keepParagraph: action.target.copyOnly)
        review.perform(action)
        return true
    }

    private func resetContext(keepParagraph: Bool = false) {
        review.cancel()
        previousWord = nil
        feedbackContext = nil
        typographyUndo = nil
        quoteRevert = nil
        leadingKeyChar = nil
        leadingKeyContext = nil
        lastKeyTime = 0
        previousPrintableKey = nil
        lastCompletedWord = ""
        lastSeparator = nil
        inputGeneration &+= 1
        lastModTapTime = 0
        optionSolo = false
        policy = TypingPolicy()
        textBuffer.clear()
        justCompletedWord = false
        if !keepParagraph { recentChars.removeAll(); literalPair = false }
    }

    /// Handles flagsChanged to catch the manual-switch modifier (Shift or Option).
    func handleFlagsChanged(event: CGEvent) {
        if event.getIntegerValueField(.eventSourceUserData) == linotypeInjectedEventMagic { return }
        if secureInputActive() { resetContext(); return }
        if let bundleID = frontmostBundleID, excludedBundleIDs.contains(bundleID) {
            return
        }
        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        // The manual switch reads currentLayout right below; make sure it sees
        // the actual system source, not a state the notification hasn't updated.
        if layoutSwitcher.syncWithSystem() { resetContext(keepParagraph: true) }

        switch SettingsStore.shared.manualTrigger {
        case .doubleShift:
            guard keyCode == 0x38 || keyCode == 0x3C else { return }
            if event.flags.contains(.maskShift) { handleDoubleTap() }
        case .doubleOption:
            guard keyCode == 0x3A || keyCode == 0x3D else { return }
            if event.flags.contains(.maskAlternate) { handleDoubleTap() }
        case .singleOption:
            guard keyCode == 0x3A || keyCode == 0x3D else { return }
            handleSingleOption(down: event.flags.contains(.maskAlternate), flags: event.flags)
        }
    }

    private func handleDoubleTap() {
        let now = Date().timeIntervalSince1970
        let delta = now - lastModTapTime
        if delta <= doubleTapInterval {
            lastModTapTime = 0
            fireManualSwitch()
        } else {
            lastModTapTime = now
        }
    }

    /// A clean single Option tap: pressed and released without touching other keys.
    private func handleSingleOption(down: Bool, flags: CGEventFlags) {
        let otherMods = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskShift)
        if down {
            optionDownTime = Date().timeIntervalSince1970
            optionSolo = !otherMods
        } else {
            let held = Date().timeIntervalSince1970 - optionDownTime
            let quick = held < optionHoldMax
            let fire = optionSolo && quick && !otherMods
            if fire { fireManualSwitch() }
            optionSolo = false
        }
    }

    func fireManualSwitch() {
        review.cancel()
        quoteRevert = nil
        leadingKeyChar = nil
        leadingKeyContext = nil
        if let edit = typographyUndo, edit.generation == inputGeneration {
            SettingsStore.shared.reverse(edit.credit)
            SettingsStore.shared.count(.undo)
            delegate?.eventTap(self, substituteDeletingLast: edit.rendered.count, with: edit.raw)
            resetContext()
            return
        }
        textBuffer.forgetLetter()
        let current = textBuffer.currentWord
        if !current.isEmpty {
            // Keep the buffer in sync with the on-screen word so further typing
            // doesn't merge into the stale form ("ujnjdj" + "готово").
            if let result = delegate?.eventTap(self, didReceiveDoubleShift: current, separator: nil) {
                reflectReviewEdit(source: current, result: result, separator: nil)
                textBuffer.replaceCurrentWord(result)
                policy.lockWord()
                review.typed()
            }
        } else if justCompletedWord, !lastCompletedWord.isEmpty {
            if let result = delegate?.eventTap(self, didReceiveDoubleShift: lastCompletedWord, separator: lastSeparator) {
                updateQuoteEdit(original: lastCompletedWord, replacement: result, separator: lastSeparator)
                lastCompletedWord = result
                previousWord = result
                policy = TypingPolicy()
                review.typed()
            }
        }
    }

    #if DEBUG
    /// Batches syncWithSystem() cost samples into the statistics and (verbose)
    /// log, so the per-keystroke price of the resync stays observable without
    /// paying for a UserDefaults write or a log line on every key.
    private func noteSyncCost(micros: Int) {
        syncSamples += 1
        syncTotalMicros += micros
        syncMaxMicros = max(syncMaxMicros, micros)
        guard syncSamples >= 200 else { return }
        let samples = syncSamples
        let total = syncTotalMicros
        let maxMicros = syncMaxMicros
        syncSamples = 0
        syncTotalMicros = 0
        syncMaxMicros = 0
        let store = SettingsStore.shared
        DispatchQueue.main.async {
            store.count(.layoutSyncs, by: samples)
            store.count(.layoutSyncMicros, by: total)
        }
        DiagnosticLog.verbose("SYNC samples=\(samples) avg_us=\(total / samples) max_us=\(maxMicros)")
    }
    #endif

    private func keyCodeToChar(event: CGEvent) -> Character? {
        guard let dataRef = layoutSwitcher.translationLayoutData() else { return nil }
        let keyLayout = unsafeBitCast(CFDataGetBytePtr(dataRef),
                                      to: UnsafePointer<UCKeyboardLayout>.self)

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        // Feed Shift/Caps Lock to preserve case. UCKeyTranslate wants modifiers
        // as (carbonFlags >> 8) & 0xFF: shiftKey → 0x02, alphaLock → 0x04.
        var modifiers: UInt32 = 0
        if event.flags.contains(.maskShift) { modifiers |= 0x02 }
        if event.flags.contains(.maskAlphaShift) { modifiers |= 0x04 }

        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var actualLength = 0

        let status = UCKeyTranslate(
            keyLayout, keyCode, UInt16(kUCKeyActionDown), modifiers,
            UInt32(LMGetKbdType()),
            UInt32(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState, 4, &actualLength, &chars
        )

        guard status == noErr, actualLength > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: actualLength).first
    }
}

/// Marker (ASCII "LINO") stamped into eventSourceUserData of every event we
/// inject, so the tap ignores its own events and avoids a feedback loop.
let linotypeInjectedEventMagic: Int64 = 0x4C_49_4E_4F

enum EventTapError: LocalizedError {
    case tapCreationFailed

    var errorDescription: String? {
        "Не удалось создать CGEventTap. Убедитесь, что разрешение Accessibility предоставлено в Системных настройках → Конфиденциальность → Универсальный доступ."
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo = userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let tap = Unmanaged<EventTap>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        // The #1 suspect when switching "silently stops" — must be visible.
        DiagnosticLog.log("TAP disabled (\(type == .tapDisabledByTimeout ? "timeout" : "userInput")) → re-enable")
        tap.reEnable()
        return Unmanaged.passUnretained(event)
    }

    switch type {
    case .keyDown:
        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let f = event.flags
        let notInjected = event.getIntegerValueField(.eventSourceUserData) != linotypeInjectedEventMagic
        if kc == 0x11, tap.handleReviewShortcut(event) { return nil }
        // ⌘⌥L — convert selection (consumed, not passed to the app).
        if kc == 0x25, f.contains(.maskCommand), f.contains(.maskAlternate),
           !f.contains(.maskControl), notInjected {
            tap.requestConvertSelection()
            return nil
        }
        // ⌘⌥' — quotes → «ёлочки» (quote keycode 0x27, layout-independent).
        if kc == 0x27, f.contains(.maskCommand), f.contains(.maskAlternate),
           !f.contains(.maskControl), notInjected {
            tap.requestSmartQuotes()
            return nil
        }
        // ⌘⇧V — paste without formatting. Absorbed everywhere the tap is active,
        // including apps whose ⌘⇧V already means "paste in document style", so
        // the behavior stays uniform; the toggle decides whether it exists at all.
        if kc == 0x09, f.contains(.maskCommand), f.contains(.maskShift),
           !f.contains(.maskAlternate), !f.contains(.maskControl), notInjected,
           SettingsStore.shared.plainPaste {
            if tap.requestPlainPaste() { return nil }
        }
        tap.handle(event: event)
        if tap.consumedKey { return nil }
    case .flagsChanged:
        tap.handleFlagsChanged(event: event)
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
        tap.handleMouseDown()
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}
