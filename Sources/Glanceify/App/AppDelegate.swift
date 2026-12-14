import AppKit

@main
enum GlanceifyEntry {
    static func main() {
        // `Glanceify --metrics-selftest [seconds]` prints live readings and exits.
        if let flag = CommandLine.arguments.firstIndex(of: "--metrics-selftest") {
            let seconds = CommandLine.arguments.dropFirst(flag + 1).first.flatMap { Int($0) } ?? 12
            MetricsSampler.runSelfTest(seconds: min(max(seconds, 3), 600))
            exit(0)
        }

        // Claude Code hook: forward the event to the running app and leave. Always exits 0.
        if CommandLine.arguments.contains("--hook") {
            ClaudeHooks.forward()
            exit(0)
        }
        // `echo "dinner with Ana friday 8pm" | Glanceify --capture`: same as typing in the calendar's capture box.
        if CommandLine.arguments.contains("--capture") {
            let sent = ClaudeHooks.forwardCapture()
            print(sent ? "Sent to Glanceify. Result in diagnostics.log (ai-capture)." : "Nothing sent: no text on stdin, or Glanceify isn't running.")
            exit(sent ? 0 : 1)
        }
        // `Glanceify --usb`: USB devices, hub ports, audio endpoints and the RGB keyboard as the app sees them.
        if CommandLine.arguments.contains("--usb") {
            print(PeripheralsStore.diagnosticReport())
            exit(0)
        }
        if CommandLine.arguments.contains("--install-hooks") || CommandLine.arguments.contains("--remove-hooks") {
            print(ClaudeHooks.setInstalled(CommandLine.arguments.contains("--install-hooks")))
            exit(0)
        }
        if CommandLine.arguments.contains("--checkerplus-selftest") {
            CheckerPlusReader.selfTest()
            exit(0)
        }

        // The dashboard only runs from its app bundle, and only once. A loose binary (the build
        // folder's) has another identity for macOS: it would ask for every permission again and stack
        // a second window on top of the real one.
        guard let bundleID = Bundle.main.bundleIdentifier, Bundle.main.bundlePath.hasSuffix(".app") else {
            print("Abre /Applications/Glanceify.app; este binario solo acepta --metrics-selftest, --checkerplus-selftest y los comandos de hooks.")
            exit(1)
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: { $0.processIdentifier != getpid() }) {
            exit(0)
        }

        let application = NSApplication.shared
        let appDelegate = AppDelegate()
        application.delegate = appDelegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: DashboardController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Fonts.registerBundled()
        PermissionProbe.logAtLaunch()
        if CommandLine.arguments.contains("--request-calendar") {
            PermissionProbe.requestCalendars()
        }
        let controller = DashboardController()
        controller.start()
        self.controller = controller
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        SystemControlsStore.shared.restoreAutomaticFansSync()
        AppMixer.shared.stop()
        controller?.flushConfig()
    }
}
