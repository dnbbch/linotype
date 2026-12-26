import Cocoa
import WebKit

// No global key posting. Use actual AppKit field editors and their public
// in-process accessibility methods, plus the production pause/key/undo path.
enum FieldTests {
    static func run(_ tap: EventTap) {
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 580, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Linotype · Проверка ввода"
        let line = NSTextField(frame: NSRect(x: 10, y: 175, width: 560, height: 26))
        let area = NSTextView(frame: NSRect(x: 10, y: 10, width: 560, height: 150))
        window.contentView?.addSubview(line)
        window.contentView?.addSubview(area)
        window.orderFrontRegardless()
        defer { window.orderOut(nil); tap.review.cancel() }
        let chord = CGEvent(keyboardEventSource: nil, virtualKey: 0x11, keyDown: true)!
        chord.flags = [.maskCommand, .maskAlternate]
        func wait(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(4)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
            }
            precondition(condition(), "timed out waiting for review")
        }
        let realUI = ParagraphReview()
        tap.review.display = realUI.display
        let sample = #"Мне нравится "Linotype"  - еще 5-10 минут..."#
        let result = "Мне нравится «Linotype» — ещё 5–10 минут…"
        var originals: [String] = []
        for control in [line, area] as [NSView] {
            tap.handleMouseDown()
            precondition(window.makeFirstResponder(control))
            let editor = window.firstResponder as! NSTextView
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            let prefix = control === area ? "Не менять этот абзац 🙂\n" : ""
            editor.insertText(prefix + sample, replacementRange: NSRange(location: 0, length: 0))
            // AppKit may have already substituted the ellipsis during insertText.
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            let before = editor.string
            originals.append(before)
            func current() -> ReviewParagraph? {
                guard window.firstResponder === editor, let value = editor.accessibilityValue() else { return nil }
                return ReviewParagraph(value as NSString, selection: editor.accessibilitySelectedTextRange())
            }
            tap.review.read = {
                guard let original = current() else { return nil }
                return ParagraphTarget(paragraph: original, anchor: nil, field: nil, isCurrent: { current() == original }) { newText, caret in
                    guard current() == original else { return false }
                    editor.setAccessibilitySelectedTextRange(original.range)
                    guard editor.accessibilitySelectedText() == original.text else { return false }
                    editor.setAccessibilitySelectedText(newText)
                    editor.setAccessibilitySelectedTextRange(NSRange(location: caret, length: 0))
                    return current()?.text == newText
                }
            }
            tap.review.typed()
            wait { tap.review.hasSuggestion }
            precondition(editor.string == before, "before=\(before) actual=\(editor.string)")
            precondition(tap.handleReviewShortcut(chord))
            wait { tap.review.hasSuggestion }
            precondition(editor.string == prefix + result, editor.string)
            precondition(tap.handleReviewShortcut(chord))
            wait { editor.string == before }
            precondition(!tap.handleReviewShortcut(chord))
            print("Real \(type(of: control)): suggestion, shortcut, replacement and undo passed")
        }
        tap.review.typed()
        wait { tap.review.hasSuggestion }
        precondition(window.makeFirstResponder(line))
        precondition(tap.handleReviewShortcut(chord))
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(area.string == originals[1] && line.stringValue == originals[0])
        print("Real focus change: stale edit rejected")
        // A real local WebKit page, deliberately withholding AX from Linotype.
        // WebKit's DOM is used only by the fixture to enter and verify text.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: window.contentView!.bounds, configuration: config)
        window.contentView!.addSubview(web)
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/fields.html")
        web.loadFileURL(url, allowingReadAccessTo: url)
        wait { !web.isLoading && web.url != nil }
        func js(_ script: String) -> String {
            var output: String?
            web.evaluateJavaScript(script) { result, error in
                precondition(error == nil, String(describing: error))
                output = result as? String
            }
            wait { output != nil }
            return output!
        }
        tap.review.read = { [weak tap] in tap?.review.bufferedTarget() }
        for selector in ["input", "textarea", "[contenteditable]"] {
            tap.handleMouseDown()
            var copied: String?
            tap.review.copyLocal = { value in copied = value; return true }
            let source = "5-10..."
            let before = js("""
            (() => {
              const field = document.querySelector('\(selector)');
              field.focus();
              document.execCommand('selectAll');
              document.execCommand('insertText', false, '\(source)');
              return field.value ?? field.innerText;
            })()
            """)
            precondition(before == source, before)
            for char in source {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
                key.flags = []
                tap.handle(event: key, translated: char)
            }
            wait { tap.review.hasSuggestion }
            precondition(copied == nil && tap.handleReviewShortcut(chord))
            wait { copied != nil }
            precondition(copied == "5–10…")
            precondition(js("document.activeElement.value ?? document.activeElement.innerText") == source)
            print("WebKit \(selector): fallback offered, explicit copy only, field untouched")
        }
    }
}
