import Cocoa
import SwiftUI
import Charts
import ServiceManagement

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
    var id: NSToolbarItem.Identifier { .init(symbol) }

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

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let preferences = Preferences()
    private(set) var page: SettingsPage = .general
    private let scroll = NSScrollView()
    private var host: NSHostingView<SettingsContent>?
    private static let width: CGFloat = 610
    private var pendingResize: DispatchWorkItem?

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 440),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        self.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "LinotypeSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        window.contentView = scroll
        select(.general)
        window.center()
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPage.allCases.map(\.id)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let section = SettingsPage.allCases.first(where: { $0.id == id }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = section.rawValue
        item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: section.rawValue)
        item.target = self
        item.action = #selector(selectSection(_:))
        return item
    }
    @objc private func selectSection(_ sender: NSToolbarItem) {
        if let page = SettingsPage.allCases.first(where: { $0.id == sender.itemIdentifier }) { select(page) }
    }
    private func select(_ section: SettingsPage) {
        guard let window, host == nil || section != page else { return }
        page = section
        window.toolbar?.selectedItemIdentifier = section.id
        window.title = section.rawValue
        pendingResize?.cancel()
        let content = SettingsContent(model: preferences, page: section, width: Self.width) { [weak self] in
            guard let self, self.page == section else { return }
            self.pendingResize?.cancel()
            let resize = DispatchWorkItem { [weak self] in self?.fitContent() }
            self.pendingResize = resize
            DispatchQueue.main.async(execute: resize)
        }
        // Measure the document at its final width before the first orderFront.
        // Never feed the animated window's intermediate dimensions back into SwiftUI.
        let document = NSHostingView(rootView: content)
        document.sizingOptions = [.intrinsicContentSize]
        document.setFrameSize(document.fittingSize)
        host = document
        let fade = window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if fade { document.alphaValue = 0.65 }
        scroll.documentView = document
        if fade {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                document.animator().alphaValue = 1
            }
        }
        fitContent()
        document.scroll(.zero)
    }

    private func fitContent() {
        guard let window, let host else { return }
        let height = ceil(host.fittingSize.height)
        guard height > 0 else { return }
        host.setFrameSize(NSSize(width: Self.width, height: height))
        let previous = window.frame
        let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: height)).size
        let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        var rect = NSRect(origin: NSPoint(x: previous.minX, y: previous.maxY - size.height), size: size)
        if let screen {
            rect.size.height = min(size.height, screen.height)
            rect.origin.y = max(screen.minY, min(rect.minY, screen.maxY - rect.height))
        }
        guard previous.size != rect.size else { return }
        window.setFrame(rect, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    func windowDidBecomeKey(_ notification: Notification) { preferences.objectWillChange.send() }
    func windowWillClose(_ notification: Notification) { returnToMenuBar(closing: window) }
}

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedApp: String?
    @State private var chartVisible = false
    private var feedback: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    @ObservedObject var model: Preferences
    let page: SettingsPage
    let width: CGFloat
    let resize: () -> Void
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
        .padding(margin)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: ContentHeight.self, value: proxy.size.height)
        })
        .onPreferenceChange(ContentHeight.self) { _ in resize() }
        .id(page)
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
            Text(title)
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
                }
                Text(paused ? "По подсказке ⌘⌥T применит или отменит правки. Если поле недоступно, сочетание скопирует исправленный фрагмент." : "Правила срабатывают при вводе. Для проверки абзаца выберите «После паузы».")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            block("Правила") {
                settingToggle("Кавычки «…» и „…“", isOn: model.binding(\.smartQuotes, notify: true))
                settingToggle("Многоточие", isOn: model.binding(\.smartEllipsis, notify: true))
                settingToggle(paused ? "Тире, диапазоны и минус" : "Тире и диапазоны", isOn: model.binding(\.smartDashes, notify: true))
                settingToggle("Буква ё в однозначных словах", isOn: model.binding(\.smartYo, notify: true))
                if paused { settingToggle("Лишние и неразрывные пробелы", isOn: model.binding(\.reviewSpacing, notify: true)) }
            }
            .animation(feedback, value: paused)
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
                    .frame(height: CGFloat(min(8, apps.count)) * rowHeight)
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
                    Text(savedTime).font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("Исправлений: \(total + s.typographyCount)")
                        Text("Сэкономлено нажатий: \(s.keystrokesSaved)").foregroundStyle(.secondary)
                    }.monospacedDigit()
                }
                .contentTransition(.numericText())
                .animation(feedback, value: s.keystrokesSaved)
                .animation(feedback, value: savedTime)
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
                                y: .value("Исправления", (chartVisible || reduceMotion) ? (day.count ?? 0) : 0), width: .ratio(0.58))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(5)
                            .annotation(position: .top) {
                                Text(day.count.map(String.init) ?? "–").font(.caption.monospacedDigit())
                            }
                    }
                    .onAppear {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) { chartVisible = true }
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

    private var savedTime: String {
        let seconds = s.estimatedSecondsSaved
        if seconds == 0 { return s.keystrokesSaved == 0 ? "0 с" : "< 1 с" }
        if seconds < 60 { return "≈ \(seconds) с" }
        if seconds < 3600 { return "≈ \(seconds / 60) мин \(seconds % 60) с" }
        return "≈ \(seconds / 3600) ч \(seconds / 60 % 60) мин"
    }

    private func direction(_ title: String, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title)
            Text(String(count)).monospacedDigit().bold()
        }
    }
}
