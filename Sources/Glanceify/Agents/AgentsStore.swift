import Foundation

nonisolated enum AgentState: Int, Sendable, Comparable {
    /// `idle`: open and ready, nothing in progress (a chat tab, a local app waiting for work).
    case waiting = 0, working = 1, finished = 2, idle = 3

    static func < (lhs: AgentState, rhs: AgentState) -> Bool { lhs.rawValue < rhs.rawValue }
}

nonisolated struct AgentSession: Identifiable, Equatable, Sendable {
    var id: String
    var pid: Int32
    /// Last component of the working directory.
    var project: String
    /// Session title as Claude Code names it.
    var name: String
    var state: AgentState
    /// What it is waiting for ("permission prompt", "input needed"), when waiting.
    var waitingFor: String?
    var stateSince: Date
    var startedAt: Date
    /// What the session is doing, from Claude Code hooks (nil without hooks).
    var lastAction: String?
}

/// Claude Code sessions running on this Mac, read from the live registry Claude Code keeps in
/// `~/.claude/sessions/<pid>.json` (one small file per running session, rewritten on every state
/// change). The file format is not documented, so decoding is tolerant and a format change
/// shows up as `formatProblem` instead of wrong data.
@Observable
final class AgentsStore {
    static let shared = AgentsStore()

    private(set) var sessions: [AgentSession] = []
    private(set) var registryMissing = false
    private(set) var formatProblem = false

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var sweep: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var hookSource: DispatchSourceRead?
    /// Per session: last action text and whether a hook says it needs the user.
    @ObservationIgnored private var hookState: [String: (action: String?, needsUser: Bool, at: Date)] = [:]
    private(set) var hooksInstalled = false
    @ObservationIgnored private let directory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/sessions", isDirectory: true)

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        if Demo.isOn {
            sessions = DemoData.agentSessions
            return
        }
        hooksInstalled = ClaudeHooks.isInstalled()
        hookSource = ClaudeHooks.listen { message in
            MainActor.assumeIsolated {
                if message["e"] == "Capture" {
                    if let text = message["text"] { AIAgentStore.shared.captureDump(text) }
                } else {
                    AgentsStore.shared.received(message)
                }
            }
        }
        reload()
        watcher = FolderWatcher(url: directory, fileExtension: "json", debounce: 0.15) { AgentsStore.shared.reload() }
        watcher?.start()
        scheduleSweep()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            if started {
                scheduleSweep()
                reload()
            }
        } else {
            sweep?.invalidate()
            sweep = nil
        }
    }

    private func scheduleSweep() {
        sweep?.invalidate()
        guard isActive else { return }
        // Sessions that crashed leave their file behind; this clears them out.
        let timer = Timer(timeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { AgentsStore.shared.reload() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        sweep = timer
    }

    func setHooksInstalled(_ install: Bool) -> String {
        let result = ClaudeHooks.setInstalled(install)
        hooksInstalled = ClaudeHooks.isInstalled()
        return result
    }

    private static var toolNames: [String: String] { [
        "Bash": loc("runs", "ejecuta"), "Read": loc("reads", "lee"), "Edit": loc("edits", "edita"), "Write": loc("writes", "escribe"),
        "Grep": loc("searches", "busca"), "Glob": loc("finds files", "busca archivos"),
        "WebFetch": loc("fetches", "consulta"), "WebSearch": loc("searches the web", "busca en la web"),
        "Agent": loc("delegates to an agent", "delega en un agente"), "Task": loc("delegates to an agent", "delega en un agente"),
    ] }

    private func received(_ message: [String: String]) {
        guard let session = message["s"], let event = message["e"] else { return }
        var entry = hookState[session] ?? (nil, false, Date())
        entry.at = Date()
        switch event {
        case "PreToolUse":
            let tool = message["t"] ?? ""
            let verb = Self.toolNames[tool] ?? tool
            entry.action = [verb, message["d"]].compactMap { $0 }.joined(separator: " ")
            entry.needsUser = tool == "AskUserQuestion" || tool == "ExitPlanMode"
        case "PermissionRequest":
            entry.needsUser = true
            entry.action = loc("asks permission for \(message["t"] ?? "a tool")", "pide permiso para \(message["t"] ?? "una herramienta")")
        case "Notification":
            if ["permission_prompt", "elicitation_dialog", "agent_needs_input"].contains(message["n"] ?? "") { entry.needsUser = true }
        case "UserPromptSubmit":
            entry.needsUser = false
            entry.action = loc("read your message", "leyó tu mensaje")
        case "PostToolUse", "Stop":
            entry.needsUser = false
        default:
            break
        }
        hookState[session] = entry
        if hookState.count > 200 { hookState = hookState.filter { Date().timeIntervalSince($0.value.at) < 86_400 } }
        reload()
    }

    private static func date(_ value: Any?) -> Date? {
        guard let number = value as? Double, number > 0 else { return nil }
        // Milliseconds since 1970.
        return Date(timeIntervalSince1970: number > 1e11 ? number / 1000 : number)
    }

    private func reload() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            if !registryMissing { registryMissing = true }
            if !sessions.isEmpty { sessions = [] }
            return
        }
        if registryMissing { registryMissing = false }
        var found: [AgentSession] = []
        var candidates = 0, unreadable = 0
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            candidates += 1
            if object["spare"] as? Bool == true { continue }
            guard let pid = (object["pid"] as? NSNumber)?.int32Value,
                  let cwd = object["cwd"] as? String else {
                unreadable += 1
                continue
            }
            let status = (object["status"] as? String) ?? "busy"
            // The process must still exist (EPERM also means it does).
            if kill(pid, 0) != 0 && errno == ESRCH { continue }
            let state: AgentState
            switch status {
            case "waiting": state = .waiting
            case "idle": state = .finished
            default: state = .working // "busy", "shell" and anything new
            }
            let started = Self.date(object["startedAt"]) ?? Date()
            let sessionID = (object["sessionId"] as? String) ?? String(pid)
            let hook = hookState[sessionID]
            // A hook can know sooner than the registry that the session is waiting for you.
            let shown = hook?.needsUser == true && state == .working ? AgentState.waiting : state
            found.append(AgentSession(
                id: sessionID,
                pid: pid,
                project: (cwd as NSString).lastPathComponent,
                name: (object["name"] as? String) ?? "",
                state: shown,
                waitingFor: object["waitingFor"] as? String,
                stateSince: Self.date(object["statusUpdatedAt"]) ?? Self.date(object["updatedAt"]) ?? started,
                startedAt: started,
                lastAction: shown == .finished ? nil : hook?.action
            ))
        }
        let problem = candidates > 0 && unreadable == candidates
        if problem != formatProblem {
            formatProblem = problem
            if problem { Diagnostics.log("agents: registry format not recognised (\(candidates) files)") }
        }
        found.sort { ($0.state, $1.stateSince) < ($1.state, $0.stateSince) }
        if found != sessions { sessions = found }
    }
}
