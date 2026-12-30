import Cocoa
import ServiceManagement

#if !INPUT_TESTS
import Sparkle
#endif
#if !INPUT_TESTS

@main
#endif
final class LinotypeApp: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private(set) var eventTap: EventTap!
    private var classifier: Classifier?
    private(set) var layoutSwitcher: LayoutSwitcher!
    private let quickMenu = NSMenu()
    #if !INPUT_TESTS
    private var updateTimer: Timer?
    private var badge: NSView?
    private lazy var updates = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                          userDriver: panel.update, delegate: self)
    private var updaterStarted = false
    #endif
    private lazy var panel = MenuPanel(access: access, retry: { [weak self] in self?.refreshAccess() },
                                      pause: { [weak self] in self?.togglePause() },
                                      checkUpdates: { [weak self] in self?.checkForUpdates() })
    private let hud = SwitchHUD()
    private let yoficator = Yoficator()
    private let switchSound = NSSound(named: NSSound.Name("Pop"))

    private var isEnabled: Bool {
        get { SettingsStore.shared.autoSwitchEnabled }
        set { SettingsStore.shared.autoSwitchEnabled = newValue; updateMenuState() }
    }

    private let access = AccessStatus()
    private var permissionTimer: Timer?
    private var accessibilityProcess: pid_t?

    // Keeps the 1.5s permission poll from writing an identical failure line on
    // every tick; reset once the tap starts so a later loss is logged again.
    private var loggedTapStartFailure = false

    private var wordCredit: SettingsStore.Credit?

    // Last auto-correction, so a manual trigger right after can undo it.
    // generation pins the undo to the exact keystroke it followed: if anything
    // was typed or clicked since, the tap falls through to a genuine manual switch.
    private var lastCorrection: (original: String, corrected: String, separator: Character?,
                                 fromLayout: Language, at: Date, generation: Int)? { didSet { wordCredit = nil } }

    // Serializes manual switches so rapid taps don't overlap into garbage.
    private var lastManualSwitchAt = Date.distantPast

    // Overlay/search fields that drop rapid synthetic backspaces — injection into
    // these is paced (see LayoutSwitcher.slowInjectionKeyDelay); everything else
    // keeps zero-latency injection.
    private static let slowInjectionApps: Set<String> = ["com.apple.Spotlight", "com.apple.campo", "com.apple.finder"]

    // Roles whose AX value is a plain editable field — the same set replaceWord
    // trusts for in-place text writes.
    private static let axTextRoles = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    // ⌘⌥L with no selection converts the just-typed word(s). Repeated presses
    // within the window extend the span one word further back each time; any real
    // keystroke (detected by a changed inputGeneration) resets the run.
    private var lastConvertTypedAt = Date.distantPast
    private var convertTypedWordCount = 0
    private var convertTypedGeneration = -1
    private static let convertTypedWindow: TimeInterval = 1.5

    // Temporary pause: a soft, timed disable that does NOT flip autoSwitchEnabled,
    // so it auto-resumes and the user's real preference is untouched.
    private var pausedUntil: Date?
    private var pauseTimer: Timer?
    private static let pauseDuration: TimeInterval = 15 * 60


    // Resolved once: the NSSpellChecker language tag for each side, used to veto
    // corrections that turn short garbage into more garbage.
    private lazy var spellCheckerLanguages: [Language: String] = {
        let available = NSSpellChecker.shared.availableLanguages
        func tag(for prefix: String) -> String {
            available.first { $0.lowercased().hasPrefix(prefix) } ?? prefix
        }
        return [.ru: tag(for: "ru"), .en: tag(for: "en")]
    }()

    // MARK: - Lifecycle

    static func main() {
        let app = NSApplication.shared
        let delegate = LinotypeApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)  // no Dock icon
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy must never install another keyboard event tap.
        if let identifier = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
            NSApp.terminate(nil)
            return
        }
        DiagnosticLog.log("START build=\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
        setupMenuBar()
        #if !INPUT_TESTS
        panel.update.focus = { [weak self] in self?.present(.update) }
        panel.updatePreferenceChanged = { [weak self] in self?.configureUpdateChecks($0) }
        configureUpdateChecks(UserDefaults.standard.bool(forKey: "showUpdateBadge"))
        #endif
        setupComponents()
        setupLoginItem()
        let firstLaunch = !SettingsStore.shared.didOnboard
        refreshAccess()
        if access.shouldPresent(firstLaunch: firstLaunch, enabled: isEnabled) {
            // Let AppKit attach the status button before resolving the popover anchor.
            DispatchQueue.main.async { [weak self] in self?.showWelcome() }
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged),
            name: .linotypeSettingsChanged, object: nil)
    }

    @objc private func checkForUpdates() {
        #if !INPUT_TESTS
        present(.update)
        guard !panel.update.pending, startUpdater() else { return }
        updates.checkForUpdates()
        #endif
    }

    @objc private func showWelcome() { present(.welcome) }
    @objc private func openSettings() { present(.settings(panel.lastPage)) }
    @objc private func showAbout() { present(.about) }

    private func present(_ route: PanelRoute) {
        eventTap?.review.cancel()
        hud.dismiss()
        panel.show(route, under: statusItem.button)
        updatePermissionTimer()
    }

    @objc private func statusClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            panel.close()
            quickMenu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.maxY), in: button)
        } else if panel.isVisible {
            panel.close()
        } else {
            refreshAccess()
            present(isEnabled && access.phase != .ready ? .welcome : .home)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SettingsStore.shared.saveTypingPace()
        DiagnosticLog.log("STOP terminating")
        // The log queue is async; without draining it the STOP line would be
        // lost to process exit.
        DiagnosticLog.flush()
    }

    /// Finder and Spotlight can reopen the panel even when the menu bar is full.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        refreshAccess()
        if isEnabled && access.phase != .ready { showWelcome() }
        else { openSettings() }
        return true
    }

    @objc private func settingsChanged() {
        refreshAccess()
    }

    // MARK: - Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            let icon = NSImage(named: "StatusIcon")
            icon?.isTemplate = true
            icon?.size = NSSize(width: 18, height: 18)
            button.image = icon
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Linotype")
        }

        let menu = quickMenu
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector?, key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            return item
        }
        let toggle = add("Автопереключение", "power", #selector(toggleEnabled))
        toggle.state = isEnabled ? .on : .off
        toggle.tag = Self.toggleItemTag
        let stats = add("", "chart.bar", nil)
        stats.isEnabled = false
        stats.tag = Self.statsItemTag
        add("Пауза на 15 минут", "pause.circle", #selector(togglePause)).tag = Self.pauseItemTag
        menu.addItem(.separator())
        add("Настройки…", "gearshape", #selector(openSettings), key: ",")
        add("Запускать при входе", "person.crop.circle", #selector(toggleLaunchAtLogin))
        menu.addItem(.separator())
        add("Добро пожаловать…", "hand.wave", #selector(showWelcome))
        add("Проверить обновления…", "arrow.triangle.2.circlepath", #selector(checkForUpdates))
        add("О Linotype", "info.circle", #selector(showAbout))
        menu.addItem(.separator())
        add("Завершить Linotype", "power.circle", #selector(NSApplication.terminate(_:)), key: "q")

        menu.delegate = self
        menu.autoenablesItems = false
        panel.visibilityChanged = { [weak self] visible in
            guard let self else { return }
            self.hud.suppressed = visible
            self.eventTap?.review.suppressed = visible
            self.updatePermissionTimer()
        }
        hud.statusItem = statusItem
        updateStatsItem()
    }

    // Tags for menu items that are updated or targeted after creation.
    private static let toggleItemTag = 1
    private static let statsItemTag = 2
    private static let pauseItemTag = 3
    private func updateStatsItem() {
        quickMenu.item(withTag: Self.statsItemTag)?.title = "Переключений: \(SettingsStore.shared.switchCount)"
    }

    private func updateMenuState() {
        guard let toggleItem = quickMenu.item(withTag: Self.toggleItemTag) else { return }
        panel.paused = isPaused
        toggleItem.state = isEnabled ? .on : .off
        // Dim the icon while disabled, paused, or waiting for permission.
        let active = isEnabled && !isPaused && (eventTap?.isRunning == true)
        statusItem.button?.alphaValue = active ? 1.0 : 0.4
        updateStatsItem()
        updatePauseItem()
    }

    private var isPaused: Bool {
        guard let until = pausedUntil else { return false }
        return until > Date()
    }

    private func updatePauseItem() {
        guard let item = quickMenu.item(withTag: Self.pauseItemTag) else { return }
        item.image = NSImage(systemSymbolName: isPaused ? "play.circle" : "pause.circle", accessibilityDescription: nil)
        if isPaused, let until = pausedUntil {
            let minutes = max(1, Int(ceil(until.timeIntervalSinceNow / 60)))
            item.title = "Возобновить (ещё \(minutes) мин)"
        } else {
            item.title = "Пауза на 15 минут"
        }
    }

    @objc private func toggleEnabled() {
        isEnabled.toggle()
        refreshAccess()
        if isEnabled && access.phase != .ready { showWelcome() }
    }

    @objc private func togglePause() {
        if isPaused { resumeFromPause() } else { startPause() }
    }

    private func startPause() {
        pausedUntil = Date().addingTimeInterval(Self.pauseDuration)
        refreshAccess()
        pauseTimer?.invalidate()
        // Fire slightly past the deadline so isPaused reads false when it runs.
        pauseTimer = Timer.scheduledTimer(withTimeInterval: Self.pauseDuration + 0.5, repeats: false) { [weak self] _ in
            self?.resumeFromPause()
        }
        DiagnosticLog.log("PAUSE 15m")
        updateMenuState()
    }

    private func resumeFromPause() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        pausedUntil = nil
        // Restart through the normal path (re-checks permission, respects the
        // user's real enabled preference).
        refreshAccess()
        DiagnosticLog.log("PAUSE resume")
        updateMenuState()
    }

    @objc private func toggleLaunchAtLogin() {
        guard let item = quickMenu.item(withTitle: "Запускать при входе") else { return }

        if #available(macOS 13.0, *) {
            do {
                if item.state == .off {
                    try SMAppService.mainApp.register()
                    item.state = .on
                } else {
                    try SMAppService.mainApp.unregister()
                    item.state = .off
                }
            } catch {
                showAlert(title: "Ошибка", message: error.localizedDescription)
            }
        }
    }

    // MARK: - Components

    func setupComponents() {
        layoutSwitcher = LayoutSwitcher()

        do {
            classifier = try Classifier()
        } catch {
            showAlert(title: "Ошибка загрузки модели", message: error.localizedDescription)
        }

        // Resolve lazy resources outside the first keyboard callback.
        _ = try? classifier?.classify(word: "hello")
        if let classifier {
            // Letter-key table (э х ж б ю ъ ё behind punctuation keys) from the
            // user's real EN/RU sources — one TIS enumeration at launch.
            let (enData, ruData) = layoutSwitcher.letterKeyLayoutData()
            classifier.letterKeyTable = Classifier.buildLetterKeyTable(en: enData, ru: ruData)
        }
        if SettingsStore.shared.liveYo { _ = yoficator.yoify("еще") }
        DispatchQueue.main.async { [weak self] in
            _ = self?.isValidWord("да", language: .ru)
            _ = self?.isValidWord("yes", language: .en)
        }
        eventTap = EventTap(layoutSwitcher: layoutSwitcher)
        eventTap.delegate = self
        eventTap.review.statusItem = statusItem
        eventTap.review.read = { [weak self] in self?.paragraphTarget() }
        eventTap.review.buffer = { [weak self] in self?.eventTap.reviewText ?? "" }
    }

    // MARK: - Accessibility

    func applicationDidBecomeActive(_ notification: Notification) {
        if eventTap != nil { refreshAccess() }
    }

    // One silent check drives both the welcome window and keyboard handling.
    private func refreshAccess() {
        let enabled = isEnabled && !isPaused
        let phase = AccessStatus.evaluate(trusted: AXIsProcessTrusted(), enabled: enabled) {
            self.tryStartTap()
            return self.eventTap.isRunning
        }
        if (!enabled || phase == .missing) && eventTap.isRunning { eventTap.stop() }
        if phase != access.phase { access.phase = phase }
        if phase == .ready && !SettingsStore.shared.didOnboard {
            SettingsStore.shared.didOnboard = true
        }
        updateMenuState()
        updatePermissionTimer()
    }

    private func updatePermissionTimer() {
        let visible = panel.isVisible
        if access.phase == .ready || ((!isEnabled || isPaused) && !visible) {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                self.refreshAccess()
            }
        }
    }

    private func tryStartTap() {
        // Never start the tap while paused — pause is a temporary disable.
        guard isEnabled, !isPaused, eventTap?.isRunning == false else { return }
        do {
            try eventTap?.start()
            loggedTapStartFailure = false
            DiagnosticLog.log("TAP started")
        } catch {
            if !loggedTapStartFailure {
                loggedTapStartFailure = true
                DiagnosticLog.log("TAP start failed")
            }
        }
    }

    // MARK: - Login item

    private func setupLoginItem() {
        if #available(macOS 13.0, *) {
            guard let item = quickMenu.item(withTitle: "Запускать при входе") else { return }
            item.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
    }

    // MARK: - Helpers

    private func playSwitchSound() {
        guard SettingsStore.shared.switchSound, let sound = switchSound else { return }
        sound.stop()
        sound.play()
    }

    var frontApp: () -> String = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
    }

    /// Whether `word` is a recognized word in `language`, per the system spellchecker.
    private var spellingCache: [String: Bool] = [:]
    private func isValidWord(_ word: String, language: Language) -> Bool {
        let key = language.short + word
        if let cached = spellingCache[key] { return cached }
        let tag = spellCheckerLanguages[language] ?? language.short
        let range = NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: tag, wrap: false,
            inSpellDocumentWithTag: 0, wordCount: nil)
        let valid = range.location == NSNotFound
        if spellingCache.count >= 256 { spellingCache.removeAll(keepingCapacity: true) }
        spellingCache[key] = valid
        return valid
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.runModal()
    }

    // MARK: - Focus and text replacement

    /// Chromium renderers can expose a window before their editing subtree.
    /// Request accessibility only for the active Electron process, never by
    /// traversing other windows or reading unrelated controls.
    private func reviewField() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        func belongsToApp(_ field: AXUIElement) -> Bool {
            var owner: pid_t = 0
            return AXUIElementGetPid(field, &owner) == .success && owner == pid
        }
        let first = axFocusedElement()
        if let first, belongsToApp(first),
           let role = axString(first, kAXRoleAttribute), Self.axTextRoles.contains(role) { return first }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        if accessibilityProcess != pid,
           let framework = app.bundleURL?.appendingPathComponent("Contents/Frameworks/Electron Framework.framework"),
           FileManager.default.fileExists(atPath: framework.path) {
            accessibilityProcess = pid
            let status = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            DiagnosticLog.log("REVIEW electron accessibility status=\(status.rawValue)")
        }
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &raw)
        guard status == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            DiagnosticLog.log("REVIEW focus unavailable status=\(status.rawValue)")
            return nil
        }
        let active = raw as! AXUIElement
        return belongsToApp(active) ? active : nil
    }

    private func paragraphTarget() -> ParagraphTarget? {
        func fallback(_ reason: String) -> ParagraphTarget? {
            DiagnosticLog.log("REVIEW fallback reason=\(reason)")
            return eventTap.review.bufferedTarget()
        }
        guard let field = reviewField() else { return fallback("focus") }
        AXUIElementSetMessagingTimeout(field, 0.08)
        guard axString(field, kAXSubroleAttribute) != "AXSecureTextField" else {
            DiagnosticLog.log("REVIEW skip secure")
            return nil
        }
        guard let role = axString(field, kAXRoleAttribute), Self.axTextRoles.contains(role) else {
            return fallback("role")
        }
        guard let initial = selectionOf(field) else { return fallback("caret") }
        guard initial.length == 0 else {
            DiagnosticLog.log("REVIEW skip selection")
            return nil
        }
        func snapshot() -> ReviewParagraph? {
            guard let active = reviewField(), CFEqual(active, field),
                  axString(field, kAXSubroleAttribute) != "AXSecureTextField",
                  let selection = selectionOf(field), selection.length == 0,
                  let value = axString(field, kAXValueAttribute) else { return nil }
            return ReviewParagraph(value as NSString, selection: selection)
        }
        guard let original = snapshot() else { return fallback("text") }
        func writable(_ attribute: String) -> Bool {
            var allowed = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(field, attribute as CFString, &allowed) == .success && allowed.boolValue
        }
        // Some single-line browser fields support only whole-value AX writes.
        // Never use that route on a document or part of a field.
        func wholeField() -> Bool {
            guard self.axString(field, kAXRoleAttribute) == "AXTextField",
                  original.range.location == 0, self.axString(field, kAXValueAttribute) == original.text
            else { return false }
            return writable(kAXValueAttribute)
        }
        let replaceSelection = writable(kAXSelectedTextAttribute)
        guard writable(kAXSelectedTextRangeAttribute), replaceSelection || wholeField() else { return fallback("write") }
        return ParagraphTarget(paragraph: original, field: field,
                               isCurrent: { snapshot() == original }) { [weak self] result, newCaret in
            guard let self, snapshot() == original else { return false }
            if replaceSelection {
                guard self.select(original.range, in: field) else { return false }
                let oldCaret = NSRange(location: original.caret, length: 0)
                guard let focused = self.reviewField(), CFEqual(focused, field),
                      self.selectionOf(field) == original.range,
                      self.axString(field, kAXSelectedTextAttribute) == original.text,
                      AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                                   result as CFString) == .success else {
                    if self.selectionOf(field) == original.range { _ = self.select(oldCaret, in: field) }
                    return false
                }
            } else {
                guard wholeField(), AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString,
                                                                 result as CFString) == .success else { return false }
            }
            guard let active = self.reviewField(), CFEqual(active, field),
                  let value = self.axString(field, kAXValueAttribute),
                  ReviewParagraph(value as NSString, selection: NSRange(location: newCaret, length: 0))?.text == result
            else { return false }
            return self.select(NSRange(location: newCaret, length: 0), in: field)
        }
    }

    /// Snapshot the paragraph once. Revalidate only if a pair needs rewriting.
    lazy var readQuoteTarget: (String) -> QuoteTarget? = { [weak self] tail in
        guard let self else { return nil }
        guard let caret = self.axCaret() else {
            // A keystroke tail can choose a closing mark, but cannot prove
            // where the cursor is. Never backspace over unverified text.
            return QuoteTarget(prefix: tail, replace: { _ in false })
        }
        guard caret.length == 0 else { return nil }
        let selection = NSRange(location: caret.caret, length: 0)
        let start = caret.value.paragraphRange(for: selection).location
        let prefix = caret.value.substring(with: NSRange(location: start, length: caret.caret - start))
        return QuoteTarget(prefix: prefix) { [weak self] edit in
            guard let self, let current = self.axCaret(),
                  let range = edit.verifiedRange(in: current.value, sameField: CFEqual(current.element, caret.element),
                                                 originalCaret: caret.caret, caret: current.caret,
                                                 selectionLength: current.length),
                  self.select(range, in: current.element) else { return false }
            guard let active = self.axFocusedElement(), CFEqual(active, current.element),
                  self.selectionOf(active) == range,
                  self.axString(active, kAXSelectedTextAttribute) == edit.source else {
                if self.selectionOf(current.element) == range { _ = self.select(selection, in: current.element) }
                return false
            }
            self.layoutSwitcher.replaceSelection(with: edit.result)
            return true
        }
    }

    /// The AX-focused element system-wide, or nil. Accessibility permission is
    /// already required for the tap, so this is just API calls.
    var axFocusedElement: () -> AXUIElement? = {
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                            kAXFocusedUIElementAttribute as CFString,
                                            &focused) == .success,
              let raw = focused, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    /// Copies a string-valued AX attribute; nil when unsupported or non-string.
    private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func selectionOf(_ element: AXUIElement) -> NSRange? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private func select(_ range: NSRange, in element: AXUIElement) -> Bool {
        var r = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &r) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    /// During automatic correction the physical separator is still pending.
    /// A manual correction after a word must replace the existing separator too.
    private func replaceWord(_ original: String, with corrected: String, separator: Character?,
                             target: Language, automatic: Bool,
                             undo: Bool = false,
                             prefix: (source: String, result: String)? = nil,
                             flexibleLeading: Bool = false,
                             record: ((String, String) -> Void)? = nil) -> Bool {
        #if DEBUG
        let started = ProcessInfo.processInfo.systemUptime
        defer {
            let micros = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000_000)
            DiagnosticLog.log("EDIT milliseconds=\(micros / 1000)")
            DispatchQueue.main.async {
                SettingsStore.shared.count(.edits)
                SettingsStore.shared.count(.editMicros, by: micros)
            }
        }
        #endif
        let element = axFocusedElement()
        var pid: pid_t = 0
        let owner = element.flatMap { field -> String? in
            guard AXUIElementGetPid(field, &pid) == .success else { return nil }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        } ?? frontApp()
        let slow = Self.slowInjectionApps.contains(owner)
        let web = owner.hasPrefix("com.apple.Safari") || owner.hasPrefix("com.google.Chrome")
            || ["org.mozilla.firefox", "company.thebrowser.Browser", "com.microsoft.edgemac",
                "com.brave.Browser"].contains(owner)
        if let element { AXUIElementSetMessagingTimeout(element, 0.08) }
        let role = element.flatMap { axString($0, kAXRoleAttribute) } ?? "?"
        DiagnosticLog.log("FOCUS \(owner)/\(role)")
        var (expected, output) = WordEdit.strings(original: original, corrected: corrected,
                                                  separator: separator, automatic: automatic)

        // Every destructive injection is logged with its payload (verbose mode).
        func logReplace() {
            DiagnosticLog.verbose("REPLACE del=\(expected.utf16.count) insert=\"\(output)\" target=\(target.short)")
        }

        let generation = eventTap.inputGeneration
        var knownSelection: NSRange?
        var knownValue: NSString?
        var inserted = corrected
        let phrase = original.contains(" ")
        var editStart: Int?
        func recordAutomaticEdit(includingSeparator: Bool) {
            guard automatic else { return }
            // Early correction already updates the in-flight word in EventTap.
            if let separator {
                eventTap.reflectReviewEdit(source: expected, result: inserted, separator: separator)
            }
            eventTap.didReplaceCompletedWord(inserted, includingSeparator: includingSeparator)
            record?(expected, inserted)
        }
        func finish(includingSeparator: Bool) -> Bool {
            logReplace()
            layoutSwitcher.switchTo(target)
            recordAutomaticEdit(includingSeparator: includingSeparator)
            scheduleReplacementVerify(field: element, expected: output, start: editStart)
            return true
        }

        if let field = element, ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) {
            let subrole = axString(field, kAXSubroleAttribute)
            guard subrole != "AXSecureTextField" else { return false }
            let selection = selectionOf(field)
            let snapshot = axString(field, kAXValueAttribute) as NSString?
            knownSelection = selection
            knownValue = snapshot
            if let selection, let value = snapshot {
                let completion = slow || role == "AXComboBox" || role == "AXSearchField" || subrole == "AXSearchField"
                guard let range = WordEdit.range(in: value, selection: selection, expected: expected,
                                                allowCompletion: completion,
                                                flexibleLeadingQuote: flexibleLeading),
                      let focused = axFocusedElement(), CFEqual(focused, field) else {
                    SettingsStore.shared.count(.declined)
                    DiagnosticLog.log("REPLACE skipped: caret or focus mismatch")
                    return false
                }
                var selectedRange = range
                if let prefix, selection.length == 0 {
                    let source = prefix.source + " " + original
                    if WordEdit.matchesPhrase(source, in: value, caret: selection.location) {
                        selectedRange = NSRange(location: selection.location - source.utf16.count,
                                                length: source.utf16.count)
                    }
                }
                editStart = range.location
                if slow || web || phrase || selection.length > 0 || selectedRange != range {
                    if select(selectedRange, in: field) {
                        let range = selectedRange
                        if let prefix, range.location != editStart {
                            expected = prefix.source + " " + expected
                            inserted = prefix.result + " " + inserted
                            output = prefix.result + " " + output
                            editStart = range.location
                        }
                        // Never issue a second destructive edit after changing the selection.
                        guard selectionOf(field) == range,
                              axString(field, kAXSelectedTextAttribute).map({ $0 == value.substring(with: range) }) ?? true,
                              let current = axFocusedElement(),
                              CFEqual(current, field) else {
                            _ = select(selection, in: field)
                            return false
                        }
                        if slow {
                            let text = automatic ? inserted : output
                            let status = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                                                       text as CFString)
                            if status == .success {
                                DiagnosticLog.log("AXREPLACE ok")
                                return finish(includingSeparator: separator == nil)
                            }
                            guard status == .attributeUnsupported || status == .notImplemented ||
                                  status == .illegalArgument, selectionOf(field) == range,
                                  let active = axFocusedElement(), CFEqual(active, field) else {
                                _ = select(selection, in: field)
                                return false
                            }
                        }
                        // One input event keeps browser input handlers in the edit path.
                        layoutSwitcher.replaceSelection(with: output)
                        DiagnosticLog.log("REPLACE selection")
                        return finish(includingSeparator: true)
                    }
                    guard selection.length == 0, selectionOf(field) == selection else { return false }
                }
            } else if (selection?.length ?? 0) > 0 || (selection?.location ?? Int.max) < expected.utf16.count
                        || (snapshot?.length ?? Int.max) < expected.utf16.count {
                return false
            }
        }

        guard generation == eventTap.inputGeneration, !phrase || undo else { return false }
        if automatic, let prefix, eventTap.precedingLetter == prefix.source,
           let pair = WordEdit.bufferedPhrase(prefix: prefix, word: original, corrected: corrected,
                                              selection: knownSelection, value: knownValue) {
            (expected, output) = WordEdit.strings(original: pair.source, corrected: pair.result,
                                                  separator: separator, automatic: true)
            inserted = pair.result
            DiagnosticLog.log("CONTEXT buffered")
        }
        // Custom editors may expose no AX text. Preserve their keyboard path.
        if let element {
            guard let current = axFocusedElement(), CFEqual(current, element) else { return false }
        }
        logReplace()
        layoutSwitcher.replaceLastWord(original: expected, corrected: output,
                                       targetLayout: target, slowInjection: slow)
        recordAutomaticEdit(includingSeparator: true)
        scheduleReplacementVerify(field: element, expected: output, start: editStart)
        return true
    }

    /// Layout whose keys produce the dominant script in `text` — so typing after a
    /// convert continues in the language the user clearly meant. Cyrillic-heavy →
    /// .ru, otherwise .en (matches Classifier.flip's own dominant-script rule).
    private func dominantLayout(of text: String) -> Language {
        var cyr = 0, lat = 0
        for u in text.unicodeScalars {
            if (0x0410...0x044F).contains(u.value) || u.value == 0x0401 || u.value == 0x0451 {
                cyr += 1
            } else if (0x41...0x5A).contains(u.value) || (0x61...0x7A).contains(u.value) {
                lat += 1
            }
        }
        return cyr >= lat ? .ru : .en
    }

    /// The AX-focused element's selection as a caret position, or nil when AX
    /// value/selection is unavailable (caller must fall back). `length` is the
    /// current selection width (0 for a plain caret).
    private func axCaret() -> (element: AXUIElement, value: NSString, caret: Int, length: Int)? {
        guard let element = axFocusedElement(),
              let value = axString(element, kAXValueAttribute) else { return nil }
        guard let selection = selectionOf(element), WordEdit.valid(selection, in: value as NSString) else { return nil }
        return (element, value as NSString, NSMaxRange(selection), selection.length)
    }

    /// Converts the last `wordCount` whitespace-delimited words before the caret via
    /// the AX API (atomic edit, no keystrokes), then switches the system layout to
    /// the flipped span's dominant script. Returns false when AX is unavailable or
    /// there is nothing to convert, so the caller can fall back. `flip` maps by the
    /// physical-key table and leaves spaces/punctuation alone, so a multi-word span
    /// flips correctly in one shot.
    private func axConvertTyped(wordCount: Int, flip: (String) -> String) -> Bool {
        guard let (element, ns, caret, _) = axCaret(), caret > 0 else { return false }

        // Walk back from the caret over N words. Skip one trailing separator right
        // before the caret (the space that just ended the word) but keep the words.
        var end = caret
        if isSpanSeparator(ns.character(at: end - 1)) { end -= 1 }
        guard end > 0 else { return false }
        var start = end
        var remaining = wordCount
        while start > 0, remaining > 0 {
            // Skip separators between words, then consume one word.
            while start > 0, isSpanSeparator(ns.character(at: start - 1)) { start -= 1 }
            while start > 0, !isSpanSeparator(ns.character(at: start - 1)) { start -= 1 }
            remaining -= 1
        }
        guard start < end else { return false }

        let range = NSRange(location: start, length: end - start)
        let before = ns.substring(with: range)
        let after = flip(before)
        guard after != before else { return false }

        var cfRange = CFRange(location: start, length: end - start)
        guard let axRange = AXValueCreate(.cfRange, &cfRange),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success,
              AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, after as CFString) == .success else {
            return false
        }
        let target = dominantLayout(of: after)
        layoutSwitcher.switchTo(target)
        let added = wordCount == 1 ? after[...] : after.prefix { !$0.isWhitespace }
        SettingsStore.shared.recordSavings(added.filter { $0.isLetter }.count, target: target)
        DiagnosticLog.log("CONVERTTYPED")
        return true
    }

    /// Word boundary for convert-typed spans: any non-alphanumeric UTF-16 unit.
    private func isSpanSeparator(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return !(Character(scalar).isLetter || Character(scalar).isNumber)
    }

    /// Do not attribute a later keystroke or another field's value to this edit.
    private func scheduleReplacementVerify(field: AXUIElement?, expected: String, start: Int?) {
        guard SettingsStore.shared.diagnosticLogging, let field, let start else { return }
        let generation = eventTap.inputGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.eventTap.inputGeneration == generation,
                  let focused = self.axFocusedElement(), CFEqual(field, focused),
                  let selection = self.selectionOf(field),
                  let value = self.axString(field, kAXValueAttribute) as NSString? else {
                DiagnosticLog.log("VERIFY unavailable")
                return
            }
            let matched = WordEdit.range(in: value, selection: selection, expected: expected,
                                         allowCompletion: true)?.location == start
            let tail = value.length > 40 ? value.substring(from: value.length - 40) : (value as String)
            DiagnosticLog.verbose("VERIFY value=\"\(tail.replacingOccurrences(of: "\n", with: "\\n"))\"")
            DiagnosticLog.log("VERIFY matched=\(matched)")
        }
    }
}

// MARK: - NSMenuDelegate

extension LinotypeApp: NSMenuDelegate {
    /// Re-reads state that can drift while the menu is closed (login item toggled
    /// in System Settings, pause timer, counter) and rebuilds the dynamic sections.
    func menuWillOpen(_ menu: NSMenu) {
        setupLoginItem()
        refreshAccess()
    }
}

// MARK: - EventTapDelegate

extension LinotypeApp: EventTapDelegate {

    // The delegate runs on the main run loop (the tap source is on main). CoreML
    // inference is fast (<1 ms) and TIS APIs (layout) MUST run on main — so all of
    // text edits stay synchronous. UI and statistics can wait until the tap returns.

    func eventTap(_ tap: EventTap, earlyWord word: String) -> String? {
        guard isEnabled, let classifier else { return nil }
        let current = layoutSwitcher.currentLayout
        let speedFloor = tap.quickTyping ? 0.99 : 0.992
        guard let corrected = classifier.earlyCorrection(word, current: current, minimum: speedFloor, policy: tap.policy),
              !Personalization.shared.protectPrefix(classifier.latinKey(word, current: current), current: current)
        else { return nil }
        // The last physical key has not reached the field yet.
        guard replaceWord(String(word.dropLast()), with: corrected, separator: nil,
                          target: current.opposite, automatic: true) else { return nil }
        lastCorrection = (word, corrected, nil, current, Date(), tap.inputGeneration)
        SettingsStore.shared.count(.early)
        DiagnosticLog.log("EARLY")
        DiagnosticLog.verbose("EARLY \"\(word)\"→\"\(corrected)\"")
        announceSwitch(current.opposite)
        return corrected
    }

    // Once typing continues after an early edit, undo and learning belong to
    // the completed word, not just the first four or five letters.
    func eventTap(_ tap: EventTap, finishedEarly word: String, source: String, separator: Character) {
        guard let classifier, let from = TypingPolicy.script(source),
              TypingPolicy.script(word) == from.opposite, word.count <= 40 else { return }
        let parts = classifier.splitToken(word, current: from.opposite)
        let original = classifier.correct(word: parts.word, targetLayout: from) + parts.suffix
        guard original.hasPrefix(source) else { return }
        var result = word
        if SettingsStore.shared.liveYo, let yo = yoficator.yoify(parts.word),
           replaceWord(word, with: yo + parts.suffix, separator: separator, target: from.opposite, automatic: true) {
            result = yo + parts.suffix
        }
        lastCorrection = (original, result, separator, from, Date(), tap.inputGeneration)
        wordCredit = SettingsStore.shared.recordSavings(result.count, target: from.opposite)
    }

    func eventTap(_ tap: EventTap, didCompleteWord word: String, separator: Character) {
        guard isEnabled, let classifier else { return }
        let current = layoutSwitcher.currentLayout
        let parts = classifier.splitToken(word, current: current)
        if !tap.policy.permits(word) {
            if current == .ru, SettingsStore.shared.liveYo, let yo = yoficator.yoify(parts.word),
               replaceWord(word, with: yo + parts.suffix, separator: separator, target: current, automatic: true) {
                lastCorrection = (word, yo + parts.suffix, separator, current, Date(), tap.inputGeneration)
                wordCredit = SettingsStore.shared.recordSavings(SettingsStore.formattingCost(word, yo + parts.suffix))
            }
            return
        }
        let learning = Personalization.shared
        let preferred = learning.preference(classifier.latinKey(parts.word, current: current), previous: tap.feedbackContext)
        let bias = learning.bias(app: tap.activeApp, target: current.opposite)

        // The token itself starts with a dual-key symbol ('nj, ;t, ,skj): blind-
        // typed EN it may begin with a RU letter, so try the whole-token reading
        // before the model — short candidates never clear the model threshold.
        if current == .en, !tap.policy.protectedToken, word.count >= 2,
           let candidate = classifier.leadingKeyWord(word, current: .en) {
            let resolved = SettingsStore.shared.liveYo
                ? yoficator.yoify(candidate) ?? candidate : candidate
            if replaceWord(word, with: resolved, separator: separator, target: .ru, automatic: true,
                           flexibleLeading: true,
                           record: { source, result in
                self.lastCorrection = (source, result, separator, current, Date(), tap.inputGeneration)
            }) {
                DiagnosticLog.verbose("WORD \"\(word)\" leading-key=\(word.first!) branch=a ru=\(resolved) cur=\(current.short) decision=true")
                DiagnosticLog.log("WORD decision=true")
                wordCredit = SettingsStore.shared.recordSavings(resolved.count, target: .ru)
                announceSwitch(.ru)
                return
            }
        }

        guard let decision = classifier.decision(word, current: current, policy: tap.policy,
                                                 base: 0.85, preference: preferred, bias: bias) else {
            DiagnosticLog.verbose("WORD skip \"\(word)\" reason=no-decision")
            return
        }
        let lang = current.opposite
        let confidence = decision.confidence
        // lang= is the classifier's own verdict, not the target layout; src=
        // names the evidence that made the call (model vs lexicon vs context).
        DiagnosticLog.verbose("WORD \"\(word)\" lang=\(decision.modelLanguage.short) conf=\(String(format: "%.2f", confidence)) cur=\(current.short) decision=\(decision.switchLayout) src=\(decision.evidence)")
        DiagnosticLog.log("WORD decision=\(decision.switchLayout)")

        if decision.switchLayout {
            var corrected = decision.stem

            // The model is overconfident on short out-of-vocabulary garbage; if the
            // result isn't a real word in the target language, a correction would
            // make things worse than leaving the typo alone.
            if !decision.trusted, corrected.count <= 4, !isValidWord(corrected, language: lang) {
                DiagnosticLog.log("WORD veto")
                return
            }

            // Apply ёфикация after the switch too: "tot" → "еще" → "ещё".
            if SettingsStore.shared.liveYo, let yo = yoficator.yoify(corrected) { corrected = yo }
            corrected += decision.suffix
            if let opener = tap.outerOpener, (opener == "«" && lang == .en || opener == "\"" && lang == .ru) {
                // The separator is still held by the tap. Include a closing quote
                // in the replacement itself so a single edit changes both marks.
                let closes = separator == "»" || separator == "\""
                let source = String(opener) + word
                let result = (lang == .ru ? "«" : "\"") + corrected + (closes ? (lang == .ru ? "»" : "\"") : "")
                let remaining: Character? = closes ? nil : separator
                guard replaceWord(source, with: result, separator: remaining, target: lang,
                                  automatic: true, flexibleLeading: true) else { return }
                tap.updateQuoteEdit(original: source, replacement: result, separator: remaining)
                let undo = source + (closes ? String(separator) : "")
                lastCorrection = (undo, result, remaining, current, Date(), tap.inputGeneration)
                wordCredit = SettingsStore.shared.recordSavings(corrected.count, target: lang)
                announceSwitch(lang)
                return
            }
            var context: (source: String, result: String)?
            if lang == .ru, let letter = tap.precedingLetter,
               let prefix = classifier.russianPrefix(letter, confidence: confidence) {
                context = (letter, prefix)
            }
            guard replaceWord(word, with: corrected, separator: separator, target: lang,
                              automatic: true, prefix: context, record: { source, result in
                self.lastCorrection = (source, result, separator, current, Date(), tap.inputGeneration)
            }) else { return }
            wordCredit = SettingsStore.shared.recordSavings(corrected.count, target: lang)
            announceSwitch(lang)
            return
        }

        // Correct layout: ёфикация only (silent).
        if SettingsStore.shared.liveYo, let yo = yoficator.yoify(parts.word) {
            if replaceWord(word, with: yo + parts.suffix, separator: separator, target: current, automatic: true) {
                lastCorrection = (word, yo + parts.suffix, separator, current, Date(), tap.inputGeneration)
                wordCredit = SettingsStore.shared.recordSavings(SettingsStore.formattingCost(word, yo + parts.suffix))
            }
        }
    }

    private func announceSwitch(_ lang: Language) {
        DispatchQueue.main.async { [weak self] in
            SettingsStore.shared.incrementSwitchCount()
            self?.updateStatsItem()
            self?.hud.show(lang.hudLabel)
            self?.playSwitchSound()
        }
    }

    @discardableResult
    func eventTap(_ tap: EventTap, didReceiveDoubleShift word: String, separator: Character?) -> String? {
        guard let classifier else { return nil }
        let dt = Date().timeIntervalSince(lastManualSwitchAt)
        // Ignore taps that arrive before the previous replacement has settled.
        guard dt > 0.12 else {
            DiagnosticLog.log("DEBOUNCE")
            return nil
        }
        lastManualSwitchAt = Date()

        // Undo is valid only for the same word and input generation. It
        // must still match: any keystroke or click since the correction means the
        // user is acting on new text, not undoing the old one, so fall through to
        // a genuine manual switch of the current word instead.
        if let last = lastCorrection, last.generation == tap.inputGeneration, word == last.corrected,
           Date().timeIntervalSince(last.at) < 5.0 {
            let credit = wordCredit
            lastCorrection = nil
            let layoutBeforeUndo = layoutSwitcher.currentLayout
            guard replaceWord(last.corrected, with: last.original, separator: last.separator,
                              target: last.fromLayout, automatic: false, undo: true) else { return nil }
            SettingsStore.shared.reverse(credit)
            if last.fromLayout != layoutBeforeUndo {
                let key = classifier.splitToken(last.original, current: last.fromLayout).word
                Personalization.shared.feedback(latin: classifier.latinKey(key, current: last.fromLayout),
                    prefer: last.fromLayout, previous: tap.feedbackContext, app: tap.activeApp, undo: true)
            }
            SettingsStore.shared.count(.undo)
            DiagnosticLog.log("UNDO")
            hud.show(last.fromLayout.hudLabel)
            playSwitchSound()
            return last.original
        }

        // A single manual switch is evidence, never a permanent rule.
        let targetLayout = layoutSwitcher.currentLayout.opposite
        let parts = classifier.splitToken(word, current: targetLayout.opposite)
        let converted = classifier.correct(word: parts.word, targetLayout: targetLayout)
        let corrected = (SettingsStore.shared.liveYo ? yoficator.yoify(converted) ?? converted : converted) + parts.suffix
        DiagnosticLog.log("MANUAL")
        DiagnosticLog.verbose("MANUAL \"\(word)\"→\"\(corrected)\"")
        guard replaceWord(word, with: corrected, separator: separator,
                          target: targetLayout, automatic: false) else { return nil }
        if word != corrected { SettingsStore.shared.recordSavings(corrected.count, target: targetLayout) }
        Personalization.shared.feedback(latin: classifier.latinKey(parts.word, current: targetLayout.opposite),
            prefer: targetLayout, previous: tap.feedbackContext, app: tap.activeApp, undo: false)
        SettingsStore.shared.incrementSwitchCount()
        updateStatsItem()
        hud.show(targetLayout.hudLabel)
        playSwitchSound()
        return corrected
    }

    func quoteTarget(tail: String) -> QuoteTarget? {
        readQuoteTarget(tail)
    }

    func eventTap(_ tap: EventTap, substituteDeletingLast deleteCount: Int, with text: String) {
        layoutSwitcher.substitute(deleteCount: deleteCount, with: text)
    }

    /// A word follows a dual-key boundary (the quote key of ЙЦУКЕН). Three
    /// readings, first match wins: (a) leading key + flipped tail is a lexicon
    /// RU word → replace the whole token ("nj → Это); (b) quote key + a tail
    /// that switches on its own → flip the tail and turn the raw " into the
    /// opening mark ("ghbdtn → «привет); (c) no leading-key reading → false,
    /// and the tap's normal quote/word rules apply ("Hello" stays "Hello").
    func eventTap(_ tap: EventTap, leadingKeyWord word: String, leading: Character,
                  context: String?, separator: Character) -> Bool {
        guard isEnabled, let classifier, layoutSwitcher.currentLayout == .en,
              !tap.policy.protectedToken, word.count >= 2 else { return false }
        let token = String(leading) + word
        // The same technical contexts the quote rules refuse — code,
        // URLs, key paths — never get the leading-key reading.
        let technical = Typography.unsafe((context ?? "") + token)

        func finish(_ branch: String, corrected: String) {
            DiagnosticLog.verbose("WORD \"\(token)\" leading-key=\(leading) branch=\(branch) ru=\(corrected) cur=en decision=true")
            DiagnosticLog.log("WORD decision=true")
            wordCredit = SettingsStore.shared.recordSavings(corrected.count, target: .ru)
            announceSwitch(.ru)
        }
        func record(_ start: Date) -> (String, String) -> Void {
            return { source, result in
                self.lastCorrection = (source, result, separator, .en, start, tap.inputGeneration)
            }
        }

        if !technical, separator != "\"",
           var candidate = classifier.leadingKeyWord(token, current: .en) {
            if SettingsStore.shared.liveYo, let yo = yoficator.yoify(candidate) { candidate = yo }
            let start = Date()
            if replaceWord(token, with: candidate, separator: separator, target: .ru,
                           automatic: true, flexibleLeading: true, record: record(start)) {
                tap.updateQuoteEdit(original: token, replacement: candidate, separator: separator)
                finish("a", corrected: candidate)
                return true
            }
        }

        if !technical, word == word.lowercased(), leading == "'" {
            let preferred = Personalization.shared.preference(
                classifier.latinKey(word, current: .en), previous: tap.feedbackContext)
            let bias = Personalization.shared.bias(app: tap.activeApp, target: .ru)
            if let decision = classifier.decision(word, current: .en, policy: tap.policy,
                                                  base: 0.85, preference: preferred, bias: bias),
               decision.switchLayout {
                var stem = decision.stem
                if SettingsStore.shared.liveYo, let yo = yoficator.yoify(stem) { stem = yo }
                let corrected = stem + decision.suffix
                // The tail proved Russian, so the quote opens a RU sentence even
                // from the EN layout (nested depth still comes from the context).
                let options = SettingsStore.shared
                let opening = options.typographyMode == .live && options.smartQuotes
                    ? String(Typography.quote(after: context ?? "", russian: true)) : String(leading)
                let start = Date()
                if replaceWord(token, with: opening + corrected, separator: separator,
                               target: .ru, automatic: true, flexibleLeading: true,
                               record: record(start)) {
                    finish("b", corrected: opening + corrected)
                    return true
                }
            }
        }

        if classifier.letterKeyTable[leading] != nil {
            DiagnosticLog.verbose("WORD \"\(token)\" leading-key=\(leading) branch=c cur=en decision=false")
        }
        return false
    }

    func eventTapDidRequestConvertSelection(_ tap: EventTap) {
        guard let classifier else { return }
        let flip: (String) -> String = { classifier.flip($0) }

        // A real selection → convert it, exactly as before.
        if let caret = axCaret(), caret.length > 0 {
            convertSelection(transform: flip, layout: true)
            return
        }

        // No selection → convert the just-typed word(s). Repeated presses within
        // the window extend the span; any keystroke since (changed generation) or a
        // lapsed window starts a fresh single-word run.
        let now = Date()
        let uninterrupted = tap.inputGeneration == convertTypedGeneration
        if uninterrupted, now.timeIntervalSince(lastConvertTypedAt) <= Self.convertTypedWindow {
            convertTypedWordCount += 1
        } else {
            convertTypedWordCount = 1
        }
        lastConvertTypedAt = now
        convertTypedGeneration = tap.inputGeneration

        if axConvertTyped(wordCount: convertTypedWordCount, flip: flip) {
            hud.show("RU/EN")
            playSwitchSound()
            return
        }

        // AX unavailable (e.g. a field that doesn't expose its value): select the
        // last word with ⇧⌥← and run the copy→flip→paste path. Single word only.
        DiagnosticLog.log("CONVERTTYPED fallback")
        convertTypedWordCount = 0  // no extend across the fallback path
        layoutSwitcher.selectWordLeft()
        convertSelection(transform: flip, layout: true)
    }

    func eventTapDidRequestSmartQuotes(_ tap: EventTap) {
        convertSelection(transform: Typography.quoted, layout: false)
    }

    func eventTapDidRequestPlainPaste(_ tap: EventTap) {
        pastePlainFromClipboard()
    }

    /// Copies the selection, applies `transform`, and pastes the result back,
    /// restoring the clipboard afterwards. Does nothing if nothing is selected or
    /// the transform is a no-op.
    private func convertSelection(transform: @escaping (String) -> String, layout: Bool) {
        DispatchQueue.main.async {
            let pb = NSPasteboard.general
            let saved = ClipboardSnapshot(pb)
            let savedChange = pb.changeCount
            let generation = self.eventTap.inputGeneration
            let app = self.frontApp()
            let field = self.axFocusedElement()
            let range = field.flatMap(self.selectionOf)

            self.layoutSwitcher.sendCommand(keyCode: 0x08)  // ⌘C
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard pb.changeCount != savedChange,
                      self.eventTap.inputGeneration == generation, self.frontApp() == app else { return }
                if let field {
                    guard let focused = self.axFocusedElement(), CFEqual(field, focused),
                          self.selectionOf(field) == range else { return }
                }
                let copied = pb.changeCount
                guard let selected = pb.string(forType: .string), !selected.isEmpty else {
                    saved.restore(pb, ifUnchanged: copied)
                    return
                }
                let converted = transform(selected)
                guard converted != selected else {
                    saved.restore(pb, ifUnchanged: copied)
                    return
                }
                guard pb.changeCount == copied else { return }
                pb.clearContents()
                guard pb.setString(converted, forType: .string) else { saved.restore(pb, ifUnchanged: pb.changeCount); return }
                let written = pb.changeCount
                self.layoutSwitcher.sendCommand(keyCode: 0x09)  // ⌘V
                self.hud.show(layout ? "RU/EN" : "«»")
                if layout {
                    self.playSwitchSound()
                    let changed = zip(selected, converted).filter { $0 != $1 }.count
                    SettingsStore.shared.recordSavings(changed, target: self.dominantLayout(of: converted))
                } else {
                    SettingsStore.shared.recordSavings(SettingsStore.formattingCost(selected, converted))
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    saved.restore(pb, ifUnchanged: written)
                }
            }
        }
    }

}

// MARK: - Plain paste (⌘⇧V)

/// One AX write attempt of the plain-paste ladder, with the pre-write value
/// snapshot the deferred verification compares against.
private struct PasteWriteAttempt {
    let attempt: PlainPastePlan.Attempt
    let snapshot: String?
    static func failed(_ attempt: PlainPastePlan.Attempt) -> PasteWriteAttempt {
        PasteWriteAttempt(attempt: attempt, snapshot: nil)
    }
}

/// Outcome of the AX half of the plain-paste ladder.
private enum PasteAXResult { case done, verifying, fallback }

extension LinotypeApp {

    /// ⌘⇧V: the tap already absorbed the hotkey. Ladder in strict order —
    /// AX selection write, AX whole-value write, then synthetic ⌘V over a
    /// temporarily plain clipboard — moving down only when the route above
    /// refused. Log lines carry only lengths and the path taken, never the
    /// clipboard contents.
    private func pastePlainFromClipboard() {
        let pb = NSPasteboard.general
        guard let plain = PlainPaste.payload(from: pb.string(forType: .string)) else {
            // Absorbed anyway; nothing pasteable is a quiet no-op.
            DiagnosticLog.log("PASTE empty")
            return
        }
        switch plainPasteViaAX(plain: plain) {
        case .done, .verifying: return
        case .fallback: pasteViaClipboard(plain: plain)
        }
    }

    /// AX paths 1–2. Returns .verifying while the deferred noop check is
    /// pending — it schedules the clipboard fallback itself when needed.
    private func plainPasteViaAX(plain: String) -> PasteAXResult {
        guard let field = axFocusedElement() else { return .fallback }
        AXUIElementSetMessagingTimeout(field, 0.08)

        let selection = selectionOf(field)
        let generation = eventTap.inputGeneration
        let clipboard = NSPasteboard.general.changeCount
        var write = pasteSelectedText(plain, in: field)
        var route = PlainPastePlan.route(afterSelectedText: write.attempt)
        if case .axValue = route {
            write = pasteValue(plain, in: field)
            route = PlainPastePlan.route(afterValueWrite: write.attempt)
        }
        guard let focused = axFocusedElement(), CFEqual(field, focused),
              clipboard == NSPasteboard.general.changeCount else { return .done }
        guard route == .verify else { return .fallback }
        guard let selection, let snapshot = write.snapshot,
              let expected = PlainPaste.spliced(snapshot as NSString, selection: selection, with: plain),
              expected != snapshot else { return .done }
        let context = PasteContext(generation: generation, clipboard: clipboard, selection: selection)
        return verifyAXWrite(field: field, snapshot: snapshot, plain: plain, context: context)
    }

    /// Path 1: replace the selection (caret included) via kAXSelectedTextAttribute.
    /// Reading the selected range first doubles as the editability proof — a
    /// field that cannot even report it gets no blind write.
    private func pasteSelectedText(_ text: String, in field: AXUIElement) -> PasteWriteAttempt {
        let role = axString(field, kAXRoleAttribute) ?? "?"
        guard Self.axTextRoles.contains(role),
              axString(field, kAXSubroleAttribute) != "AXSecureTextField" else {
            return .failed(.ineligible)
        }
        guard selectionOf(field) != nil else { return .failed(.readRejected) }
        let snapshot = axString(field, kAXValueAttribute)
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString,
                                           text as CFString) == .success else {
            return .failed(.writeRejected)
        }
        DiagnosticLog.log("PASTE ax n=\(text.utf16.count)")
        return PasteWriteAttempt(attempt: .accepted, snapshot: snapshot)
    }

    /// Path 2: the field refused a selection write (documented behavior of
    /// WebKit/Electron inputs) — splice the plain text into the whole kAXValue
    /// at the selection and write the value back.
    private func pasteValue(_ text: String, in field: AXUIElement) -> PasteWriteAttempt {
        guard let selection = selectionOf(field),
              let value = axString(field, kAXValueAttribute),
              let spliced = PlainPaste.spliced(value as NSString, selection: selection, with: text) else {
            return .failed(.readRejected)
        }
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString,
                                           spliced as CFString) == .success else {
            return .failed(.writeRejected)
        }
        DiagnosticLog.log("PASTE ax-value n=\(text.utf16.count)")
        return PasteWriteAttempt(attempt: .accepted, snapshot: value)
    }

    /// Deferred noop check: some inputs accept an AX write and silently drop
    /// the change. If the value is unchanged after 250 ms the field refused it
    /// and the clipboard fallback takes over; unreadable value means the write
    /// cannot be disproven and counts as done.
    private func verifyAXWrite(field: AXUIElement, snapshot: String, plain: String,
                               context: PasteContext) -> PasteAXResult {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let outcome: PlainPastePlan.Verify
            if let current = self.axString(field, kAXValueAttribute) {
                outcome = current == snapshot ? .unchanged : .changed
            } else {
                outcome = .unavailable
            }
            switch PlainPastePlan.route(afterVerify: outcome) {
            case .clipboard:
                guard let focused = self.axFocusedElement(),
                      context.canRetry(sameField: CFEqual(focused, field),
                                       generation: self.eventTap.inputGeneration,
                                       clipboard: NSPasteboard.general.changeCount,
                                       selection: self.selectionOf(field)) else { return }
                DiagnosticLog.log("PASTE ax noop → fallback")
                self.pasteViaClipboard(plain: plain)
            case .done:
                DiagnosticLog.log(outcome == .changed ? "PASTE verify ok" : "PASTE verify unavailable")
            default:
                break
            }
        }
        return .verifying
    }

    /// Path 3: swap the clipboard to plain text, paste synthetically (the
    /// injected ⌘V carries the marker, so our own tap ignores it), then put the
    /// user's clipboard back — unless they copied something new in the meantime.
    private func pasteViaClipboard(plain: String) {
        let pb = NSPasteboard.general
        let saved = ClipboardSnapshot(pb)
        pb.clearContents()
        pb.setString(plain, forType: .string)
        let writtenChange = pb.changeCount
        layoutSwitcher.sendCommand(keyCode: 0x09)  // ⌘V
        DiagnosticLog.log("PASTE fallback n=\(plain.utf16.count)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            saved.restore(pb, ifUnchanged: writtenChange)
        }
    }
}

/// Keep HUD panels nonactivating and delegate material rendering to AppKit.
func hudSurface(_ content: NSView) -> NSView {
    let bounds = NSRect(origin: .zero, size: content.frame.size)
    if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
        let glass = NSGlassEffectView(frame: bounds)
        glass.cornerRadius = bounds.height / 2
        glass.contentView = content
        return glass
    }
    let blur = NSVisualEffectView(frame: bounds)
    blur.material = .hudWindow
    blur.state = .active
    blur.wantsLayer = true
    blur.layer?.cornerRadius = 12
    blur.layer?.masksToBounds = true
    blur.addSubview(content)
    return blur
}

#if !INPUT_TESTS
extension LinotypeApp: SPUUpdaterDelegate {
    private func startUpdater() -> Bool {
        if updaterStarted { return true }
        do {
            try updates.start()
            updaterStarted = true
            return true
        } catch {
            panel.update.display(.failed(error.localizedDescription))
            return false
        }
    }

    private func configureUpdateChecks(_ enabled: Bool) {
        updateTimer?.invalidate()
        updateTimer = nil
        guard enabled else { showUpdate(false); return }
        let interval: TimeInterval = 24 * 3600
        let last = UserDefaults.standard.object(forKey: "lastLinotypeUpdateCheck") as? Date ?? .distantPast
        let timer = Timer(fire: min(last.addingTimeInterval(interval), Date().addingTimeInterval(interval)),
                          interval: interval, repeats: true) { [weak self] _ in
            guard let self, self.startUpdater(), self.updates.canCheckForUpdates else { return }
            UserDefaults.standard.set(Date(), forKey: "lastLinotypeUpdateCheck")
            self.updates.checkForUpdateInformation()
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .default)
        updateTimer = timer
        let found = UserDefaults.standard.integer(forKey: "availableLinotypeBuild")
        let current = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        showUpdate(found > current)
    }

    private func showUpdate(_ available: Bool) {
        panel.updateAvailable = available
        badge?.removeFromSuperview()
        badge = nil
        guard let button = statusItem.button else { return }
        button.setAccessibilityLabel(available ? "Linotype, доступно обновление" : "Linotype")
        guard available else { return }
        let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)!)
        dot.contentTintColor = .systemOrange
        dot.frame = NSRect(x: button.bounds.width - 7, y: button.bounds.height - 8, width: 6, height: 6)
        dot.autoresizingMask = [.minXMargin, .minYMargin]
        button.addSubview(dot)
        badge = dot
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        UserDefaults.standard.set(Int(item.versionString) ?? 0, forKey: "availableLinotypeBuild")
        showUpdate(updateTimer != nil)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        UserDefaults.standard.removeObject(forKey: "availableLinotypeBuild")
        showUpdate(false)
    }
}
#endif
