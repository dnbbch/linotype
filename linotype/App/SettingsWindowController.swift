import Combine
import Cocoa
import SwiftUI
import Charts
import ServiceManagement

enum PanelMetrics {
    static let width: CGFloat = 460
    static let maximumHeight: CGFloat = 680
}

enum PanelMotion {
    static func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        if #available(macOS 14, *) { return .snappy(duration: 0.18, extraBounce: 0) }
        return .easeOut(duration: 0.18)
    }

}

extension View {
    @ViewBuilder func linotypeButton(primary: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if primary { buttonStyle(.glassProminent).controlSize(.large) }
            else { buttonStyle(.glass).controlSize(.large) }
        } else if primary { buttonStyle(.borderedProminent).controlSize(.large) }
        else { buttonStyle(.bordered).controlSize(.large) }
    }
}

extension SettingsStore.ManualTrigger {
    var title: String {
        switch self {
        case .doubleShift: return "Двойной Shift"
        case .doubleOption: return "Двойной Option"
        case .singleOption: return "Одиночный Option"
        }
    }
}

enum SettingsPage: String, CaseIterable {
    case general = "Общие", switching = "Переключение", text = "Текст"
    case exclusions = "Исключения", stats = "Статистика"

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .switching: return "keyboard"
        case .text: return "textformat"
        case .exclusions: return "nosign"
        case .stats: return "chart.bar"
        }
    }
}

final class Preferences: ObservableObject {
    let store = SettingsStore.shared

    func binding<T>(_ key: ReferenceWritableKeyPath<SettingsStore, T>, notify: Bool = false) -> Binding<T> {
        Binding(get: { self.store[keyPath: key] }, set: { value in
            self.objectWillChange.send()
            self.store[keyPath: key] = value
            if notify { NotificationCenter.default.post(name: .linotypeSettingsChanged, object: nil) }
        })
    }

    func exclude(_ id: String, enabled: Bool) {
        var ids = store.excludedBundleIDs
        if enabled { ids.insert(id) } else { ids.remove(id) }
        binding(\.excludedBundleIDs, notify: true).wrappedValue = ids
    }
}

struct ExcludedApplication: Identifiable {
    let id: String
    let url: URL?
    let name: String

    init(id: String) {
        self.id = id
        let location = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        url = location
        name = location?.deletingPathExtension().lastPathComponent ?? id
    }

    static func sorted(_ ids: Set<String>) -> [Self] {
        ids.map(Self.init).sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }
}

private struct SettingsContent: View {
    @State private var selectedApp: String?

    @ObservedObject var model: Preferences
    let page: SettingsPage
    private var s: SettingsStore { model.store }
    @State private var loginError = ""
    @State private var showReset = false
    private let margin: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: margin) {
            switch page {
            case .general: general
            case .switching: switching
            case .text: typography
            case .exclusions: exceptions
            case .stats: statistics
            }
        }
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, margin)
        .padding(.bottom, margin)
    }

    private func block<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title { Text(title).font(.headline) }
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func actionRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack {
            Spacer()
            content().linotypeButton()
        }
    }

    private func settingRow<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: 24)
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        settingRow(title) { Toggle(title, isOn: isOn).labelsHidden() }
    }

    private var general: some View {
        Group {
            block {
                settingToggle("Автопереключение раскладки", isOn: model.binding(\.autoSwitchEnabled, notify: true))
                settingToggle("Запускать при входе в систему", isOn: Binding(get: {
                    SMAppService.mainApp.status == .enabled
                }, set: { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                        loginError = SMAppService.mainApp.status == .requiresApproval ? "Подтвердите запуск в настройках macOS." : ""
                    } catch { loginError = error.localizedDescription }
                    model.objectWillChange.send()
                }))
                if !loginError.isEmpty { Text(loginError).foregroundStyle(.secondary) }
            }
            block("При смене раскладки") {
                settingToggle("Показывать РУ или EN в строке меню", isOn: model.binding(\.showHUD))
                settingToggle("Воспроизводить тихий звук", isOn: model.binding(\.switchSound))
            }
            #if DEBUG
            block("Диагностика") {
                settingToggle("Вести локальный журнал", isOn: model.binding(\.diagnosticLogging))
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    settingToggle("Записывать текст на 10 минут", isOn: model.binding(\.verboseLogging))
                        .disabled(!s.diagnosticLogging)
                }
                Text("Подробная запись сохраняет слова и нажатия клавиш на этом Mac. Защищённые поля и исключённые приложения пропускаются.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            actionRow {
                Button("Показать журнал в Finder") {
                    let url = DiagnosticLog.fileURL
                    if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    else { NSWorkspace.shared.open(url.deletingLastPathComponent()) }
                }
            }
            #endif
        }
    }

    private var switching: some View {
        Group {
            block("Ручное переключение") {
                settingRow("Исправить слово или отменить замену") {
                    Picker("Сочетание клавиш", selection: model.binding(\.manualTrigger)) {
                        ForEach([SettingsStore.ManualTrigger.doubleShift, .doubleOption, .singleOption], id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }.labelsHidden().fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Обучение").font(.headline)
                Text("Linotype запоминает повторяющиеся исправления на вашем Mac. Со временем их влияние ослабевает.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            actionRow {
                Button("Сбросить историю обучения…") { showReset = true }
                    .alert("Сбросить историю обучения?", isPresented: $showReset) {
                        Button("Сбросить", role: .destructive) { Personalization.shared.reset() }
                        Button("Отмена", role: .cancel) {}
                    } message: { Text("Предпочтения для слов и сочетаний будут удалены. Исключения сохранятся.") }
            }
        }
    }

    private var typography: some View {
        let paused = s.typographyMode == .afterPause
        return Group {
            VStack(alignment: .leading, spacing: 8) {
                block {
                    settingRow("Когда исправлять") {
                        Picker("Когда исправлять", selection: model.binding(\.typographyMode, notify: true)) {
                            Text("При наборе").tag(SettingsStore.TypographyMode.live)
                            Text("После паузы").tag(SettingsStore.TypographyMode.afterPause)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    if paused {
                        settingToggle("Показывать подсказку «Исправить типографику»", isOn: model.binding(\.showReviewHint))
                    }
                }
                Text(paused ? "После паузы ⌘⌥T применит или отменит правки. Если поле недоступно, сочетание скопирует исправленный фрагмент." : "Правила срабатывают при вводе. Для проверки абзаца выберите «После паузы».")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            block("Правила") {
                settingToggle("Кавычки «…» и „…“", isOn: model.binding(\.smartQuotes, notify: true))
                settingToggle("Многоточие", isOn: model.binding(\.smartEllipsis, notify: true))
                settingToggle(paused ? "Тире, диапазоны и минус" : "Тире и диапазоны", isOn: model.binding(\.smartDashes, notify: true))
                settingToggle("Буква ё в однозначных словах", isOn: model.binding(\.smartYo, notify: true))
                if paused { settingToggle("Лишние и неразрывные пробелы", isOn: model.binding(\.reviewSpacing, notify: true)) }
            }
            block("Сочетания клавиш") {
                settingRow("Сменить раскладку выделения") { Text("⌘⌥L") }
                settingRow("Оформить кавычки в выделении") { Text("⌘⌥'") }
                settingToggle("Вставлять без форматирования по ⌘⇧V", isOn: model.binding(\.plainPaste))
            }
        }
    }

    private var exceptions: some View {
        let apps = ExcludedApplication.sorted(s.excludedBundleIDs)
        return Group {
            VStack(alignment: .leading, spacing: 9) {
                Text("Приложения без автозамены").font(.headline)
                if apps.isEmpty {
                    block {
                        VStack(spacing: 12) {
                            Image(systemName: "app.dashed").font(.system(size: 38)).foregroundStyle(.secondary)
                            Text("Нет исключений").font(.title2.bold())
                            Text("Выберите приложения, в которых Linotype не будет исправлять текст.").foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                } else {
                    let rowHeight: CGFloat = 44
                    let shape = RoundedRectangle(cornerRadius: 12)
                    List(apps, selection: $selectedApp) { app in
                        HStack(spacing: 10) {
                            if let url = app.url {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable().frame(width: 24, height: 24)
                            } else {
                                Image(systemName: "app").frame(width: 24)
                            }
                            Text(app.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                        }
                        .frame(height: rowHeight)
                        .contentShape(Rectangle())
                        .tag(app.id)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .listRowSeparator(.hidden)
                        .overlay(alignment: .bottom) {
                            if app.id != apps.last?.id { Divider() }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .frame(height: CGFloat(min(6, apps.count)) * rowHeight)
                    .background(.quaternary.opacity(0.5), in: shape)
                    .clipShape(shape)
                    .accessibilityLabel("Приложения без автозамены")
                }
            }
            HStack {
                Button("Удалить") {
                    guard let id = selectedApp else { return }
                    selectedApp = nil
                    model.exclude(id, enabled: false)
                }
                .linotypeButton()
                .disabled(selectedApp == nil)
                .accessibilityHint("Убрать выбранное приложение из исключений")
                Spacer()
                addApplication
            }
        }
    }

    private var addApplication: some View {
        Button {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.application]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            guard let window = NSApp.keyWindow else { return }
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
                    model.exclude(id, enabled: true)
                }
            }
        } label: { Label("Добавить приложение", systemImage: "plus") }.linotypeButton(primary: true)
    }

    private var statistics: some View {
        let total = s.switchesRuToEn + s.switchesEnToRu
        let days = s.lastSevenDays
        let peak = days.compactMap(\.count).max() ?? 0
        return Group {
            block("Сэкономлено времени") {
                HStack(alignment: .center) {
                    Text(s.savedTimeLabel).font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("Исправлений: \(total + s.typographyCount)")
                        Text("Сэкономлено нажатий: \(s.keystrokesSaved)").foregroundStyle(.secondary)
                    }.monospacedDigit()
                }
                .contentTransition(.numericText())
                .help("Оценка по числу исправленных символов. Учитываются ручные и автоматические исправления и типографика.")
            }
            HStack(spacing: 6) {
                Image(systemName: "speedometer")
                if let speed = s.charactersPerMinute {
                    Text("Ваш темп набора — \(speed) знаков/мин")
                } else {
                    Text("Измеряем ваш темп. Пока используем 240 знаков/мин.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .help("Средняя скорость непрерывного набора без длинных пауз, сочетаний клавиш и автоповторов. Текст для расчёта не сохраняется.")
            block("Исправления за 7 дней") {
                if peak == 0 {
                    Label("График появится после первого исправления за неделю.", systemImage: "chart.bar")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 116)
                } else {
                    Chart(days, id: \.date) { day in
                        BarMark(x: .value("День", day.date, unit: .day),
                                y: .value("Исправления", day.count ?? 0), width: .ratio(0.58))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(5)
                            .annotation(position: .top) {
                                Text(day.count.map(String.init) ?? "–").font(.caption.monospacedDigit())
                            }
                    }
                    .chartYAxis(.hidden)
                    .chartYScale(domain: 0...max(1.0, Double(peak) * 1.32))
                    .chartXAxis {
                        AxisMarks(values: days.map(\.date)) { value in
                            AxisValueLabel(centered: true) {
                                if let date = value.as(Date.self) {
                                    Text(date, format: .dateTime.day().month(.abbreviated).locale(Locale(identifier: "ru_RU")))
                                }
                            }
                        }
                    }
                    .frame(height: 126).padding(.vertical, 6)
                }
            }
            block("Переключения раскладки за всё время") {
                VStack(spacing: 10) {
                    if total > 0 {
                        Chart {
                            BarMark(x: .value("На русский", s.switchesEnToRu), y: .value("Язык", "Всего"))
                                .foregroundStyle(Color.indigo)
                            BarMark(x: .value("На английский", s.switchesRuToEn), y: .value("Язык", "Всего"))
                                .foregroundStyle(Color.teal)
                        }
                        .chartXAxis(.hidden).chartYAxis(.hidden)
                        .chartXScale(domain: 0...total).frame(height: 14).clipShape(Capsule())
                    }
                    HStack {
                        direction("На русский", s.switchesEnToRu, .indigo)
                        Spacer()
                        direction("На английский", s.switchesRuToEn, .teal)
                    }
                }.padding(.vertical, 4)
            }
            actionRow {
                Button("Сбросить статистику…") { showReset = true }
                .alert("Сбросить статистику?", isPresented: $showReset) {
                    Button("Сбросить", role: .destructive) { s.resetStatistics(); model.objectWillChange.send() }
                    Button("Отмена", role: .cancel) {}
                }
            }
        }
    }

    private func direction(_ title: String, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title)
            Text(String(count)).monospacedDigit().bold()
        }
    }
}

private extension SettingsStore {
    var savedTimeLabel: String {
        let seconds = estimatedSecondsSaved
        if seconds == 0 { return keystrokesSaved == 0 ? "0 с" : "< 1 с" }
        if seconds < 60 { return "≈ \(seconds) с" }
        if seconds < 3600 { return "≈ \(seconds / 60) мин \(seconds % 60) с" }
        return "≈ \(seconds / 3600) ч \(seconds / 60 % 60) мин"
    }
}

enum PanelRoute: Equatable, Sendable {
    case home, settings(SettingsPage), welcome, about, update

    var title: String {
        switch self {
        case .home: return "Linotype"
        case .settings(let page): return page.rawValue
        case .welcome: return "Знакомство"
        case .update: return "Обновление"
        case .about: return "О Linotype"
        }
    }
}

private struct PanelMeasurement: Equatable, Sendable {
    let route: PanelRoute
    let height: CGFloat
}

private final class PanelNavigation: ObservableObject {
    @Published private(set) var route: PanelRoute = .home
    @Published var requested = false
    @Published var paused = false
    @Published var updateAvailable = false

    private let defaults: UserDefaults
    init(defaults: UserDefaults) { self.defaults = defaults }

    var lastPage: SettingsPage {
        SettingsPage(rawValue: defaults.string(forKey: "lastSettingsPage") ?? "") ?? .general
    }

    func select(_ destination: PanelRoute) {
        if requested { requested = false }
        if case .settings(let page) = destination, page != lastPage {
            defaults.set(page.rawValue, forKey: "lastSettingsPage")
        }
        route = destination
    }
}

private struct PanelIcon: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 18, height: 18)
        }
        .linotypeButton()
        .help(title).accessibilityLabel(title)
        if #available(macOS 14, *) {
            button.buttonBorderShape(.circle).frame(width: 32, height: 32)
        } else {
            button
        }
    }
}

private struct PanelHeader: View {
    @ObservedObject var navigation: PanelNavigation
    private var route: PanelRoute { navigation.route }
    let navigate: (PanelRoute) -> Void
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: SettingsPage?

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Text(route.title).font(.headline).fixedSize()
                HStack {
                    PanelIcon(symbol: "chevron.left", title: "Назад") { navigate(.home) }
                    Spacer()
                    PanelIcon(symbol: "xmark", title: "Закрыть", action: close)
                }
            }
            if case .settings(let page) = route {
                if #available(macOS 26, *) {
                    HStack(spacing: 2) {
                        ForEach(SettingsPage.allCases, id: \.self) { tab in
                            Button { navigate(.settings(tab)) } label: {
                                Image(systemName: tab.symbol)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(tab == page ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity).frame(height: 32)
                                    .background {
                                        Capsule().fill(.primary.opacity(tab == page ? 0.10 : hovered == tab ? 0.05 : 0))
                                    }
                                    .animation(PanelMotion.animation(reduceMotion: reduceMotion), value: tab == page)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                if inside { hovered = tab } else if hovered == tab { hovered = nil }
                            }
                            .accessibilityLabel(tab.rawValue).help(tab.rawValue)
                            .accessibilityAddTraits(tab == page ? .isSelected : [])
                        }
                    }
                    .padding(4).glassEffect(.regular, in: .capsule)
                } else {
                    Picker("Раздел настроек", selection: Binding(get: { page }, set: { navigate(.settings($0)) })) {
                        ForEach(SettingsPage.allCases, id: \.self) { tab in
                            Image(systemName: tab.symbol).accessibilityLabel(tab.rawValue).help(tab.rawValue).tag(tab)
                        }
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                }
            }
        }.padding(20).frame(width: PanelMetrics.width)
    }
}

private final class PanelLayout: NSView {
    override var isFlipped: Bool { true }
}

final class MenuPanel: NSObject, NSPopoverDelegate, NSWindowDelegate {
    private let popover = NSPopover()
    private let controller = NSViewController()
    private let viewport = PanelLayout()
    private var header: NSHostingView<PanelHeader>?
    private var bodyHost: NSHostingView<PanelContent>?
    private let scroll = NSScrollView()
    private let navigation: PanelNavigation
    var route: PanelRoute { navigation.route }
    var lastPage: SettingsPage { navigation.lastPage }
    var updateAvailable: Bool {
        get { navigation.updateAvailable }
        set { if newValue != navigation.updateAvailable { navigation.updateAvailable = newValue } }
    }
    var updatePreferenceChanged: (Bool) -> Void = { _ in }
    var contentView: NSScrollView { scroll }
    private var fallback: NSPanel?
    private weak var anchor: NSStatusBarButton?
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var maxHeight = PanelMetrics.maximumHeight
    private let access: AccessStatus
    private let retry: () -> Void
    private let pause: () -> Void
    private let checkUpdates: () -> Void
    private let openSettings: () -> Void
    private var showing = false
    let preferences = Preferences()
    let update = UpdatePanel()
    var visibilityChanged: (Bool) -> Void = { _ in }
    var isVisible: Bool { showing }
    var isAnchored: Bool { popover.isShown }
    var paused: Bool {
        get { navigation.paused }
        set { if newValue != navigation.paused { navigation.paused = newValue } }
    }

    init(access: AccessStatus, retry: @escaping () -> Void, pause: @escaping () -> Void,
         checkUpdates: @escaping () -> Void,
         defaults: UserDefaults = .standard, openSettings: @escaping () -> Void = {
             if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                 NSWorkspace.shared.open(url)
             }
         }) {
        self.access = access
        navigation = PanelNavigation(defaults: defaults)
        self.retry = retry
        self.pause = pause
        self.checkUpdates = checkUpdates
        self.openSettings = openSettings
        super.init()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        viewport.addSubview(scroll)
        controller.view = viewport
        popover.delegate = self
        // Explicit dismissal lets sheets and the Accessibility settings stay open.
        popover.behavior = .applicationDefined
    }

    func show(_ destination: PanelRoute, under button: NSStatusBarButton?) {
        guard !showing else { navigate(destination); return }
        let screen = button?.window?.screen ?? NSScreen.main
        maxHeight = min(PanelMetrics.maximumHeight, (screen?.visibleFrame.height ?? 720) - 36)
        anchor = button
        // Resolve both SwiftUI layouts before AppKit places the popover under its anchor.
        var opening = Transaction()
        opening.disablesAnimations = true
        withTransaction(opening) {
            navigation.select(destination)
            if bodyHost == nil { installContent() }
            header?.isHidden = destination == .home
            header?.layoutSubtreeIfNeeded()
            bodyHost?.layoutSubtreeIfNeeded()
            fit()
            bodyHost?.scroll(.zero)
        }
        showing = true
        visibilityChanged(true)
        NSApp.activate(ignoringOtherApps: true)
        if let button, let window = button.window, window.isVisible,
           !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty,
           screen?.frame.contains(window.convertToScreen(button.convert(button.bounds, to: nil)).centerPoint) == true {
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let target = viewport.frame.size
            popover.contentViewController = controller
            popover.contentSize = target
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        if !popover.isShown {
            popover.contentViewController = nil
            let panel = NSPanel(contentRect: viewport.frame, styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.standardWindowButton(.closeButton)?.isHidden = true
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.delegate = self
            panel.contentViewController = controller
            if let frame = screen?.visibleFrame {
                panel.setFrameTopLeftPoint(NSPoint(x: frame.midX - panel.frame.width/2, y: frame.maxY - 8))
            }
            fallback = panel
            panel.makeKeyAndOrderFront(nil)
        }
        button?.highlight(true)
        scroll.window?.makeKey()
        installMonitors()
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            guard let self, self.scroll.window?.attachedSheet == nil else { return }
            if self.route == .welcome && self.navigation.requested && self.access.phase != .ready &&
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" { return }
            self.close()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self, self.scroll.window?.attachedSheet == nil else { return event }
            if event.type != .keyDown {
                if event.window !== self.anchor?.window && event.window !== self.scroll.window &&
                    event.window?.parent !== self.scroll.window && event.window?.level == .normal { self.close() }
            } else if event.window === self.scroll.window && self.handleKey(event) {
                return nil
            }
            return event
        }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            back()
            return true
        }
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return false }
        switch event.charactersIgnoringModifiers {
        case ",": navigate(.settings(lastPage))
        case let digit? where digit.count == 1 && digit.first?.isNumber == true:
            guard case .settings = route, let index = Int(digit),
                  (1...SettingsPage.allCases.count).contains(index) else { return false }
            navigate(.settings(SettingsPage.allCases[index - 1]))
        case "q": NSApp.terminate(nil)
        default: return false
        }
        return true
    }

    func navigate(_ destination: PanelRoute) {
        guard destination != route else { return }
        navigation.select(destination)
        header?.isHidden = destination == .home
        // The two hosts update independently. Resolve the visible header before
        // the document reports its height, especially when leaving Home.
        if destination != .home { header?.layoutSubtreeIfNeeded() }
        bodyHost?.scroll(.zero)
    }

    func back() {
        if route == .home { close() } else { navigate(.home) }
    }

    func requestAccess() {
        retry()
        guard access.phase == .missing else { return }
        navigation.requested = true
        openSettings()
    }

    private func installContent() {
        let navigate: (PanelRoute) -> Void = { [weak self] in self?.navigate($0) }
        let close: () -> Void = { [weak self] in self?.close() }
        let top = NSHostingView(rootView: PanelHeader(navigation: navigation, navigate: navigate, close: close))
        viewport.addSubview(top)
        header = top
        let content = PanelContent(navigation: navigation, update: update, access: access,
                                   updatePreferenceChanged: { [weak self] in self?.updatePreferenceChanged($0) },
                                   model: preferences, pause: pause, checkUpdates: checkUpdates, navigate: navigate,
                                   request: { [weak self] in self?.requestAccess() }, close: close,
                                   resize: { [weak self] in self?.fit($0) })
        let host = NSHostingView(rootView: content)
        host.sizingOptions = [.intrinsicContentSize]
        bodyHost = host
        scroll.documentView = host
    }

    private func fit(_ measurement: PanelMeasurement? = nil) {
        guard let host = bodyHost else { return }
        if let measurement {
            guard showing, route == measurement.route else { return }
        }
        let height = ceil(measurement?.height ?? host.fittingSize.height)
        guard height > 0 else { return }
        let documentSize = NSSize(width: PanelMetrics.width, height: height)
        if host.frame.size != documentSize { host.setFrameSize(documentSize) }
        let top = route == .home ? 0 : ceil(header?.fittingSize.height ?? 0)
        let size = NSSize(width: PanelMetrics.width, height: min(maxHeight, height + top))
        header?.frame = NSRect(x: 0, y: 0, width: PanelMetrics.width, height: top)
        scroll.frame = NSRect(x: 0, y: top, width: PanelMetrics.width, height: max(0, size.height - top))
        // While visible, AppKit owns the content view frame and animates the resize.
        if popover.isShown {
            guard popover.contentSize != size else { return }
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.contentSize = size
        } else if let window = fallback {
            guard window.frame.size != size else { return }
            var frame = window.frame
            frame.origin.y += frame.height - size.height
            frame.size = size
            window.setFrame(frame, display: true)
        } else {
            viewport.setFrameSize(size)
        }
    }

    func close() {
        if popover.isShown { popover.close() }
        else { fallback?.close() }
    }

    func popoverDidClose(_ notification: Notification) { finish() }
    func windowWillClose(_ notification: Notification) { finish() }

    private func finish() {
        guard showing else { return }
        showing = false
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
        fallback?.contentViewController = nil
        fallback = nil
        anchor?.highlight(false)
        visibilityChanged(false)
    }
}

private extension NSRect {
    var centerPoint: NSPoint { NSPoint(x: midX, y: midY) }
}

private struct PanelContent: View {
    @ObservedObject var navigation: PanelNavigation
    @ObservedObject var update: UpdatePanel
    @ObservedObject var access: AccessStatus
    let updatePreferenceChanged: (Bool) -> Void
    @AppStorage("showUpdateBadge") private var showUpdateBadge = false
    @ObservedObject var model: Preferences
    private var route: PanelRoute { navigation.route }
    private var phase: AccessStatus.Phase { access.phase }
    let pause: () -> Void
    let checkUpdates: () -> Void
    let navigate: (PanelRoute) -> Void
    let request: () -> Void
    let close: () -> Void
    let resize: (PanelMeasurement) -> Void

    var body: some View {
        VStack(spacing: 16) {
            switch route {
            case .home: home
            case .welcome:
                WelcomeScreen(phase: phase, requested: navigation.requested, request: request, close: close)
            case .update:
                UpdateScreen(model: update, retry: checkUpdates, close: close)
            case .about:
                VStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
                    Text("Linotype").font(.title.bold())
                    let info = Bundle.main.infoDictionary
                    let version = info?["CFBundleShortVersionString"] as? String ?? "—"
                    Text("Версия \(version)").foregroundStyle(.secondary)
                    Button(navigation.updateAvailable ? "Доступно обновление…" : "Проверить обновления…", action: checkUpdates).linotypeButton()
                    Toggle("Показывать точку при наличии обновления", isOn: Binding(
                        get: { showUpdateBadge },
                        set: { showUpdateBadge = $0; updatePreferenceChanged($0) }
                    ))
                    .toggleStyle(.switch).padding(.top, 8)
                }.padding(.horizontal, 20).padding(.bottom, 20)
            case .settings(let page):
                SettingsContent(model: model, page: page)
            }
        }
        .frame(width: PanelMetrics.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: PanelMeasurement.self) { [route] proxy in
            PanelMeasurement(route: route, height: proxy.size.height)
        } action: { measurement in
            resize(measurement)
        }
    }

    private var home: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Linotype").font(.title2.bold())
                    Text(phase == .startFailed ? "Ввод недоступен" : phase != .ready ? "Нужен доступ" : navigation.paused ? "На паузе" :
                            model.store.autoSwitchEnabled ? "Работает" : "Выключено").foregroundStyle(.secondary)
                }
                Spacer()
                PanelIcon(symbol: "xmark", title: "Закрыть", action: close)
            }
            VStack(spacing: 12) {
                HStack {
                    Text("Автопереключение раскладки")
                    Spacer()
                    Toggle("Автопереключение раскладки", isOn: model.binding(\.autoSwitchEnabled, notify: true))
                        .toggleStyle(.switch).labelsHidden()
                }
                Divider()
                Button(action: pause) {
                    Label(navigation.paused ? "Возобновить" : "Пауза на 15 минут", systemImage: navigation.paused ? "play.circle" : "pause.circle")
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!model.store.autoSwitchEnabled && !navigation.paused)
            }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            Button { navigate(.settings(.stats)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Сэкономлено времени").foregroundStyle(.secondary)
                        Text(model.store.savedTimeLabel).font(.system(size: 24, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                    Image(systemName: "chart.bar").font(.title2).foregroundStyle(Color.accentColor)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            }.buttonStyle(.plain)
            VStack(spacing: 0) {
                link("Настройки", "gearshape", .settings(navigation.lastPage))
                Divider()
                link(phase == .ready ? "Добро пожаловать" : "Настроить доступ", "hand.wave", .welcome)
                Divider()
                if update.pending {
                    link("Обновление Linotype", "arrow.down.circle", .update)
                    Divider()
                }
                link("О Linotype", "info.circle", .about)
            }
            Divider()
            HStack {
                Button("Завершить Linotype") { NSApp.terminate(nil) }.buttonStyle(.plain)
                Spacer()
                Text("⌘Q").foregroundStyle(.secondary)
            }
        }.padding(20)
    }

    private func link(_ title: String, _ symbol: String, _ destination: PanelRoute) -> some View {
        Button { navigate(destination) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(title)
                if destination == .about && navigation.updateAvailable {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        .accessibilityLabel("Доступно обновление")
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
