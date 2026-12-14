import Foundation
import EventKit

/// Small append-only log in Application Support. Counts, states and error codes only:
/// never message, mail or reminder content.
enum Diagnostics {
    private nonisolated static let queue = DispatchQueue(label: "app.glanceify.Glanceify.diagnostics")
    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()
    private nonisolated static let maxBytes = 256 * 1024

    nonisolated static func log(_ message: String) {
        append(message, to: AppPaths.diagnosticsLog, limit: maxBytes, formatter: isoFormatter)
    }

    private nonisolated(unsafe) static let preciseFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Jarvis's voice pipeline, step by step (`jarvis-voice.log`): what the recogniser heard
    /// while Jarvis talked, microphone levels and every decision, to tune barge-in. It only
    /// ever holds the few seconds around Jarvis speaking, stays on this Mac and is capped.
    nonisolated static func voice(_ message: String) {
        append(message, to: AppPaths.voiceLog,
               limit: 512 * 1024, formatter: preciseFormatter)
    }

    private nonisolated static func append(_ message: String, to url: URL, limit: Int, formatter: ISO8601DateFormatter) {
        let now = Date()
        queue.async {
            let stamp = formatter.string(from: now)
            let line = "\(stamp) \(message)\n"
            let maxBytes = limit
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                try? fm.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

/// Reads the state of every macOS permission the app depends on, without prompting.
nonisolated enum PermissionProbe {
    static func describe(_ status: EKAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .fullAccess: return "fullAccess"
        case .writeOnly: return "writeOnly"
        @unknown default: return "unknown"
        }
    }

    /// Full Disk Access cannot be queried; opening a protected file is the only reliable test.
    static func fullDiskAccess() -> String {
        let path = NSHomeDirectory() + "/Library/Messages/chat.db"
        let fd = open(path, O_RDONLY)
        if fd >= 0 {
            close(fd)
            return "granted"
        }
        return errno == ENOENT ? "noMessagesDatabase" : "notGranted(errno \(errno))"
    }

    static func summary() -> String {
        let calendars = describe(EKEventStore.authorizationStatus(for: .event))
        let reminders = describe(EKEventStore.authorizationStatus(for: .reminder))
        return "calendars=\(calendars) reminders=\(reminders) fullDisk=\(fullDiskAccess())"
    }

    static func logAtLaunch() {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        Diagnostics.log("launch build=\(build) \(summary())")
    }

    /// Triggers the system prompt for calendar access and logs the outcome.
    static func requestCalendars() {
        let store = EKEventStore()
        store.requestFullAccessToEvents { granted, error in
            let code = (error as NSError?)?.code
            Diagnostics.log("requestCalendars granted=\(granted) error=\(code.map(String.init) ?? "none") \(summary())")
        }
    }
}
