import Cocoa
import SwiftUI
import Carbon

struct ParagraphTarget {
    let paragraph: ReviewParagraph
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
        var credit: SettingsStore.Credit? = nil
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
        return ParagraphTarget(paragraph: paragraph, field: nil, copyOnly: true,
                               isCurrent: { [weak self] in
            self?.buffer() == text && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }, write: { _, _ in false })
    }
    var suppressed = false { didSet { if suppressed { cancel() } } }
    private let hint = ReviewHint()
    weak var statusItem: NSStatusItem?
    lazy var display: (String?) -> Void = { [weak self] title in
        self?.hint.show(title, under: self?.statusItem)
    }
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
        if action != nil { display(nil) }
        action = nil
    }

    private var enabled: Bool {
        let settings = SettingsStore.shared
        return !suppressed && settings.typographyMode == .afterPause && settings.autoSwitchEnabled &&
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
        guard !suppressed else { return }
        action = next
        if SettingsStore.shared.showReviewHint {
            let title = next.target.copyOnly ? "Скопировать исправленный фрагмент" :
                (next.undo ? "Отменить правки" : "Исправить типографику")
            DiagnosticLog.log("REVIEW hint=\(next.target.copyOnly ? "copy" : next.undo ? "undo" : "apply")")
            display(title)
        }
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
            if next.undo {
                SettingsStore.shared.reverse(next.credit)
                return
            }
            let original = next.target.paragraph
            let credit = SettingsStore.shared.recordSavings(SettingsStore.formattingCost(original.text, next.result))
            guard let updated = self.read(), updated.field == next.target.field,
                  updated.paragraph.text == next.result,
                  updated.paragraph.range.location == original.range.location,
                  updated.paragraph.caret == next.caret else { return }
            self.offer(Action(target: updated, result: original.text, caret: original.caret, undo: true, credit: credit))
        }
    }
}

// A hint must never take keyboard focus away from the editor.
private struct HintBubble: View {
    let tip: CGFloat?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = Outline(tip: tip)
        if reduceTransparency {
            shape.fill(Color(nsColor: .windowBackgroundColor))
        } else if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }

    private struct Outline: Shape {
        let tip: CGFloat?
        func path(in rect: CGRect) -> Path {
            let body = rect.divided(atDistance: tip == nil ? 0 : 7, from: .minYEdge).remainder
            var path = Path(roundedRect: body, cornerRadius: 13)
            if let tip {
                let x = min(max(tip, 24), rect.width - 24)
                path.move(to: CGPoint(x: x - 10, y: 7))
                path.addCurve(to: CGPoint(x: x + 10, y: 7),
                              control1: CGPoint(x: x, y: -2), control2: CGPoint(x: x, y: -2))
                path.closeSubpath()
            }
            return path
        }
    }
}

/// A new presentation invalidates any pending orderOut from an earlier fade.
final class HintVisibility {
    private var generation = 0
    private var shown = false

    func set(_ visible: Bool, on panel: NSPanel, immediate: Bool = false) {
        guard visible != shown || immediate else { return }
        shown = visible
        generation += 1
        let token = generation
        if visible && !panel.isVisible {
            panel.animationBehavior = .none
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        let opacity: CGFloat = visible ? 1 : 0
        if immediate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = opacity
            if !visible { panel.orderOut(nil) }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = visible ? 0.16 : 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = opacity
        } completionHandler: { [weak self, weak panel] in
            if !visible && self?.generation == token { panel?.orderOut(nil) }
        }
    }
}

private final class ReviewHint {
    private var panel: NSPanel?

    private let visibility = HintVisibility()

    func show(_ title: String?, under item: NSStatusItem?) {
        guard let title else {
            if let panel { visibility.set(false, on: panel) }
            return
        }
        let anchor = item?.button.flatMap { button -> CGFloat? in
            guard let window = button.window, window.isVisible,
                  !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty else { return nil }
            let x = window.convertToScreen(button.convert(button.bounds, to: nil)).midX
            guard let screen = window.screen, x >= screen.frame.minX, x <= screen.frame.maxX else { return nil }
            return x
        }
        let row = HStack(spacing: 14) {
            Text(title).fontWeight(.medium)
            Text("⌘⌥T").fontWeight(.semibold).foregroundStyle(.secondary)
        }.padding(.horizontal, 14).padding(.vertical, 9)
        let host = NSHostingView(rootView: row)
        var size = host.fittingSize
        if anchor != nil { size.height += 7 }
        let rect = menuHintFrame(size: size, item: item)
        let surface = HintBubble(tip: anchor.map { $0 - rect.minX })
        let bubble = NSHostingView(rootView: row.padding(.top, anchor == nil ? 0 : 7)
            .background { surface })
        bubble.sizingOptions = []
        bubble.frame = NSRect(origin: .zero, size: size)
        let window = panel ?? NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.contentView = bubble
        window.setFrame(rect, display: true)
        panel = window
        visibility.set(true, on: window)
    }
}

/// Keep both types of hint away from the editor, including with a hidden menu bar.
func menuHintFrame(size: NSSize, item: NSStatusItem?) -> NSRect {
    let button = item?.button
    let anchor = button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
    let display = anchor.flatMap { rect in NSScreen.screens.first { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) } }
    guard let screen = display ?? NSScreen.main else { return NSRect(origin: .zero, size: size) }
    let frame = screen.visibleFrame.insetBy(dx: 8, dy: 8)
    let center = display == nil ? frame.midX : anchor?.midX ?? frame.midX
    return NSRect(x: min(max(center - size.width / 2, frame.minX), frame.maxX - size.width),
                  y: frame.maxY - size.height, width: size.width, height: size.height)
}
