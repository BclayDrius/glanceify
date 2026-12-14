import Foundation

/// Runs AppleScripts strictly serialized on one utility queue so `NSAppleScript` is never
/// compiled or executed concurrently across threads, with short default timeouts.
nonisolated enum AppleScriptRunner {
    private static let queue = DispatchQueue(label: "app.glanceify.Glanceify.applescript", qos: .utility)

    static func escapeString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func runSync(_ source: String, timeoutSeconds: Int = 2) -> String? {
        queue.sync {
            executeSync(source, timeoutSeconds: timeoutSeconds).value
        }
    }

    static func runAsync(_ source: String, timeoutSeconds: Int = 2) {
        queue.async {
            _ = executeSync(source, timeoutSeconds: timeoutSeconds)
        }
    }

    static func runAdminSync(_ source: String) -> (ok: Bool, error: String?) {
        queue.sync {
            let result = executeSync(source, timeoutSeconds: nil)
            return (result.ok, result.error)
        }
    }

    private static func executeSync(_ source: String, timeoutSeconds: Int?) -> (ok: Bool, value: String?, error: String?) {
        let wrapped: String
        if let timeoutSeconds,
           timeoutSeconds > 0,
           !source.localizedCaseInsensitiveContains("with timeout of"),
           !source.localizedCaseInsensitiveContains("with administrator privileges") {
            wrapped = """
            with timeout of \(timeoutSeconds) seconds
            \(source)
            end timeout
            """
        } else {
            wrapped = source
        }
        var errorInfo: NSDictionary?
        let script = NSAppleScript(source: wrapped)
        guard let descriptor = script?.executeAndReturnError(&errorInfo) else {
            return (false, nil, errorInfo.map { String(describing: $0) })
        }
        return (true, descriptor.stringValue, nil)
    }
}
