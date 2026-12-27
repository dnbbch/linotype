import Cocoa
import SwiftUI
import Combine

final class AccessStatus: ObservableObject {
    enum Phase { case missing, startFailed, ready }
    @Published var phase: Phase = .missing

    func shouldPresent(firstLaunch: Bool, enabled: Bool) -> Bool {
        firstLaunch || (enabled && phase != .ready)
    }

    static func evaluate(trusted: Bool, enabled: Bool, start: () -> Bool) -> Phase {
        guard trusted else { return .missing }
        guard enabled else { return .ready }
        return start() ? .ready : .startFailed
    }
}

final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private var observation: AnyCancellable?
    private var requested = false
    private var request: (() -> Void)?

    func requestAccess() { request?() }

    convenience init(access: AccessStatus, retry: @escaping () -> Void,
                     openSettings: @escaping () -> Void = OnboardingWindowController.openAccessibility) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        self.init(window: window)
        window.title = "Добро пожаловать в Linotype"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        request = { [weak self] in
            retry()
            guard access.phase == .missing else { return }
            self?.requested = true
            self?.present(.missing)
            openSettings()
        }
        observation = access.$phase.removeDuplicates().sink { [weak self] phase in
            self?.present(phase)
        }
        window.center()
    }

    private static func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func present(_ phase: AccessStatus.Phase) {
        guard let window else { return }
        let screen = WelcomeScreen(phase: phase, requested: requested, request: { [weak self] in self?.requestAccess() }) { [weak window] in
            window?.close()
        }
        // Measure the entire new screen before attaching it, even while System Settings is active.
        let host = NSHostingView(rootView: screen)
        host.sizingOptions = [.intrinsicContentSize]
        let size = host.fittingSize
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.contentView = host
        window.setFrame(frame, display: true, animate: window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func windowWillClose(_ notification: Notification) {
        observation = nil
        window?.contentView = nil
        returnToMenuBar(closing: window)
    }
}

private struct WelcomeScreen: View {
    let phase: AccessStatus.Phase
    let requested: Bool
    let request: () -> Void
    private var trusted: Bool { phase == .ready }
    @GestureState private var pressingIcon = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // The system icon canvas includes a transparent border around the artwork.
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 84, height: 84)
                .padding(-8)
                .scaleEffect(pressingIcon && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressingIcon)
                .gesture(DragGesture(minimumDistance: 0).updating($pressingIcon) { _, pressed, _ in
                    pressed = true
                })
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Добро пожаловать в Linotype")
                    .font(.system(size: 25, weight: .bold))
                HStack(spacing: 8) {
                    Text("ghbdtn").foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text("привет").fontWeight(.semibold)
                }.font(.title3)
            }
            if trusted {
                if requested {
                    Label("Доступ предоставлен", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                VStack(spacing: 0) {
                    shortcut("Исправить слово или отменить", SettingsStore.shared.manualTrigger.title)
                    Divider()
                    shortcut("Сменить раскладку выделения", "⌘⌥L")
                    Divider()
                    shortcut("Оформить кавычки", "⌘⌥'")
                    if SettingsStore.shared.plainPaste {
                        Divider()
                        shortcut("Вставить без форматирования", "⌘⇧V")
                    }
                }
                .padding(.horizontal, 14)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 4) {
                    Text("Настройки доступны через значок")
                    Image("StatusIcon").renderingMode(.template).resizable()
                        .scaledToFit().frame(width: 16, height: 16)
                    Text("в строке меню.")
                }
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Настройки доступны через значок Linotype в строке меню.")
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if phase == .startFailed {
                        explanation("keyboard", "Доступ есть, но ввод пока недоступен", "Повторите проверку. Если это не поможет, завершите Linotype и откройте его снова из «Программ».")
                    } else {
                        explanation("keyboard", requested ? "Ждём разрешения macOS" : "Разрешите универсальный доступ", "Включите Linotype в системных настройках. Если его нет в списке, нажмите «+» и выберите Linotype в «Программах».")
                        explanation("arrow.clockwise", "Уже включено?", "После обновления macOS может помнить прежнюю версию. Уберите Linotype из списка кнопкой «−», добавьте снова через «+» и включите доступ.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack(spacing: 12) {
                primaryButton.linotypeButton(primary: true)
                if !trusted { Button("Позже", action: close).linotypeButton() }
            }
        }
        .padding(40)
        .frame(width: 460, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var primaryButton: some View {
        Button(trusted ? "Начать печатать" : phase == .startFailed ? "Проверить снова" : "Открыть настройки") {
            if trusted { close(); return }
            request()
        }.keyboardShortcut(.defaultAction)
    }

    private func explanation(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func shortcut(_ label: String, _ keys: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(keys).font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(.secondary)
        }.frame(height: 40)
    }
}
