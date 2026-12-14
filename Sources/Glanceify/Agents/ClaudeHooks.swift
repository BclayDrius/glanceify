import Foundation

/// Claude Code hooks: optional extra for the Agents widget. The session registry already gives
/// state; hooks add what each session is doing right now ("last action").
///
/// Claude Code runs `Glanceify --hook` on each event with the event as JSON on stdin. That
/// short-lived process forwards a few whitelisted fields to the running app over a local
/// datagram socket and exits 0 no matter what, so a hook can never block or fail a session.
/// Prompts, assistant text and tool output are never forwarded.
nonisolated enum ClaudeHooks {
    static var socketPath: String { AppPaths.diagnosticsLog.deletingLastPathComponent().appendingPathComponent("cc.sock").path }
    static let events = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification", "Stop"]
    static let marker = "Glanceify.app/Contents/MacOS/Glanceify"
    private static var settingsURL: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json") }

    private static func address() -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in path.enumerated() { buffer[index] = byte }
        }
        return address
    }

    // MARK: Hook process

    /// Body of `Glanceify --hook`.
    static func forward() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard input.count < 2_000_000,
              let event = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let session = event["session_id"] as? String else { return }
        var message: [String: String] = ["s": session, "e": (event["hook_event_name"] as? String) ?? ""]
        if let tool = event["tool_name"] as? String { message["t"] = tool }
        if let kind = event["notification_type"] as? String { message["n"] = kind }
        if let tool = event["tool_input"] as? [String: Any] {
            // One short hint of what the tool is working on.
            if let path = tool["file_path"] as? String {
                message["d"] = (path as NSString).lastPathComponent
            } else if let detail = (tool["description"] ?? tool["command"] ?? tool["pattern"] ?? tool["url"] ?? tool["query"]) as? String {
                message["d"] = String(detail.split(whereSeparator: \.isNewline).first?.prefix(80) ?? "")
            }
        }
        _ = send(message)
    }

    /// Body of `Glanceify --capture`: hands the text on stdin to the running app's capture
    /// box (free text -> AI -> calendar), so a script or a Shortcut can use it too.
    static func forwardCapture() -> Bool {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        // One datagram carries it, so the text is capped well under the receive buffer.
        let text = String(decoding: input.prefix(3000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return send(["e": "Capture", "text": text])
    }

    private static func send(_ message: [String: String]) -> Bool {
        guard let payload = try? JSONSerialization.data(withJSONObject: message), var address = address() else { return false }
        let descriptor = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        let sent = payload.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        return sent == payload.count
    }

    // MARK: Receiving (in the app)

    /// Binds the socket; `handler` gets each forwarded event on the main queue.
    static func listen(_ handler: @escaping @Sendable ([String: String]) -> Void) -> DispatchSourceRead? {
        unlink(socketPath)
        guard var address = address() else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            close(descriptor)
            return nil
        }
        chmod(socketPath, 0o600)
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                let count = recv(descriptor, &buffer, buffer.count, 0)
                guard count > 0 else { break }
                if let message = (try? JSONSerialization.jsonObject(with: Data(buffer[0..<count]))) as? [String: String] {
                    handler(message)
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    // MARK: Installing into ~/.claude/settings.json

    private static func hookEntry() -> [String: Any] {
        let binary = "/Applications/" + marker
        return [
            "type": "command",
            "command": "h='\(binary)'; [ -x \"$h\" ] && exec \"$h\" --hook; exit 0",
            "async": true,
            "timeout": 5,
        ]
    }

    private static func isOurs(_ group: Any) -> Bool {
        guard let hooks = (group as? [String: Any])?["hooks"] as? [[String: Any]] else { return false }
        return hooks.contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    static func isInstalled() -> Bool {
        guard let data = try? Data(contentsOf: settingsURL),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { (hooks[$0] as? [Any])?.contains(where: isOurs) == true }
    }

    /// Adds (or removes) this app's hook to each event, leaving every other setting and hook as
    /// it is. A copy of the file is kept next to it first. Returns a line describing the result.
    static func setInstalled(_ install: Bool) -> String {
        let manager = FileManager.default
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL) {
            guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return locOffMain("Claude’s settings.json isn’t valid JSON; left it untouched.", "settings.json de Claude no es JSON válido; no lo toqué.")
            }
            root = parsed
            let backup = settingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.glanceify-backup")
            try? manager.removeItem(at: backup)
            guard (try? manager.copyItem(at: settingsURL, to: backup)) != nil else { return locOffMain("Couldn’t create the backup; changed nothing.", "No pude crear la copia de seguridad; no toqué nada.") }
        } else if !install {
            return locOffMain("There were no hooks to remove.", "No había hooks que quitar.")
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        for event in Set(events).union(hooks.keys) {
            var groups = ((hooks[event] as? [Any]) ?? []).filter { !isOurs($0) }
            if install, events.contains(event) {
                var group: [String: Any] = ["hooks": [hookEntry()]]
                if ["PreToolUse", "PostToolUse", "PermissionRequest"].contains(event) { group["matcher"] = "*" }
                groups.append(group)
            }
            hooks[event] = groups.isEmpty ? nil : groups
        }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        guard let output = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              (try? output.write(to: settingsURL, options: .atomic)) != nil else { return locOffMain("Couldn’t write settings.json.", "No pude escribir settings.json.") }
        return install ? locOffMain("Hooks installed. New Claude Code sessions will use them.", "Hooks instalados. Las sesiones nuevas de Claude Code los usarán.") : locOffMain("Hooks removed.", "Hooks quitados.")
    }
}
