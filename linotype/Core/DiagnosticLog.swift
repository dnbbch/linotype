import Foundation

// MARK: - Diagnostic log

/// Opt-in local log of switching decisions, written off the main thread to
/// ~/Library/Logs/linotype/linotype.log. Used to diagnose real-world issues over
/// time. Technical events always go through log(_:); verbose(_:) additionally
/// records the typed words and keystrokes when the user left the verbose toggle
/// on for a temporary session. Never logs secure fields or excluded apps (those paths bail
/// earlier).
enum DiagnosticLog {
    #if DEBUG

    private static let queue = DispatchQueue(label: "com.linotype.diaglog", qos: .utility)
    private static let maxBytes: UInt64 = 12 * 1024 * 1024

    // Kept open across writes (open/seek/close per line is wasteful). Only ever
    // touched on `queue`, so no extra locking; closed and reopened on rotation.
    private static var handle: FileHandle?

    static let fileURL: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("Logs/linotype", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("linotype.log")
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    static func log(_ message: @autoclosure () -> String) {
        guard SettingsStore.shared.diagnosticLogging else { return }
        let now = Date()
        let msg = message()
        queue.async {
            rotateIfNeeded()
            let line = formatter.string(from: now) + " " + msg + "\n"
            guard let data = line.data(using: .utf8) else { return }
            if handle == nil { handle = openHandle() }
            handle?.write(data)
        }
    }

    /// Verbose channel: keystrokes, words and correction payloads. Gated by the
    /// separate verboseLogging toggle so the technical log stays text-free for
    /// users who want it that way.
    static func verbose(_ message: @autoclosure () -> String) {
        guard SettingsStore.shared.verboseLogging else { return }
        log(message())
    }

    /// Private, local event log.
    private static func openHandle() -> FileHandle? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil,
                          attributes: [.posixPermissions: 0o600])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
        guard let h = try? FileHandle(forWritingTo: fileURL) else { return nil }
        h.seekToEndOfFile()
        return h
    }

    /// Blocks until all queued lines hit the file. Only needed at termination,
    /// where pending async writes would otherwise be lost to process exit.
    static func flush() {
        queue.sync {}
    }

    /// Rotates to one .old backup once the log passes the size cap.
    private static func rotateIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size]) as? UInt64,
              size > maxBytes else { return }
        try? handle?.close()
        handle = nil
        let backup = fileURL.deletingPathExtension().appendingPathExtension("old.log")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: fileURL, to: backup)
        // Mark the fresh file directly through the new handle — going through
        // log() would re-enter the queue.
        handle = openHandle()
        if let data = (formatter.string(from: Date()) + " LOG rotated\n").data(using: .utf8) {
            handle?.write(data)
        }
    }
    #else
    // Keep call sites lazy. Release builds have no file writer or diagnostic queue.
    static func log(_ message: @autoclosure () -> String) {}
    static func verbose(_ message: @autoclosure () -> String) {}
    static func flush() {}
    #endif
}
