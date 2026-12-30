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
        #if DEBUG
        static let diagnosticLogging = "diagnosticLogging"
        #endif
        static let plainPaste = "plainPaste"
        static let didOnboard = "didOnboard"
        static let switchesRuToEn = "switchesRuToEn"
        static let switchesEnToRu = "switchesEnToRu"
        static let typography = "stats.typography"
        static let pace = "stats.typingPace"
        static let daily = "stats.dailyCorrections"
        static let keystrokesSaved = "keystrokesSaved"
    }

    enum TypographyMode: String { case live, afterPause }
    var typographyMode: TypographyMode {
        get { TypographyMode(rawValue: d.string(forKey: "typographyMode") ?? "") ?? .live }
        set { d.set(newValue.rawValue, forKey: "typographyMode") }
    }

    var liveYo: Bool { typographyMode == .live && smartYo }

    var showReviewHint: Bool {
        get { d.object(forKey: "showReviewHint") as? Bool ?? true }
        set { d.set(newValue, forKey: "showReviewHint") }
    }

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

    #if DEBUG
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

    #else
    var diagnosticLogging: Bool { false }
    #endif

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

    // Active typing pace, not elapsed session time. Only a weighted average and
    // its sample weight survive a restart, never event timestamps or text.
    private struct Pace {
        var mean: Double = 0
        var weight: Int = 0
        var unsaved = 0
    }

    private lazy var pace: Pace = {
        guard let values = d.dictionary(forKey: Keys.pace),
              let mean = values["mean"] as? Double, (0.035...1.5).contains(mean),
              let weight = values["weight"] as? Int, (1...400).contains(weight) else { return Pace() }
        return Pace(mean: mean, weight: weight)
    }()

    func sampleTypingInterval(_ interval: TimeInterval) {
        guard (0.035...1.5).contains(interval) else { return }
        pace.weight = min(400, pace.weight + 1)
        pace.mean += (interval - pace.mean) / Double(pace.weight)
        pace.unsaved += 1
        if pace.unsaved >= 40 { saveTypingPace() }
    }

    func saveTypingPace() {
        guard pace.unsaved > 0 else { return }
        d.set(["mean": pace.mean, "weight": pace.weight] as [String: Any], forKey: Keys.pace)
        pace.unsaved = 0
    }

    var charactersPerMinute: Int? {
        pace.weight >= 40 ? Int((60 / pace.mean).rounded()) : nil
    }

    var estimatedSecondsSaved: Int {
        let seconds = Double(keystrokesSaved) * (pace.weight >= 40 ? pace.mean : 0.25)
        return Int(seconds.rounded())
    }

    struct Day {
        let date: Date
        let count: Int?
    }

    private func week(ending date: Date) -> [(date: Date, key: String)] {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: date)
        return (-6...0).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = parts.year, let m = parts.month, let d = parts.day else { return nil }
            return (day, "\(y)-\(m)-\(d)")
        }
    }

    var lastSevenDays: [Day] {
        let counts = d.dictionary(forKey: Keys.daily) as? [String: Int] ?? [:]
        var started = false
        return week(ending: now()).map { day in
            if counts[day.key] != nil { started = true }
            return Day(date: day.date, count: started ? counts[day.key] ?? 0 : nil)
        }
    }

    private func recordDay() -> String {
        let days = week(ending: now())
        guard let today = days.last else { return "" }
        let counts = d.dictionary(forKey: Keys.daily) as? [String: Int] ?? [:]
        var recent: [String: Int] = [:]
        var started = false
        for day in days {
            if counts[day.key] != nil { started = true }
            if started { recent[day.key] = counts[day.key] ?? 0 }
        }
        recent[today.key, default: 0] += 1
        d.set(recent, forKey: Keys.daily)
        return today.key
    }

    var typographyCount: Int { d.integer(forKey: Keys.typography) }
    private var resetGeneration = 0

    struct Credit {
        fileprivate let generation: Int
        fileprivate let day: String
        fileprivate let counter: String
        fileprivate let amount: Int
    }

    // Only store counters. An undo receipt lives as long as the corresponding edit.
    @discardableResult
    func recordSavings(_ amount: Int, target: Language? = nil) -> Credit? {
        guard amount > 0 else { return nil }
        let counter: String
        switch target {
        case .ru: counter = Keys.switchesEnToRu
        case .en: counter = Keys.switchesRuToEn
        case nil: counter = Keys.typography
        }
        d.set(d.integer(forKey: counter) + 1, forKey: counter)
        keystrokesSaved += amount
        return Credit(generation: resetGeneration, day: recordDay(), counter: counter, amount: amount)
    }

    func reverse(_ credit: Credit?) {
        guard let credit, credit.generation == resetGeneration else { return }
        keystrokesSaved = max(0, keystrokesSaved - credit.amount)
        d.set(max(0, d.integer(forKey: credit.counter) - 1), forKey: credit.counter)
        if var counts = d.dictionary(forKey: Keys.daily) as? [String: Int], let n = counts[credit.day] {
            counts[credit.day] = max(0, n - 1)
            d.set(counts, forKey: Keys.daily)
        }
    }

    // Formatting preserves word order. Count net changed characters, not the
    // length of the selected paragraph. Linear even for a very long selection.
    static func formattingCost(_ before: String, _ after: String) -> Int {
        var balance: [Character: Int] = [:]
        for c in before { balance[c, default: 0] += 1 }
        for c in after { balance[c, default: 0] -= 1 }
        let removed = balance.values.reduce(0) { $0 + max($1, 0) }
        let inserted = balance.values.reduce(0) { $0 + max(-$1, 0) }
        return max(removed, inserted)
    }

    enum Metric: String, CaseIterable {
        case early, undo, declined, edits, editMicros
        // syncWithSystem() cost per keystroke (see EventTap.noteSyncCost).
        case layoutSyncs, layoutSyncMicros
    }

    #if DEBUG
    private func metric(_ key: Metric) -> Int { d.integer(forKey: "stats." + key.rawValue) }

    func count(_ key: Metric, by amount: Int = 1) {
        d.set(metric(key) + amount, forKey: "stats." + key.rawValue)
    }

    #else
    func count(_ key: Metric, by amount: Int = 1) {}
    #endif

    /// Clears every statistic, including the plain switch counter.
    func resetStatistics() {
        for key in Metric.allCases { d.removeObject(forKey: "stats." + key.rawValue) }
        resetGeneration &+= 1
        pace = Pace()
        d.removeObject(forKey: Keys.pace)
        d.removeObject(forKey: Keys.typography)
        d.removeObject(forKey: Keys.daily)
        switchCount = 0
        switchesRuToEn = 0
        switchesEnToRu = 0
        keystrokesSaved = 0
    }
}
