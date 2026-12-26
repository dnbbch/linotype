import Cocoa

/// Preserve all readable pasteboard formats and never restore over a newer copy.
struct ClipboardSnapshot {
    private let saved: [[String: Data]]
    init(_ pb: NSPasteboard) {
        saved = (pb.pasteboardItems ?? []).map { item in
            var data: [String: Data] = [:]
            for type in item.types {
                if let raw = item.data(forType: type) { data[type.rawValue] = raw }
            }
            return data
        }
    }

    func restore(_ pb: NSPasteboard, ifUnchanged change: Int) {
        guard PlainPaste.shouldRestore(saved: change, current: pb.changeCount) else { return }
        pb.clearContents()
        let items = saved.map { snapshot in
            let item = NSPasteboardItem()
            for (type, data) in snapshot { item.setData(data, forType: .init(type)) }
            return item
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}
