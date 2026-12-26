import Foundation

extension Notification.Name {
    static let linotypeSettingsChanged = Notification.Name("linotypeSettingsChanged")
}

/// Persistent app settings, backed by UserDefaults.
final class SettingsStore {

    #if INPUT_TESTS
    static let shared = SettingsStore(defaults: isolatedDefaults)
    #else
    static let shared = SettingsStore()
    #endif
    private let d: UserDefaults
    private let now: () -> Date
    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        d = defaults
        self.now = now
    }

    private enum Keys {
        static let autoSwitch = "autoSwitchEnabled"
        static let excludedApps = "excludedBundleIDs"
        static let switchCount = "switchCount"
        static let showHUD = "showHUD"
        static let smartDashes = "smartDashes"
        static let manualTrigger = "manualTrigger"
        static let switchSound = "switchSound"
        static let smartYo = "smartYo"
        static let diagnosticLogging = "diagnosticLogging"
        static let plainPaste = "plainPaste"
        static let didOnboard = "didOnboard"
        static let switchesRuToEn = "switchesRuToEn"
        static let switchesEnToRu = "switchesEnToRu"
        static let keystrokesSaved = "keystrokesSaved"
    }

    enum TypographyMode: String { case live, afterPause }
    var typographyMode: TypographyMode {
        get { TypographyMode(rawValue: d.string(forKey: "typographyMode") ?? "") ?? .live }
        set { d.set(newValue.rawValue, forKey: "typographyMode") }
    }

    var liveYo: Bool { typographyMode == .live && smartYo }

    var reviewSpacing: Bool {
        get { d.object(forKey: "reviewSpacing") as? Bool ?? true }
        set { d.set(newValue, forKey: "reviewSpacing") }
    }

    /// What triggers a manual switch of the last word.
    enum ManualTrigger: Int {
        case doubleShift = 0
        case doubleOption = 1
        case singleOption = 2
    }

    /// Apps where interception is off by default (terminals, IDEs).
    static let defaultExclusions: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.VSCode",
        "com.jetbrains.intellij",
        "com.jetbrains.AppCode",
        "com.sublimetext.4",
        "com.panic.Nova",
        "com.apple.dt.Xcode",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
    ]

    var autoSwitchEnabled: Bool {
        get { d.object(forKey: Keys.autoSwitch) == nil ? true : d.bool(forKey: Keys.autoSwitch) }
        set { d.set(newValue, forKey: Keys.autoSwitch) }
    }

    /// Show the РУ/EN HUD on a switch (default on).
    var showHUD: Bool {
        get { d.object(forKey: Keys.showHUD) == nil ? true : d.bool(forKey: Keys.showHUD) }
        set { d.set(newValue, forKey: Keys.showHUD) }
    }

    /// Smart dashes: digit-digit → en dash, space-hyphen-space → em dash (default on).
    var smartDashes: Bool {
        get { d.object(forKey: Keys.smartDashes) as? Bool ?? true }
        set { d.set(newValue, forKey: Keys.smartDashes) }
    }

    var smartQuotes: Bool {
        get { d.object(forKey: "smartQuotes") as? Bool ?? true }
        set { d.set(newValue, forKey: "smartQuotes") }
    }

    var smartEllipsis: Bool {
        get { d.object(forKey: "smartEllipsis") as? Bool ?? true }
        set { d.set(newValue, forKey: "smartEllipsis") }
    }

    var manualTrigger: ManualTrigger {
        get { ManualTrigger(rawValue: d.integer(forKey: Keys.manualTrigger)) ?? .doubleShift }
        set { d.set(newValue.rawValue, forKey: Keys.manualTrigger) }
    }

    /// Soft sound on a switch (default off).
    var switchSound: Bool {
        get { d.bool(forKey: Keys.switchSound) }
        set { d.set(newValue, forKey: Keys.switchSound) }
    }

    /// Place ё in unambiguous words (default on).
    var smartYo: Bool {
        get { d.object(forKey: Keys.smartYo) as? Bool ?? true }
        set { d.set(newValue, forKey: Keys.smartYo) }
    }

    /// ⌘⇧V inserts the clipboard as plain text, everywhere the tap is active (default on).
    var plainPaste: Bool {
        get { d.object(forKey: Keys.plainPaste) == nil ? true : d.bool(forKey: Keys.plainPaste) }
        set { d.set(newValue, forKey: Keys.plainPaste) }
    }

    var excludedBundleIDs: Set<String> {
        get {
            if let arr = d.array(forKey: Keys.excludedApps) as? [String] { return Set(arr) }
            return Self.defaultExclusions
        }
        set { d.set(Array(newValue).sorted(), forKey: Keys.excludedApps) }
    }

    /// Write a local diagnostic log of switching decisions (default off).
    var diagnosticLogging: Bool {
        get { d.bool(forKey: Keys.diagnosticLogging) }
        set {
            d.set(newValue, forKey: Keys.diagnosticLogging)
            if !newValue { verboseLogging = false }
        }
    }

    // Consent expires after ten minutes or on quit. Ignore legacy persisted flags.
    static let verboseDuration: TimeInterval = 10 * 60
    private var verboseUntil = Date.distantPast
    var verboseRemaining: TimeInterval { max(0, verboseUntil.timeIntervalSince(now())) }
    var verboseLogging: Bool {
        get { verboseRemaining > 0 }
        set { verboseUntil = newValue && diagnosticLogging ? now().addingTimeInterval(Self.verboseDuration) : .distantPast }
    }

    // MARK: - Onboarding

    /// Whether the first-run Accessibility onboarding has been shown.
    var didOnboard: Bool {
        get { d.bool(forKey: Keys.didOnboard) }
        set { d.set(newValue, forKey: Keys.didOnboard) }
    }

    var switchCount: Int {
        get { d.integer(forKey: Keys.switchCount) }
        set { d.set(newValue, forKey: Keys.switchCount) }
    }

    func incrementSwitchCount() {
        switchCount += 1
    }

    // MARK: - Statistics

    var switchesRuToEn: Int { get { d.integer(forKey: Keys.switchesRuToEn) } set { d.set(newValue, forKey: Keys.switchesRuToEn) } }
    var switchesEnToRu: Int { get { d.integer(forKey: Keys.switchesEnToRu) } set { d.set(newValue, forKey: Keys.switchesEnToRu) } }

    /// Rough count of keystrokes the user didn't have to redo — one corrected word
    /// would otherwise have been deleted and retyped, so its length is the saving.
    var keystrokesSaved: Int { get { d.integer(forKey: Keys.keystrokesSaved) } set { d.set(newValue, forKey: Keys.keystrokesSaved) } }

    /// Records one automatic correction: direction, keystrokes saved, and the word.
    /// Auto-corrections only — manual switches and silent ёфикация stay out so the
    /// numbers reflect what the model did unprompted.
    func recordCorrection(from: Language, to: Language, corrected: String) {
        if from == .ru && to == .en { switchesRuToEn += 1 }
        else if from == .en && to == .ru { switchesEnToRu += 1 }

        keystrokesSaved += corrected.count

    }

    enum Metric: String, CaseIterable {
        case early, undo, declined, edits, editMicros
        // syncWithSystem() cost per keystroke (see EventTap.noteSyncCost).
        case layoutSyncs, layoutSyncMicros
    }

    func metric(_ key: Metric) -> Int { d.integer(forKey: "stats." + key.rawValue) }

    func count(_ key: Metric, by amount: Int = 1) {
        d.set(metric(key) + amount, forKey: "stats." + key.rawValue)
    }

    /// Clears every statistic, including the plain switch counter.
    func resetStatistics() {
        for key in Metric.allCases { d.removeObject(forKey: "stats." + key.rawValue) }
        switchCount = 0
        switchesRuToEn = 0
        switchesEnToRu = 0
        keystrokesSaved = 0
    }
}
