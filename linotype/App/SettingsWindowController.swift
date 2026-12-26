import Cocoa
import ServiceManagement

/// Settings window: a flat (non-vibrant) sidebar of sections on the left,
/// grouped outline cards on the right. Orange accent.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {

    /// Brand accent (orange, matches the icon).
    static let accent = NSColor(red: 0.96, green: 0.51, blue: 0.12, alpha: 1)

    private struct Section { let title: String; let symbol: String; let build: () -> NSView }

    private var sections: [Section] = []
    private var sidebarItems: [SidebarItem] = []
    private var contentScroll: NSScrollView!
    private var selectedIndex = -1
    private weak var verboseSwitch: NSSwitch?

    // Exception table editors, cached so they can be saved on close / section switch.
    private weak var appsEditor: AppListEditor?
    private var cachedSections: [Int: NSView] = [:]

    // MARK: - Init

    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "Linotype " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self

        sections = [
            Section(title: "Общие", symbol: "gearshape", build: { [weak self] in self?.generalSection() ?? NSView() }),
            Section(title: "Переключение", symbol: "keyboard", build: { [weak self] in self?.switchingSection() ?? NSView() }),
            Section(title: "Текст", symbol: "textformat", build: { [weak self] in self?.textSection() ?? NSView() }),
            Section(title: "Исключения", symbol: "nosign", build: { [weak self] in self?.exceptionsSection() ?? NSView() }),
            Section(title: "Статистика", symbol: "chart.bar", build: { [weak self] in self?.statsSection() ?? NSView() }),
        ]
        buildLayout()
        select(0)
        window.center()
    }

    // MARK: - Layout

    private func buildLayout() {
        guard let content = window?.contentView else { return }

        // Flat sidebar — a plain view, no vibrancy.
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sidebar)

        // Thin vertical divider between sidebar and content.
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(divider)

        let sidebarStack = NSStackView()
        sidebarStack.orientation = .vertical
        sidebarStack.alignment = .leading
        sidebarStack.spacing = 2
        sidebarStack.edgeInsets = NSEdgeInsets(top: 16, left: 10, bottom: 16, right: 10)
        sidebarStack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarStack)

        for (i, section) in sections.enumerated() {
            let item = SidebarItem(title: section.title, symbol: section.symbol) { [weak self] in
                self?.select(i)
            }
            sidebarItems.append(item)
            sidebarStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: sidebarStack.widthAnchor, constant: -20).isActive = true
        }

        // Version label at the bottom of the sidebar.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let footer = NSTextField(labelWithString: "linotype v\(version)")
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(footer)

        contentScroll = NSScrollView()
        contentScroll.hasVerticalScroller = true
        contentScroll.drawsBackground = false
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(contentScroll)

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 200),

            sidebarStack.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarStack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarStack.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),

            footer.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18),
            footer.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -16),

            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            contentScroll.topAnchor.constraint(equalTo: content.topAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            // Deterministic content size: the sidebar and scroll only follow the
            // window height, they don't define it, so without this the window's
            // fitting height is ~0 and it collapses to the title bar.
            contentScroll.widthAnchor.constraint(equalToConstant: 519),
            contentScroll.heightAnchor.constraint(equalToConstant: 520),
        ])
    }

    private func select(_ index: Int) {
        guard index != selectedIndex else { return }
        saveExceptions()
        if appsEditor != nil || selectedIndex == 4 { cachedSections[selectedIndex] = nil }
        selectedIndex = index
        for (i, item) in sidebarItems.enumerated() { item.isSelected = (i == index) }

        let view = cachedSections[index] ?? sections[index].build()
        cachedSections[index] = view

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: doc.topAnchor, constant: 28),
            view.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 28),
            view.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -28),
            view.bottomAnchor.constraint(lessThanOrEqualTo: doc.bottomAnchor, constant: -28),
        ])
        contentScroll.documentView = doc
        doc.widthAnchor.constraint(equalTo: contentScroll.widthAnchor).isActive = true
    }

    // MARK: - Sections

    @objc private func changeVerboseLogging(_ sender: NSSwitch) {
        SettingsStore.shared.verboseLogging = sender.state == .on
        refreshVerboseSwitch()
    }

    private func refreshVerboseSwitch() {
        let settings = SettingsStore.shared
        verboseSwitch?.isEnabled = settings.diagnosticLogging
        verboseSwitch?.state = settings.verboseLogging ? .on : .off
        if settings.verboseLogging {
            DispatchQueue.main.asyncAfter(deadline: .now() + settings.verboseRemaining) { [weak self] in
                self?.refreshVerboseSwitch()
            }
        }
    }

    private func generalSection() -> NSView {
        let s = SettingsStore.shared
        let verbose = NSSwitch()
        verboseSwitch = verbose
        verbose.target = self
        verbose.action = #selector(changeVerboseLogging(_:))
        refreshVerboseSwitch()
        return verticalStack([
            group("Основное", [
                toggleRow("Автопереключение раскладки", s.autoSwitchEnabled) { s.autoSwitchEnabled = $0; self.notifyChanged() },
                toggleRow("Запускать при входе в систему", loginEnabled()) { self.setLogin($0) },
            ]),
            group("Уведомления", [
                toggleRow("Показывать плашку РУ/EN", s.showHUD) { s.showHUD = $0 },
                toggleRow("Мягкий звук при переключении", s.switchSound) { s.switchSound = $0 },
            ]),
            group("Диагностика", [
                toggleRow("Вести журнал (для отладки)", s.diagnosticLogging) { [weak self] enabled in
                    s.diagnosticLogging = enabled
                    self?.refreshVerboseSwitch()
                },
                controlRow("Записывать текст на 10 минут", verbose),
                controlRow("Файл журнала", revealLogButton()),
            ], hint: "Журнал хранится локально. Без подробного режима в нём только типы событий и время; в подробном режиме записываются набранные слова и нажатия клавиш. Пароли (поля защищённого ввода) и исключённые приложения не записываются."),
        ])
    }

    private func switchingSection() -> NSView {
        let s = SettingsStore.shared
        let popup = NSPopUpButton()
        popup.addItems(withTitles: ["Двойной Shift", "Двойной Option", "Одиночный Option"])
        popup.selectItem(at: s.manualTrigger.rawValue)
        popup.action = #selector(triggerChanged(_:))
        popup.target = self

        let reset = NSButton(title: "Сбросить историю обучения…", target: self, action: #selector(resetLearning))
        return verticalStack([
            group("Управление", [controlRow("Исправить слово или отменить замену", popup)],
                  hint: "Повторяющиеся исправления учитываются автоматически. Без повторений их влияние ослабевает."),
            group("Обучение", [controlRow("Локальная история", reset)],
                  hint: "Сброс удалит предпочтения для слов, сочетаний и приложений. Исключения приложений сохранятся.")
        ])
    }

    @objc private func resetLearning() {
        let alert = NSAlert()
        alert.messageText = "Сбросить историю обучения?"
        alert.informativeText = "Linotype начнёт учиться заново. Это действие нельзя отменить."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Сбросить")
        if alert.runModal() == .alertSecondButtonReturn {
            Personalization.shared.reset()
            notifyChanged()
        }
    }

    @objc private func typographyModeChanged(_ sender: NSSegmentedControl) {
        SettingsStore.shared.typographyMode = sender.selectedSegment == 1 ? .afterPause : .live
        notifyChanged()
        let current = selectedIndex
        cachedSections[current] = nil
        selectedIndex = -1
        select(current)
    }

    private func textSection() -> NSView {
        let s = SettingsStore.shared
        let paused = s.typographyMode == .afterPause
        let mode = NSSegmentedControl(labels: ["При наборе", "После паузы"], trackingMode: .selectOne,
                                      target: self, action: #selector(typographyModeChanged(_:)))
        mode.selectedSegment = paused ? 1 : 0
        let hint = paused
            ? "После паузы Linotype проверит текущий абзац на этом Mac. Если есть правки, появится подсказка. Нажмите ⌘⌥T, чтобы применить их без выделения. Повторное нажатие отменит правки, пока видна подсказка."
            : "Выбранные правила срабатывают сразу при вводе. В режиме «После паузы» текст меняется только по ⌘⌥T. Раскладка переключается автоматически в обоих режимах."
        var rules = [
            toggleRow("Кавычки «…» и „…“", s.smartQuotes) { [weak self] in s.smartQuotes = $0; self?.notifyChanged() },
            toggleRow("Многоточие (…)", s.smartEllipsis) { [weak self] in s.smartEllipsis = $0; self?.notifyChanged() },
            toggleRow(paused ? "Тире, диапазоны и минус (—, 5–10, −3)" : "Тире и диапазоны (—, 5–10)", s.smartDashes) { [weak self] in s.smartDashes = $0; self?.notifyChanged() },
            toggleRow("Буква ё в однозначных словах", s.smartYo) { [weak self] in s.smartYo = $0; self?.notifyChanged() }
        ]
        if paused {
            rules.append(toggleRow("Лишние и неразрывные пробелы", s.reviewSpacing) { [weak self] in
                s.reviewSpacing = $0
                self?.notifyChanged()
            })
        }
        return verticalStack([
            group("Типографика", [controlRow("Когда исправлять", mode)], hint: hint),
            group(paused ? "Что предложить после паузы" : "Что исправлять при наборе", rules,
                  hint: paused ? "Если редактор скрывает текст, ⌘⌥T скопирует исправленный фрагмент вместо замены. Подсказка покажет, какое действие доступно. В исключённых приложениях проверка отключена." : "Дополнительные правила для минуса и пробелов доступны после паузы."),
            group("Горячие клавиши", [
                shortcutRow("Сменить раскладку выделенного текста", "⌘⌥L"),
                shortcutRow("Оформить кавычки в выделении", "⌘⌥'"),
                toggleRow("⌘⇧V — вставка без форматирования", s.plainPaste) { s.plainPaste = $0 },
            ])
        ])
    }

    private func exceptionsSection() -> NSView {
        let s = SettingsStore.shared
        let apps = AppListEditor(bundleIDs: s.excludedBundleIDs.sorted(), onChange: { [weak self] in self?.notifyChanged() })
        apps.addAppAction = { [weak self] in self?.addApp() }
        appsEditor = apps

        return verticalStack([groupHeader("Приложения без автозамены"), apps])
    }

    private func statsSection() -> NSView {
        let s = SettingsStore.shared
        let ruEn = s.switchesRuToEn
        let enRu = s.switchesEnToRu
        let total = ruEn + enRu
        let maxDir = max(ruEn, enRu, 1)  // bar scale (avoid div-by-zero)

        let reset = NSButton(title: "Сбросить", target: self, action: #selector(resetStats))
        reset.bezelStyle = .rounded

        return verticalStack([
            group("Всего исправлений", [
                controlRow("Автозамен", label("\(total)")),
            ]),
            group("По направлениям", [
                barRow(title: "РУ → EN", count: ruEn, max: maxDir),
                barRow(title: "EN → РУ", count: enRu, max: maxDir),
            ]),
            group("Работа движка", [
                controlRow("Ранние переключения", label("\(s.metric(.early))")),
                controlRow("Отмены исправлений", label("\(s.metric(.undo))")),
                controlRow("Пропуски при смене поля или текста", label("\(s.metric(.declined))")),
                controlRow("Среднее время обработки замены", label(String(format: "%.1f мс",
                    Double(s.metric(.editMicros)) / Double(max(1, s.metric(.edits))) / 1000))),
                controlRow("Сверка раскладки (средняя)", label(String(format: "%.0f мкс",
                    Double(s.metric(.layoutSyncMicros)) / Double(max(1, s.metric(.layoutSyncs))))))
            ], hint: "Время обработки внутри Linotype. Скорость отображения текста зависит от приложения."),
            group("Экономия", [
                controlRow("Клавиш не перепечатано", label("≈ \(s.keystrokesSaved)")),
            ], hint: "Оценка: каждое исправленное слово иначе пришлось бы стереть и набрать заново."),
            reset,
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        l.textColor = .secondaryLabelColor
        return l
    }

    /// A row with a title on the left and a value on the right (like controlRow but
    /// the value is a monospaced count).
    private func statValueRow(_ title: String, _ value: String) -> NSView {
        controlRow(title, label(value))
    }

    /// A direction row: label, a proportional accent bar, and the count.
    private func barRow(title: String, count: Int, max: Int) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13)
        let bar = BarView(fraction: Double(count) / Double(max))
        bar.widthAnchor.constraint(equalToConstant: 160).isActive = true
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        return controlRow2(name, stack([bar, label("\(count)")], spacing: 10))
    }

    /// Like controlRow but takes a leading view rather than a title string.
    private func controlRow2(_ leading: NSView, _ control: NSView) -> NSView {
        let row = NSView()
        leading.translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(leading)
        row.addSubview(control)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 42),
            leading.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            leading.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }


    // MARK: - Building blocks

    private func verticalStack(_ views: [NSView]) -> NSView {
        let st = NSStackView(views: views)
        st.orientation = .vertical
        st.alignment = .leading
        st.spacing = 22
        for v in views { v.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true }
        return st
    }

    private func stack(_ views: [NSView], spacing: CGFloat) -> NSView {
        let st = NSStackView(views: views)
        st.orientation = .horizontal
        st.spacing = spacing
        return st
    }

    /// A group: uppercase header + outline card of rows (+ optional hint below).
    private func group(_ title: String, _ rows: [NSView], hint: String? = nil) -> NSView {
        let header = groupHeader(title)
        let card = card(rows)

        var items: [NSView] = [header, card]
        if let hint = hint { items.append(sectionHint(hint)) }

        let st = NSStackView(views: items)
        st.orientation = .vertical
        st.alignment = .leading
        st.spacing = 7
        card.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true
        if let hint = items.last, hint !== card {
            hint.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true
        }
        return st
    }

    /// Outline card: a thin border only, no fill (the window shows through).
    private func card(_ rows: [NSView]) -> NSView {
        let container = CardView()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(sep)
                sep.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: 14).isActive = true
                sep.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            row.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        return container
    }

    private func toggleRow(_ title: String, _ initial: Bool, _ onChange: @escaping (Bool) -> Void) -> NSView {
        // Native NSSwitch (Liquid Glass on macOS 26). Its on-color comes from the
        // custom AccentColor asset (orange) when the system accent is "Multicolor",
        // otherwise the user's chosen system accent — there is no public API to
        // force an NSSwitch color.
        let sw = NSSwitch()
        sw.state = initial ? .on : .off
        let handler = SwitchHandler(onChange: onChange)
        sw.target = handler
        sw.action = #selector(SwitchHandler.changed(_:))
        objc_setAssociatedObject(sw, &SwitchHandler.key, handler, .OBJC_ASSOCIATION_RETAIN)
        return controlRow(title, sw)
    }

    private func controlRow(_ title: String, _ control: NSView) -> NSView {
        let row = NSView()
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(label)
        row.addSubview(control)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 42),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -12),
        ])
        return row
    }

    private func revealLogButton() -> NSView {
        let b = NSButton(title: "Показать в Finder", target: self, action: #selector(revealLog))
        b.bezelStyle = .rounded
        return b
    }

    @objc private func revealLog() {
        let url = DiagnosticLog.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    /// Shortcut row: description on the left, key combo on the right (monospaced).
    private func shortcutRow(_ title: String, _ keys: String) -> NSView {
        let l = NSTextField(labelWithString: keys)
        l.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        l.textColor = .secondaryLabelColor
        return controlRow(title, l)
    }

    /// Group header — uppercase with light tracking, like System Settings.
    private func groupHeader(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: "")
        l.attributedStringValue = NSAttributedString(string: text.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.4,
        ])
        return l
    }

    private func sectionHint(_ text: String) -> NSView {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: 11)
        l.textColor = .tertiaryLabelColor
        l.isEditable = false
        l.isSelectable = false
        l.drawsBackground = false
        l.isBezeled = false
        return l
    }

    // MARK: - Actions

    @objc private func triggerChanged(_ sender: NSPopUpButton) {
        SettingsStore.shared.manualTrigger =
            SettingsStore.ManualTrigger(rawValue: sender.indexOfSelectedItem) ?? .doubleShift
    }

    @objc private func resetStats() {
        SettingsStore.shared.resetStatistics()
        // Rebuild the stats view so bars/lists reflect the cleared counters.
        cachedSections[4] = nil
        if selectedIndex == 4 { selectedIndex = -1; select(4) }
        notifyChanged()
    }

    @objc private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url,
                  let id = Bundle(url: url)?.bundleIdentifier else { return }
            self?.appsEditor?.addBundleID(id)
        }
    }

    private func saveExceptions() {
        var changed = false
        if let apps = appsEditor {
            SettingsStore.shared.excludedBundleIDs = Set(apps.currentBundleIDs); changed = true
        }
        if changed { notifyChanged() }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .linotypeSettingsChanged, object: nil)
    }

    // MARK: - Login item

    private func loginEnabled() -> Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }

    private func setLogin(_ on: Bool) {
        if #available(macOS 13.0, *) {
            do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { NSSound.beep() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        saveExceptions()
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - Sidebar item

private final class SidebarItem: NSView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let onClick: () -> Void
    var isSelected = false { didSet { update() } }

    init(title: String, symbol: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false

        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.font = .systemFont(ofSize: 13)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon); addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func update() {
        layer?.backgroundColor = isSelected ? SettingsWindowController.accent.cgColor : NSColor.clear.cgColor
        label.textColor = isSelected ? .white : .labelColor
        icon.contentTintColor = isSelected ? .white : .secondaryLabelColor
    }

    override func mouseDown(with event: NSEvent) { onClick() }
}

// MARK: - Helpers

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Outline settings card: a thin border only, no fill — the window shows
/// through. Re-applies on appearance (light/dark) changes.
private final class CardView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply()
    }

    private func apply() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Holds the closure for an NSSwitch (target/action takes no closure directly).
private final class SwitchHandler: NSObject {
    static var key = 0
    let onChange: (Bool) -> Void
    init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }
    @objc func changed(_ sender: NSSwitch) { onChange(sender.state == .on) }
}

/// A thin proportional bar filled with the brand accent. Used for the stats
/// direction breakdown. Re-applies on appearance changes like CardView.
private final class BarView: NSView {
    private let fraction: Double
    init(fraction: Double) {
        self.fraction = max(0, min(1, fraction))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 3
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); apply() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); apply() }

    private func apply() {
        layer?.sublayers?.removeAll()
        layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        let fill = CALayer()
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
        fill.cornerRadius = 3
        fill.backgroundColor = SettingsWindowController.accent.cgColor
        layer?.addSublayer(fill)
    }
}

// MARK: - Table editors

/// Shared chrome for the exceptions editors: a bordered table in a scroll view
/// with a ＋/－ segmented control below. Subclasses supply the table columns and
/// data source; edits are surfaced via `onChange`.
private class TableEditor: NSView {
    let table = NSTableView()
    let onChange: () -> Void
    private let scroll = NSScrollView()

    init(height: CGFloat, onChange: @escaping () -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .default
        table.headerView = nil
        table.allowsMultipleSelection = true

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let addRemove = NSSegmentedControl(
            images: [NSImage(systemSymbolName: "plus", accessibilityDescription: "Добавить")!,
                     NSImage(systemSymbolName: "minus", accessibilityDescription: "Удалить")!],
            trackingMode: .momentary, target: self, action: #selector(addRemoveClicked(_:)))
        addRemove.translatesAutoresizingMaskIntoConstraints = false
        addSubview(addRemove)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: height),
            addRemove.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            addRemove.leadingAnchor.constraint(equalTo: leadingAnchor),
            addRemove.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func addRemoveClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { addRow() } else { removeSelectedRows() }
    }

    /// Overridden by subclasses to append a fresh (usually editable) row.
    func addRow() {}

    /// Removes the selected rows from the backing store; subclasses provide it.
    func removeSelectedRows() {}
}

/// Single-column editable list of words never auto-corrected. Words are stored
/// lowercased and trimmed; blank rows are dropped on read.
private final class AppListEditor: TableEditor, NSTableViewDataSource, NSTableViewDelegate {
    private var bundleIDs: [String]
    var addAppAction: (() -> Void)?

    var currentBundleIDs: [String] { bundleIDs }

    init(bundleIDs: [String], onChange: @escaping () -> Void) {
        self.bundleIDs = bundleIDs
        super.init(height: 120, onChange: onChange)
        let col = NSTableColumn(identifier: .init("app"))
        col.isEditable = false
        table.addTableColumn(col)
        table.dataSource = self
        table.delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func addBundleID(_ id: String) {
        guard !bundleIDs.contains(id) else { return }
        bundleIDs.append(id)
        table.reloadData()
        onChange()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { bundleIDs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = bundleIDs[row]
        let name = appDisplayName(for: id)
        let field = NSTextField(labelWithString: name.map { "\($0)  —  \(id)" } ?? id)
        field.font = .systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingMiddle
        return field
    }

    /// Best-effort human name for a bundle ID (running app, then a bundle lookup).
    private func appDisplayName(for id: String) -> String? {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
           let name = app.localizedName { return name }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
           let bundle = Bundle(url: url) {
            return (bundle.infoDictionary?["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
        }
        return nil
    }

    // ＋ opens the app picker instead of adding a blank row (bundle IDs must resolve).
    override func addRow() { addAppAction?() }

    override func removeSelectedRows() {
        for row in table.selectedRowIndexes.sorted(by: >) where row < bundleIDs.count { bundleIDs.remove(at: row) }
        table.reloadData()
        onChange()
    }
}

/// A borderless editable text field for a table cell.
private func editableField(_ value: String) -> NSTextField {
    let field = NSTextField(string: value)
    field.isBordered = false
    field.drawsBackground = false
    field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    field.isAutomaticTextCompletionEnabled = false
    field.usesSingleLineMode = true
    return field
}
