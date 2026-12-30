import Cocoa

/// A small РУ/EN plaque shown on a switch, anchored under the menu-bar icon.
/// On frequent switches it doesn't flicker — it just updates the text and
/// extends the display. Toggleable in settings.
final class SwitchHUD {

    weak var statusItem: NSStatusItem?

    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?
    private let visibility = HintVisibility()
    var suppressed = false

    func dismiss() {
        hideWorkItem?.cancel()
        if let panel { visibility.set(false, on: panel, immediate: true) }
    }

    func show(_ text: String) {
        guard SettingsStore.shared.showHUD else { return }
        if Thread.isMainThread { present(text) }
        else { DispatchQueue.main.async { self.present(text) } }
    }

    private func present(_ text: String) {
        guard !suppressed else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        label?.stringValue = text

        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: item)

        panel.setFrame(menuHintFrame(size: panel.frame.size, item: statusItem), display: false)
        visibility.set(true, on: panel)
    }

    private func fadeOut() {
        if let panel { visibility.set(false, on: panel) }
    }

    private func makePanel() -> NSPanel {
        let size = NSSize(width: 60, height: 38)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let blur = NSView(frame: NSRect(origin: .zero, size: size))
        let lbl = NSTextField(labelWithString: "")
        lbl.font = .systemFont(ofSize: 16, weight: .semibold)
        lbl.alignment = .center
        lbl.textColor = .labelColor
        lbl.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.centerXAnchor.constraint(equalTo: blur.centerXAnchor),
            lbl.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
        ])
        self.label = lbl

        panel.contentView = hudSurface(blur)
        return panel
    }
}
