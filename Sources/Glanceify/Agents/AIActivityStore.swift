import AppKit
import Observation

/// Every AI agent active on this Mac, live: Claude Code (registry + hooks + transcript),
/// Antigravity, Codex and other CLI agents, AutoPublish, Studio Director, Voice Studio, and
/// AI chats open in browsers or desktop apps. Titles come from each agent's own live title
/// (Claude's ai-title, Antigravity's conversation title, the chat title…), so they follow the
/// session's purpose as it changes.
@Observable
final class AIActivityStore {
    static let shared = AIActivityStore()

    private(set) var items: [AIAgentItem] = []

    @ObservationIgnored private var scanned: [AIAgentItem] = []
    @ObservationIgnored private var claudeInfo: [String: TranscriptInfo] = [:]
    @ObservationIgnored private let context = AIScanContext()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var scanning = false
    @ObservationIgnored private var active = true
    @ObservationIgnored private var ambient = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tick = 0

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        if Demo.isOn {
            items = DemoData.agentItems
            return
        }
        trackClaude()
        setActive(true)
    }

    /// Scans every 3 s while someone is using the dashboard, every minute while it only sits on
    /// screen (ambient), and stops when it is hidden.
    func setActive(_ active: Bool, ambient: Bool = false) {
        self.active = active
        self.ambient = ambient
        if Demo.isOn { return }
        timer?.invalidate()
        timer = nil
        guard active, started else { return }
        scan()
        let interval: TimeInterval = ambient ? 60 : 3
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { AIActivityStore.shared.scan() }
        }
        timer.tolerance = interval * 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func trackClaude() {
        withObservationTracking { _ = AgentsStore.shared.sessions } onChange: {
            Task { @MainActor in
                AIActivityStore.shared.merge()
                AIActivityStore.shared.trackClaude()
            }
        }
    }

    private struct ScanResult: Sendable {
        var claude: [String: TranscriptInfo]
        var items: [AIAgentItem]
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        tick += 1
        let claudeIDs = AgentsStore.shared.sessions.map(\.id)
        let apps = NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { RunningAppInfo(bundleID: $0, pid: app.processIdentifier, name: app.localizedName ?? "") }
        }
        // Browsers are asked over AppleScript: every other scan is plenty (every scan in ambient,
        // which already runs once a minute).
        let refreshBrowsers = ambient || tick % 2 == 1
        let context = context
        Task.detached(priority: .utility) {
            let now = Date()
            let claude = AIScanners.claudeInfo(sessionIDs: claudeIDs, context: context)
            async let publish = AIScanners.autopublish(context: context, now: now)
            async let studio = AIScanners.studioDirector(now: now)
            async let voice = AIScanners.voiceStudio(now: now)
            var items = AIScanners.antigravity(context: context, now: now)
            let codex = AIScanners.codex(now: now)
            items += codex
            // A Codex process already described by its transcript is not listed twice.
            items += AIScanners.cliAgents(now: now).filter { !($0.source == .codex && codex.contains { $0.state == .working }) }
            let studioResult = await studio
            items += studioResult?.items ?? []
            items += await publish
            items += await voice
            if refreshBrowsers {
                context.browserItems = await AIScanners.browserTabs(apps: apps, studioProducing: studioResult?.producing ?? false, now: now)
            }
            items += context.browserItems
            items += AIScanners.desktop(apps: apps, now: now)
            let result = ScanResult(claude: claude, items: items)
            await MainActor.run { AIActivityStore.shared.apply(result) }
        }
    }

    private func apply(_ result: ScanResult) {
        scanning = false
        claudeInfo = result.claude
        // Keep "since" stable for rows whose state did not change (idle rows are rebuilt each scan).
        let previous = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        scanned = result.items.map { item in
            var item = item
            if let old = previous[item.id], old.state == item.state, item.state == .idle { item.since = old.since }
            return item
        }
        merge()
    }

    private func merge() {
        let claude = AgentsStore.shared.sessions.map { session -> AIAgentItem in
            let info = claudeInfo[session.id]
            let liveAction = session.state == .finished ? nil : session.lastAction
            return AIAgentItem(
                id: "cc:" + session.id,
                source: .claudeCode,
                origin: "Claude Code",
                title: info?.title ?? info?.lastPrompt ?? (session.name.isEmpty ? session.project : session.name),
                context: session.project,
                activity: liveAction.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? info?.activity,
                tasks: info?.tasks ?? [],
                state: session.state,
                waitingFor: session.waitingFor,
                since: session.stateSince,
                startedAt: session.startedAt,
                pid: session.pid
            )
        }
        var all = claude + scanned
        all.sort { lhs, rhs in
            lhs.state != rhs.state ? lhs.state < rhs.state : lhs.since > rhs.since
        }
        if all != items { items = all }
    }
}
