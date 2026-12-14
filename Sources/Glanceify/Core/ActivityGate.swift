import AppKit
import IOKit.ps

/// Tracks whether anyone can see the dashboard (displays awake, session unlocked) and whether
/// the Mac is on battery. The controller pauses everything when nobody can.
final class ActivityGate {
    static let shared = ActivityGate()

    private(set) var displaysAsleep = false
    private(set) var locked = false
    private(set) var onBattery = false
    var onChange: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var powerSource: CFRunLoopSource?
    private var started = false

    var isAwake: Bool { !displaysAsleep && !locked }
    var ecoMode: Bool { onBattery || ProcessInfo.processInfo.isLowPowerModeEnabled }

    func start() {
        guard !started else { return }
        started = true
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        }
        refreshPower()
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
        observe(NotificationCenter.default, .NSProcessInfoPowerStateDidChange) { $0.refreshPower() }

        let source = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ActivityGate.shared.refreshPower()
                    ActivityGate.shared.onChange?()
                }
            }
        }, nil)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ update: @escaping @MainActor (ActivityGate) -> Void) {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                update(ActivityGate.shared)
                ActivityGate.shared.onChange?()
            }
        })
    }

    private func refreshPower() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return }
        onBattery = type == kIOPMBatteryPowerKey
    }
}
