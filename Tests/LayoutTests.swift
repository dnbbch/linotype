import Cocoa
import Carbon

// Link the production switcher without the application delegate or event tap.
// Never select a real source or post a keyboard event.
enum Language { case ru, en }
let linotypeInjectedEventMagic: Int64 = 0
enum DiagnosticLog { static func log(_ message: String) {} }

@main struct LayoutTests {
    static func main() {
        let sources = TISCreateInputSourceList(nil, false).takeRetainedValue() as! [TISInputSource]
        func find(_ name: String) -> TISInputSource? {
            sources.first {
                guard let id = TISGetInputSourceProperty($0, kTISPropertyInputSourceID) else { return false }
                return (Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String).contains(name)
            }
        }
        guard let en = find("keylayout.ABC") ?? find("keylayout.US"),
              let ru = find("keylayout.Russian") else { fatalError("Enable English and Russian for layout tests") }
        var actual: TISInputSource? = en
        let layout = LayoutSwitcher(readSource: { actual }, selectSource: { _ in noErr })
        func wait(_ delay: Double) { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
        layout.syncWithSystem()
        let original = layout.observedSourceID
        layout.switchTo(.ru)
        wait(0.03)
        precondition(layout.switchPending && layout.observedSourceID == original && layout.currentLayout == .ru)
        actual = nil
        wait(0.04)
        precondition(layout.switchPending)
        actual = ru
        wait(0.16)
        precondition(!layout.switchPending && layout.currentLayout == .ru && layout.observedSourceID != original)
        layout.switchTo(.en)
        wait(0.5)
        precondition(!layout.switchPending && layout.currentLayout == .ru)
        precondition(layout.syncWithSystem() && !layout.syncWithSystem())
        layout.switchTo(.en)
        layout.switchTo(.ru)
        wait(0.04)
        precondition(!layout.switchPending && layout.currentLayout == .ru)
        actual = en
        precondition(layout.syncWithSystem() && layout.currentLayout == .en)
        print("Layout delay, missing read, timeout, reversal and manual change passed")
    }
}
