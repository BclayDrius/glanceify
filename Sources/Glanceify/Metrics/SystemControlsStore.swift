import Foundation
import AppKit
import CryptoKit
import CBridge
import Darwin

/// Live hardware controls: per-display brightness (DisplayServices / DDC / gamma), keyboard
/// backlight, default audio output device switching, device volume / mute, and SMC fan speed.
@Observable
final class SystemControlsStore {
    static let shared = SystemControlsStore()

    nonisolated enum FanControlMode: String, Equatable, Sendable {
        case automatic
        case smartCurve
        case manual
    }

    nonisolated struct DisplayControl: Identifiable, Equatable, Sendable {
        nonisolated enum Backend: Equatable, Sendable {
            case displayServices
            case ddc(index: Int, max: UInt16)
            case gamma(ddcIndex: Int?)
        }

        let id: UInt32
        var name: String
        var brightness: Double
        var backend: Backend
    }

    nonisolated struct AudioDevice: Identifiable, Equatable, Sendable {
        let id: UInt32
        let name: String
        let isDefault: Bool
    }

    nonisolated enum RazerLightingMode: String, Equatable, Sendable {
        case dashboardSync
        case staticColor
        case spectrum
        case waveUp
        case waveDown
        case off
    }

    nonisolated struct RazerPreset: Identifiable, Equatable, Sendable {
        let id: String
        let englishName: String
        let spanishName: String
        let hex: UInt32
        var name: String { locOffMain(englishName, spanishName) }
        var color: RGBA { RGBA(hex: hex) }
    }

    nonisolated struct RazerDevice: Equatable, Sendable {
        let productID: Int
        let name: String
        let kind: String
        var brightness: Double
        var mode: RazerLightingMode
        var staticColor: RGBA

        var shortName: String {
            if name.hasPrefix("Razer ") {
                return String(name.dropFirst(6))
            }
            return name
        }
    }

    nonisolated struct RazerHardwareCommand: Equatable, Sendable {
        var generation: UInt64
        var effectMode: Int32?
        var r: UInt8
        var g: UInt8
        var b: UInt8
        var param: UInt8
        var brightness: Float?
    }

    nonisolated final class RazerMailbox: @unchecked Sendable {
        private let lock = NSLock()
        private var pendingFast: RazerHardwareCommand?
        private var draining = false
        private var latestGeneration: UInt64 = 0

        func enqueueFast(_ build: (UInt64) -> RazerHardwareCommand) -> (cmd: RazerHardwareCommand, shouldStartDrain: Bool) {
            lock.lock()
            defer { lock.unlock() }
            latestGeneration &+= 1
            var cmd = build(latestGeneration)
            if let existing = pendingFast {
                if cmd.effectMode == nil, let prevEff = existing.effectMode {
                    cmd.effectMode = prevEff
                    cmd.r = existing.r
                    cmd.g = existing.g
                    cmd.b = existing.b
                    cmd.param = existing.param
                }
                if cmd.brightness == nil, let prevBri = existing.brightness {
                    cmd.brightness = prevBri
                }
            }
            pendingFast = cmd
            let start = !draining
            if start { draining = true }
            return (cmd, start)
        }

        func takeNextFast() -> RazerHardwareCommand? {
            lock.lock()
            defer { lock.unlock() }
            if let next = pendingFast {
                pendingFast = nil
                return next
            }
            draining = false
            return nil
        }

        func currentGeneration() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return latestGeneration
        }
    }

    nonisolated static let razerPresets: [RazerPreset] = [
        RazerPreset(id: "razer-green", englishName: "Razer Green", spanishName: "Verde Razer", hex: 0x00FF00),
        RazerPreset(id: "glanceify-violet", englishName: "Glanceify Violet", spanishName: "Violeta Glanceify", hex: 0xA196F5),
        RazerPreset(id: "ice-cyan", englishName: "Ice Cyan", spanishName: "Cian Hielo", hex: 0x00E5FF),
        RazerPreset(id: "electric-blue", englishName: "Electric Blue", spanishName: "Azul Eléctrico", hex: 0x2979FF),
        RazerPreset(id: "crimson-red", englishName: "Crimson Red", spanishName: "Rojo Carmesí", hex: 0xFF1744),
        RazerPreset(id: "amber-gold", englishName: "Amber", spanishName: "Ámbar", hex: 0xFFB300),
        RazerPreset(id: "neon-magenta", englishName: "Neon Magenta", spanishName: "Magenta Neón", hex: 0xFF00AA),
        RazerPreset(id: "pure-white", englishName: "Pure White", spanishName: "Blanco Puro", hex: 0xFFFFFF),
    ]

    private(set) var displays: [DisplayControl] = []
    private(set) var keyboardBrightness: Double?
    private(set) var razerDevice: RazerDevice?
    private(set) var volume: Double = 0
    private(set) var isMuted: Bool = false
    private(set) var audioDevices: [AudioDevice] = []
    private(set) var fanMode: FanControlMode = .automatic
    private(set) var fanIntensity: Double = 0
    private(set) var fanReadings: [FanReading] = []
    private(set) var fanTargetRPMs: [Double] = []
    private(set) var fanStatusMessage: String?

    var currentAudioDevice: AudioDevice? {
        audioDevices.first(where: \.isDefault) ?? audioDevices.first
    }

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var lastEditAt: [String: Date] = [:]
    @ObservationIgnored private var probeGeneration = 0
    @ObservationIgnored private var externalGammaCache: [UInt32: Double] = [:]
    @ObservationIgnored private var fanDebounceWork: DispatchWorkItem?
    @ObservationIgnored private var pendingDisplayWriteWork: [UInt32: DispatchWorkItem] = [:]
    @ObservationIgnored private var pendingKbdWriteWork: DispatchWorkItem?
    @ObservationIgnored private var pendingVolumeWriteWork: DispatchWorkItem?
    @ObservationIgnored private var pendingRazerPersistWork: DispatchWorkItem?
    @ObservationIgnored private var razerColorTarget: RazerColorPanelTarget?
    @ObservationIgnored private var razerLastNonZeroBrightness: Double = 0.65
    @ObservationIgnored private var razerLastActiveMode: RazerLightingMode = .staticColor
    @ObservationIgnored private var razerReassertWork: [DispatchWorkItem] = []
    @ObservationIgnored private var wakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var smartLastAppliedAt: Date = .distantPast
    @ObservationIgnored private var smartLastRatio: Double = -1
    @ObservationIgnored private var installingFanHelper = false
    @ObservationIgnored private var lastInstallDeclinedAt: Date = .distantPast
    @ObservationIgnored private var refreshInFlight = false
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "app.glanceify.Glanceify.controls", qos: .userInteractive)
    @ObservationIgnored private let razerQueue = DispatchQueue(label: "app.glanceify.Glanceify.razer", qos: .userInteractive)
    @ObservationIgnored private let razerMailbox = RazerMailbox()
    @ObservationIgnored private let fanPoller = SMCFanPoller()

    nonisolated private static let installedFanHelperPath = "/Library/Application Support/Glanceify/glanceify-smc"
    nonisolated private static let razerSyncKey = "gfy.razer.syncDashboard"
    nonisolated private static let razerLastHexKey = "gfy.razer.lastHex"
    nonisolated private static let razerLastBrightnessKey = "gfy.razer.lastBrightness"
    /// The lighting the user last chose (mode, colour, brightness). It is the source of truth:
    /// whenever the device comes back (launch, wake, replug) it is written to it again.
    nonisolated private static let razerDesiredKey = "gfy.razer.desired"

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let savedBright = UserDefaults.standard.double(forKey: Self.razerLastBrightnessKey)
        if savedBright > 0.02 && savedBright <= 1.0 {
            razerLastNonZeroBrightness = savedBright
        }
        probeDisplays()
        if Demo.isOn {
            refreshFastState()
            scheduleTimer()
            return
        }
        probeRazer(reassert: true)
        gfy_razer_watch_hotplug {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.scheduleRazerReassert()
                }
            }
        }
        refreshFastState()

        // Razer devices drop back to their onboard lighting when the Mac sleeps, the screen
        // locks or USB power is cut; put the user's choice back each time.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            wakeObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.scheduleRazerReassert()
                }
            })
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                SystemControlsStore.shared.probeDisplays()
            }
        }

        scheduleTimer()
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if active {
            if started {
                if fanMode == .smartCurve {
                    smartLastAppliedAt = .distantPast
                    smartLastRatio = -1
                }
                refreshFastState()
                probeRazer()
                scheduleTimer()
            }
        } else {
            timer?.invalidate()
            timer = nil
            if fanMode == .smartCurve {
                restoreAutomaticFansAsync()
            }
        }
    }

    func refreshTimerForEco() {
        if isActive && started {
            scheduleTimer()
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard isActive else { return }
        let interval: TimeInterval = AppState.shared.ecoMode ? 16.0 : 10.0
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                SystemControlsStore.shared.refreshFastState()
            }
        }
        timer.tolerance = 2.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setDisplayBrightness(_ id: UInt32, _ value: Double) {
        let clamped = min(max(value, 0), 1)
        lastEditAt["disp.\(id)"] = Date()
        guard let idx = displays.firstIndex(where: { $0.id == id }) else { return }
        displays[idx].brightness = clamped
        let backend = displays[idx].backend
        if case .gamma = backend {
            externalGammaCache[id] = clamped
        }

        // Coalesce rapid scroll-wheel / drag updates off the main thread.
        pendingDisplayWriteWork[id]?.cancel()
        let work = DispatchWorkItem { [ioQueue] in
            ioQueue.async {
                switch backend {
                case .displayServices:
                    _ = gfy_ds_set_brightness(id, Float(clamped))
                case .ddc(let ddcIndex, let maxValue):
                    let raw = UInt16((clamped * Double(maxValue)).rounded())
                    _ = gfy_ddc_write(Int32(ddcIndex), 0x10, raw)
                case .gamma(let ddcIndex):
                    _ = gfy_gamma_set_brightness(id, Float(clamped))
                    if let ddcIndex {
                        let raw = UInt16((clamped * 100).rounded())
                        _ = gfy_ddc_write(Int32(ddcIndex), 0x10, raw)
                    }
                }
            }
        }
        pendingDisplayWriteWork[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
    }

    func adjustDisplayBrightness(_ id: UInt32, by delta: Double) {
        guard let current = displays.first(where: { $0.id == id })?.brightness else { return }
        setDisplayBrightness(id, current + delta)
    }

    func setKeyboardBrightness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        lastEditAt["kbd"] = Date()
        keyboardBrightness = clamped

        pendingKbdWriteWork?.cancel()
        let work = DispatchWorkItem { [ioQueue] in
            ioQueue.async {
                _ = gfy_kbd_set(Float(clamped))
            }
        }
        pendingKbdWriteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
    }

    func adjustKeyboardBrightness(by delta: Double) {
        guard let current = keyboardBrightness else { return }
        setKeyboardBrightness(current + delta)
    }

    // MARK: - Razer Chroma (Native IOKit HID)

    /// `reassert` writes the saved lighting to the device even when it reads back as already
    /// set: after sleep or replug the stored readback can lag behind what the LEDs show.
    func probeRazer(reassert: Bool = false) {
        if Demo.isOn { return }
        razerQueue.async {
            let raw = gfy_razer_probe() as? [String: Any]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.applyRazerProbe(raw, reassert: reassert)
                }
            }
        }
    }

    /// Re-applies the saved lighting a few times while the device settles (USB enumeration
    /// after wake or replug takes a moment, and the first writes can be lost).
    func scheduleRazerReassert() {
        razerReassertWork.forEach { $0.cancel() }
        razerReassertWork = [0.6, 2.0, 5.0].map { delay in
            let work = DispatchWorkItem {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.probeRazer(reassert: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    private struct RazerDesired {
        var mode: RazerLightingMode
        var color: RGBA
        var brightness: Double
    }

    private func loadRazerDesired() -> RazerDesired? {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.razerDesiredKey),
              let modeRaw = dict["mode"] as? String, let mode = RazerLightingMode(rawValue: modeRaw),
              let hex = dict["hex"] as? String, let color = ColorMath.parseHex(hex),
              let brightness = (dict["brightness"] as? NSNumber)?.doubleValue else { return nil }
        return RazerDesired(mode: mode, color: color, brightness: min(max(brightness, 0), 1))
    }

    private func saveRazerDesired(mode: RazerLightingMode, color: RGBA, brightness: Double) {
        UserDefaults.standard.set([
            "mode": mode.rawValue,
            "hex": ColorMath.hexString(color),
            "brightness": min(max(brightness, 0), 1),
        ], forKey: Self.razerDesiredKey)
    }

    /// Whether what the device reports already is `desired`.
    private static func razerMatches(
        effect: Int, waveDir: Int, color: RGBA, brightness: Double, desired: RazerDesired
    ) -> Bool {
        if desired.mode == .off { return brightness <= 0.01 }
        guard abs(brightness - desired.brightness) <= 0.025 else { return false }
        switch desired.mode {
        case .staticColor, .dashboardSync:
            let tolerance = 3.0 / 255.0
            return effect == 1
                && abs(color.r - desired.color.r) <= tolerance
                && abs(color.g - desired.color.g) <= tolerance
                && abs(color.b - desired.color.b) <= tolerance
        case .spectrum: return effect == 3
        case .waveUp: return effect == 4 && waveDir != 2
        case .waveDown: return effect == 4 && waveDir == 2
        case .off: return true
        }
    }

    private func applyRazerProbe(_ raw: [String: Any]?, reassert: Bool = false) {
        guard !recentlyEdited("razer") else { return }
        guard let raw,
              let name = raw["name"] as? String,
              let pid = (raw["productId"] as? NSNumber)?.intValue,
              let kind = raw["kind"] as? String else {
            razerDevice = nil
            return
        }

        let brightness = min(max((raw["brightness"] as? NSNumber)?.doubleValue ?? 0, 0), 1)
        if brightness > 0.02 {
            razerLastNonZeroBrightness = brightness
            UserDefaults.standard.set(brightness, forKey: Self.razerLastBrightnessKey)
        }

        let eff = (raw["effect"] as? NSNumber)?.intValue ?? 3
        let waveDir = (raw["waveDir"] as? NSNumber)?.intValue ?? 1
        let r = (raw["r"] as? NSNumber)?.uint8Value ?? 0
        let g = (raw["g"] as? NSNumber)?.uint8Value ?? 255
        let b = (raw["b"] as? NSNumber)?.uint8Value ?? 0

        let hwColor = RGBA(r: Double(r) / 255.0, g: Double(g) / 255.0, b: Double(b) / 255.0)

        if var desired = loadRazerDesired() {
            if desired.mode == .dashboardSync {
                desired.color = Self.vividLEDColor(from: AppState.shared.palette.seed)
            }
            if desired.mode != .off {
                razerLastActiveMode = desired.mode
                if desired.brightness > 0.02 { razerLastNonZeroBrightness = desired.brightness }
            }
            razerDevice = RazerDevice(
                productID: pid, name: name, kind: kind,
                brightness: desired.mode == .off ? 0 : desired.brightness,
                mode: desired.mode, staticColor: desired.color
            )
            let inSync = Self.razerMatches(effect: eff, waveDir: waveDir, color: hwColor, brightness: brightness, desired: desired)
            if !inSync || reassert {
                reassertRazer(desired, commit: !inSync)
            }
            return
        }
        let savedHex = UserDefaults.standard.string(forKey: Self.razerLastHexKey).flatMap { ColorMath.parseHex($0) }
        let isZeroColor = r == 0 && g == 0 && b == 0

        let syncEnabled = UserDefaults.standard.bool(forKey: Self.razerSyncKey)
        var resolvedMode: RazerLightingMode
        var resolvedColor = (eff == 1 && !isZeroColor) ? hwColor : (savedHex ?? RGBA(hex: 0x00FF00))

        if syncEnabled {
            resolvedMode = .dashboardSync
            resolvedColor = Self.vividLEDColor(from: AppState.shared.palette.seed)
        } else if brightness <= 0.005 {
            resolvedMode = .off
        } else {
            switch eff {
            case 1: resolvedMode = .staticColor
            case 4: resolvedMode = waveDir == 2 ? .waveDown : .waveUp
            default: resolvedMode = .spectrum
            }
        }

        if resolvedMode != .off {
            razerLastActiveMode = resolvedMode
        }

        let device = RazerDevice(
            productID: pid,
            name: name,
            kind: kind,
            brightness: brightness,
            mode: resolvedMode,
            staticColor: resolvedColor
        )
        razerDevice = device
        // First run with this device: what it shows now becomes the saved choice.
        saveRazerDesired(mode: resolvedMode, color: resolvedColor, brightness: brightness)

        if syncEnabled && brightness > 0.005 {
            pushRazerFast(
                effectMode: 1,
                color: resolvedColor,
                param: 0,
                brightness: nil,
                persistState: (mode: .dashboardSync, color: resolvedColor, brightness: brightness)
            )
        }
    }

    /// Writes the saved lighting to the device. `commit` also stores it in the device's own
    /// memory (only when it had drifted, to spare its flash).
    private func reassertRazer(_ desired: RazerDesired, commit: Bool) {
        let tuple = Self.hardwareEffectTuple(for: desired.mode, color: desired.color)
        let brightness = Float(desired.mode == .off ? 0 : desired.brightness)
        if commit {
            Diagnostics.log("razer: restored \(desired.mode.rawValue) \(ColorMath.hexString(desired.color)) \(Int(desired.brightness * 100))%")
        }
        razerQueue.async {
            if let tuple {
                _ = gfy_razer_set_effect(tuple.mode, tuple.r, tuple.g, tuple.b, tuple.param, commit)
            }
            _ = gfy_razer_set_brightness(brightness, commit)
        }
    }

    func setRazerBrightness(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        lastEditAt["razer"] = Date()
        guard var device = razerDevice else { return }

        let wasOff = device.mode == .off || device.brightness <= 0.005
        device.brightness = clamped
        var wakeModeTuple: (mode: Int32, r: UInt8, g: UInt8, b: UInt8, param: UInt8)?
        if clamped > 0.02 {
            razerLastNonZeroBrightness = clamped
            UserDefaults.standard.set(clamped, forKey: Self.razerLastBrightnessKey)
            if device.mode == .off {
                let restored = razerLastActiveMode == .off ? .staticColor : razerLastActiveMode
                device.mode = restored
                if restored == .dashboardSync {
                    device.staticColor = Self.vividLEDColor(from: AppState.shared.palette.seed)
                }
            }
            if wasOff {
                wakeModeTuple = Self.hardwareEffectTuple(for: device.mode, color: device.staticColor)
            }
        } else {
            if device.mode != .off {
                razerLastActiveMode = device.mode
            }
            device.mode = .off
        }
        razerDevice = device

        pushRazerFast(
            effectMode: wakeModeTuple?.mode,
            color: device.staticColor,
            param: wakeModeTuple?.param ?? 0,
            brightness: clamped,
            persistState: (mode: device.mode, color: device.staticColor, brightness: clamped)
        )
    }

    func adjustRazerBrightness(by delta: Double) {
        guard let current = razerDevice?.brightness else { return }
        setRazerBrightness(current + delta)
    }

    func toggleRazerPower() {
        guard let device = razerDevice else { return }
        if device.brightness > 0.01 && device.mode != .off {
            razerLastNonZeroBrightness = device.brightness
            UserDefaults.standard.set(device.brightness, forKey: Self.razerLastBrightnessKey)
            razerLastActiveMode = device.mode
            setRazerBrightness(0)
        } else {
            let target = razerLastNonZeroBrightness > 0.05 ? razerLastNonZeroBrightness : 0.65
            let restored = razerLastActiveMode == .off ? .staticColor : razerLastActiveMode
            lastEditAt["razer"] = Date()
            UserDefaults.standard.set(restored == .dashboardSync, forKey: Self.razerSyncKey)
            var next = device
            next.brightness = target
            next.mode = restored
            if restored == .dashboardSync {
                next.staticColor = Self.vividLEDColor(from: AppState.shared.palette.seed)
            }
            razerDevice = next
            let tuple = Self.hardwareEffectTuple(for: restored, color: next.staticColor)
            pushRazerFast(
                effectMode: tuple?.mode,
                color: next.staticColor,
                param: tuple?.param ?? 0,
                brightness: target,
                persistState: (mode: restored, color: next.staticColor, brightness: target)
            )
        }
    }

    func setRazerStaticColor(_ color: RGBA, continuousDrag: Bool = false) {
        lastEditAt["razer"] = Date()
        UserDefaults.standard.set(false, forKey: Self.razerSyncKey)
        UserDefaults.standard.set(ColorMath.hexString(color), forKey: Self.razerLastHexKey)
        razerLastActiveMode = .staticColor

        guard var device = razerDevice else { return }
        let needsWake = device.brightness < 0.02
        let wakeBrightness = razerLastNonZeroBrightness > 0.05 ? razerLastNonZeroBrightness : 0.65
        if needsWake {
            device.brightness = wakeBrightness
        }
        device.mode = .staticColor
        device.staticColor = color
        razerDevice = device

        pushRazerFast(
            effectMode: 1,
            color: color,
            param: 0,
            brightness: needsWake ? wakeBrightness : nil,
            persistState: (mode: .staticColor, color: color, brightness: device.brightness)
        )
    }

    func setRazerMode(_ mode: RazerLightingMode) {
        lastEditAt["razer"] = Date()
        UserDefaults.standard.set(mode == .dashboardSync, forKey: Self.razerSyncKey)
        if mode != .off {
            razerLastActiveMode = mode
        }

        guard var device = razerDevice else { return }
        if mode == .off {
            if device.brightness > 0.02 {
                razerLastNonZeroBrightness = device.brightness
                UserDefaults.standard.set(device.brightness, forKey: Self.razerLastBrightnessKey)
            }
            device.brightness = 0
            device.mode = .off
            razerDevice = device
            pushRazerFast(
                effectMode: nil,
                color: device.staticColor,
                param: 0,
                brightness: 0,
                persistState: (mode: .off, color: device.staticColor, brightness: 0)
            )
            return
        }

        let needsWake = device.brightness < 0.02
        let wakeBrightness = razerLastNonZeroBrightness > 0.05 ? razerLastNonZeroBrightness : 0.65
        if needsWake {
            device.brightness = wakeBrightness
        }
        device.mode = mode
        if mode == .dashboardSync {
            device.staticColor = Self.vividLEDColor(from: AppState.shared.palette.seed)
        }
        razerDevice = device

        let tuple = Self.hardwareEffectTuple(for: mode, color: device.staticColor)
        pushRazerFast(
            effectMode: tuple?.mode,
            color: device.staticColor,
            param: tuple?.param ?? 0,
            brightness: needsWake ? wakeBrightness : nil,
            persistState: (mode: mode, color: device.staticColor, brightness: device.brightness)
        )
    }

    func syncRazerWithDashboardIfNeeded(_ palette: Palette) {
        guard var device = razerDevice, device.mode == .dashboardSync else { return }
        let vivid = Self.vividLEDColor(from: palette.seed)
        guard device.staticColor != vivid else { return }
        lastEditAt["razer"] = Date()
        device.staticColor = vivid
        razerDevice = device
        pushRazerFast(
            effectMode: 1,
            color: vivid,
            param: 0,
            brightness: nil,
            persistState: (mode: .dashboardSync, color: vivid, brightness: device.brightness)
        )
    }

    func openRazerColorPanel() {
        let target = razerColorTarget ?? {
            let created = RazerColorPanelTarget()
            razerColorTarget = created
            return created
        }()
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        if let color = razerDevice?.staticColor {
            panel.color = NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1)
        }
        panel.setTarget(target)
        panel.setAction(#selector(RazerColorPanelTarget.colorDidChange(_:)))
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func pushRazerFast(
        effectMode: Int32?,
        color: RGBA,
        param: UInt8,
        brightness: Double?,
        persistState: (mode: RazerLightingMode, color: RGBA, brightness: Double)
    ) {
        let r = UInt8(min(max((color.r * 255).rounded(), 0), 255))
        let g = UInt8(min(max((color.g * 255).rounded(), 0), 255))
        let b = UInt8(min(max((color.b * 255).rounded(), 0), 255))
        let brightnessFloat = brightness.map { Float(min(max($0, 0), 1)) }

        let (cmd, shouldStartDrain) = razerMailbox.enqueueFast { gen in
            RazerHardwareCommand(
                generation: gen,
                effectMode: effectMode,
                r: r,
                g: g,
                b: b,
                param: param,
                brightness: brightnessFloat
            )
        }

        if shouldStartDrain {
            let mailbox = razerMailbox
            razerQueue.async {
                while let next = mailbox.takeNextFast() {
                    if let eff = next.effectMode {
                        _ = gfy_razer_set_effect(eff, next.r, next.g, next.b, next.param, false)
                    }
                    if let bri = next.brightness {
                        _ = gfy_razer_set_brightness(bri, false)
                    }
                }
            }
        }

        saveRazerDesired(mode: persistState.mode, color: persistState.color, brightness: persistState.brightness)

        pendingRazerPersistWork?.cancel()
        let gen = cmd.generation
        let commitTuple = Self.hardwareEffectTuple(for: persistState.mode, color: persistState.color)
        let commitBrightness = Float(min(max(persistState.brightness, 0), 1))
        let mailbox = razerMailbox
        let work = DispatchWorkItem { [razerQueue] in
            razerQueue.async {
                guard mailbox.currentGeneration() == gen else { return }
                if let commitTuple {
                    _ = gfy_razer_set_effect(commitTuple.mode, commitTuple.r, commitTuple.g, commitTuple.b, commitTuple.param, true)
                }
                _ = gfy_razer_set_brightness(commitBrightness, true)
            }
        }
        pendingRazerPersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    nonisolated private static func hardwareEffectTuple(
        for mode: RazerLightingMode,
        color: RGBA
    ) -> (mode: Int32, r: UInt8, g: UInt8, b: UInt8, param: UInt8)? {
        let r = UInt8(min(max((color.r * 255).rounded(), 0), 255))
        let g = UInt8(min(max((color.g * 255).rounded(), 0), 255))
        let b = UInt8(min(max((color.b * 255).rounded(), 0), 255))
        switch mode {
        case .dashboardSync, .staticColor: return (1, r, g, b, 0)
        case .spectrum: return (2, 0, 0, 0, 0)
        case .waveUp: return (3, 0, 0, 0, 1)
        case .waveDown: return (3, 0, 0, 0, 2)
        case .off: return nil
        }
    }

    nonisolated static func vividLEDColor(from seed: RGBA) -> RGBA {
        let hsl = ColorMath.hsl(seed)
        if hsl.s < 0.06 {
            return RGBA(r: 1, g: 1, b: 1)
        }
        return ColorMath.rgb(h: hsl.h, s: max(hsl.s, 0.88), l: 0.50)
    }

    nonisolated static func matchingPreset(for color: RGBA) -> RazerPreset? {
        razerPresets.first { preset in
            let p = preset.color
            return abs(p.r - color.r) < 0.03 && abs(p.g - color.g) < 0.03 && abs(p.b - color.b) < 0.03
        }
    }

    nonisolated static func razerModeLabel(for device: RazerDevice) -> String {
        switch device.mode {
        case .dashboardSync: return "Dashboard"
        case .staticColor: return matchingPreset(for: device.staticColor)?.name ?? ColorMath.hexString(device.staticColor)
        case .spectrum: return locOffMain("Spectrum", "Espectro")
        case .waveUp: return locOffMain("Wave ↑", "Ola ↑")
        case .waveDown: return locOffMain("Wave ↓", "Ola ↓")
        case .off: return locOffMain("Off", "Apagado")
        }
    }

    func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        lastEditAt["vol"] = Date()
        volume = clamped
        if clamped > 0.001 { isMuted = false }
        let devID = currentAudioDevice?.id

        pendingVolumeWriteWork?.cancel()
        let work = DispatchWorkItem { [ioQueue] in
            ioQueue.async {
                let resolvedID = devID ?? gfy_audio_default_output_device()
                if resolvedID != 0 {
                    _ = gfy_audio_set_volume(resolvedID, Float(clamped))
                }
            }
        }
        pendingVolumeWriteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016, execute: work)
    }

    func adjustVolume(by delta: Double) {
        setVolume(volume + delta)
    }

    func toggleMute() {
        lastEditAt["vol"] = Date()
        let next = !isMuted
        isMuted = next
        let devID = currentAudioDevice?.id
        ioQueue.async {
            let resolvedID = devID ?? gfy_audio_default_output_device()
            if resolvedID != 0 {
                _ = gfy_audio_set_muted(resolvedID, next)
            }
        }
    }

    /// Re-reads devices and volume shortly, after something outside the widget changed them.
    func refreshAudioSoon() {
        ioQueue.async {
            let snapshot = Self.readAudioOffMain(preferredDeviceID: nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.applyAudioSnapshot(snapshot, ignoreDebounce: true)
                }
            }
        }
    }

    func selectAudioDevice(_ id: UInt32) {
        lastEditAt["vol"] = Date()
        audioDevices = audioDevices.map { dev in
            AudioDevice(id: dev.id, name: dev.name, isDefault: dev.id == id)
        }
        ioQueue.async {
            _ = gfy_audio_set_default_output_device(id)
            let snapshot = Self.readAudioOffMain(preferredDeviceID: id)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.applyAudioSnapshot(snapshot, ignoreDebounce: true)
                }
            }
        }
    }

    // MARK: - Fan Control (AppleSMC + Smart Curve)

    func setFanMode(_ mode: FanControlMode, allowPrompt: Bool = true) {
        lastEditAt["fan"] = Date()
        fanDebounceWork?.cancel()
        fanMode = mode
        switch mode {
        case .automatic:
            fanStatusMessage = nil
            scheduleFanWrite(mode: 0, rpms: [], allowPrompt: allowPrompt, immediate: true)
        case .smartCurve:
            smartLastAppliedAt = .distantPast
            applySmartCurveIfNeeded(allowPrompt: allowPrompt)
        case .manual:
            let targets = targetRPMs(for: fanIntensity)
            fanTargetRPMs = targets
            scheduleFanWrite(mode: 1, rpms: targets, allowPrompt: allowPrompt, immediate: true)
        }
    }

    func setFanIntensity(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        lastEditAt["fan"] = Date()
        fanMode = .manual
        fanIntensity = clamped
        fanStatusMessage = nil
        let targets = targetRPMs(for: clamped)
        fanTargetRPMs = targets
        scheduleFanWrite(mode: 1, rpms: targets, allowPrompt: true, immediate: false)
    }

    func adjustFanIntensity(by delta: Double) {
        setFanIntensity(fanIntensity + delta)
    }

    func setFanPreset(intensity: Double) {
        let clamped = min(max(intensity, 0), 1)
        lastEditAt["fan"] = Date()
        fanMode = .manual
        fanIntensity = clamped
        fanStatusMessage = nil
        let targets = targetRPMs(for: clamped)
        fanTargetRPMs = targets
        scheduleFanWrite(mode: 1, rpms: targets, allowPrompt: true, immediate: true)
    }

    private func targetRPMs(for intensity: Double) -> [Double] {
        let clamped = min(max(intensity, 0), 1)
        let source = fanReadings.isEmpty
            ? [FanReading(rpm: 1500, minimum: 1499, maximum: 4296), FanReading(rpm: 1500, minimum: 1499, maximum: 4744)]
            : fanReadings
        return source.map { fan in
            let lo = max(fan.minimum, 1200)
            let hi = max(fan.maximum, lo + 500)
            return (lo + (hi - lo) * clamped).rounded()
        }
    }

    private func smartCurveTargetRatio() -> Double {
        let temps = MetricsStore.shared.temps
        let hot = max(temps?.cpu ?? 45, temps?.gpu ?? 45)
        if hot <= 45 { return 0 }
        if hot >= 90 { return 1 }
        let t = (hot - 45) / 45
        return min(max(t * t * 0.4 + t * 0.6, 0), 1)
    }

    private func applySmartCurveIfNeeded(allowPrompt: Bool) {
        let ratio = smartCurveTargetRatio()
        let delta = abs(ratio - smartLastRatio)
        let elapsed = Date().timeIntervalSince(smartLastAppliedAt)
        guard delta >= 0.03 || elapsed >= 8 else { return }
        smartLastRatio = ratio
        smartLastAppliedAt = Date()
        fanIntensity = ratio
        let targets = targetRPMs(for: ratio)
        fanTargetRPMs = targets
        scheduleFanWrite(mode: 1, rpms: targets, allowPrompt: allowPrompt, immediate: allowPrompt)
    }

    private func scheduleFanWrite(mode: Int32, rpms: [Double], allowPrompt: Bool, immediate: Bool) {
        fanDebounceWork?.cancel()
        let rpm0 = Float(rpms.first ?? 1500)
        let rpm1 = Float(rpms.dropFirst().first ?? rpms.first ?? 1500)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.commitFanWrite(mode: mode, rpm0: rpm0, rpm1: rpm1, allowPrompt: allowPrompt)
            }
        }
        fanDebounceWork = work
        if immediate {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    private func commitFanWrite(mode: Int32, rpm0: Float, rpm1: Float, allowPrompt: Bool) {
        let bundledHelper = Self.bundledFanHelperPath()
        ioQueue.async {
            if Self.isFanHelperReady() {
                let args = mode == 0
                    ? ["auto"]
                    : ["manual", String(Int(rpm0.rounded())), String(Int(rpm1.rounded()))]
                let ok = Self.runInstalledHelper(args: args)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        SystemControlsStore.shared.fanStatusMessage = ok ? nil : loc("SMC write failed.", "Error al escribir SMC.")
                    }
                }
                return
            }
            guard allowPrompt else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.promptAndInstallHelper(bundledPath: bundledHelper, mode: mode, rpm0: rpm0, rpm1: rpm1)
                }
            }
        }
    }

    private func restoreAutomaticFansAsync() {
        fanDebounceWork?.cancel()
        ioQueue.async {
            guard Self.isFanHelperReady() else { return }
            _ = Self.runInstalledHelper(args: ["auto"])
        }
    }

    func restoreAutomaticFansSync() {
        guard fanMode != .automatic else { return }
        fanDebounceWork?.cancel()
        if Self.isFanHelperReady() {
            _ = Self.runInstalledHelper(args: ["auto"])
        }
    }

    private func promptAndInstallHelper(bundledPath: String?, mode: Int32, rpm0: Float, rpm1: Float) {
        guard !installingFanHelper else { return }
        if Date().timeIntervalSince(lastInstallDeclinedAt) < 8 {
            fanStatusMessage = loc("glanceify-smc needs authorization", "Requiere autorizar glanceify-smc")
            return
        }
        guard let bundledPath, FileManager.default.isExecutableFile(atPath: bundledPath) else {
            fanStatusMessage = loc("glanceify-smc binary missing", "Falta binario glanceify-smc")
            return
        }
        installingFanHelper = true
        let escapedSrc = bundledPath.replacingOccurrences(of: "'", with: "'\\''")
        let dst = Self.installedFanHelperPath
        let dir = (dst as NSString).deletingLastPathComponent
        let shellCmd = "mkdir -p '\(dir)' && chown root:wheel '\(dir)' && chmod 0755 '\(dir)' && cp '\(escapedSrc)' '\(dst)' && chown root:wheel '\(dst)' && chmod 4755 '\(dst)'"
        let appleScriptSource = "do shell script \"\(shellCmd.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

        ioQueue.async {
            let result = AppleScriptRunner.runAdminSync(appleScriptSource)
            let ok = result.ok
            let errorDesc = result.error
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = SystemControlsStore.shared
                    store.installingFanHelper = false
                    if ok && Self.isFanHelperReady() {
                        store.fanStatusMessage = nil
                        store.commitFanWrite(mode: mode, rpm0: rpm0, rpm1: rpm1, allowPrompt: false)
                    } else {
                        store.lastInstallDeclinedAt = Date()
                        store.fanStatusMessage = loc("Permission denied", "Permiso denegado")
                        Diagnostics.log("fan helper install declined/failed: \(errorDesc ?? "unknown")")
                    }
                }
            }
        }
    }

    nonisolated private static func bundledFanHelperPath() -> String? {
        let local = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/glanceify-smc").path
        if FileManager.default.isExecutableFile(atPath: local) { return local }
        let appPath = "/Applications/Glanceify.app/Contents/MacOS/glanceify-smc"
        if FileManager.default.isExecutableFile(atPath: appPath) { return appPath }
        return nil
    }

    nonisolated private static func isFanHelperReady() -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: installedFanHelperPath),
              let attrs = try? fm.attributesOfItem(atPath: installedFanHelperPath) else {
            return false
        }
        let ownerID = (attrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let isRoot = ownerID == 0
        let isSetuid = (perms & 0o4000) != 0
        let isExec = (perms & 0o100) != 0
        guard isRoot && isSetuid && isExec else { return false }

        let parentDir = (installedFanHelperPath as NSString).deletingLastPathComponent
        if let parentAttrs = try? fm.attributesOfItem(atPath: parentDir) {
            let parentOwner = (parentAttrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            let parentPerms = (parentAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
            guard parentOwner == 0 && (parentPerms & 0o022) == 0 else { return false }
        }

        guard let bundledPath = bundledFanHelperPath(),
              let installedData = try? Data(contentsOf: URL(fileURLWithPath: installedFanHelperPath)),
              let bundledData = try? Data(contentsOf: URL(fileURLWithPath: bundledPath)) else {
            return false
        }
        return SHA256.hash(data: installedData) == SHA256.hash(data: bundledData)
    }

    nonisolated private static func runInstalledHelper(args: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: installedFanHelperPath)
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Refresh & Probing

    private nonisolated struct AudioSnapshot: Sendable {
        var devices: [AudioDevice]?
        var volume: Double?
        var isMuted: Bool?
    }

    private nonisolated struct FastStateSnapshot: Sendable {
        var displayBrightness: [UInt32: Double]
        var keyboardBrightness: Double?
        var hasKeyboardReading: Bool
        var audio: AudioSnapshot
        var fans: [FanReading]
    }

    private func recentlyEdited(_ key: String) -> Bool {
        guard let at = lastEditAt[key] else { return false }
        let window: TimeInterval = key == "razer" ? 2.5 : 1.5
        return Date().timeIntervalSince(at) < window
    }

    private func refreshFastState() {
        guard !refreshInFlight else { return }
        refreshInFlight = true

        let displayTargets = displays.compactMap { disp -> (id: UInt32, backend: DisplayControl.Backend)? in
            guard !recentlyEdited("disp.\(disp.id)") else { return nil }
            return (disp.id, disp.backend)
        }
        let gammaCache = externalGammaCache
        let pollKeyboard = !recentlyEdited("kbd")
        let pollVolume = !recentlyEdited("vol")
        let currentAudioID = currentAudioDevice?.id
        let poller = fanPoller

        ioQueue.async {
            var nextDisp: [UInt32: Double] = [:]
            for item in displayTargets {
                switch item.backend {
                case .displayServices:
                    var val: Float = 0
                    if gfy_ds_get_brightness(item.id, &val) {
                        nextDisp[item.id] = Double(val)
                    }
                case .gamma:
                    var val: Float = 0
                    if gfy_gamma_get_brightness(item.id, &val) {
                        nextDisp[item.id] = gammaCache[item.id] ?? Double(val)
                    }
                case .ddc:
                    break
                }
            }

            var nextKbd: Double?
            var hasKbd = false
            if pollKeyboard {
                var kbd: Float = 0
                hasKbd = true
                nextKbd = gfy_kbd_get(&kbd) ? Double(kbd) : nil
            }

            let audioSnap = Self.readAudioOffMain(preferredDeviceID: pollVolume ? currentAudioID : nil, includeVolume: pollVolume)
            let fanSnap = poller.readFans()

            let snapshot = FastStateSnapshot(
                displayBrightness: nextDisp,
                keyboardBrightness: nextKbd,
                hasKeyboardReading: hasKbd,
                audio: audioSnap,
                fans: fanSnap
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    SystemControlsStore.shared.applyFastState(snapshot)
                }
            }
        }
    }

    private func applyFastState(_ snapshot: FastStateSnapshot) {
        refreshInFlight = false

        for i in displays.indices {
            let id = displays[i].id
            guard !recentlyEdited("disp.\(id)"),
                  let next = snapshot.displayBrightness[id],
                  abs(displays[i].brightness - next) > 0.005 else { continue }
            displays[i].brightness = next
        }

        if snapshot.hasKeyboardReading && !recentlyEdited("kbd") {
            let nextKbd = snapshot.keyboardBrightness
            if (keyboardBrightness == nil) != (nextKbd == nil) ||
                abs((keyboardBrightness ?? 0) - (nextKbd ?? 0)) > 0.005 {
                keyboardBrightness = nextKbd
            }
        }

        applyAudioSnapshot(snapshot.audio, ignoreDebounce: false)
        applyFansSnapshot(snapshot.fans)
    }

    private func applyFansSnapshot(_ readFans: [FanReading]) {
        guard !readFans.isEmpty else { return }
        if readFans != fanReadings { fanReadings = readFans }
        if !recentlyEdited("fan") {
            if fanMode == .smartCurve {
                if isActive {
                    applySmartCurveIfNeeded(allowPrompt: false)
                }
            } else {
                let hardwareManual = readFans.contains { $0.mode == 1 }
                let inferredMode: FanControlMode = hardwareManual ? .manual : .automatic
                if fanMode != inferredMode { fanMode = inferredMode }
                let targets = readFans.map { $0.target > 10 ? $0.target : $0.rpm }
                if fanTargetRPMs != targets { fanTargetRPMs = targets }

                let ratios: [Double] = readFans.map { fan in
                    let lo = max(fan.minimum, 1200)
                    let hi = max(fan.maximum, lo + 500)
                    let current = hardwareManual && fan.target > 10 ? fan.target : fan.rpm
                    return min(max((current - lo) / (hi - lo), 0), 1)
                }
                let avgRatio = ratios.reduce(0, +) / Double(ratios.count)
                if abs(fanIntensity - avgRatio) > 0.005 {
                    fanIntensity = avgRatio
                }
            }
        }
    }

    private func applyAudioSnapshot(_ snapshot: AudioSnapshot, ignoreDebounce: Bool) {
        if let nextDevices = snapshot.devices, nextDevices != audioDevices {
            audioDevices = nextDevices
        }
        guard ignoreDebounce || !recentlyEdited("vol") else { return }
        if let nextVol = snapshot.volume, abs(volume - nextVol) > 0.005 {
            volume = nextVol
        }
        if let muted = snapshot.isMuted, isMuted != muted {
            isMuted = muted
        }
    }

    private nonisolated final class SMCFanPoller: @unchecked Sendable {
        private var reader: SMCReader?
        private var fanCount: Int = 0

        func readFans() -> [FanReading] {
            if reader == nil {
                reader = SMCReader()
                if let reader {
                    fanCount = min(max(Int(reader.value("FNum") ?? 0), 0), 4)
                }
            }
            guard let reader, fanCount > 0 else { return [] }
            var readFans: [FanReading] = []
            readFans.reserveCapacity(fanCount)
            for idx in 0..<fanCount {
                guard let rpm = reader.value("F\(idx)Ac") else { continue }
                readFans.append(FanReading(
                    rpm: max(0, rpm),
                    minimum: reader.value("F\(idx)Mn") ?? 0,
                    maximum: reader.value("F\(idx)Mx") ?? 0,
                    target: reader.value("F\(idx)Tg") ?? 0,
                    mode: Int(reader.value("F\(idx)Md") ?? 0)
                ))
            }
            return readFans
        }
    }

    nonisolated private static func readAudioOffMain(preferredDeviceID: UInt32?, includeVolume: Bool = true) -> AudioSnapshot {
        var devices: [AudioDevice]?
        var defaultFromList: UInt32?
        if let rawList = gfy_audio_output_devices() as? [[String: Any]] {
            let parsed: [AudioDevice] = rawList.compactMap { entry in
                guard let idNum = entry["id"] as? NSNumber,
                      let name = entry["name"] as? String else { return nil }
                let isDef = (entry["isDefault"] as? NSNumber)?.boolValue ?? false
                return AudioDevice(id: idNum.uint32Value, name: name, isDefault: isDef)
            }
            devices = parsed
            defaultFromList = parsed.first(where: \.isDefault)?.id
        }

        var nextVol: Double?
        var nextMuted: Bool?
        if includeVolume {
            let defID = preferredDeviceID ?? defaultFromList ?? gfy_audio_default_output_device()
            if defID != 0 {
                var vol: Float = 0
                var muted = false
                if gfy_audio_get_volume(defID, &vol, &muted) {
                    nextVol = Double(vol)
                }
                nextMuted = muted
            }
        }
        return AudioSnapshot(devices: devices, volume: nextVol, isMuted: nextMuted)
    }

    private func probeDisplays() {
        probeGeneration += 1
        let generation = probeGeneration

        let screensSnapshot: [(id: UInt32, name: String, isBuiltin: Bool)] = NSScreen.screens.compactMap { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = num.uint32Value
            let isBuiltin = CGDisplayIsBuiltin(id) != 0
            let name = isBuiltin ? "Integrada" : screen.localizedName
            return (id: id, name: name, isBuiltin: isBuiltin)
        }
        let gammaCache = externalGammaCache

        ioQueue.async {
            var initial: [DisplayControl] = []
            var externalIDs: [UInt32] = []

            for entry in screensSnapshot {
                var val: Float = 0
                if gfy_ds_get_brightness(entry.id, &val) {
                    initial.append(DisplayControl(id: entry.id, name: entry.name, brightness: Double(val), backend: .displayServices))
                } else {
                    var gammaVal: Float = 1
                    _ = gfy_gamma_get_brightness(entry.id, &gammaVal)
                    let initialVal = gammaCache[entry.id] ?? Double(gammaVal)
                    initial.append(DisplayControl(id: entry.id, name: entry.name, brightness: initialVal, backend: .gamma(ddcIndex: nil)))
                    if !entry.isBuiltin {
                        externalIDs.append(entry.id)
                    }
                }
            }

            let ddcResolved = externalIDs.isEmpty ? [:] : Self.probeDDCOffMain(targetIDs: externalIDs)
            for i in initial.indices {
                let id = initial[i].id
                if let resolved = ddcResolved[id] {
                    initial[i].backend = resolved.backend
                    if let b = resolved.brightness {
                        initial[i].brightness = b
                    }
                }
            }

            let sorted = initial.sorted { lhs, rhs in
                if lhs.name == "Integrada" && rhs.name != "Integrada" { return true }
                if lhs.name != "Integrada" && rhs.name == "Integrada" { return false }
                return lhs.name < rhs.name
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = SystemControlsStore.shared
                    guard store.probeGeneration == generation else { return }
                    var merged = sorted
                    for i in merged.indices {
                        let id = merged[i].id
                        if store.recentlyEdited("disp.\(id)"),
                           let existing = store.displays.first(where: { $0.id == id }) {
                            merged[i].brightness = existing.brightness
                        }
                    }
                    store.displays = merged
                }
            }
        }
    }

    nonisolated private static func probeDDCOffMain(
        targetIDs: [UInt32]
    ) -> [UInt32: (backend: DisplayControl.Backend, brightness: Double?)] {
        let ddcCount = Int(gfy_ddc_refresh())
        var ddcResolved: [UInt32: (backend: DisplayControl.Backend, brightness: Double?)] = [:]
        for (extIndex, id) in targetIDs.enumerated() where extIndex < ddcCount {
            var current: UInt16 = 0
            var maximum: UInt16 = 0
            if gfy_ddc_read(Int32(extIndex), 0x10, &current, &maximum), maximum > 0 {
                let norm = min(max(Double(current) / Double(maximum), 0), 1)
                ddcResolved[id] = (.ddc(index: extIndex, max: maximum), norm)
            } else {
                ddcResolved[id] = (.gamma(ddcIndex: extIndex), nil)
            }
        }
        return ddcResolved
    }
}

@MainActor
private final class RazerColorPanelTarget: NSObject {
    @objc func colorDidChange(_ sender: NSColorPanel) {
        guard let srgb = sender.color.usingColorSpace(.sRGB) else { return }
        let rgba = RGBA(
            r: Double(srgb.redComponent),
            g: Double(srgb.greenComponent),
            b: Double(srgb.blueComponent)
        )
        SystemControlsStore.shared.setRazerStaticColor(rgba, continuousDrag: true)
    }
}
