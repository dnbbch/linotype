import Cocoa
import SwiftUI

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

struct WelcomeScreen: View {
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
                .animation(PanelMotion.animation(reduceMotion: reduceMotion), value: pressingIcon)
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
            accessContent
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 28)
        .frame(width: PanelMetrics.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var accessContent: some View {
        VStack(alignment: .leading, spacing: 20) {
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
                        explanation("keyboard", requested ? "Ждём разрешения macOS" : "Разрешите универсальный доступ", "Включите Linotype в списке. Если переключатель уже включён, удалите старую запись кнопкой «−» и перетащите приложение из Finder в список.")
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Запущенная копия").fontWeight(.semibold)
                            Text(Bundle.main.bundleURL.path).font(.callout).foregroundStyle(.secondary)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Button("Показать в Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }.buttonStyle(.link)
                        }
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
