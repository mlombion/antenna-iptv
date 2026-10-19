import AppKit
import Foundation

/// If the app stops responding for 3 seconds, saves a snapshot of what it was doing
/// (`/usr/bin/sample`) to ~/Library/Logs/Antenna IPTV/, so a freeze can be fixed instead of guessed at.
enum FreezeWatch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastBeat = Date()
    nonisolated(unsafe) private static var timer: DispatchSourceTimer?

    static func start() {
        guard timer == nil else { return }
        // The main thread checks in twice a second…
        let beat = DispatchSource.makeTimerSource(queue: .main)
        beat.schedule(deadline: .now(), repeating: 0.5)
        beat.setEventHandler { lock.lock(); lastBeat = Date(); lock.unlock() }
        beat.resume()
        timer = beat
        // …and a background thread notices when it stops.
        Thread.detachNewThread {
            var reported = false
            while true {
                Thread.sleep(forTimeInterval: 1)
                lock.lock(); let stuck = Date().timeIntervalSince(lastBeat); lock.unlock()
                if stuck >= 3, !reported {
                    reported = true
                    snapshot(after: stuck)
                } else if stuck < 1 {
                    if reported { AppLog.write("freeze: responding again") }
                    reported = false
                }
            }
        }
    }

    private static func snapshot(after seconds: TimeInterval) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = AppLog.fileURL.deletingLastPathComponent().appending(path: "freeze-\(stamp).txt")
        AppLog.write("freeze: not responding for \(Int(seconds)) s, saving \(file.lastPathComponent)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "3", "-mayDie", "-file", file.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        // Keep only the five most recent.
        let dir = file.deletingLastPathComponent()
        let old = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("freeze-") }.sorted()
        old.dropLast(5).forEach { try? FileManager.default.removeItem(at: dir.appending(path: $0)) }
    }
}
