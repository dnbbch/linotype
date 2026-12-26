import Foundation

/// Pure decision logic for the ⌘⇧V plain-paste feature. No AX or pasteboard
/// calls here — LinotypeApp feeds the observed results in; keeping the ladder's
/// branching and the UTF-16 arithmetic in this file makes both unit-testable
/// without a live session.
enum PlainPaste {

    /// The string a plain paste should insert, or nil when the clipboard holds
    /// nothing pasteable as text (empty or whitespace-only). Otherwise the
    /// payload is returned untouched — a plain paste stays faithful to the copy.
    static func payload(from raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    /// `value` with the AX selection (UTF-16 offsets, caret included) replaced
    /// by `text`; nil when the selection cannot be trusted against this value —
    /// out of bounds, or cutting through a surrogate pair.
    static func spliced(_ value: NSString, selection: NSRange, with text: String) -> String? {
        guard WordEdit.valid(selection, in: value) else { return nil }
        // Ranges arriving over AX from other processes are never trusted to sit
        // on scalar boundaries; splitting a pair would corrupt the field text.
        func breaksPair(_ index: Int) -> Bool {
            guard index > 0, index < value.length else { return false }
            let prev = value.character(at: index - 1)
            let next = value.character(at: index)
            return (0xD800...0xDBFF).contains(prev) && (0xDC00...0xDFFF).contains(next)
        }
        guard !breaksPair(selection.location), !breaksPair(NSMaxRange(selection)) else { return nil }
        let head = value.substring(with: NSRange(location: 0, length: selection.location))
        let tail = value.substring(with: NSRange(location: NSMaxRange(selection),
                                                 length: value.length - NSMaxRange(selection)))
        return head + text + tail
    }

    /// Restore the saved clipboard only when nothing has been written since our
    /// own plain-text write — a moved change count means the user copied anew,
    /// and the old contents must not clobber it.
    static func shouldRestore(saved: Int, current: Int) -> Bool { saved == current }
}

/// The plain-paste ladder: which route follows each attempt. The order is fixed
/// (selection write → whole-value write → synthetic ⌘V) and moving down is
/// allowed only when the route above refused the job.
enum PlainPastePlan {

    /// Result of one AX write attempt.
    enum Attempt: Equatable {
        case accepted       // AX reported success
        case writeRejected  // the write itself errored — the next path may try
        case readRejected   // the attributes needed to even try were unreadable
        case ineligible     // focus is not a plain editable text field
    }

    /// Result of the deferred write verification.
    enum Verify: Equatable {
        case changed        // value moved since the write — it landed
        case unchanged      // the field silently dropped it (WebKit/Electron inputs)
        case unavailable    // value unreadable — the write cannot be disproven
    }

    enum Route: Equatable {
        case verify         // written; confirm with the deferred value check
        case axValue        // fall to the whole-value AX write
        case clipboard      // fall to the synthetic ⌘V over a plain clipboard
        case done
    }

    static func route(afterSelectedText attempt: Attempt) -> Route {
        switch attempt {
        case .accepted: return .verify
        // Only a rejected write earns the heavier whole-value path; an unread
        // selection means this field's AX text cannot be trusted at all.
        case .writeRejected: return .axValue
        case .readRejected, .ineligible: return .clipboard
        }
    }

    static func route(afterValueWrite attempt: Attempt) -> Route {
        switch attempt {
        case .accepted: return .verify
        case .writeRejected, .readRejected, .ineligible: return .clipboard
        }
    }

    static func route(afterVerify verify: Verify) -> Route {
        switch verify {
        case .changed: return .done
        case .unchanged: return .clipboard
        case .unavailable: return .done
        }
    }
}

/// Captured before the AX write. A delayed synthetic paste is valid only
/// while the original interaction is still current.
struct PasteContext {
    let generation: Int
    let clipboard: Int
    let selection: NSRange

    func canRetry(sameField: Bool, generation: Int, clipboard: Int, selection: NSRange?) -> Bool {
        sameField && self.generation == generation && self.clipboard == clipboard && self.selection == selection
    }
}
