import AppKit
import Darwin

// Background scanners for the "Agentes de IA" widget. Every source is read-only and local:
// files other agents already write (Claude Code, Antigravity, Codex), loopback APIs of the
// user's own apps (AutoPublish, Studio Director, Voice Studio), browser tabs and process info.
// Each scanner fails silently: a missing app simply contributes no rows.

nonisolated enum AIAgentSource: String, Sendable {
    case claudeCode, antigravity, autopublish, voiceStudio, studioDirector, gemini, chatgpt, claudeWeb, codex, otherAI

    var label: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .autopublish: return "AutoPublish"
        case .voiceStudio: return "Voice Studio"
        case .studioDirector: return "Studio Director"
        case .gemini: return "Gemini"
        case .chatgpt: return "ChatGPT"
        case .claudeWeb: return "Claude"
        case .codex: return "Codex"
        case .otherAI: return "IA"
        }
    }

    var symbol: String {
        switch self {
        case .claudeCode, .claudeWeb: return "asterisk"
        case .antigravity: return "atom"
        case .autopublish: return "paperplane.fill"
        case .voiceStudio: return "waveform"
        case .studioDirector: return "film.stack"
        case .gemini: return "sparkle"
        case .chatgpt: return "bubble.left.and.text.bubble.right"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .otherAI: return "brain"
        }
    }
}

nonisolated struct AIAgentItem: Identifiable, Equatable, Sendable {
    var id: String
    var source: AIAgentSource
    /// "Antigravity", "ChatGPT · Chrome", "AutoPublish · Cuenta 2"…
    var origin: String
    /// What the session is for. Comes from the agent's own live title when it has one.
    var title: String
    /// Project folder or instance.
    var context: String?
    /// What it is doing right now.
    var activity: String?
    /// Task list (✓ done, ▸ in progress, ○ pending) or the latest steps, newest first.
    var tasks: [String] = []
    var state: AgentState
    var waitingFor: String?
    var since: Date
    var startedAt: Date?
    var pid: Int32?
}

/// What a transcript says about a session.
nonisolated struct TranscriptInfo: Equatable, Sendable {
    var title: String?
    var activity: String?
    var tasks: [String] = []
    var lastPrompt: String?
}

nonisolated struct RunningAppInfo: Sendable {
    var bundleID: String
    var pid: Int32
    var name: String
}

/// Cross-scan memory. Only touched by one scan at a time (the store never overlaps scans).
nonisolated final class AIScanContext: @unchecked Sendable {
    var transcriptCache: [String: (mtime: Date, size: Int, info: TranscriptInfo)] = [:]
    var claudePaths: [String: URL] = [:]
    var autopublishPorts: [(port: Int, name: String)] = [(4477, "AutoPublish")]
    var browserItems: [AIAgentItem] = []
}

nonisolated enum AIScanners {
    static let home = URL(fileURLWithPath: NSHomeDirectory())

    // MARK: Helpers

    static func oneLine(_ text: String?, _ limit: Int = 90) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        guard !line.isEmpty else { return nil }
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    /// Last `bytes` of a file, split into complete lines.
    static func tailLines(_ url: URL, bytes: Int = 160_000) -> [Substring] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) ?? String(data: data.dropFirst(min(4, data.count)), encoding: .utf8) else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    static func json(_ line: Substring) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    }

    static func basename(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func modification(_ url: URL) -> (Date, Int)? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let date = values.contentModificationDate else { return nil }
        return (date, values.fileSize ?? 0)
    }

    /// Parses a checklist (`- [x]`, `- [/]`, `- [ ]`) into marked lines, in-progress first.
    static func checklist(_ text: String) -> [String] {
        var doing: [String] = [], todo: [String] = [], done: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- [") || line.hasPrefix("* ["), line.count > 6 else { continue }
            let mark = line[line.index(line.startIndex, offsetBy: 3)]
            let body = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            guard let body = oneLine(body, 80) else { continue }
            switch mark {
            case "x", "X": done.append("✓ " + body)
            case "/", "-", "~": doing.append("▸ " + body)
            default: todo.append("○ " + body)
            }
        }
        return doing + todo + done
    }

    // MARK: Claude Code transcripts (~/.claude/projects/*/<session>.jsonl)

    private static var claudeVerbs: [String: String] { [
        "Bash": locOffMain("Runs", "Ejecuta"), "Read": locOffMain("Reads", "Lee"), "Edit": locOffMain("Edits", "Edita"),
        "MultiEdit": locOffMain("Edits", "Edita"), "Write": locOffMain("Writes", "Escribe"), "NotebookEdit": locOffMain("Edits", "Edita"),
        "Grep": locOffMain("Searches", "Busca"), "Glob": locOffMain("Finds files", "Busca archivos"), "WebFetch": locOffMain("Fetches", "Consulta"),
        "WebSearch": locOffMain("Searches the web", "Busca en la web"),
        "Agent": locOffMain("Delegates to an agent", "Delega en un agente"), "Task": locOffMain("Delegates to an agent", "Delega en un agente"),
        "AskUserQuestion": locOffMain("Asks you a question", "Te hace una pregunta"),
        "ExitPlanMode": locOffMain("Presents a plan", "Presenta un plan"), "Skill": locOffMain("Uses a skill", "Usa una skill"),
    ] }

    static func describeClaudeTool(_ name: String, _ input: [String: Any]) -> String {
        let verb = claudeVerbs[name] ?? name.split(separator: "_").last.map(String.init) ?? name
        if let description = oneLine(input["description"] as? String, 80) {
            return name == "Bash" ? description : "\(verb): \(description)"
        }
        if let path = (input["file_path"] ?? input["notebook_path"]) as? String { return "\(verb) \(basename(path))" }
        if let detail = oneLine((input["pattern"] ?? input["query"] ?? input["url"] ?? input["command"] ?? input["skill"]) as? String, 60) {
            return "\(verb) \(detail)"
        }
        return verb
    }

    static func claudeTranscriptURL(_ sessionID: String, context: AIScanContext) -> URL? {
        if let known = context.claudePaths[sessionID], FileManager.default.fileExists(atPath: known.path) { return known }
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        guard let folders = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil) else { return nil }
        for folder in folders {
            let candidate = folder.appendingPathComponent("\(sessionID).jsonl")
            if FileManager.default.fileExists(atPath: candidate.path) {
                context.claudePaths[sessionID] = candidate
                return candidate
            }
        }
        return nil
    }

    static func claudeInfo(sessionIDs: [String], context: AIScanContext) -> [String: TranscriptInfo] {
        var result: [String: TranscriptInfo] = [:]
        for id in sessionIDs {
            guard let url = claudeTranscriptURL(id, context: context), let (mtime, size) = modification(url) else { continue }
            let key = "cc:" + id
            if let cached = context.transcriptCache[key], cached.mtime == mtime, cached.size == size {
                result[id] = cached.info
                continue
            }
            var info = parseClaudeTranscript(url)
            if info.title == nil {
                info.title = context.transcriptCache[key]?.info.title ?? findLastClaudeTitle(url)
            }
            context.transcriptCache[key] = (mtime, size, info)
            result[id] = info
        }
        return result
    }

    private static func findLastClaudeTitle(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let range = data.range(of: Data("\"aiTitle\":\"".utf8), options: .backwards) else { return nil }
        let rest = data[range.upperBound...].prefix(400)
        guard let text = String(data: rest, encoding: .utf8), let end = text.firstIndex(of: "\"") else { return nil }
        return String(text[..<end])
    }

    static func parseClaudeTranscript(_ url: URL) -> TranscriptInfo {
        var info = TranscriptInfo()
        var steps: [String] = []
        var todos: [String] = []
        var lastText: String?
        for line in tailLines(url) {
            guard let entry = json(line), let type = entry["type"] as? String else { continue }
            switch type {
            case "ai-title":
                if let title = entry["aiTitle"] as? String, !title.isEmpty { info.title = title }
            case "custom-title":
                if let title = entry["customTitle"] as? String, !title.isEmpty { info.title = title }
            case "last-prompt":
                if let prompt = entry["lastPrompt"] as? String { info.lastPrompt = oneLine(prompt) }
            case "user":
                if let message = entry["message"] as? [String: Any], let text = message["content"] as? String,
                   !text.hasPrefix("<"), entry["isMeta"] as? Bool != true {
                    info.lastPrompt = oneLine(text)
                    steps.removeAll()
                    lastText = nil
                }
            case "assistant":
                guard let content = (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
                for part in content {
                    switch part["type"] as? String {
                    case "tool_use":
                        let name = part["name"] as? String ?? ""
                        let input = part["input"] as? [String: Any] ?? [:]
                        if name == "TodoWrite", let list = input["todos"] as? [[String: Any]] {
                            let doing = list.filter { $0["status"] as? String == "in_progress" }.compactMap { oneLine(($0["activeForm"] ?? $0["content"]) as? String, 80) }.map { "▸ " + $0 }
                            let pending = list.filter { $0["status"] as? String == "pending" }.compactMap { oneLine($0["content"] as? String, 80) }.map { "○ " + $0 }
                            let done = list.filter { $0["status"] as? String == "completed" }.compactMap { oneLine($0["content"] as? String, 80) }.map { "✓ " + $0 }
                            todos = doing + pending + done
                        } else {
                            steps.append(describeClaudeTool(name, input))
                        }
                    case "text":
                        if let text = oneLine(part["text"] as? String, 120) { lastText = text }
                    default: break
                    }
                }
            default: break
            }
        }
        let recent = Array(steps.suffix(6).reversed())
        info.activity = todos.first(where: { $0.hasPrefix("▸") }).map { String($0.dropFirst(2)) } ?? recent.first ?? lastText
        info.tasks = todos.isEmpty ? recent : todos
        return info
    }

    // MARK: Antigravity (~/.gemini/<app>/conversation_summaries.db + brain transcripts)

    private static var agyVerbs: [String: String] { [
        "run_command": locOffMain("Runs", "Ejecuta"), "read_file": locOffMain("Reads", "Lee"), "edit_file": locOffMain("Edits", "Edita"),
        "write_file": locOffMain("Writes", "Escribe"), "search_web": locOffMain("Searches the web", "Busca en la web"),
        "invoke_subagent": locOffMain("Delegates to a subagent", "Delega en un subagente"), "send_message": locOffMain("Messages an agent", "Escribe a un agente"),
        "ask_question": locOffMain("Asks you a question", "Te hace una pregunta"),
        "run_workflow": locOffMain("Runs an agent workflow", "Ejecuta un flujo de agentes"), "call_mcp_tool": locOffMain("Uses", "Usa"),
        "schedule": locOffMain("Schedules a reminder", "Programa un aviso"),
        "manage_task": locOffMain("Manages a task", "Gestiona una tarea"), "swarm": locOffMain("Coordinates a swarm", "Coordina un enjambre"),
    ] }

    /// Antigravity stores tool arguments as JSON-encoded strings.
    private static func agyArg(_ args: [String: Any], _ key: String) -> String? {
        guard let raw = args[key] as? String else { return nil }
        if raw.hasPrefix("\""), let decoded = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) as? String { return decoded }
        return raw
    }

    static func describeAgyTool(_ name: String, _ args: [String: Any]) -> String {
        if let summary = oneLine(agyArg(args, "toolSummary"), 80) { return summary }
        let verb = agyVerbs[name] ?? name.replacingOccurrences(of: "_", with: " ")
        if let role = oneLine(agyArg(args, "Role"), 60) { return "\(verb): \(role)" }
        if let path = agyArg(args, "Path") ?? agyArg(args, "AbsolutePath") { return "\(verb) \(basename(path))" }
        if let tool = agyArg(args, "ToolName") { return "\(verb) \(tool)" }
        if let query = oneLine(agyArg(args, "query") ?? agyArg(args, "CommandLine"), 60) { return "\(verb) \(query)" }
        return verb
    }

    static func parseAgyTranscript(_ url: URL) -> TranscriptInfo {
        var info = TranscriptInfo()
        var steps: [String] = []
        var lastText: String?
        for line in tailLines(url, bytes: 200_000) {
            guard let entry = json(line), let type = entry["type"] as? String else { continue }
            if type == "USER_INPUT", let content = entry["content"] as? String {
                var text = content
                if let open = text.range(of: "<USER_REQUEST>"), let close = text.range(of: "</USER_REQUEST>"), open.upperBound <= close.lowerBound {
                    text = String(text[open.upperBound..<close.lowerBound])
                }
                info.lastPrompt = oneLine(text)
                steps.removeAll()
                lastText = nil
            } else if type == "PLANNER_RESPONSE" {
                for call in entry["tool_calls"] as? [[String: Any]] ?? [] {
                    steps.append(describeAgyTool(call["name"] as? String ?? "", call["args"] as? [String: Any] ?? [:]))
                }
                if let text = oneLine(entry["content"] as? String, 120) { lastText = text }
            }
        }
        let recent = Array(steps.suffix(6).reversed())
        info.activity = recent.first ?? lastText
        info.tasks = recent
        return info
    }

    private static let utcFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func antigravity(context: AIScanContext, now: Date) -> [AIAgentItem] {
        let cutoff = utcFormatter.string(from: now.addingTimeInterval(-1800))
        var items: [AIAgentItem] = []
        var subagents: [String: Int] = [:]
        for app in ["antigravity", "antigravity-cli", "antigravity-ide"] {
            let base = home.appendingPathComponent(".gemini/\(app)", isDirectory: true)
            let path = base.appendingPathComponent("conversation_summaries.db").path
            guard FileManager.default.fileExists(atPath: path), let db = try? SQLiteReader(path: path) else { continue }
            let rows = db.rows("""
                SELECT conversation_id, title, preview, last_modified_time, status, source, nesting_depth, workspace_uris,
                       app_data_dir, parent_conversation_id, last_user_input_time
                FROM conversation_summaries
                WHERE killed = 0 AND (status = 'CASCADE_RUN_STATUS_RUNNING' OR last_modified_time > '\(cutoff)')
                ORDER BY last_modified_time DESC LIMIT 30
                """) ?? []
            for row in rows {
                guard let id = row["conversation_id"]?.string else { continue }
                let preview = row["preview"]?.string ?? ""
                // The dashboard's own copilot runs through the Antigravity CLI: not a user session.
                if preview.hasPrefix("Eres el copiloto") || preview.hasPrefix("Eres un curador") || preview.hasPrefix("You file a person's raw notes") { continue }
                let running = row["status"]?.string == "CASCADE_RUN_STATUS_RUNNING"
                if (row["nesting_depth"]?.int ?? 0) > 0 {
                    if running, let parent = row["parent_conversation_id"]?.string, !parent.isEmpty { subagents[parent, default: 0] += 1 }
                    continue
                }
                let modified = (row["last_modified_time"]?.string).flatMap { utcFormatter.date(from: String($0.prefix(19))) } ?? now
                let started = (row["last_user_input_time"]?.string).flatMap { utcFormatter.date(from: String($0.prefix(19))) }
                let workspace = (row["workspace_uris"]?.string)
                    .flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String] }?
                    .first.flatMap { URL(string: $0)?.lastPathComponent }
                let dataDir = row["app_data_dir"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? app
                let brain = home.appendingPathComponent(".gemini/\(dataDir)/brain/\(id)", isDirectory: true)
                let transcript = brain.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                var info = TranscriptInfo()
                if let (mtime, size) = modification(transcript) {
                    let key = "agy:" + id
                    if let cached = context.transcriptCache[key], cached.mtime == mtime, cached.size == size {
                        info = cached.info
                    } else {
                        info = parseAgyTranscript(transcript)
                        context.transcriptCache[key] = (mtime, size, info)
                    }
                }
                if let taskFile = try? String(contentsOf: brain.appendingPathComponent("task.md"), encoding: .utf8) {
                    let list = checklist(taskFile)
                    if !list.isEmpty {
                        info.tasks = list
                        if let doing = list.first(where: { $0.hasPrefix("▸") }) { info.activity = String(doing.dropFirst(2)) }
                    }
                }
                let title = row["title"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? info.lastPrompt ?? oneLine(preview) ?? locOffMain("New conversation", "Conversación nueva")
                items.append(AIAgentItem(
                    id: "agy:" + id,
                    source: .antigravity,
                    origin: app == "antigravity-cli" ? "Antigravity CLI" : "Antigravity",
                    title: title,
                    context: workspace,
                    activity: running ? info.activity : (info.activity.map { locOffMain("Last step: \($0)", "Último paso: \($0)") }),
                    tasks: info.tasks,
                    state: running ? .working : .finished,
                    since: modified,
                    startedAt: started
                ))
            }
        }
        for index in items.indices {
            let id = String(items[index].id.dropFirst(4))
            if let count = subagents[id] {
                items[index].origin += locOffMain(" · \(count) subagent\(count == 1 ? "" : "s")", " · \(count) subagente\(count == 1 ? "" : "s")")
            }
        }
        return items
    }

    // MARK: Codex CLI / desktop (~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl)

    static func codex(now: Date) -> [AIAgentItem] {
        let calendar = Calendar.current
        var files: [(URL, Date)] = []
        for offset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            let folder = home.appendingPathComponent(String(format: ".codex/sessions/%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where file.pathExtension == "jsonl" {
                if let (mtime, _) = modification(file), now.timeIntervalSince(mtime) < 1800 { files.append((file, mtime)) }
            }
        }
        return files.prefix(6).map { file, mtime in
            var title: String?
            var cwd: String?
            var steps: [String] = []
            var finished = false
            for line in tailLines(file, bytes: 120_000) {
                guard let entry = json(line), let payload = entry["payload"] as? [String: Any] else { continue }
                switch payload["type"] as? String {
                case "user_message": title = oneLine(payload["message"] as? String) ?? title; steps.removeAll(); finished = false
                case "function_call":
                    let name = payload["name"] as? String ?? locOffMain("tool", "herramienta")
                    let args = (payload["arguments"] as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
                    let command = (args?["command"] as? [String])?.joined(separator: " ") ?? (args?["cmd"] as? String)
                    steps.append(oneLine(command.map { locOffMain("Runs \($0)", "Ejecuta \($0)") } ?? name, 80) ?? name)
                case "agent_message": if let text = oneLine(payload["message"] as? String, 100) { steps.append(text) }
                case "task_complete": finished = true
                default: if let dir = payload["cwd"] as? String { cwd = dir }
                }
            }
            let recent = Array(steps.suffix(6).reversed())
            let active = !finished && now.timeIntervalSince(mtime) < 120
            return AIAgentItem(
                id: "codex:" + file.lastPathComponent, source: .codex, origin: "Codex",
                title: title ?? locOffMain("Codex session", "Sesión de Codex"), context: cwd.map(basename), activity: recent.first, tasks: recent,
                state: active ? .working : .finished, since: mtime
            )
        }
    }

    // MARK: Loopback HTTP

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    static func getJSON(_ url: String) async -> Any? {
        guard let url = URL(string: url), let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// First `data:` event of a server-sent-events stream, then hangs up.
    static func firstEvent(_ url: String) async -> [String: Any]? {
        guard let url = URL(string: url), let (bytes, response) = try? await session.bytes(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        defer { bytes.task.cancel() }
        do {
            for try await line in bytes.lines where line.hasPrefix("data:") {
                return (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any]
            }
        } catch {}
        return nil
    }

    private static let isoLock = NSLock()
    private nonisolated(unsafe) static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private nonisolated(unsafe) static let isoBasicFormatter = ISO8601DateFormatter()

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        isoLock.lock()
        defer { isoLock.unlock() }
        return isoFormatter.date(from: text) ?? isoBasicFormatter.date(from: text)
    }

    // MARK: AutoPublish (http://127.0.0.1:4477/api/events and its other instances)

    private static var publishStatus: [String: String] { [
        "queued": locOffMain("queued", "en cola"), "preparing": locOffMain("preparing", "preparando"),
        "ready": locOffMain("ready to publish", "lista para publicar"), "publishing": locOffMain("publishing", "publicando"),
        "published": locOffMain("published", "publicado"), "manual": locOffMain("needs your help", "necesita tu ayuda"),
        "skipped": locOffMain("skipped", "omitido"), "error": "error", "failed": locOffMain("failed", "falló"),
    ] }

    static func autopublish(context: AIScanContext, now: Date) async -> [AIAgentItem] {
        var states: [(name: String, port: Int, state: [String: Any])] = []
        if let first = await firstEvent("http://127.0.0.1:4477/api/events") {
            if let instances = first["instances"] as? [[String: Any]] {
                let ports = instances.compactMap { entry -> (Int, String)? in
                    guard let port = entry["port"] as? Int else { return nil }
                    return (port, entry["name"] as? String ?? "AutoPublish")
                }
                if !ports.isEmpty { context.autopublishPorts = ports.map { (port: $0.0, name: $0.1) } }
            }
            states.append((((first["instance"] as? [String: Any])?["name"] as? String) ?? "AutoPublish", 4477, first))
        }
        for instance in context.autopublishPorts where instance.port != 4477 {
            if let state = await firstEvent("http://127.0.0.1:\(instance.port)/api/events") {
                states.append((((state["instance"] as? [String: Any])?["name"] as? String) ?? instance.name, instance.port, state))
            }
        }
        guard !states.isEmpty else { return [] }

        var items: [AIAgentItem] = []
        var lastPost: (Date, String)?
        for (name, port, state) in states {
            if let history = state["history"] as? [[String: Any]], let entry = history.first,
               let date = isoDate(entry["date"]), let text = oneLine(entry["text"] as? String, 70), date > (lastPost?.0 ?? .distantPast) {
                lastPost = (date, "\(name): “\(text)”")
            }
            if let link = state["link"] as? [String: Any] {
                let network = (link["name"] ?? link["network"] ?? link["id"]) as? String
                items.append(AIAgentItem(
                    id: "ap:link:\(port)", source: .autopublish, origin: "AutoPublish · \(name)",
                    title: locOffMain("Linking an account", "Vinculando una cuenta"), activity: network.map { locOffMain("Sign in to \($0) in the AutoPublish window", "Inicia sesión en \($0) en la ventana de AutoPublish") },
                    state: .waiting, waitingFor: locOffMain("waiting for you to sign in", "espera que inicies sesión"), since: now
                ))
            }
            guard let run = state["run"] as? [String: Any] else { continue }
            let created = isoDate(run["createdAt"]) ?? now
            let finished = run["finished"] as? Bool ?? false
            if finished && now.timeIntervalSince(created) > 2700 { continue }
            let auto = run["auto"] as? Bool ?? true
            let posts = run["items"] as? [[String: Any]] ?? []
            let status = { (post: [String: Any]) in post["status"] as? String ?? "" }
            let named = { (filter: String) in posts.filter { status($0) == filter }.compactMap { $0["name"] as? String } }
            let publishing = named("publishing"), preparing = named("preparing")
            let needsYou = named("manual") + (auto ? [] : named("ready"))
            let published = named("published").count
            let activity: String
            if !needsYou.isEmpty { activity = locOffMain("Needs you on \(needsYou.joined(separator: ", "))", "Te necesita en \(needsYou.joined(separator: ", "))") }
            else if !publishing.isEmpty { activity = locOffMain("Publishing to \(publishing.joined(separator: ", "))", "Publicando en \(publishing.joined(separator: ", "))") }
            else if !preparing.isEmpty { activity = locOffMain("Preparing \(preparing.joined(separator: ", "))", "Preparando \(preparing.joined(separator: ", "))") }
            else { activity = locOffMain("\(published) of \(posts.count) networks published", "\(published) de \(posts.count) redes publicadas") }
            let tasks = posts.map { post -> String in
                let label = publishStatus[status(post)] ?? status(post)
                let mark = status(post) == "published" ? "✓" : ["publishing", "preparing"].contains(status(post)) ? "▸" : "○"
                return "\(mark) \(post["name"] as? String ?? locOffMain("Network", "Red")) · \(label)"
            }
            let text = oneLine(run["baseText"] as? String, 70) ?? locOffMain("new content", "contenido nuevo")
            items.append(AIAgentItem(
                id: "ap:run:\(port):\(run["id"] as? String ?? "")", source: .autopublish, origin: "AutoPublish · \(name)",
                title: locOffMain("Publish “\(text)”", "Publicar “\(text)”"), context: locOffMain("\(posts.count) networks", "\(posts.count) redes"), activity: activity, tasks: tasks,
                state: finished ? .finished : (needsYou.isEmpty ? .working : .waiting),
                waitingFor: needsYou.isEmpty ? nil : locOffMain("needs you", "te necesita"), since: created, startedAt: created
            ))
        }
        if items.isEmpty {
            items.append(AIAgentItem(
                id: "ap:idle", source: .autopublish, origin: locOffMain("AutoPublish · \(states.count) account\(states.count == 1 ? "" : "s")", "AutoPublish · \(states.count) cuenta\(states.count == 1 ? "" : "s")"),
                title: locOffMain("Ready to publish", "Listo para publicar"), activity: lastPost.map { locOffMain("Last: \($0.1)", "Última: \($0.1)") },
                state: .idle, since: lastPost?.0 ?? now
            ))
        }
        return items
    }

    // MARK: Studio Director (http://127.0.0.1:4545/api/projects)

    static func studioDirector(now: Date) async -> (items: [AIAgentItem], producing: Bool)? {
        guard let projects = await getJSON("http://127.0.0.1:4545/api/projects") as? [[String: Any]] else { return nil }
        var items: [AIAgentItem] = []
        var producing = false
        for project in projects {
            guard let id = project["id"] as? String else { continue }
            let running = project["running"] as? Bool == true || project["planning"] as? Bool == true || project["stopping"] as? Bool == true
            let updated = isoDate(project["updatedAt"]) ?? .distantPast
            guard running || now.timeIntervalSince(updated) < 1800 || ["paused", "planning", "producing"].contains(project["status"] as? String ?? "") else { continue }
            producing = producing || running
            let summary = await getJSON("http://127.0.0.1:4545/api/projects/\(id)/summary") as? [String: Any]
            let clips = project["clips"] as? [String: Any], assets = project["assets"] as? [String: Any]
            var tasks: [String] = []
            if let clips { tasks.append("Clips \(clips["done"] as? Int ?? 0)/\(clips["total"] as? Int ?? 0)") }
            if let assets { tasks.append(locOffMain("References \(assets["done"] as? Int ?? 0)/\(assets["total"] as? Int ?? 0)", "Referencias \(assets["done"] as? Int ?? 0)/\(assets["total"] as? Int ?? 0)")) }
            for group in ["clips", "refs"] {
                for pending in ((summary?[group] as? [String: Any])?["notDone"] as? [[String: Any]] ?? []).prefix(4) {
                    let item = pending["item"] as? String ?? ""
                    let why = (pending["why"] as? String).map { " — \($0)" } ?? ""
                    tasks.append(oneLine("○ \(item) · \(pending["status"] as? String ?? "")\(why)", 100) ?? item)
                }
            }
            let needsUser = summary?["needsUser"] as? String
            let detail = oneLine(project["statusDetail"] as? String, 110)
            items.append(AIAgentItem(
                id: "sd:" + id, source: .studioDirector, origin: "Studio Director",
                title: project["title"] as? String ?? locOffMain("Project", "Proyecto"), context: (project["aspectRatio"] as? String).map { "Vertical \($0)" },
                activity: needsUser.flatMap { oneLine($0, 110) } ?? detail, tasks: tasks,
                state: needsUser != nil ? .waiting : running ? .working : .finished,
                waitingFor: needsUser != nil ? locOffMain("needs you", "te necesita") : nil,
                since: updated == .distantPast ? now : updated, startedAt: isoDate(project["createdAt"])
            ))
        }
        if items.isEmpty {
            let last = projects.first
            items.append(AIAgentItem(
                id: "sd:idle", source: .studioDirector, origin: "Studio Director", title: "Studio Director",
                activity: last.map { locOffMain("Last: \($0["title"] as? String ?? "") · \(oneLine($0["statusDetail"] as? String, 50) ?? "")", "Último: \($0["title"] as? String ?? "") · \(oneLine($0["statusDetail"] as? String, 50) ?? "")") },
                state: .idle, since: isoDate(last?["updatedAt"]) ?? now
            ))
        }
        return (items, producing)
    }

    // MARK: Voice Studio (http://127.0.0.1:3900)

    private static var voiceJobs: [String: String] { [
        "dub_generate": locOffMain("Dubbing", "Doblaje"), "dub": locOffMain("Dubbing", "Doblaje"), "prep": locOffMain("Audio prep", "Preparación de audio"),
        "audiobook": locOffMain("Audiobook", "Audiolibro"), "batch": locOffMain("Voice batch", "Lote de voces"),
        "export": locOffMain("Export", "Exportación"), "transcribe": locOffMain("Transcription", "Transcripción"),
    ] }

    static func voiceStudio(now: Date) async -> [AIAgentItem] {
        let base = "http://127.0.0.1:3900"
        guard let model = await getJSON("\(base)/model/status") as? [String: Any] else { return [] }
        var items: [AIAgentItem] = []
        for job in await getJSON("\(base)/jobs?status=active&limit=10") as? [[String: Any]] ?? [] {
            let type = job["type"] as? String ?? locOffMain("job", "trabajo")
            let started = (job["created_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            let meta = (job["meta_json"] as? String).flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
            let detail = oneLine((meta?["title"] ?? meta?["name"] ?? meta?["text"] ?? meta?["stage"]) as? String, 80)
            items.append(AIAgentItem(
                id: "vs:" + (job["id"] as? String ?? type), source: .voiceStudio, origin: "Voice Studio",
                title: { let jobs = voiceJobs; return jobs[type] ?? jobs.first(where: { type.hasPrefix($0.key) })?.value ?? type.capitalized }(),
                activity: detail ?? (job["status"] as? String == "pending" ? locOffMain("Queued", "En cola") : locOffMain("Generating…", "Generando…")),
                state: .working, since: (job["updated_at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? now, startedAt: started
            ))
        }
        let history = await getJSON("\(base)/history?limit=4") as? [[String: Any]] ?? []
        let recent = history.compactMap { entry -> String? in
            guard let text = oneLine(entry["text"] as? String, 70) else { return nil }
            return "✓ “\(text)” · \(entry["language"] as? String ?? "")"
        }
        if model["loading"] as? Bool == true {
            items.append(AIAgentItem(
                id: "vs:model", source: .voiceStudio, origin: "Voice Studio", title: locOffMain("Preparing the voice model", "Preparando el modelo de voz"),
                activity: oneLine((model["detail"] ?? model["sub_stage"]) as? String) ?? locOffMain("Loading model", "Cargando modelo"), tasks: recent, state: .working, since: now
            ))
        }
        if items.isEmpty {
            let lastDate = (history.first?["created_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            let fresh = lastDate.map { now.timeIntervalSince($0) < 600 } ?? false
            items.append(AIAgentItem(
                id: "vs:idle", source: .voiceStudio, origin: "Voice Studio",
                title: fresh ? locOffMain("Generating voices", "Generando voces") : locOffMain("Ready to generate voices", "Listo para generar voces"),
                activity: recent.first.map { locOffMain("Last voice: ", "Última voz: ") + $0.dropFirst(2) }, tasks: recent,
                state: fresh ? .finished : .idle, since: lastDate ?? now
            ))
        }
        return items
    }

    // MARK: Browser tabs (Chrome DevTools ports, AppleScript for the rest)

    private static let aiHosts: [(host: String, source: AIAgentSource, name: String)] = [
        ("gemini.google.com", .gemini, "Gemini"), ("aistudio.google.com", .gemini, "AI Studio"),
        ("notebooklm.google.com", .gemini, "NotebookLM"), ("chatgpt.com", .chatgpt, "ChatGPT"),
        ("chat.openai.com", .chatgpt, "ChatGPT"), ("sora.chatgpt.com", .chatgpt, "Sora"), ("claude.ai", .claudeWeb, "Claude"),
        ("perplexity.ai", .otherAI, "Perplexity"), ("grok.com", .otherAI, "Grok"), ("chat.deepseek.com", .otherAI, "DeepSeek"),
        ("copilot.microsoft.com", .otherAI, "Copilot"), ("chat.mistral.ai", .otherAI, "Le Chat"), ("chat.qwen.ai", .otherAI, "Qwen"),
        ("poe.com", .otherAI, "Poe"), ("labs.google", .gemini, "Google Labs"),
    ]

    static func classify(url: String) -> (source: AIAgentSource, name: String)? {
        guard let host = URL(string: url)?.host?.lowercased() else { return nil }
        return aiHosts.first { host == $0.host || host.hasSuffix("." + $0.host) }.map { ($0.source, $0.name) }
    }

    static func chatTitle(_ raw: String, service: String) -> String {
        var title = raw
        for suffix in [" - \(service)", " | \(service)", " – \(service)", " - Google Gemini", " - Gemini", " | Claude", " - Claude"] where title.hasSuffix(suffix) {
            title = String(title.dropLast(suffix.count))
        }
        if title.hasPrefix("\(service) - ") || title.hasPrefix("\(service) – ") { title = String(title.dropFirst(service.count + 3)) }
        let generic: Set<String> = ["", "gemini", "google gemini", "chatgpt", "claude", "new chat", "nuevo chat", "nueva conversación", service.lowercased()]
        return generic.contains(title.lowercased().trimmingCharacters(in: .whitespaces)) ? locOffMain("New conversation", "Conversación nueva") : title
    }

    /// argv of another process of this user (KERN_PROCARGS2).
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 } // executable path
        while index < size, buffer[index] == 0 { index += 1 }
        var result: [String] = []
        while result.count < Int(argc), index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            result.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return result
    }

    static func browserTabs(apps: [RunningAppInfo], studioProducing: Bool, now: Date) async -> [AIAgentItem] {
        var items: [AIAgentItem] = []
        var seen = Set<String>()
        func add(url: String, title: String, browser: String, controller: String?) {
            guard let (source, name) = classify(url: url) else { return }
            var key = "tab:\(url)"
            var n = 1
            while seen.contains(key) { n += 1; key = "tab:\(url)#\(n)" }
            seen.insert(key)
            let automated = controller != nil
            items.append(AIAgentItem(
                id: key, source: source, origin: controller.map { "\(name) · \($0)" } ?? "\(name) · \(browser)",
                title: chatTitle(title, service: name),
                activity: automated ? (studioProducing ? locOffMain("Generating scenes for Studio Director", "Generando escenas para Studio Director") : locOffMain("Window opened by Studio Director", "Ventana abierta por Studio Director")) : locOffMain("Tab open in \(browser)", "Pestaña abierta en \(browser)"),
                state: automated && studioProducing ? .working : .idle, since: now
            ))
        }

        // Chrome instances started with a DevTools port (Studio Director's Gemini windows).
        let chromes = apps.filter { $0.bundleID == "com.google.Chrome" }
        var plainChrome = false
        for chrome in chromes {
            let args = arguments(of: chrome.pid)
            guard let port = args.first(where: { $0.hasPrefix("--remote-debugging-port=") })?.split(separator: "=").last.flatMap({ Int($0) }) else {
                plainChrome = true
                continue
            }
            let profile = args.first { $0.hasPrefix("--user-data-dir=") } ?? ""
            let controller = profile.contains("generador-videos-gemini") ? "Studio Director" : profile.contains("autopublish") ? "AutoPublish" : "Chrome automatizado"
            for tab in await getJSON("http://127.0.0.1:\(port)/json/list") as? [[String: Any]] ?? [] where tab["type"] as? String == "page" {
                add(url: tab["url"] as? String ?? "", title: tab["title"] as? String ?? "", browser: "Chrome", controller: controller)
            }
        }

        // Regular browsers: ask them directly (only the ones already open, so nothing gets launched).
        let browsers: [(id: String, name: String, safari: Bool)] = [
            ("com.google.Chrome", "Chrome", false), ("com.brave.Browser", "Brave", false), ("com.microsoft.edgemac", "Edge", false),
            ("company.thebrowser.Browser", "Arc", false), ("com.vivaldi.Vivaldi", "Vivaldi", false), ("com.apple.Safari", "Safari", true),
        ]
        for browser in browsers where apps.contains(where: { $0.bundleID == browser.id }) {
            if browser.id == "com.google.Chrome" && !plainChrome { continue }
            for line in tabsViaAppleScript(bundleID: browser.id, safari: browser.safari) {
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let url = String(parts[0])
                if items.contains(where: { $0.id.hasPrefix("tab:\(url)") && $0.origin.contains("Studio Director") }) { continue }
                add(url: url, title: String(parts[1]), browser: browser.name, controller: nil)
            }
        }
        return items
    }

    private static func tabsViaAppleScript(bundleID: String, safari: Bool) -> [Substring] {
        let hosts = aiHosts.map { "u contains \"\($0.host)\"" }.joined(separator: " or ")
        let titleProperty = safari ? "name" : "title"
        let script = """
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)"
                set out to ""
                repeat with w in windows
                    repeat with t in tabs of w
                        set u to URL of t
                        if u is not missing value and (\(hosts)) then set out to out & u & tab & (\(titleProperty) of t) & linefeed
                    end repeat
                end repeat
                return out
            end tell
        end if
        """
        guard let output = AppleScriptRunner.runSync(script, timeoutSeconds: 3) else { return [] }
        return output.split(separator: "\n")
    }

    // MARK: Desktop AI apps

    private static let desktopApps: [(id: String, source: AIAgentSource, name: String)] = [
        ("com.openai.chat", .chatgpt, "ChatGPT"), ("com.google.GeminiMacOS", .gemini, "Gemini"),
        ("com.anthropic.claudefordesktop", .claudeWeb, "Claude"), ("ai.perplexity.mac", .otherAI, "Perplexity"),
        ("com.openai.codex", .codex, "Codex"),
    ]

    static func desktop(apps: [RunningAppInfo], now: Date) -> [AIAgentItem] {
        let running = desktopApps.compactMap { entry in apps.first { $0.bundleID == entry.id }.map { (entry, $0) } }
        guard !running.isEmpty else { return [] }
        let windows = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return running.map { entry, app in
            let names = windows.filter {
                ($0[kCGWindowOwnerPID as String] as? Int32) == app.pid && ($0[kCGWindowLayer as String] as? Int) == 0
            }.compactMap { $0[kCGWindowName as String] as? String }.filter { !$0.isEmpty && $0 != entry.name }
            return AIAgentItem(
                id: "app:" + entry.id, source: entry.source, origin: "\(entry.name) · app",
                title: names.first.map { chatTitle($0, service: entry.name) } ?? locOffMain("App open", "App abierta"),
                activity: names.count > 1 ? locOffMain("\(names.count) windows", "\(names.count) ventanas") : nil,
                state: .idle, since: now, pid: app.pid
            )
        }
    }

    // MARK: Other CLI agents (by process)

    private static let cliNames: [String: (AIAgentSource, String)] = [
        "codex": (.codex, "Codex CLI"), "aider": (.otherAI, "Aider"), "opencode": (.otherAI, "OpenCode"), "goose": (.otherAI, "Goose"),
        "crush": (.otherAI, "Crush"), "cursor-agent": (.otherAI, "Cursor Agent"), "kiro-cli": (.otherAI, "Kiro CLI"), "qwen": (.otherAI, "Qwen Code"),
        "gemini": (.gemini, "Gemini CLI"), "amp": (.otherAI, "Amp"),
    ]
    private static let nodeScripts: [(String, AIAgentSource, String)] = [
        ("@google/gemini-cli", .gemini, "Gemini CLI"), ("/bin/gemini", .gemini, "Gemini CLI"), ("@openai/codex", .codex, "Codex CLI"),
        ("@qwen-code", .otherAI, "Qwen Code"), ("opencode", .otherAI, "OpenCode"), ("@sourcegraph/amp", .otherAI, "Amp"),
    ]

    static func cliAgents(now: Date) -> [AIAgentItem] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard count > 0 else { return [] }
        var items: [AIAgentItem] = []
        let me = getuid()
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0, info.pbi_uid == me else { continue }
            let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let short = name.isEmpty ? withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : name
            var match = cliNames[short]
            if match == nil, short == "node" || short == "bun" {
                let args = arguments(of: pid).prefix(3).joined(separator: " ")
                if let script = nodeScripts.first(where: { args.contains($0.0) }) { match = (script.1, script.2) }
            }
            guard let (source, label) = match else { continue }
            var vnode = proc_vnodepathinfo()
            let cwd: String? = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0
                ? withUnsafeBytes(of: vnode.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : nil
            let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
            items.append(AIAgentItem(
                id: "cli:\(pid)", source: source, origin: label, title: locOffMain("\(label) session", "Sesión de \(label)"),
                context: cwd.map(basename), activity: locOffMain("Running", "En curso"), state: .working, since: started, startedAt: started, pid: pid
            ))
        }
        return items
    }
}
