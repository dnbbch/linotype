import Cocoa
import Carbon

struct ParagraphTarget {
    let paragraph: ReviewParagraph
    let anchor: CGRect?
    let field: AXUIElement?
    var copyOnly = false
    let isCurrent: () -> Bool
    let write: (String, Int) -> Bool
}

/// One pending pause, one visible suggestion. Only a matching key press can
/// write. A subsequent input invalidates both the timer and any in-flight result.
final class ParagraphReview {
    struct Action {
        let target: ParagraphTarget
        let result: String
        let caret: Int
        let undo: Bool
    }

    var read: () -> ParagraphTarget? = { nil }
    var buffer: () -> String = { "" }
    var copyLocal: (String) -> Bool = { text in
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        return board.setString(text, forType: .string)
    }

    /// No permission to infer a replaceable range from keystrokes alone.
    /// Only an explicit copy shortcut can export this transient fragment.
    func bufferedTarget() -> ParagraphTarget? {
        let text = buffer()
        let end = NSRange(location: text.utf16.count, length: 0)
        guard let paragraph = ReviewParagraph(text as NSString, selection: end) else {
            DiagnosticLog.log("REVIEW skip empty-buffer")
            return nil
        }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return ParagraphTarget(paragraph: paragraph, anchor: nil, field: nil, copyOnly: true,
                               isCurrent: { [weak self] in
            self?.buffer() == text && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, write: { _, _ in false })
    }
    var display: (String?, CGRect?) -> Void = {
        let hint = ReviewHint()
        return { hint.show($0, at: $1) }
    }()
    private let worker = DispatchQueue(label: "com.linotype.review", qos: .userInitiated)
    private let formatter = ParagraphFormatter()
    private var generation = 0
    private var timer: DispatchWorkItem?
    private var action: Action?
    var hasSuggestion: Bool { action != nil }

    func cancel() {
        timer?.cancel()
        timer = nil
        generation &+= 1
        if action != nil { display(nil, nil) }
        action = nil
    }

    private var enabled: Bool {
        let settings = SettingsStore.shared
        return settings.typographyMode == .afterPause && settings.autoSwitchEnabled &&
            !InputPrivacy.secure &&
            !settings.excludedBundleIDs.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }

    func typed() {
        cancel()
        guard SettingsStore.shared.typographyMode == .afterPause else { return }
        let ticket = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == ticket else { return }
            guard self.enabled else { DiagnosticLog.log("REVIEW skip inactive"); return }
            DiagnosticLog.log("REVIEW pause")
            guard let target = self.read() else { DiagnosticLog.log("REVIEW skip unavailable"); return }
            DiagnosticLog.log("REVIEW source=\(target.copyOnly ? "buffer" : "field")")
            let rules = ParagraphFormatter.Rules(.shared)
            let snapshot = target.paragraph
            self.worker.async { [weak self] in
                guard let self else { return }
                let formatted = self.formatter.format(snapshot.text, rules: rules)
                guard formatted != snapshot.text else { DiagnosticLog.log("REVIEW clean"); return }
                let caret = snapshot.mappedCaret(in: formatted)
                DispatchQueue.main.async {
                    guard self.generation == ticket, self.enabled, target.isCurrent() else {
                        DiagnosticLog.log("REVIEW skip stale")
                        return
                    }
                    self.offer(Action(target: target, result: formatted, caret: caret, undo: false))
                }
            }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func offer(_ next: Action) {
        action = next
        let title = next.target.copyOnly ? "Скопировать исправленный фрагмент" :
            (next.undo ? "Отменить правки" : "Исправить типографику")
        DiagnosticLog.log("REVIEW hint=\(next.target.copyOnly ? "copy" : next.undo ? "undo" : "apply")")
        display(title, next.target.anchor)
        let expiry = DispatchWorkItem { [weak self] in self?.cancel() }
        timer = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: expiry)
    }

    func takeAction() -> Action? {
        guard enabled, let current = action else { cancel(); return nil }
        cancel()
        return current
    }

    func perform(_ next: Action) {
        let ticket = generation
        // Do AX work outside the event tap callback.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == ticket, self.enabled, next.target.isCurrent() else {
                DiagnosticLog.log("REVIEW action cancelled stale")
                return
            }
            if next.target.copyOnly {
                let success = self.copyLocal(next.result)
                DiagnosticLog.log("REVIEW copied=\(success)")
                return
            }
            guard next.target.write(next.result, next.caret) else {
                DiagnosticLog.log("REVIEW write declined")
                return
            }
            DiagnosticLog.log("REVIEW applied undo=\(next.undo)")
            guard !next.undo else { return }
            let original = next.target.paragraph
            guard let updated = self.read(), updated.field == next.target.field,
                  updated.paragraph.text == next.result,
                  updated.paragraph.range.location == original.range.location,
                  updated.paragraph.caret == next.caret else { return }
            self.offer(Action(target: updated, result: original.text, caret: original.caret, undo: true))
        }
    }
}

private final class ReviewHint {
    private var panel: NSPanel?

    func show(_ title: String?, at bounds: CGRect?) {
        panel?.orderOut(nil)
        panel = nil
        guard let title, let primary = NSScreen.screens.first else { return }
        let cursor = bounds.map { NSPoint(x: $0.minX, y: primary.frame.maxY - $0.maxY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(cursor) } ?? primary
        let frame = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        let keys = NSTextField(labelWithString: "⌘⌥T")
        keys.font = .systemFont(ofSize: 13, weight: .semibold)
        keys.textColor = .secondaryLabelColor
        let row = NSStackView(views: [label, keys])
        row.spacing = 14
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 11
        background.layer?.masksToBounds = true
        background.addSubview(row)
        row.frame = NSRect(origin: NSPoint(x: 14, y: 9), size: row.fittingSize)
        let size = NSSize(width: row.frame.width + 28, height: row.frame.height + 18)
        let x = cursor.x + (bounds == nil ? 12 : 0)
        var y = cursor.y - size.height - 8
        if y < frame.minY { y += size.height + (bounds?.height ?? 0) + 16 }
        let rect = NSRect(x: min(max(frame.minX, x), frame.maxX - size.width),
                          y: min(max(frame.minY, y), frame.maxY - size.height),
                          width: size.width, height: size.height)
        let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.contentView = background
        window.orderFrontRegardless()
        panel = window
    }
}
