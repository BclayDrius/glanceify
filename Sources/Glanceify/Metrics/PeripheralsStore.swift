import Foundation
import AppKit
import CBridge

/// USB peripherals: what hangs from the dock, cutting / pausing / replugging each hub port,
/// lighting of SONiX-family RGB keyboards (VSG Alnilam and relatives), audio endpoints in detail
/// (mic, format) and a watchdog that brings a USB headset back when it drops off the bus.
@Observable
final class PeripheralsStore {
    static let shared = PeripheralsStore()

    // MARK: - Model

    nonisolated enum DeviceKind: String, Sendable {
        case keyboard, mouse, camera, headset, storage, other

        var icon: String {
            switch self {
            case .keyboard: return "keyboard.fill"
            case .mouse: return "computermouse.fill"
            case .camera: return "web.camera.fill"
            case .headset: return "headphones"
            case .storage: return "externaldrive.fill"
            case .other: return "cable.connector"
            }
        }
    }

    nonisolated enum PortState: String, Sendable {
        /// Powered and enumerated.
        case active
        /// Port suspended: the device keeps its power but stops talking.
        case suspended
        /// Port power cut from the dashboard; it stays cut until turned back on.
        case off
        /// Plugged straight into the Mac, where there is no hub to switch the port.
        case direct
    }

    nonisolated struct USBDevice: Identifiable, Equatable, Sendable {
        /// `hub:port` for devices behind a hub, `loc:…` for the ones on a Mac port.
        let id: String
        var name: String
        var productName: String
        var vendor: String
        var vendorID: Int
        var productID: Int
        var location: UInt32
        var hub: UInt32
        var port: Int
        var kind: DeviceKind
        var linkBps: UInt64
        var maxPowerMA: Int
        var periodicBytesPerMs: Double
        var hasAudio: Bool
        var state: PortState
        /// False for the remembered identity of a port that is off and no longer enumerated.
        var present: Bool

        var modelKey: String { PeripheralsStore.modelKey(vendorID: vendorID, productID: productID) }
        var controllable: Bool { hub != 0 }
    }

    nonisolated struct HubPort: Equatable, Sendable {
        let port: Int
        let powered: Bool
        let connected: Bool
        let suspended: Bool
    }

    nonisolated struct Hub: Identifiable, Equatable, Sendable {
        let id: UInt32
        var name: String
        var vendor: String
        var vendorID: Int
        var linkBps: UInt64
        var parentHub: UInt32
        /// Port of the parent hub this hub hangs from.
        var port: Int
        var multiTT: Bool
        var selfPowered: Bool
        var maxPowerMA: Int
        /// 0 = ganged, 1 = per port, 2/3 = none (what the hub descriptor claims).
        var powerSwitching: Int
        var ports: [HubPort]
    }

    /// How loaded one Mac port is by everything hanging from it.
    nonisolated struct BusLoad: Identifiable, Equatable, Sendable {
        let id: UInt32
        var title: String
        var deviceCount: Int
        var powerMA: Int
        var selfPowered: Bool
        /// Worst-case periodic traffic of the full/low-speed devices behind the hub's
        /// transaction translator, as a share of what one 1 ms frame can carry.
        var fullSpeedRatio: Double
        /// Same for high-speed devices against the 480 Mb/s bus.
        var highSpeedRatio: Double
    }

    nonisolated struct AudioFormat: Hashable, Sendable {
        let rate: Double
        let bits: Int
        let channels: Int
    }

    nonisolated struct AudioEndpoint: Identifiable, Equatable, Sendable {
        let id: UInt32
        var uid: String
        var name: String
        var transport: String
        var hasInput: Bool
        var hasOutput: Bool
        var isDefaultInput: Bool
        var isDefaultOutput: Bool
        var sampleRate: Double
        var sampleRates: [Double]
        var outputBits: Int
        var outputChannels: Int
        var formats: [AudioFormat]
        var outputVolume: Double?
        var outputMuted: Bool
        var inputVolume: Double?
        var inputMuted: Bool
        var canMuteInput: Bool
    }

    nonisolated struct KeyboardDevice: Equatable, Sendable {
        var name: String
        var vendorID: Int
        var productID: Int
        var location: UInt32
        /// Open-source firmware that takes brightness as a percent 0…100 (ack byte 4 == 0x51). It also
        /// keeps nothing in flash, so the dashboard re-sends the light whenever it appears.
        var fineBrightness = false
    }

    /// The whole lighting state of the keyboard. It cannot be read back from the hardware, so
    /// this is what the dashboard last wrote.
    nonisolated struct KeyboardLight: Equatable, Sendable {
        var mode: Int = 1
        var color = RGBA(hex: 0xA196F5)
        var rainbow = false
        /// Brightness percent 1…100 while lit (off is `isOn == false`). Keyboards without fine
        /// brightness only use multiples of 20.
        var percent: Int = 100
        /// The legacy 1…5 level of `percent`.
        var brightness: Int { Self.level(forPercent: percent) }
        nonisolated static func level(forPercent percent: Int) -> Int { min(max((percent + 10) / 20, 1), 5) }
        /// 0…5, higher is faster.
        var speed: Int = 3
        var reversed = false
        var isOn = true
    }

    nonisolated struct LightMode: Identifiable, Equatable, Sendable {
        let id: Int
        let english: String
        let spanish: String
        let icon: String
        /// Whether speed changes anything in this mode.
        let animated: Bool
        var name: String { locOffMain(english, spanish) }
    }

    /// Mode numbers of the SONiX vendor protocol (0 is "off", handled by the power toggle).
    nonisolated static let lightModes: [LightMode] = [
        LightMode(id: 1, english: "Static", spanish: "Fijo", icon: "circle.fill", animated: false),
        LightMode(id: 7, english: "Breathing", spanish: "Respiración", icon: "lungs.fill", animated: true),
        LightMode(id: 8, english: "Color cycle", spanish: "Ciclo de color", icon: "arrow.triangle.2.circlepath", animated: true),
        LightMode(id: 6, english: "Spectrum", spanish: "Espectro", icon: "rainbow", animated: true),
        LightMode(id: 10, english: "Wave", spanish: "Ola", icon: "water.waves", animated: true),
        LightMode(id: 11, english: "Diagonal wave", spanish: "Ola diagonal", icon: "line.diagonal", animated: true),
        LightMode(id: 12, english: "Rotating", spanish: "Giratorio", icon: "rotate.right.fill", animated: true),
        LightMode(id: 9, english: "Ripple", spanish: "Onda central", icon: "dot.radiowaves.left.and.right", animated: true),
        LightMode(id: 4, english: "Twinkle", spanish: "Centelleo", icon: "sparkle", animated: true),
        LightMode(id: 5, english: "Starlight", spanish: "Estrellas", icon: "sparkles", animated: true),
        LightMode(id: 3, english: "Random keys", spanish: "Teclas al azar", icon: "dice.fill", animated: false),
        LightMode(id: 2, english: "On key press", spanish: "Al pulsar", icon: "hand.tap.fill", animated: true),
        LightMode(id: 13, english: "Row on press", spanish: "Fila al pulsar", icon: "minus", animated: true),
        LightMode(id: 14, english: "Ripple on press", spanish: "Onda al pulsar", icon: "circle.dotted", animated: true),
        LightMode(id: 15, english: "Wide ripple on press", spanish: "Onda amplia al pulsar", icon: "circle.dashed", animated: true),
    ]

    /// Names for devices whose USB product string says nothing ("USB DEVICE").
    nonisolated static let knownModels: [String: String] = [
        "0c45:8006": "VSG Alnilam",
        "0c45:8009": "AJAZZ AK820 Pro",
        "3654:4a55": "Haylou S40",
    ]

    // MARK: - State

    private(set) var devices: [USBDevice] = []
    private(set) var hubs: [Hub] = []
    private(set) var loads: [BusLoad] = []
    private(set) var audioEndpoints: [AudioEndpoint] = []
    private(set) var keyboard: KeyboardDevice?
    private(set) var keyboardLight = KeyboardLight()
    private(set) var nightMode = false
    /// Models that stay on when night mode cuts the rest.
    private(set) var nightKeep: Set<String> = []
    /// Headsets whose watchdog the user turned off.
    private(set) var guardDisabled: Set<String> = []
    /// Last resort of the watchdog: restart every port of the dock.
    private(set) var dockResetEscalation = false
    /// Keeps the Mac's microphone off Bluetooth headphones, so they stay in high-quality (A2DP)
    /// mode instead of dropping to the call profile, which sounds awful.
    private(set) var bluetoothHighQuality = true
    /// What the watchdog is doing per model, for the panel.
    private(set) var recoveryStatus: [String: String] = [:]
    private(set) var statusMessage: String?
    /// Drops of each headset in the last 10 minutes, for the panel.
    private(set) var recentDrops: [String: Int] = [:]
    /// Output and input the watchdog keeps on the headset (device UIDs).
    private(set) var pinnedOutputUID: String?
    private(set) var pinnedInputUID: String?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshInFlight = false
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var hotplugWork: DispatchWorkItem?
    @ObservationIgnored private var statusWork: DispatchWorkItem?
    @ObservationIgnored private var wakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var aliases: [String: String] = [:]
    /// Ports the user cut, with what was plugged there so the row survives while it is off.
    @ObservationIgnored private var killed: [String: Remembered] = [:]
    @ObservationIgnored private var nightKilled: Set<String> = []
    @ObservationIgnored private var nightLightsOff = false
    @ObservationIgnored private var nightRazerOff = false
    @ObservationIgnored private var pendingLightRestore = false
    @ObservationIgnored private var guards: [String: GuardState] = [:]
    @ObservationIgnored private var lastLightSendAt = Date.distantPast
    @ObservationIgnored private var lightWork: DispatchWorkItem?
    @ObservationIgnored private var lastBrightness = 100
    @ObservationIgnored private var scrollAccumulator = 0.0
    @ObservationIgnored private var colorTarget: KeyboardColorPanelTarget?
    @ObservationIgnored private var audioEditAt: [UInt32: Date] = [:]
    @ObservationIgnored private var lastTopologyChangeAt = Date.distantPast
    @ObservationIgnored private var pinnedAbsentAt = Date.distantPast
    @ObservationIgnored private var pinnedAbsent = false
    @ObservationIgnored private var dropLog: [String: [Date]] = [:]
    @ObservationIgnored private var knownAudioUIDs: Set<String> = []
    @ObservationIgnored private var audioCheckInFlight = false
    @ObservationIgnored private var audioCheckQueued = false
    @ObservationIgnored private var lastKeyboardProbeAt = Date.distantPast
    @ObservationIgnored private var forgotAt: [UInt32: Date] = [:]
    @ObservationIgnored private let usbQueue = DispatchQueue(label: "app.glanceify.Glanceify.usb", qos: .userInitiated)
    @ObservationIgnored private let keyboardQueue = DispatchQueue(label: "app.glanceify.Glanceify.sonix", qos: .userInitiated)
    @ObservationIgnored private let lightBox = LightBox()

    nonisolated struct Remembered: Equatable, Sendable {
        var name: String
        var productName: String
        var vendor: String
        var vendorID: Int
        var productID: Int
        var kind: DeviceKind
        var linkBps: UInt64
        var maxPowerMA: Int
        var hasAudio: Bool
    }

    private struct GuardState {
        var name: String
        var hub: UInt32
        var port: Int
        var wasDefaultOutput: Bool
        var wasDefaultInput: Bool
        var missingSince: Date?
        var attempts = 0
        var nextAttemptAt: Date?
        var gaveUp = false
    }

    /// Latest lighting state for the writer queue, so a burst of changes ends in one write.
    nonisolated final class LightBox: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: KeyboardLight?

        func put(_ light: KeyboardLight) {
            lock.lock(); pending = light; lock.unlock()
        }

        func take() -> KeyboardLight? {
            lock.lock(); defer { lock.unlock() }
            let next = pending
            pending = nil
            return next
        }
    }

    nonisolated private static let aliasesKey = "gfy.usb.aliases"
    nonisolated private static let killedKey = "gfy.usb.killed"
    nonisolated private static let nightKey = "gfy.usb.night"
    nonisolated private static let nightKilledKey = "gfy.usb.nightKilled"
    nonisolated private static let nightKeepKey = "gfy.usb.nightKeep"
    nonisolated private static let nightLightsKey = "gfy.usb.nightLights"
    nonisolated private static let guardDisabledKey = "gfy.usb.guardDisabled"
    nonisolated private static let dockResetKey = "gfy.usb.dockReset"
    nonisolated private static let bluetoothHQKey = "gfy.audio.bluetoothHQ"
    nonisolated private static let lightKey = "gfy.sonix.light"
    nonisolated private static let pinnedOutputKey = "gfy.usb.pinnedOutput"
    nonisolated private static let pinnedInputKey = "gfy.usb.pinnedInput"

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        loadPersisted()
        if Demo.isOn {
            devices = DemoData.usbDevices
            return
        }
        gfy_usb_watch_hotplug {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.usbChanged()
                }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.usbChanged()
                }
            })
        }
        gfy_audio_watch {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.audioChanged()
                }
            }
        }
        probeKeyboard()
        refresh()
        audioChanged()
        scheduleTimer()
    }

    func setActive(_ active: Bool) {
        if Demo.isOn { isActive = active; return }
        guard isActive != active else { return }
        isActive = active
        if active {
            refresh()
            scheduleTimer()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        guard started, isActive else { return }
        // Hot-plug and wake already refresh; this only catches a hub that reset quietly. Every
        // refresh asks the hub for its port states, so it stays rare.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                PeripheralsStore.shared.refresh()
            }
        }
    }

    /// A device came or went, or the Mac woke up: every hub port is powered again by default.
    private func usbChanged() {
        hotplugWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                PeripheralsStore.shared.refresh()
            }
        }
        hotplugWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func refresh(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                PeripheralsStore.shared.refresh()
            }
        }
    }

    // MARK: - Persistence

    private func loadPersisted() {
        let defaults = UserDefaults.standard
        aliases = defaults.dictionary(forKey: Self.aliasesKey) as? [String: String] ?? [:]
        pinnedOutputUID = defaults.string(forKey: Self.pinnedOutputKey)
        pinnedInputUID = defaults.string(forKey: Self.pinnedInputKey)
        nightMode = defaults.bool(forKey: Self.nightKey)
        nightKilled = Set(defaults.stringArray(forKey: Self.nightKilledKey) ?? [])
        nightKeep = Set(defaults.stringArray(forKey: Self.nightKeepKey) ?? [])
        guardDisabled = Set(defaults.stringArray(forKey: Self.guardDisabledKey) ?? [])
        dockResetEscalation = defaults.bool(forKey: Self.dockResetKey)
        bluetoothHighQuality = defaults.object(forKey: Self.bluetoothHQKey) as? Bool ?? true
        if let flags = defaults.dictionary(forKey: Self.nightLightsKey) as? [String: Bool] {
            nightLightsOff = flags["keyboard"] ?? false
            nightRazerOff = flags["razer"] ?? false
        }
        if let raw = defaults.dictionary(forKey: Self.killedKey) as? [String: [String: Any]] {
            for (slot, entry) in raw {
                guard let name = entry["name"] as? String else { continue }
                killed[slot] = Remembered(
                    name: name,
                    productName: entry["productName"] as? String ?? name,
                    vendor: entry["vendor"] as? String ?? "",
                    vendorID: entry["vendorID"] as? Int ?? 0,
                    productID: entry["productID"] as? Int ?? 0,
                    kind: DeviceKind(rawValue: entry["kind"] as? String ?? "") ?? .other,
                    linkBps: UInt64(entry["linkBps"] as? Int ?? 0),
                    maxPowerMA: entry["maxPowerMA"] as? Int ?? 0,
                    hasAudio: entry["hasAudio"] as? Bool ?? false
                )
            }
        }
        if let raw = defaults.dictionary(forKey: Self.lightKey) {
            var light = KeyboardLight()
            if let mode = raw["mode"] as? Int, Self.lightModes.contains(where: { $0.id == mode }) { light.mode = mode }
            if let hex = raw["color"] as? String, let color = ColorMath.parseHex(hex) { light.color = color }
            light.rainbow = raw["rainbow"] as? Bool ?? false
            // Older versions stored only the 1…5 level.
            if let percent = raw["percent"] as? Int {
                light.percent = min(max(percent, 1), 100)
            } else {
                light.percent = min(max(raw["brightness"] as? Int ?? 5, 1), 5) * 20
            }
            light.speed = min(max(raw["speed"] as? Int ?? 3, 0), 5)
            light.reversed = raw["reversed"] as? Bool ?? false
            light.isOn = raw["isOn"] as? Bool ?? true
            keyboardLight = light
            lastBrightness = light.percent
        }
    }

    private func saveKilled() {
        var raw: [String: [String: Any]] = [:]
        for (slot, item) in killed {
            raw[slot] = [
                "name": item.name, "productName": item.productName, "vendor": item.vendor,
                "vendorID": item.vendorID, "productID": item.productID, "kind": item.kind.rawValue,
                "linkBps": Int(item.linkBps), "maxPowerMA": item.maxPowerMA, "hasAudio": item.hasAudio,
            ]
        }
        UserDefaults.standard.set(raw, forKey: Self.killedKey)
    }

    private func saveNight() {
        let defaults = UserDefaults.standard
        defaults.set(nightMode, forKey: Self.nightKey)
        defaults.set(Array(nightKilled), forKey: Self.nightKilledKey)
        defaults.set(Array(nightKeep), forKey: Self.nightKeepKey)
        defaults.set(["keyboard": nightLightsOff, "razer": nightRazerOff], forKey: Self.nightLightsKey)
    }

    private func saveLight() {
        UserDefaults.standard.set([
            "mode": keyboardLight.mode,
            "color": ColorMath.hexString(keyboardLight.color),
            "rainbow": keyboardLight.rainbow,
            "brightness": keyboardLight.brightness,
            "percent": keyboardLight.percent,
            "speed": keyboardLight.speed,
            "reversed": keyboardLight.reversed,
            "isOn": keyboardLight.isOn,
        ] as [String: Any], forKey: Self.lightKey)
    }

    // MARK: - Pure helpers

    nonisolated static func modelKey(vendorID: Int, productID: Int) -> String {
        String(format: "%04x:%04x", vendorID, productID)
    }

    nonisolated static func slotKey(hub: UInt32, port: Int) -> String {
        String(format: "%08x:%d", hub, port)
    }

    nonisolated static func parseSlot(_ slot: String) -> (hub: UInt32, port: Int)? {
        let parts = slot.split(separator: ":")
        guard parts.count == 2, let hub = UInt32(parts[0], radix: 16), let port = Int(parts[1]) else { return nil }
        return (hub, port)
    }

    nonisolated static func speedLabel(_ bps: UInt64) -> String {
        switch bps {
        case 10_000_000_000...: return "SuperSpeed+ 10 Gb/s"
        case 5_000_000_000...: return "SuperSpeed 5 Gb/s"
        case 480_000_000...: return "High Speed 480 Mb/s"
        case 12_000_000...: return "Full Speed 12 Mb/s"
        case 1...: return "Low Speed 1.5 Mb/s"
        default: return "USB"
        }
    }

    nonisolated static func inferKind(
        name: String, hasAudio: Bool, hasVideo: Bool, hasHID: Bool, hasStorage: Bool
    ) -> DeviceKind {
        let lower = name.lowercased()
        if hasVideo || lower.contains("webcam") || lower.contains("camera") { return .camera }
        if hasAudio { return .headset }
        if hasStorage { return .storage }
        if lower.contains("keyboard") || lower.contains("teclado") || lower.contains("alnilam") { return .keyboard }
        if lower.contains("mouse") || lower.contains("basilisk") || lower.contains("deathadder")
            || lower.contains("viper") || lower.contains("trackball") { return .mouse }
        return .other
    }

    /// CoreAudio names a USB device's UID after its location (or serial) and product, so that
    /// is enough to tie an endpoint to the USB device it belongs to.
    nonisolated static func endpoint(_ endpoint: AudioEndpoint, belongsTo productName: String, location: UInt32) -> Bool {
        guard endpoint.transport == "usb" else { return false }
        let uid = endpoint.uid.lowercased()
        if location != 0, uid.contains(String(location, radix: 16)) { return true }
        let product = productName.lowercased()
        guard !product.isEmpty else { return false }
        return endpoint.name.lowercased() == product || uid.contains(product)
    }

    /// Full-speed frame: 1500 bytes, 90 % of it usable for periodic transfers. High-speed
    /// microframe: 7500 bytes, 80 % usable, eight per millisecond.
    nonisolated static let fullSpeedBudgetPerMs = 1350.0
    nonisolated static let highSpeedBudgetPerMs = 48_000.0

    nonisolated static func busLoads(devices: [USBDevice], hubs: [Hub]) -> [BusLoad] {
        var loads: [BusLoad] = []
        let roots = Set(hubs.map { $0.id & 0xFF00_0000 })
        for root in roots.sorted() {
            let rootHubs = hubs.filter { $0.id & 0xFF00_0000 == root }
            let members = devices.filter { $0.hub != 0 && $0.hub & 0xFF00_0000 == root && $0.present && $0.state != .off }
            guard let first = rootHubs.first else { continue }
            let multiTT = rootHubs.contains { $0.multiTT && $0.linkBps < 5_000_000_000 }
            let slow = members.filter { $0.linkBps < 480_000_000 }
            // One translator shared by every port unless the hub has one per port.
            let slowLoad = multiTT ? (slow.map(\.periodicBytesPerMs).max() ?? 0) : slow.reduce(0) { $0 + $1.periodicBytesPerMs }
            let fastLoad = members.filter { $0.linkBps >= 480_000_000 && $0.linkBps < 5_000_000_000 }
                .reduce(0) { $0 + $1.periodicBytesPerMs }
            let vendor = first.vendor.isEmpty ? "USB" : first.vendor
            loads.append(BusLoad(
                id: root,
                title: "Dock · \(vendor)",
                deviceCount: members.count,
                powerMA: members.reduce(0) { $0 + $1.maxPowerMA } + rootHubs.reduce(0) { $0 + $1.maxPowerMA },
                selfPowered: rootHubs.contains(where: \.selfPowered),
                fullSpeedRatio: min(slowLoad / fullSpeedBudgetPerMs, 1.5),
                highSpeedRatio: min(fastLoad / highSpeedBudgetPerMs, 1.5)
            ))
        }
        return loads
    }

    /// The USB 2 and USB 3 halves of one physical hub: same vendor, same Mac port, same number
    /// of ports, different speed. A SuperSpeed device falls back to the USB 2 half when only its
    /// USB 3 port is cut, so both go together.
    nonisolated static func companion(of hub: Hub, in hubs: [Hub]) -> Hub? {
        hubs.first { other in
            other.id != hub.id
                && other.vendorID == hub.vendorID
                && other.id & 0xFF00_0000 == hub.id & 0xFF00_0000
                && other.parentHub == hub.parentHub
                && other.ports.count == hub.ports.count
                && (other.linkBps >= 5_000_000_000) != (hub.linkBps >= 5_000_000_000)
        }
    }

    /// Every port night mode cuts: all ports of every hub, empty ones and both USB 2 / USB 3
    /// halves included, except where a kept device or a nested hub hangs and what is already
    /// off. Empty ports too, so nothing plugged in at night (a dongle) comes alive.
    nonisolated static func nightSlots(hubs: [Hub], devices: [USBDevice], keep: Set<String>, killed: Set<String>) -> Set<String> {
        var slots: Set<String> = []
        for hub in hubs {
            var spared: Set<Int> = []
            for member in [hub.id] + (companion(of: hub, in: hubs).map { [$0.id] } ?? []) {
                spared.formUnion(devices.filter { $0.hub == member && keep.contains($0.modelKey) }.map(\.port))
                spared.formUnion(hubs.filter { $0.parentHub == member }.map(\.port))
                spared.formUnion(hub.ports.map(\.port).filter { killed.contains(slotKey(hub: member, port: $0)) })
            }
            for port in hub.ports where !spared.contains(port.port) {
                slots.insert(slotKey(hub: hub.id, port: port.port))
            }
        }
        return slots
    }

    // MARK: - Snapshot

    private nonisolated struct Snapshot: Sendable {
        var hubs: [Hub]
        var devices: [RawDevice]
        var endpoints: [AudioEndpoint]
    }

    private nonisolated struct RawDevice: Sendable {
        var productName: String
        var vendor: String
        var vendorID: Int
        var productID: Int
        var location: UInt32
        var hub: UInt32
        var port: Int
        var linkBps: UInt64
        var maxPowerMA: Int
        var periodicBytesPerMs: Double
        var hasAudio: Bool
        var hasVideo: Bool
        var hasHID: Bool
        var hasStorage: Bool
    }

    func refresh() {
        guard started, !Demo.isOn else { return }
        if refreshInFlight {
            refreshQueued = true
            return
        }
        refreshInFlight = true
        usbQueue.async {
            let snapshot = Self.readSnapshot()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = PeripheralsStore.shared
                    store.refreshInFlight = false
                    store.apply(snapshot)
                    if store.refreshQueued {
                        store.refreshQueued = false
                        store.refresh()
                    }
                }
            }
        }
    }

    nonisolated private static func readSnapshot() -> Snapshot {
        var hubs: [Hub] = []
        var devices: [RawDevice] = []
        for entry in (gfy_usb_snapshot() as? [[String: Any]]) ?? [] {
            func int(_ key: String) -> Int { (entry[key] as? NSNumber)?.intValue ?? 0 }
            func flag(_ key: String) -> Bool { (entry[key] as? NSNumber)?.boolValue ?? false }
            let location = (entry["locationId"] as? NSNumber)?.uint32Value ?? 0
            let linkBps = (entry["linkBps"] as? NSNumber)?.uint64Value ?? 0
            let name = (entry["name"] as? String ?? "USB").trimmingCharacters(in: .whitespaces)
            let vendor = (entry["vendor"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let parent = (entry["parentHub"] as? NSNumber)?.uint32Value ?? 0
            if flag("isHub") {
                let ports = (entry["ports"] as? [[String: Any]] ?? []).map { port in
                    HubPort(
                        port: (port["port"] as? NSNumber)?.intValue ?? 0,
                        powered: (port["powered"] as? NSNumber)?.boolValue ?? false,
                        connected: (port["connected"] as? NSNumber)?.boolValue ?? false,
                        suspended: (port["suspended"] as? NSNumber)?.boolValue ?? false
                    )
                }
                hubs.append(Hub(
                    id: location, name: name, vendor: vendor, vendorID: int("vendorId"), linkBps: linkBps,
                    parentHub: parent, port: int("port"), multiTT: int("deviceProtocol") == 2, selfPowered: flag("selfPowered"),
                    maxPowerMA: int("maxPowerMA"), powerSwitching: int("powerSwitching"), ports: ports
                ))
            } else if int("deviceClass") != 0x11 {      // Billboard devices only announce alt modes.
                devices.append(RawDevice(
                    productName: name, vendor: vendor, vendorID: int("vendorId"), productID: int("productId"),
                    location: location, hub: parent, port: int("port"), linkBps: linkBps,
                    maxPowerMA: int("maxPowerMA"),
                    periodicBytesPerMs: (entry["periodicBytesPerMs"] as? NSNumber)?.doubleValue ?? 0,
                    hasAudio: flag("hasAudio"), hasVideo: flag("hasVideo"), hasHID: flag("hasHID"),
                    hasStorage: flag("hasStorage")
                ))
            }
        }
        return Snapshot(hubs: hubs, devices: devices, endpoints: readEndpoints())
    }

    nonisolated private static func readEndpoints() -> [AudioEndpoint] {
        var endpoints: [AudioEndpoint] = []
        for entry in (gfy_audio_endpoints() as? [[String: Any]]) ?? [] {
            guard let id = (entry["id"] as? NSNumber)?.uint32Value else { continue }
            func flag(_ key: String) -> Bool { (entry[key] as? NSNumber)?.boolValue ?? false }
            let hasOutput = flag("hasOutput")
            var outputVolume: Double?
            var outputMuted = false
            if hasOutput {
                var volume: Float = 0
                var muted = false
                if gfy_audio_get_volume(id, &volume, &muted) { outputVolume = Double(volume) }
                outputMuted = muted
            }
            let inputVolume = (entry["inputVolume"] as? NSNumber)?.doubleValue ?? -1
            let formats = (entry["formats"] as? [[String: Any]] ?? []).map { item in
                AudioFormat(
                    rate: (item["rate"] as? NSNumber)?.doubleValue ?? 0,
                    bits: (item["bits"] as? NSNumber)?.intValue ?? 0,
                    channels: (item["channels"] as? NSNumber)?.intValue ?? 0
                )
            }
            endpoints.append(AudioEndpoint(
                id: id,
                uid: entry["uid"] as? String ?? "",
                name: entry["name"] as? String ?? "Audio",
                transport: entry["transport"] as? String ?? "other",
                hasInput: flag("hasInput"),
                hasOutput: hasOutput,
                isDefaultInput: flag("isDefaultInput"),
                isDefaultOutput: flag("isDefaultOutput"),
                sampleRate: (entry["sampleRate"] as? NSNumber)?.doubleValue ?? 0,
                sampleRates: (entry["sampleRates"] as? [NSNumber] ?? []).map(\.doubleValue),
                outputBits: (entry["outputBits"] as? NSNumber)?.intValue ?? 0,
                outputChannels: (entry["outputChannels"] as? NSNumber)?.intValue ?? 0,
                formats: formats.sorted { ($0.rate, $0.bits, $0.channels) < ($1.rate, $1.bits, $1.channels) },
                outputVolume: outputVolume,
                outputMuted: outputMuted,
                inputVolume: inputVolume >= 0 ? inputVolume : nil,
                inputMuted: flag("inputMuted"),
                canMuteInput: flag("canMuteInput")
            ))
        }
        return endpoints
    }

    /// The row for a device macOS lists: its slot and state come from the hub port it is on.
    nonisolated private static func makeDevice(_ raw: RawDevice, hubs: [Hub], name: String, kind: DeviceKind) -> USBDevice {
        var id = "loc:" + String(raw.location, radix: 16)
        var state = PortState.direct
        if raw.hub != 0, let port = hubs.first(where: { $0.id == raw.hub })?.ports.first(where: { $0.port == raw.port }) {
            id = slotKey(hub: raw.hub, port: raw.port)
            state = !port.powered ? .off : (port.suspended ? .suspended : .active)
        }
        return USBDevice(
            id: id, name: name, productName: raw.productName, vendor: raw.vendor, vendorID: raw.vendorID,
            productID: raw.productID, location: raw.location, hub: raw.hub, port: raw.port, kind: kind,
            linkBps: raw.linkBps, maxPowerMA: raw.maxPowerMA, periodicBytesPerMs: raw.periodicBytesPerMs,
            hasAudio: raw.hasAudio, state: state, present: true
        )
    }

    /// `Glanceify --usb`: what the store sees, as text. Touches nothing.
    nonisolated static func diagnosticReport() -> String {
        let snapshot = readSnapshot()
        var lines: [String] = []
        for hub in snapshot.hubs {
            let ports = hub.ports.map { port in
                "\(port.port):" + (!port.powered ? "off" : port.suspended ? "paused" : port.connected ? "device" : "empty")
            }.joined(separator: " ")
            lines.append("hub \(String(hub.id, radix: 16)) \(hub.name) [\(speedLabel(hub.linkBps))] switching=\(hub.powerSwitching) multiTT=\(hub.multiTT) selfPowered=\(hub.selfPowered) ports \(ports)")
        }
        var devices: [USBDevice] = []
        for raw in snapshot.devices {
            let key = modelKey(vendorID: raw.vendorID, productID: raw.productID)
            let name = knownModels[key] ?? raw.productName
            let kind = inferKind(name: name, hasAudio: raw.hasAudio, hasVideo: raw.hasVideo, hasHID: raw.hasHID, hasStorage: raw.hasStorage)
            let device = makeDevice(raw, hubs: snapshot.hubs, name: name, kind: kind)
            devices.append(device)
            let audio = snapshot.endpoints.filter { endpoint($0, belongsTo: raw.productName, location: raw.location) }.map(\.name)
            lines.append("device \(device.id) \(name) (\(key)) kind=\(kind.rawValue) state=\(device.state.rawValue) \(speedLabel(raw.linkBps)) \(raw.maxPowerMA)mA periodic=\(Int(raw.periodicBytesPerMs))B/ms audio=\(audio)")
        }
        for load in busLoads(devices: devices, hubs: snapshot.hubs) {
            lines.append("load \(load.title): \(load.deviceCount) devices, \(load.powerMA) mA, full-speed lane \(Int(load.fullSpeedRatio * 100))%, high-speed lane \(Int(load.highSpeedRatio * 100))%")
        }
        for endpoint in snapshot.endpoints {
            let best = bestFormat(endpoint.formats).map { "\(Int($0.rate))Hz/\($0.bits)bit/\($0.channels)ch" } ?? "-"
            lines.append("audio \(endpoint.id) \(endpoint.name) [\(endpoint.transport)] in=\(endpoint.hasInput) out=\(endpoint.hasOutput) rate=\(Int(endpoint.sampleRate)) rates=\(endpoint.sampleRates.map { Int($0) }) formats=\(endpoint.formats.count) best=\(best) micLevel=\(endpoint.inputVolume.map { String(format: "%.2f", $0) } ?? "-") micMuted=\(endpoint.inputMuted) canMuteMic=\(endpoint.canMuteInput)")
        }
        if let keyboard = gfy_sonix_probe() as? [String: Any] {
            lines.append("rgb keyboard \(keyboard)")
        } else {
            lines.append("rgb keyboard: none answered the handshake")
        }
        return lines.joined(separator: "\n")
    }

    private func displayName(productName: String, modelKey: String) -> String {
        if let alias = aliases[modelKey], !alias.isEmpty { return alias }
        if let known = Self.knownModels[modelKey] { return known }
        return productName
    }

    private func apply(_ snapshot: Snapshot) {
        let now = Date()
        var nextEndpoints = snapshot.endpoints
        // A value the user just dragged wins over a reading taken before the write landed.
        for index in nextEndpoints.indices {
            let id = nextEndpoints[index].id
            if let at = audioEditAt[id], now.timeIntervalSince(at) < 1.5,
               let current = audioEndpoints.first(where: { $0.id == id }) {
                nextEndpoints[index].outputVolume = current.outputVolume
                nextEndpoints[index].outputMuted = current.outputMuted
                nextEndpoints[index].inputVolume = current.inputVolume
                nextEndpoints[index].inputMuted = current.inputMuted
            }
        }

        var next: [USBDevice] = []
        var seenSlots: Set<String> = []
        for raw in snapshot.devices {
            let key = Self.modelKey(vendorID: raw.vendorID, productID: raw.productID)
            var kind = Self.inferKind(
                name: displayName(productName: raw.productName, modelKey: key),
                hasAudio: raw.hasAudio, hasVideo: raw.hasVideo, hasHID: raw.hasHID, hasStorage: raw.hasStorage
            )
            if let keyboard, keyboard.location == raw.location { kind = .keyboard }
            if raw.vendorID == 0x1532, let razer = SystemControlsStore.shared.razerDevice {
                kind = razer.kind == "keyboard" ? .keyboard : .mouse
            }
            let device = Self.makeDevice(raw, hubs: snapshot.hubs, name: displayName(productName: raw.productName, modelKey: key), kind: kind)
            if device.state != .direct { seenSlots.insert(device.id) }
            next.append(device)
        }

        // A cut port keeps its row even after macOS forgets the device that was on it.
        for (slot, item) in killed where !seenSlots.contains(slot) {
            guard let (hubID, port) = Self.parseSlot(slot), snapshot.hubs.contains(where: { $0.id == hubID }) else { continue }
            let key = Self.modelKey(vendorID: item.vendorID, productID: item.productID)
            next.append(USBDevice(
                id: slot, name: displayName(productName: item.productName, modelKey: key),
                productName: item.productName, vendor: item.vendor, vendorID: item.vendorID, productID: item.productID,
                location: 0, hub: hubID, port: port, kind: item.kind, linkBps: item.linkBps,
                maxPowerMA: item.maxPowerMA, periodicBytesPerMs: 0, hasAudio: item.hasAudio,
                state: .off, present: false
            ))
        }
        next.sort { ($0.hub, $0.port, $0.location) < ($1.hub, $1.port, $1.location) }

        if hubs != snapshot.hubs { hubs = snapshot.hubs }
        if devices.map(\.id) != next.map(\.id) || devices.map(\.state) != next.map(\.state) {
            Diagnostics.log("usb: " + next.map { "\($0.name)=\($0.state.rawValue)" }.joined(separator: ", "))
        }
        let devicesChanged = devices != next
        if devicesChanged { devices = next }
        if audioEndpoints != nextEndpoints { audioEndpoints = nextEndpoints }
        let nextLoads = Self.busLoads(devices: next, hubs: snapshot.hubs)
        if loads != nextLoads { loads = nextLoads }

        // The keyboard handshake costs a few control transfers, so it runs only when a SONiX
        // device shows up, not on every hot-plug (a flapping headset fires dozens of them).
        if let keyboard, !next.contains(where: { $0.present && $0.state == .active && $0.location == keyboard.location }) {
            self.keyboard = nil
        }
        if keyboard == nil, now.timeIntervalSince(lastKeyboardProbeAt) > 3,
           next.contains(where: { $0.present && $0.state == .active && $0.vendorID == 0x0C45 }) {
            probeKeyboard()
        }

        reassertKilled(snapshot.hubs)
        runGuards(now: now)
        // A headset that just enumerated may already be the default output; pin it now.
        if devicesChanged { audioChanged() }
    }

    /// A hub that resets (wake, replug, the dock moved to another Mac port) powers every port
    /// again. Whatever the user cut is cut again, wherever it shows up.
    private func reassertKilled(_ hubs: [Hub]) {
        // Night mode also cuts the empty ports, which have no row to remember them by.
        if nightMode {
            let back = nightKilled.filter { slot in
                guard killed[slot] == nil, !devices.contains(where: { $0.id == slot }),
                      let (hubID, port) = Self.parseSlot(slot) else { return false }
                return hubs.first { $0.id == hubID }?.ports.first { $0.port == port }?.powered == true
            }
            if !back.isEmpty {
                Diagnostics.log("usb: \(back.count) empty dock ports came back on; cutting them again")
                switchPorts(back, on: false)
            }
        }
        guard !killed.isEmpty else { return }
        var changed = false
        for (slot, item) in killed {
            guard let (hubID, port) = Self.parseSlot(slot) else { continue }
            if let hub = hubs.first(where: { $0.id == hubID }) {
                if hub.ports.first(where: { $0.port == port })?.powered == true {
                    Diagnostics.log("usb: \(item.name) came back on \(slot); cutting it again")
                    sendPortAction(hub: hubID, port: port, action: 0)
                    forgetCut(devices.filter { $0.id == slot && $0.present }.map(\.location))
                }
            } else if let moved = devices.first(where: {
                $0.present && $0.controllable && $0.state != .off
                    && $0.vendorID == item.vendorID && $0.productID == item.productID
            }) {
                Diagnostics.log("usb: \(item.name) moved to \(moved.id); cutting it there")
                killed[slot] = nil
                killed[moved.id] = item
                if nightKilled.remove(slot) != nil { nightKilled.insert(moved.id) }
                changed = true
                sendPortAction(hub: moved.hub, port: moved.port, action: 0)
            }
        }
        if changed {
            saveKilled()
            saveNight()
            refresh(after: 1.0)
        }
    }

    // MARK: - Port control

    private func sendPortAction(hub: UInt32, port: Int, action: Int32, then: (@Sendable (Int32) -> Void)? = nil) {
        let companionID = hubs.first(where: { $0.id == hub }).flatMap { Self.companion(of: $0, in: hubs) }?.id
        // Suspend and resume belong to the half the device is on; power goes to both halves.
        let alsoCompanion = action == 0 || action == 1
        usbQueue.async {
            let result = gfy_usb_port_action(hub, Int32(port), action)
            if alsoCompanion, let companionID {
                _ = gfy_usb_port_action(companionID, Int32(port), action)
            }
            then?(result)
        }
    }

    private func report(_ result: Int32, _ what: String) {
        guard result != 0 else { return }
        let text = loc("Could not \(what) (USB error 0x\(String(UInt32(bitPattern: result), radix: 16)))",
                       "No se pudo \(what) (error USB 0x\(String(UInt32(bitPattern: result), radix: 16)))")
        Diagnostics.log("usb: \(text)")
        showStatus(text)
    }

    private func showStatus(_ text: String) {
        statusMessage = text
        statusWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated { PeripheralsStore.shared.statusMessage = nil }
        }
        statusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func remember(_ device: USBDevice) -> Remembered {
        Remembered(
            name: device.name, productName: device.productName, vendor: device.vendor,
            vendorID: device.vendorID, productID: device.productID, kind: device.kind,
            linkBps: device.linkBps, maxPowerMA: device.maxPowerMA, hasAudio: device.hasAudio
        )
    }

    private func setState(_ state: PortState, for id: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].state = state
        let nextLoads = Self.busLoads(devices: devices, hubs: hubs)
        if loads != nextLoads { loads = nextLoads }
    }

    /// Cuts or restores the power of the device's port. Cut stays cut across sleep and replugs.
    func setPower(_ device: USBDevice, on: Bool) {
        guard device.controllable else { return }
        if on {
            killed[device.id] = nil
            nightKilled.subtract(pairSlots(device))
            setState(.active, for: device.id)
        } else {
            releaseAudio(of: [device])
            killed[device.id] = remember(device)
            setState(.off, for: device.id)
        }
        saveKilled()
        saveNight()
        Diagnostics.log("usb: \(device.name) port \(device.id) -> \(on ? "on" : "off")")
        let what = on ? loc("turn on \(device.name)", "encender \(device.name)") : loc("turn off \(device.name)", "apagar \(device.name)")
        sendPortAction(hub: device.hub, port: device.port, action: on ? 1 : 0) { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.report(result, what)
                    PeripheralsStore.shared.refresh(after: on ? 1.5 : 0.4)
                }
            }
        }
        if !on { forgetCut([device.location]) }
    }

    /// A hub whose port is cut from here does not tell macOS the device left. A keyboard or mouse
    /// is noticed at once (its next poll fails), but an idle device such as a webcam stays listed:
    /// its microphone and camera services then retry it for hours, and when the port comes back
    /// the USB audio service can spin and take the hub's keyboard and mouse down with it. Asking
    /// the kernel to re-enumerate the dead port makes it forget the device, like an unplug.
    private func forgetCut(_ locations: [UInt32]) {
        let now = Date()
        let fresh = locations.filter { $0 != 0 && now.timeIntervalSince(forgotAt[$0] ?? .distantPast) > 60 }
        guard !fresh.isEmpty else { return }
        for location in fresh { forgotAt[location] = now }
        usbQueue.asyncAfter(deadline: .now() + 1.0) {
            var forgot = false
            for location in fresh {
                let result = gfy_usb_reenumerate(location)
                guard result != kIOReturnNotFound else { continue }
                forgot = true
                Diagnostics.log("usb: made macOS forget the cut device at \(String(location, radix: 16)) (0x\(String(UInt32(bitPattern: result), radix: 16)))")
            }
            if forgot {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { PeripheralsStore.shared.refresh(after: 1.0) }
                }
            }
        }
    }

    /// Suspends or resumes the port: the device keeps its power but goes quiet. macOS wakes it
    /// by itself if an app insists on using it, so this is a pause, not a lock.
    func setSuspended(_ device: USBDevice, _ suspended: Bool) {
        guard device.controllable, device.state != .off else { return }
        setState(suspended ? .suspended : .active, for: device.id)
        Diagnostics.log("usb: \(device.name) port \(device.id) -> \(suspended ? "suspend" : "resume")")
        let what = suspended ? loc("pause \(device.name)", "pausar \(device.name)") : loc("resume \(device.name)", "reanudar \(device.name)")
        sendPortAction(hub: device.hub, port: device.port, action: suspended ? 2 : 3) { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.report(result, what)
                    PeripheralsStore.shared.refresh(after: 0.5)
                }
            }
        }
    }

    /// Unplug and plug back without touching the cable: power off, wait, power on.
    func reconnect(_ device: USBDevice) {
        guard device.controllable else { return }
        killed[device.id] = nil
        saveKilled()
        Diagnostics.log("usb: reconnecting \(device.name) on \(device.id)")
        powerCycle(hub: device.hub, ports: [device.port])
        showStatus(loc("Reconnecting \(device.name)…", "Reconectando \(device.name)…"))
    }

    /// The device's slot and the same port on the other half of the hub.
    private func pairSlots(_ device: USBDevice) -> [String] {
        let companion = hubs.first { $0.id == device.hub }.flatMap { Self.companion(of: $0, in: hubs) }
        return [device.id] + (companion.map { [Self.slotKey(hub: $0.id, port: device.port)] } ?? [])
    }

    /// Powers whole slots on or off, each on its own hub half: the caller lists both halves.
    private func switchPorts(_ slots: Set<String>, on: Bool) {
        let targets = slots.compactMap(Self.parseSlot)
        usbQueue.async {
            for (hub, port) in targets { _ = gfy_usb_port_action(hub, Int32(port), on ? 1 : 0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { PeripheralsStore.shared.refresh(after: on ? 1.5 : 0.6) }
            }
        }
    }

    /// Whether the device's hub switches power for every port at once (or not at all). Such hubs
    /// rarely cut the 5 V at all: the GenesysLogic dock kept a mouse's unsaved settings alive
    /// with all eight ports off, so "off" stops data, not power, and LEDs stay lit.
    func sharesPower(_ device: USBDevice) -> Bool {
        hubs.first { $0.id == device.hub }.map { $0.powerSwitching != 1 } ?? false
    }

    private func powerCycle(hub: UInt32, ports: [Int]) {
        let companionID = hubs.first(where: { $0.id == hub }).flatMap { Self.companion(of: $0, in: hubs) }?.id
        usbQueue.async {
            for port in ports {
                _ = gfy_usb_port_action(hub, Int32(port), 0)
                if let companionID { _ = gfy_usb_port_action(companionID, Int32(port), 0) }
            }
            Thread.sleep(forTimeInterval: 1.5)
            for port in ports {
                _ = gfy_usb_port_action(hub, Int32(port), 1)
                if let companionID { _ = gfy_usb_port_action(companionID, Int32(port), 1) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.refresh(after: 1.5)
                    PeripheralsStore.shared.refresh(after: 4)
                }
            }
        }
    }

    func rename(_ device: USBDevice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        aliases[device.modelKey] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(aliases, forKey: Self.aliasesKey)
        if var item = killed[device.id] {
            item.name = displayName(productName: item.productName, modelKey: device.modelKey)
            killed[device.id] = item
            saveKilled()
        }
        refresh()
    }

    // MARK: - Night mode

    var controllableDevices: [USBDevice] { devices.filter(\.controllable) }
    var offCount: Int { devices.filter { $0.state == .off }.count }

    func toggleNightKeep(_ device: USBDevice) {
        if nightKeep.contains(device.modelKey) { nightKeep.remove(device.modelKey) } else { nightKeep.insert(device.modelKey) }
        saveNight()
    }

    /// Night mode: lights out first (a port without data can no longer be told to dim), then
    /// every port of the dock, empty ones and both halves included, so nothing on it talks to the
    /// Mac until morning. Leaving it powers exactly those ports back on.
    func setNightMode(_ on: Bool) {
        guard nightMode != on else { return }
        nightMode = on
        if on {
            let slots = Self.nightSlots(hubs: hubs, devices: devices, keep: nightKeep, killed: Set(killed.keys))
            let targets = devices.filter { slots.contains($0.id) && $0.present }
            nightLightsOff = keyboard != nil && keyboardLight.isOn
                && targets.contains { $0.kind == .keyboard && $0.location == keyboard?.location }
            let razer = SystemControlsStore.shared.razerDevice
            nightRazerOff = razer.map { $0.brightness > 0.005 && $0.mode != .off } == true
                && targets.contains { $0.vendorID == 0x1532 }
            if nightLightsOff { setKeyboardLightOn(false) }
            if nightRazerOff { SystemControlsStore.shared.toggleRazerPower() }
            releaseAudio(of: targets)
            nightKilled = slots
            saveNight()
            Diagnostics.log("usb: night mode on, cutting \(slots.count) ports: \(targets.map(\.name).joined(separator: ", "))")
            // The lighting writes need the ports alive for a moment longer.
            let delay = (nightLightsOff || nightRazerOff) ? 1.2 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    let store = PeripheralsStore.shared
                    guard store.nightMode else { return }
                    for device in targets {
                        store.killed[device.id] = store.remember(device)
                        store.setState(.off, for: device.id)
                    }
                    store.saveKilled()
                    store.switchPorts(store.nightKilled, on: false)
                    store.forgetCut(targets.map(\.location))
                }
            }
        } else {
            let slots = nightKilled
            Diagnostics.log("usb: night mode off, restoring \(slots.count) ports")
            for slot in slots {
                killed[slot] = nil
                setState(.active, for: slot)
            }
            switchPorts(slots, on: true)
            nightKilled = []
            pendingLightRestore = nightLightsOff
            let restoreRazer = nightRazerOff
            nightLightsOff = false
            nightRazerOff = false
            saveKilled()
            saveNight()
            if restoreRazer {
                for delay in [4.0, 8.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        MainActor.assumeIsolated {
                            let controls = SystemControlsStore.shared
                            if let razer = controls.razerDevice, razer.brightness <= 0.005 || razer.mode == .off {
                                controls.toggleRazerPower()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Keyboard lighting (SONiX)

    func probeKeyboard() {
        lastKeyboardProbeAt = Date()
        keyboardQueue.async {
            let raw = gfy_sonix_probe() as? [String: Any]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PeripheralsStore.shared.applyKeyboardProbe(raw)
                }
            }
        }
    }

    private func applyKeyboardProbe(_ raw: [String: Any]?) {
        guard let raw, let productID = (raw["productId"] as? NSNumber)?.intValue else {
            if keyboard != nil { keyboard = nil }
            return
        }
        let vendorID = (raw["vendorId"] as? NSNumber)?.intValue ?? 0x0C45
        let key = Self.modelKey(vendorID: vendorID, productID: productID)
        let next = KeyboardDevice(
            name: displayName(productName: raw["name"] as? String ?? "SONiX", modelKey: key),
            vendorID: vendorID, productID: productID,
            location: (raw["locationId"] as? NSNumber)?.uint32Value ?? 0,
            fineBrightness: (raw["fineBrightness"] as? NSNumber)?.boolValue ?? false
        )
        let arrived = keyboard == nil
        let changed = keyboard != next
        if changed {
            keyboard = next
            Diagnostics.log("sonix: \(next.name) (\(key)) answers the lighting handshake")
        }
        if arrived { refresh() }
        if pendingLightRestore {
            pendingLightRestore = false
            setKeyboardLightOn(true)
        } else if next.fineBrightness && changed {
            // That firmware does not persist the light: put the stored one back.
            pushLight()
        }
    }

    private func pushLight() {
        saveLight()
        lightBox.put(keyboardLight)
        let fine = keyboard?.fineBrightness ?? false
        lightWork?.cancel()
        // The keyboard stores every write in its flash, so a drag is thinned to a few writes.
        let wait = max(0.04, 0.3 - Date().timeIntervalSince(lastLightSendAt))
        let work = DispatchWorkItem { [keyboardQueue, lightBox, fine] in
            MainActor.assumeIsolated { PeripheralsStore.shared.lastLightSendAt = Date() }
            keyboardQueue.async {
                guard let light = lightBox.take() else { return }
                // The vendor driver lists brightness 0 and mode 0 as "off", but this firmware rejects
                // them and falls back to its default (mode 11, a rainbow wave, at brightness 5). Off is
                // therefore static black at level 1: every byte stays inside what it accepts.
                let dark = !light.isOn
                // Fine firmware is static-colour only: effects and the rainbow flag are not sent to it.
                // Off is a fully black static profile (percent 0 there, level 1 for stock firmware).
                let percent = fine ? UInt8(dark ? 0 : min(max(light.percent, 1), 100)) : UInt8(light.brightness)
                let ok = gfy_sonix_set_light_fine(
                    dark || fine ? 1 : UInt8(light.mode),
                    dark ? 0 : UInt8((light.color.r * 255).rounded()),
                    dark ? 0 : UInt8((light.color.g * 255).rounded()),
                    dark ? 0 : UInt8((light.color.b * 255).rounded()),
                    dark || fine ? false : light.rainbow,
                    percent,
                    UInt8(light.speed),
                    light.reversed ? 2 : 0,
                    fine
                )
                if !ok {
                    Diagnostics.log("sonix: lighting write was not acknowledged")
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            PeripheralsStore.shared.showStatus(loc("The keyboard did not confirm the change", "El teclado no confirmó el cambio"))
                        }
                    }
                }
            }
        }
        lightWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Whether the connected keyboard takes brightness as a percent (open-source firmware).
    var keyboardHasFineBrightness: Bool { keyboard?.fineBrightness ?? false }

    /// 0…1 for the slider rows; zero while the lights are off.
    var keyboardBrightnessRatio: Double {
        guard keyboardLight.isOn else { return 0 }
        return keyboardHasFineBrightness ? Double(keyboardLight.percent) / 100 : Double(keyboardLight.brightness) / 5
    }

    func setKeyboardBrightness(ratio: Double) {
        let clamped = min(max(ratio, 0), 1)
        let percent = keyboardHasFineBrightness ? Int((clamped * 100).rounded()) : Int((clamped * 5).rounded()) * 20
        if percent == 0 {
            guard keyboardLight.isOn else { return }
            keyboardLight.isOn = false
        } else {
            guard !keyboardLight.isOn || keyboardLight.percent != percent else { return }
            keyboardLight.isOn = true
            keyboardLight.percent = percent
            lastBrightness = percent
        }
        pushLight()
    }

    func adjustKeyboardBrightness(by delta: Double) {
        // The bar reports small deltas; a hardware step is a fifth of the range (5 % on fine firmware).
        if (delta > 0) != (scrollAccumulator > 0) { scrollAccumulator = 0 }
        scrollAccumulator += delta
        guard abs(scrollAccumulator) >= 0.1 else { return }
        let step = scrollAccumulator > 0 ? 1 : -1
        scrollAccumulator = 0
        if keyboardHasFineBrightness {
            let current = keyboardLight.isOn ? keyboardLight.percent : 0
            setKeyboardBrightness(ratio: Double(min(max(current + step * 5, 0), 100)) / 100)
        } else {
            let current = keyboardLight.isOn ? keyboardLight.brightness : 0
            setKeyboardBrightness(ratio: Double(min(max(current + step, 0), 5)) / 5)
        }
    }

    func setKeyboardLightOn(_ on: Bool) {
        guard keyboardLight.isOn != on else { return }
        keyboardLight.isOn = on
        if on { keyboardLight.percent = min(max(lastBrightness, 1), 100) }
        pushLight()
    }

    func toggleKeyboardLight() { setKeyboardLightOn(!keyboardLight.isOn) }

    func setKeyboardMode(_ mode: Int) {
        guard Self.lightModes.contains(where: { $0.id == mode }) else { return }
        keyboardLight.mode = mode
        keyboardLight.isOn = true
        pushLight()
    }

    func setKeyboardColor(_ color: RGBA) {
        keyboardLight.color = RGBA(r: color.r, g: color.g, b: color.b)
        keyboardLight.rainbow = false
        if keyboardHasFineBrightness { keyboardLight.mode = 1 }
        keyboardLight.isOn = true
        pushLight()
    }

    func setKeyboardRainbow(_ rainbow: Bool) {
        keyboardLight.rainbow = rainbow
        keyboardLight.isOn = true
        pushLight()
    }

    func setKeyboardSpeed(_ speed: Int) {
        let clamped = min(max(speed, 0), 5)
        guard keyboardLight.speed != clamped else { return }
        keyboardLight.speed = clamped
        pushLight()
    }

    func setKeyboardReversed(_ reversed: Bool) {
        guard keyboardLight.reversed != reversed else { return }
        keyboardLight.reversed = reversed
        pushLight()
    }

    func openKeyboardColorPanel() {
        let target = colorTarget ?? {
            let created = KeyboardColorPanelTarget()
            colorTarget = created
            return created
        }()
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        let color = keyboardLight.color
        panel.color = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1)
        panel.setTarget(target)
        panel.setAction(#selector(KeyboardColorPanelTarget.colorDidChange(_:)))
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
    }

    // MARK: - Audio endpoints

    /// A cut device can linger in CoreAudio until its port is powered again; it has no audio.
    func endpoints(for device: USBDevice) -> [AudioEndpoint] {
        guard device.present, device.state != .off else { return [] }
        return audioEndpoints.filter { Self.endpoint($0, belongsTo: device.productName, location: device.location) }
    }

    /// Before a device is cut, the Mac's sound and microphone leave it for the built-in ones:
    /// otherwise apps keep playing into, and recording from, a device that is no longer there.
    private func releaseAudio(of cut: [USBDevice]) {
        let theirs = audioEndpoints.filter { endpoint in
            cut.contains { Self.endpoint(endpoint, belongsTo: $0.productName, location: $0.location) }
        }
        guard !theirs.isEmpty else { return }
        unpin(Set(theirs.map(\.uid)))
        if theirs.contains(where: \.isDefaultOutput),
           let speakers = audioEndpoints.first(where: { $0.transport == "builtin" && $0.hasOutput }) {
            useAsOutput(speakers)
        }
        if theirs.contains(where: \.isDefaultInput),
           let mic = audioEndpoints.first(where: { $0.transport == "builtin" && $0.hasInput }) {
            useAsInput(mic)
        }
        Diagnostics.log("audio: released \(theirs.map(\.name)) before cutting their port")
    }

    private func unpin(_ uids: Set<String>) {
        if let pin = pinnedOutputUID, uids.contains(pin) {
            pinnedOutputUID = nil
            UserDefaults.standard.removeObject(forKey: Self.pinnedOutputKey)
        }
        if let pin = pinnedInputUID, uids.contains(pin) {
            pinnedInputUID = nil
            UserDefaults.standard.removeObject(forKey: Self.pinnedInputKey)
        }
    }

    private func editEndpoint(_ id: UInt32, _ change: (inout AudioEndpoint) -> Void) {
        audioEditAt[id] = Date()
        guard let index = audioEndpoints.firstIndex(where: { $0.id == id }) else { return }
        change(&audioEndpoints[index])
    }

    func useAsOutput(_ endpoint: AudioEndpoint) {
        for index in audioEndpoints.indices { audioEndpoints[index].isDefaultOutput = audioEndpoints[index].id == endpoint.id }
        SystemControlsStore.shared.selectAudioDevice(endpoint.id)
        refresh(after: 0.5)
    }

    func useAsInput(_ endpoint: AudioEndpoint) {
        for index in audioEndpoints.indices { audioEndpoints[index].isDefaultInput = audioEndpoints[index].id == endpoint.id }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_default_input_device(id) }
        refresh(after: 0.5)
    }

    func setOutputVolume(_ endpoint: AudioEndpoint, _ value: Double) {
        let clamped = min(max(value, 0), 1)
        editEndpoint(endpoint.id) { $0.outputVolume = clamped; if clamped > 0.001 { $0.outputMuted = false } }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_volume(id, Float(clamped)) }
    }

    func setOutputMuted(_ endpoint: AudioEndpoint, _ muted: Bool) {
        editEndpoint(endpoint.id) { $0.outputMuted = muted }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_muted(id, muted) }
    }

    func setInputVolume(_ endpoint: AudioEndpoint, _ value: Double) {
        let clamped = min(max(value, 0), 1)
        editEndpoint(endpoint.id) { $0.inputVolume = clamped }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_input_volume(id, Float(clamped)) }
    }

    func setInputMuted(_ endpoint: AudioEndpoint, _ muted: Bool) {
        editEndpoint(endpoint.id) { $0.inputMuted = muted }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_input_muted(id, muted) }
    }

    func setFormat(_ endpoint: AudioEndpoint, _ format: AudioFormat) {
        editEndpoint(endpoint.id) { $0.sampleRate = format.rate; $0.outputBits = format.bits }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_output_format(id, format.rate, UInt32(format.bits), UInt32(format.channels)) }
        refresh(after: 0.8)
    }

    func setSampleRate(_ endpoint: AudioEndpoint, _ rate: Double) {
        editEndpoint(endpoint.id) { $0.sampleRate = rate }
        let id = endpoint.id
        usbQueue.async { _ = gfy_audio_set_sample_rate(id, rate) }
        refresh(after: 0.8)
    }

    /// The richest format the device offers: most bits first, then the highest rate, in stereo
    /// (or whatever the widest layout is).
    nonisolated static func bestFormat(_ formats: [AudioFormat]) -> AudioFormat? {
        formats.max { ($0.channels >= 2 ? 1 : 0, $0.bits, $0.rate, $0.channels) < ($1.channels >= 2 ? 1 : 0, $1.bits, $1.rate, $1.channels) }
    }

    // MARK: - Keeping audio on the headset

    /// A USB headset that resets drops off the bus for 30–50 ms. macOS moves the default output
    /// and input to the Mac in that gap and does not always move them back, so sound comes out
    /// of the speakers while the menu still looks right. The store remembers which endpoint the
    /// user listens on and, when it vanishes and returns, puts the defaults back on it. It never
    /// mutes anything: a headset that is simply off would silence calls and music.
    private nonisolated struct AudioRouting: Sendable {
        var outputUID: String?
        var outputID: UInt32
        var inputUID: String?
        var inputID: UInt32
        var present: [String: UInt32]
        var endpoints: [AudioEndpoint]
    }

    private func audioChanged() {
        guard started, !Demo.isOn else { return }
        if audioCheckInFlight {
            audioCheckQueued = true
            return
        }
        audioCheckInFlight = true
        usbQueue.async {
            let outputID = gfy_audio_default_output_device()
            let inputID = gfy_audio_default_input_device()
            let endpoints = Self.readEndpoints()
            let present = Dictionary(endpoints.map { ($0.uid, $0.id) }, uniquingKeysWith: { first, _ in first })
            let routing = AudioRouting(
                outputUID: gfy_audio_device_uid(outputID) as String?, outputID: outputID,
                inputUID: gfy_audio_device_uid(inputID) as String?, inputID: inputID,
                present: present, endpoints: endpoints
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = PeripheralsStore.shared
                    store.audioCheckInFlight = false
                    store.applyRouting(routing)
                    if store.audioCheckQueued {
                        store.audioCheckQueued = false
                        store.audioChanged()
                    }
                }
            }
        }
    }

    /// Whether an endpoint belongs to a headset the watchdog looks after.
    private func guardedHeadset(for endpoint: AudioEndpoint) -> USBDevice? {
        devices.first { device in
            // Also on a Mac port: keeping the sound on it needs no hub.
            device.present && device.state != .off && device.kind == .headset && !guardDisabled.contains(device.modelKey)
                && Self.endpoint(endpoint, belongsTo: device.productName, location: device.location)
        }
    }

    private func applyRouting(_ routing: AudioRouting) {
        let now = Date()
        let uids = Set(routing.present.keys)
        if uids != knownAudioUIDs {
            lastTopologyChangeAt = now
            knownAudioUIDs = uids
            refresh()
        }

        // Pinned endpoint gone: a drop. Remember when, so the defaults macOS picks meanwhile
        // are not mistaken for a choice of the user.
        let pinned = [pinnedOutputUID, pinnedInputUID].compactMap { $0 }
        let pinnedGone = !pinned.isEmpty && pinned.contains { routing.present[$0] == nil }
        if pinnedGone {
            if !pinnedAbsent {
                pinnedAbsent = true
                Diagnostics.log("audio: headset endpoint vanished; holding its place")
                if let key = devices.first(where: { $0.kind == .headset && guardEnabled(for: $0) })?.modelKey { recordDrop(key) }
            }
            pinnedAbsentAt = now
        } else if pinnedAbsent {
            pinnedAbsent = false
        }
        // A change of default this close to a drop (or to the device list moving at all) is
        // macOS falling back, not the user.
        let automatic = now.timeIntervalSince(pinnedAbsentAt) < 15 || now.timeIntervalSince(lastTopologyChangeAt) < 3

        var nextOutput = pinnedOutputUID
        if let pin = pinnedOutputUID, routing.outputUID != pin {
            if let id = routing.present[pin] {
                if automatic {
                    Diagnostics.log("audio: output fell back to another device; putting it back on the headset")
                    _ = gfy_audio_set_default_output_device(id)
                    SystemControlsStore.shared.refreshAudioSoon()
                } else {
                    nextOutput = nil
                }
            }
        }
        if nextOutput == nil, let uid = routing.outputUID,
           let endpoint = routing.endpoints.first(where: { $0.uid == uid }), guardedHeadset(for: endpoint) != nil {
            nextOutput = uid
        }

        var nextInput = pinnedInputUID
        if let pin = pinnedInputUID, routing.inputUID != pin {
            if let id = routing.present[pin] {
                if automatic {
                    Diagnostics.log("audio: microphone fell back to another device; putting it back on the headset")
                    _ = gfy_audio_set_default_input_device(id)
                } else {
                    nextInput = nil
                }
            }
        }
        if nextInput == nil, let uid = routing.inputUID,
           let endpoint = routing.endpoints.first(where: { $0.uid == uid }), guardedHeadset(for: endpoint) != nil {
            nextInput = uid
        }

        if nextOutput != pinnedOutputUID {
            pinnedOutputUID = nextOutput
            UserDefaults.standard.set(nextOutput, forKey: Self.pinnedOutputKey)
        }
        if nextInput != pinnedInputUID {
            pinnedInputUID = nextInput
            UserDefaults.standard.set(nextInput, forKey: Self.pinnedInputKey)
        }

        moveOffCutDevices(routing)
        keepBluetoothOffMicrophone(routing)
    }

    /// When the default microphone is a Bluetooth headset, macOS switches it to the call profile
    /// (mono, 16 kHz) for as long as anything listens. The microphone moves to another one.
    private func keepBluetoothOffMicrophone(_ routing: AudioRouting) {
        guard bluetoothHighQuality,
              let input = routing.endpoints.first(where: { $0.id == routing.inputID }),
              input.transport == "bluetooth" else { return }
        let others = routing.endpoints.filter { $0.hasInput && $0.transport != "bluetooth" }
        guard let mic = others.first(where: { $0.transport == "builtin" }) ?? others.first else { return }
        Diagnostics.log("audio: microphone was on Bluetooth \(input.name); moving it to \(mic.name) to keep high quality")
        _ = gfy_audio_set_default_input_device(mic.id)
    }

    /// A cut device can linger in CoreAudio, and macOS may even pick its microphone as it
    /// enumerates just before the cut lands. The Mac's sound and microphone never stay on it.
    private func moveOffCutDevices(_ routing: AudioRouting) {
        let cut = devices.filter { $0.state == .off }
        guard !cut.isEmpty else { return }
        let dead = routing.endpoints.filter { endpoint in
            cut.contains { Self.endpoint(endpoint, belongsTo: $0.productName, location: $0.location) }
        }
        if dead.contains(where: { $0.id == routing.inputID }),
           let mic = routing.endpoints.first(where: { $0.transport == "builtin" && $0.hasInput }) {
            Diagnostics.log("audio: the microphone was on a cut device; moving it to \(mic.name)")
            _ = gfy_audio_set_default_input_device(mic.id)
        }
        if dead.contains(where: { $0.id == routing.outputID }),
           let speakers = routing.endpoints.first(where: { $0.transport == "builtin" && $0.hasOutput }) {
            Diagnostics.log("audio: the sound was on a cut device; moving it to \(speakers.name)")
            _ = gfy_audio_set_default_output_device(speakers.id)
            SystemControlsStore.shared.refreshAudioSoon()
        }
    }

    private func recordDrop(_ key: String) {
        let cutoff = Date().addingTimeInterval(-600)
        var log = (dropLog[key] ?? []).filter { $0 > cutoff }
        log.append(Date())
        dropLog[key] = log
        recentDrops[key] = log.count
    }

    /// A Bluetooth endpoint with the same model name: the headset is paired too, and its
    /// firmware may hop between the cable and the radio.
    func bluetoothTwin(of device: USBDevice) -> AudioEndpoint? {
        let words = device.name.lowercased().split(separator: " ").filter { $0.count >= 3 }
        guard let first = words.first else { return nil }
        return audioEndpoints.first { $0.transport == "bluetooth" && $0.name.lowercased().contains(first) }
    }

    // MARK: - Headset watchdog

    func guardEnabled(for device: USBDevice) -> Bool {
        device.kind == .headset && device.controllable && !guardDisabled.contains(device.modelKey)
    }

    func setGuardEnabled(_ device: USBDevice, _ enabled: Bool) {
        if enabled { guardDisabled.remove(device.modelKey) } else {
            guardDisabled.insert(device.modelKey)
            guards[device.modelKey] = nil
            recoveryStatus[device.modelKey] = nil
            unpin(Set(endpoints(for: device).map(\.uid)))
        }
        UserDefaults.standard.set(Array(guardDisabled), forKey: Self.guardDisabledKey)
    }

    func setBluetoothHighQuality(_ enabled: Bool) {
        bluetoothHighQuality = enabled
        UserDefaults.standard.set(enabled, forKey: Self.bluetoothHQKey)
        audioChanged()
    }

    func setDockResetEscalation(_ enabled: Bool) {
        dockResetEscalation = enabled
        UserDefaults.standard.set(enabled, forKey: Self.dockResetKey)
    }

    /// Some USB headsets (the Haylou S40 among them) drop off the bus when their battery fills
    /// while they play, and stay silent until replugged. The watchdog does the replug: it cycles
    /// the port's power, and once the headset is back it hands it the audio it was carrying.
    private func runGuards(now: Date) {
        for device in devices where guardEnabled(for: device) {
            let key = device.modelKey
            let endpoints = endpoints(for: device)
            let healthy = device.present && device.state == .active && !endpoints.isEmpty
            if healthy {
                let previous = guards[key]
                if let previous, previous.missingSince != nil {
                    Diagnostics.log("usb: \(device.name) is back after \(previous.attempts) reconnect attempts")
                    if previous.wasDefaultOutput, let output = endpoints.first(where: \.hasOutput), !output.isDefaultOutput {
                        useAsOutput(output)
                    }
                    if previous.wasDefaultInput, let input = endpoints.first(where: \.hasInput), !input.isDefaultInput {
                        useAsInput(input)
                    }
                    recoveryStatus[key] = nil
                    showStatus(loc("\(device.name) is back", "\(device.name) volvió a conectarse"))
                }
                let recovered = previous?.missingSince != nil
                guards[key] = GuardState(
                    name: device.name, hub: device.hub, port: device.port,
                    wasDefaultOutput: recovered ? (previous?.wasDefaultOutput ?? false) : endpoints.contains(where: \.isDefaultOutput),
                    wasDefaultInput: recovered ? (previous?.wasDefaultInput ?? false) : endpoints.contains(where: \.isDefaultInput)
                )
            }
        }

        for (key, var state) in guards {
            let slot = Self.slotKey(hub: state.hub, port: state.port)
            let device = devices.first { $0.modelKey == key && $0.present }
            let healthy = device.map { $0.state == .active && !endpoints(for: $0).isEmpty } ?? false
            if healthy { continue }
            // Off or paused on purpose, or the dock itself is gone: nothing to rescue.
            if killed[slot] != nil || device?.state == .suspended || nightMode { continue }
            guard let hub = hubs.first(where: { $0.id == state.hub }) else { continue }
            if guardDisabled.contains(key) { continue }
            // Someone else is on that port now.
            if device == nil, devices.contains(where: { $0.id == slot && $0.present && $0.modelKey != key }) {
                guards[key] = nil
                recoveryStatus[key] = nil
                continue
            }
            if state.missingSince == nil {
                state.missingSince = now
                state.attempts = 0
                state.gaveUp = false
                state.nextAttemptAt = now.addingTimeInterval(3)
                guards[key] = state
                Diagnostics.log("usb: \(state.name) dropped off \(slot); will try to reconnect")
                recordDrop(key)
                recoveryStatus[key] = loc("Dropped off; reconnecting…", "Se desconectó; reconectando…")
                refresh(after: 3.2)
                continue
            }
            guard !state.gaveUp, let due = state.nextAttemptAt, now >= due else { continue }
            if state.attempts < 3 {
                state.attempts += 1
                Diagnostics.log("usb: reconnect attempt \(state.attempts) for \(state.name) on \(slot)")
                recoveryStatus[key] = loc("Reconnecting… attempt \(state.attempts) of 3", "Reconectando… intento \(state.attempts) de 3")
                powerCycle(hub: state.hub, ports: [state.port])
                let wait = [8.0, 15.0, 25.0][state.attempts - 1]
                state.nextAttemptAt = now.addingTimeInterval(wait)
                refresh(after: wait + 0.2)
            } else if dockResetEscalation {
                state.gaveUp = true
                Diagnostics.log("usb: restarting every port of the dock for \(state.name)")
                recoveryStatus[key] = loc("Restarting the whole dock…", "Reiniciando todo el dock…")
                let ports = hub.ports.map(\.port).filter { killed[Self.slotKey(hub: hub.id, port: $0)] == nil }
                powerCycle(hub: hub.id, ports: ports)
            } else {
                state.gaveUp = true
                Diagnostics.log("usb: gave up reconnecting \(state.name)")
                recoveryStatus[key] = loc("Did not come back; replug the cable", "No volvió; reconecta el cable")
            }
            guards[key] = state
        }
    }
}

private final class KeyboardColorPanelTarget: NSObject {
    @objc func colorDidChange(_ sender: NSColorPanel) {
        guard let rgb = sender.color.usingColorSpace(.sRGB) else { return }
        PeripheralsStore.shared.setKeyboardColor(RGBA(r: rgb.redComponent, g: rgb.greenComponent, b: rgb.blueComponent))
    }
}
