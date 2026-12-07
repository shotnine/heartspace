import Foundation

/// A small on-device log of what the app was doing, so a crash can be traced to its last step.
/// Kept only on this iPhone (Settings › Diagnostics), never sent anywhere. No session content.
enum Diag {
    private static let lock = NSLock()
    private static let maxLines = 300

    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("diagnostics.log")
    }

    /// Appends a line immediately (synchronously), so it survives a crash right after.
    static func log(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        let line = "\(f.string(from: Date()))  \(message)\n"
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    static func read() -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Called at launch: trims the log and records the app and iOS version.
    static func launch() {
        let lines = read().split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > maxLines {
            try? lines.suffix(maxLines).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        let info = Bundle.main.infoDictionary
        let v = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        log("—— launch \(v), iOS \(os)")
        // Objective-C exceptions (e.g. from the audio engine) are logged before the app goes down.
        NSSetUncaughtExceptionHandler { e in
            Diag.log("CRASH: \(e.name.rawValue): \(e.reason ?? "")")
        }
    }

    static func clear() { try? FileManager.default.removeItem(at: url) }
}
