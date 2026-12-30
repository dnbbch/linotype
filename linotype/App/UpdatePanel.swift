import SwiftUI
#if !INPUT_TESTS
import Sparkle
#endif

/// Keeps Sparkle's pending decision alive when the popover loses focus.
final class UpdatePanel: NSObject, ObservableObject {
    enum Phase: Hashable {
        case idle, checking, available(String), downloading, extracting, ready, installing, current, failed(String), installed
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double?
    @Published private(set) var notes = ""
    var focus: () -> Void = {}
    private var accept: (() -> Void)?
    private var decline: (() -> Void)?
    private var abortInstallation: (() -> Void)?
    private var received: UInt64 = 0
    private var expected: UInt64 = 0

    var pending: Bool {
        switch phase {
        case .idle, .current, .failed, .installed: return false
        default: return true
        }
    }

    func display(_ next: Phase, accept: (() -> Void)? = nil,
                 decline: (() -> Void)? = nil, abortInstallation: (() -> Void)? = nil) {
        self.accept = accept
        self.decline = decline
        self.abortInstallation = abortInstallation
        progress = nil
        notes = ""
        phase = next
    }

    func confirm() {
        guard let accept else { return }
        display(phase == .ready || phase == .installing ? .installing : .downloading)
        accept()
    }

    func cancel(abortingInstallation: Bool = false) {
        guard let action = abortingInstallation ? abortInstallation : decline else { return }
        display(.idle)
        action()
    }

    var canAbortInstallation: Bool { abortInstallation != nil }
    var canCancel: Bool { decline != nil }
    var canConfirm: Bool { accept != nil }
}

struct UpdateScreen: View {
    @ObservedObject var model: UpdatePanel
    let retry: () -> Void
    let close: () -> Void

    private var title: String {
        switch model.phase {
        case .idle: return "Обновление Linotype"
        case .checking: return "Проверяем обновления…"
        case .available(let version): return "Доступен Linotype " + version
        case .downloading: return "Загружаем обновление…"
        case .extracting: return "Подготавливаем обновление…"
        case .ready: return "Всё готово к установке"
        case .installing: return "Устанавливаем обновление…"
        case .current: return "Установлена последняя версия"
        case .failed: return "Не удалось обновить Linotype"
        case .installed: return "Обновление установлено"
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .frame(width: 80, height: 80).accessibilityHidden(true)
            phaseContent
        }
        .padding(.horizontal, 20).padding(.bottom, 20)
    }

    private var phaseContent: some View {
        VStack(spacing: 16) {
            Text(title).font(.title2.bold()).multilineTextAlignment(.center)
            switch model.phase {
            case .available, .current:
                Text("Сейчас установлен Linotype " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""))
                    .foregroundStyle(.secondary)
                if !model.notes.isEmpty {
                    Text(model.notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            case .checking, .downloading, .extracting, .installing:
                ProgressView(value: model.progress, total: 1).progressViewStyle(.linear)
                    .accessibilityLabel(title)
            case .ready:
                Text("Можно перезапустить Linotype сейчас или установить обновление при выходе.").multilineTextAlignment(.center).foregroundStyle(.secondary)
            case .failed(let reason):
                Text(reason).foregroundStyle(.secondary).textSelection(.enabled)
            default: EmptyView()
            }
            HStack(spacing: 12) {
                if model.canCancel {
                    let label = model.phase == .ready ? "При выходе" : model.canConfirm ? "Позже" : "Отменить"
                    Button(label) { model.cancel(); close() }.linotypeButton()
                }
                if model.canConfirm {
                    Button(model.phase == .ready ? "Установить и перезапустить" :
                            model.phase == .installing ? "Повторить" : "Обновить") {
                        model.confirm()
                    }.linotypeButton(primary: true)
                } else if !model.pending {
                    if case .failed = model.phase {
                        Button("Повторить", action: retry).linotypeButton(primary: true)
                    } else if model.phase == .idle {
                        Button("Проверить обновления", action: retry).linotypeButton(primary: true)
                    } else {
                        Button("Готово", action: close).linotypeButton(primary: true)
                    }
                }
            }
            if model.canAbortInstallation {
                Button("Отменить установку") { model.cancel(abortingInstallation: true); close() }
                    .buttonStyle(.link)
            }
        }
    }
}

#if !INPUT_TESTS
extension UpdatePanel: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        // Linotype schedules only opt-in information checks, without profiling.
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        display(.checking, decline: cancellation)
    }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if item.isInformationOnlyUpdate {
            display(.available(item.displayVersionString), decline: { reply(.dismiss) })
            notes = "Установка через приложение для этой версии недоступна."
            focus()
            return
        }
        display(state.stage == .installing ? .ready : .available(item.displayVersionString),
                accept: { reply(.install) }, decline: { reply(.dismiss) })
        if item.itemDescriptionFormat == "plain-text" { notes = item.itemDescription ?? "" }
        focus()
    }

    func showUpdateReleaseNotes(with data: SPUDownloadData) {
        if data.mimeType == "text/plain" { notes = String(decoding: data.data, as: UTF8.self) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        notes = "Не удалось загрузить описание обновления."
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        display(.current)
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        display(.failed(error.localizedDescription))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        received = 0
        expected = 0
        display(.downloading, decline: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        expected = length
        received = 0
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 { progress = min(1, Double(received) / Double(expected)) }
    }

    func showDownloadDidStartExtractingUpdate() { display(.extracting) }
    func showExtractionReceivedProgress(_ value: Double) { progress = min(1, max(0, value)) }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        display(.ready, accept: { reply(.install) }, decline: { reply(.dismiss) }, abortInstallation: { reply(.skip) })
        focus()
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool,
                              retryTerminatingApplication retry: @escaping () -> Void) {
        display(.installing, accept: terminated ? nil : retry)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        display(.installed)
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        if pending { display(.idle) }
    }

    func showUpdateInFocus() { focus() }
}
#endif
