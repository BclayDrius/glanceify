import AppKit
import CoreAudio
import Observation
import CBridge

/// Per-app volume, like EarTrumpet on Windows.
///
/// macOS has no per-app volume, so each app below 100 % gets a Core Audio process tap that mutes
/// its own output, plus a private aggregate device that plays the tapped audio back at the chosen
/// gain. Every process of the app goes into the same tap (browser renderers, audio helpers…), so
/// all its windows move together. An app at 100 % is not touched at all.
@Observable
final class AppMixer {
    static let shared = AppMixer()

    struct App: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
        var volume: Double
        var muted: Bool
        var playing: Bool
    }

    struct Setting: Codable, Equatable {
        var volume: Double = 1
        var muted = false
        var isNeutral: Bool { !muted && volume >= 0.995 }
        /// Squared so the slider feels even to the ear.
        var gain: Float { muted ? 0 : Float(volume * volume) }
    }

    private(set) var apps: [App] = []
    private(set) var isOpen = false
    private(set) var permissionDenied = false

    @ObservationIgnored private var settings: [String: Setting] = [:]
    @ObservationIgnored private var taps: [String: AppTap] = [:]
    @ObservationIgnored private var lastPlayed: [String: Date] = [:]
    @ObservationIgnored private var lastEdit: [String: Date] = [:]
    @ObservationIgnored private var watched = Set<AudioObjectID>()
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshQueued = false
    @ObservationIgnored private var requestingPermission = false
    @ObservationIgnored private var icons: [String: NSImage] = [:]

    private static let defaultsKey = "gfy.mixer.volumes"
    /// How long the playback side stays up after an app goes quiet. Running it forever would keep
    /// the Mac from sleeping.
    private static let idleGrace: TimeInterval = 20

    private init() {}

    func start() {
        guard listener == nil else { return }
        if Demo.isOn { apps = DemoData.mixerApps; isOpen = ProcessInfo.processInfo.environment["GLANCEIFY_DEMO_MIXER"] != nil; return }
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([String: Setting].self, from: data) {
            settings = saved
        }
        // Delivered on the main queue (see `gfy_audio_watch` for why that matters).
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { AppMixer.shared.refreshSoon() }
        }
        listener = block
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main, block)
        }
        refresh()
    }

    /// Releases every tap, so apps go back to their normal volume.
    func stop() {
        for tap in taps.values { tap.invalidate() }
        taps.removeAll()
    }

    func toggleOpen() {
        isOpen.toggle()
        if isOpen { permissionDenied = Self.permission() == .denied }
        refresh()
    }

    func setVolume(_ id: String, _ value: Double) {
        var setting = settings[id] ?? Setting()
        setting.volume = min(max(value, 0), 1)
        setting.muted = false
        apply(setting, to: id)
    }

    func adjustVolume(_ id: String, by delta: Double) {
        setVolume(id, (settings[id]?.volume ?? 1) + delta)
    }

    func toggleMute(_ id: String) {
        var setting = settings[id] ?? Setting()
        setting.muted.toggle()
        apply(setting, to: id)
    }

    private func apply(_ setting: Setting, to id: String) {
        if Demo.isOn {
            if let i = apps.firstIndex(where: { $0.id == id }) { apps[i].volume = setting.volume; apps[i].muted = setting.muted }
            return
        }
        lastEdit[id] = Date()
        settings[id] = setting
        if let index = apps.firstIndex(where: { $0.id == id }) {
            apps[index].volume = setting.volume
            apps[index].muted = setting.muted
        }
        save()
        if let tap = taps[id] {
            tap.gain = setting.gain
            // Back at 100 %: let go of the tap once the slider has rested.
            if setting.isNeutral { refreshSoon(after: 1.6) }
        } else if !setting.isNeutral {
            refresh()
        }
    }

    private func save() {
        let kept = settings.filter { !$0.value.isNeutral }
        if let data = try? JSONEncoder().encode(kept) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }

    private func refreshSoon(after delay: TimeInterval = 0.05) {
        if delay < 0.1 {
            guard !refreshQueued else { return }
            refreshQueued = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                if delay < 0.1 { AppMixer.shared.refreshQueued = false }
                AppMixer.shared.refresh()
            }
        }
    }

    private func refresh() {
        if Demo.isOn { return }
        let processes = Self.audioProcesses()
        watch(processes.map(\.object))
        let groups = Dictionary(grouping: processes, by: \.app)
        let now = Date()

        for (id, members) in groups where members.contains(where: \.playing) { lastPlayed[id] = now }

        // Taps of apps that quit, or that are back at 100 %.
        for (id, tap) in taps {
            let setting = settings[id] ?? Setting()
            let rested = now.timeIntervalSince(lastEdit[id] ?? .distantPast) > 1.5
            if groups[id] == nil || (setting.isNeutral && rested) {
                tap.invalidate()
                taps[id] = nil
                if setting.isNeutral { settings[id] = nil }
            }
        }

        let wanted = groups.filter { id, _ in settings[id].map { !$0.isNeutral } ?? false }
        if !wanted.isEmpty, allowed() {
            let defaultOutput = gfy_audio_default_output_device()
            for (id, members) in wanted {
                guard let setting = settings[id] else { continue }
                let objects = members.map(\.object).sorted()
                // An app that picked its own output keeps playing there.
                let device = members.first(where: \.playing)?.device ?? defaultOutput
                guard let output = gfy_audio_device_uid(device) as String? else { continue }

                if let tap = taps[id], !tap.update(processes: objects) {
                    tap.invalidate()
                    taps[id] = nil
                }
                if taps[id] == nil {
                    taps[id] = AppTap(processes: objects, gain: setting.gain)
                    Diagnostics.log("mixer: \(Self.displayName(id)) con \(objects.count) procesos")
                }
                guard let tap = taps[id] else { continue }
                tap.gain = setting.gain
                let active = now.timeIntervalSince(lastPlayed[id] ?? .distantPast) < Self.idleGrace
                if !active {
                    tap.stopPlayback()
                } else if !tap.startPlayback(on: output) {
                    // Without playback the tap would leave the app silent: give its sound back.
                    Diagnostics.log("mixer: no se pudo reproducir \(id); se devuelve su volumen normal")
                    tap.invalidate()
                    taps[id] = nil
                }
            }
        }

        publish(groups)
        schedule()
    }

    /// Apps that have made sound since launch, plus the ones with a saved volume.
    private func publish(_ groups: [String: [AudioProcess]]) {
        guard isOpen else { return }
        let listed = groups.keys.filter { lastPlayed[$0] != nil || settings[$0] != nil }
        let next = listed.map { id in
            let setting = settings[id] ?? Setting()
            return App(
                id: id, name: Self.displayName(id), icon: icon(for: id),
                volume: setting.volume, muted: setting.muted,
                playing: groups[id]?.contains(where: \.playing) ?? false
            )
        }
        // By name only: rows must not jump around while one is being dragged.
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        apps = next
    }

    private func schedule() {
        let interval: TimeInterval? = isOpen ? 1 : (taps.isEmpty ? nil : 3)
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = interval.map { seconds in
            Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { _ in
                MainActor.assumeIsolated { AppMixer.shared.refresh() }
            }
        }
    }

    /// Hears about an app starting to play right away, instead of on the next timer tick.
    private func watch(_ objects: [AudioObjectID]) {
        guard let listener else { return }
        for object in objects where !watched.contains(object) {
            var address = Self.address(kAudioProcessPropertyIsRunningOutput)
            AudioObjectAddPropertyListenerBlock(object, &address, .main, listener)
        }
        watched = Set(objects)
    }

    private func icon(for id: String) -> NSImage {
        if let cached = icons[id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: id)
        icons[id] = image
        return image
    }

    private static func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: Permission ("System Audio Recording")

    private enum Permission { case granted, denied, unknown }

    /// A tap without this permission delivers silence, which would mute the app instead of
    /// turning it down, so nothing is tapped until it is granted.
    private func allowed() -> Bool {
        let status = Self.permission()
        permissionDenied = status == .denied
        if status == .unknown, !requestingPermission {
            requestingPermission = true
            Self.requestPermission()
        }
        return status == .granted
    }

    func permissionAnswered() {
        requestingPermission = false
        refresh()
    }

    func openPermissionSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated private static let tcc = "/System/Library/PrivateFrameworks/TCC.framework/TCC"

    private static func permission() -> Permission {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
        guard let handle = dlopen(tcc, RTLD_NOW), let symbol = dlsym(handle, "TCCAccessPreflight") else { return .granted }
        switch unsafeBitCast(symbol, to: Preflight.self)("kTCCServiceAudioCapture" as CFString, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Off the main actor: the answer arrives on a TCC thread.
    nonisolated private static func requestPermission() {
        typealias Request = @convention(c) (CFString, CFDictionary?, @convention(block) @Sendable (Bool) -> Void) -> Void
        guard let handle = dlopen(tcc, RTLD_NOW), let symbol = dlsym(handle, "TCCAccessRequest") else { return }
        unsafeBitCast(symbol, to: Request.self)("kTCCServiceAudioCapture" as CFString, nil) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { AppMixer.shared.permissionAnswered() }
            }
        }
    }

    // MARK: Processes

    struct AudioProcess {
        let object: AudioObjectID
        let app: String
        let playing: Bool
        let device: AudioObjectID?
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var address = address(selector)
        var value: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func audioProcesses() -> [AudioProcess] {
        let own = getpid()
        return objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid = number(object, kAudioProcessPropertyPID), pid > 0, pid != own else { return nil }
            let responsible = gfy_responsible_pid(pid)
            guard let app = appKey(ownPath: path(of: pid),
                                   responsiblePath: responsible > 0 && responsible != pid ? path(of: responsible) : nil)
            else { return nil }
            return AudioProcess(
                object: object, app: app,
                playing: number(object, kAudioProcessPropertyIsRunningOutput) ?? 0 != 0,
                device: Self.objects(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput).first
            )
        }
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
        return length > 0 ? String(decoding: buffer.prefix(length), as: UTF8.self) : nil
    }

    /// The app a process belongs to: the outermost `.app` it runs from, so helpers count as their
    /// app. Only a process outside any app (Safari's WebKit service) counts as whoever is
    /// responsible for it. The other way round, a Roblox Studio window opened by another app would
    /// count as that app and ignore Roblox's slider.
    /// nil for daemons and system agents, which are not offered in the mixer.
    nonisolated static func appKey(ownPath: String?, responsiblePath: String?) -> String? {
        func bundle(_ path: String?) -> String? {
            guard let path else { return nil }
            var result = ""
            for component in path.split(separator: "/") {
                result += "/" + component
                if component.hasSuffix(".app") { return result.hasPrefix("/System/Library/") ? nil : result }
            }
            return nil
        }
        return bundle(ownPath) ?? bundle(responsiblePath)
    }
}

/// One app's tap and, while it is playing, the aggregate device that replays it.
final class AppTap {
    /// Devices created by the mixer. `gfy_audio_is_mixer_device` hides them from the device lists.
    static let deviceUIDPrefix = "app.glanceify.Glanceify.mixer."

    private let description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var outputUID: String?
    private var processes: [AudioObjectID]
    private let level: MixerLevel

    var gain: Float {
        get { level.target }
        set { level.target = newValue }
    }

    init?(processes: [AudioObjectID], gain: Float) {
        self.processes = processes
        level = MixerLevel(gain)
        description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Glanceify mixer"
        description.uuid = UUID()
        description.isPrivate = true
        // Muted for as long as the tap exists, so an app that starts playing is never
        // heard at full volume while the playback side comes up.
        description.muteBehavior = .muted
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            Diagnostics.log("mixer: no se pudo crear el tap (\(status))")
            return nil
        }
    }

    /// Adds or removes processes without interrupting the sound.
    func update(processes next: [AudioObjectID]) -> Bool {
        guard next != processes else { return true }
        description.processes = next
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = Unmanaged.passUnretained(description)
        let status = AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: value)), &value)
        guard status == noErr else { return false }
        Diagnostics.log("mixer: tap actualizado, \(processes.count) -> \(next.count) procesos")
        processes = next
        return true
    }

    func startPlayback(on output: String) -> Bool {
        if procID != nil, outputUID == output { return true }
        stopPlayback()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceUIDKey: Self.deviceUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceNameKey: "Glanceify mixer",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID) == noErr else { return false }
        level.restart()
        guard AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil, Self.ioBlock(level)) == noErr, let procID else {
            stopPlayback()
            return false
        }
        useOnlyTapInput(procID)
        guard AudioDeviceStart(deviceID, procID) == noErr else {
            stopPlayback()
            return false
        }
        outputUID = output
        Diagnostics.log("mixer: reproduciendo en \(output)")
        return true
    }

    /// A headset with a microphone brings its input into the aggregate. Switching those streams
    /// off keeps the mic closed; only the tap (the last stream) is read.
    private func useOnlyTapInput(_ procID: AudioDeviceIOProcID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioHardwareIOProcStreamUsage>.size else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        let procPointer = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: procPointer, as: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        let count = Int(usage.pointee.mNumberStreams)
        guard count > 1, let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let flags = (raw + offset).assumingMemoryBound(to: UInt32.self)
        for index in 0..<count { flags[index] = index == count - 1 ? 1 : 0 }
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, raw)
    }

    func stopPlayback() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        procID = nil
        outputUID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
    }

    func invalidate() {
        stopPlayback()
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Built outside the main actor: Core Audio calls it on its real-time thread.
    nonisolated private static func ioBlock(_ level: MixerLevel) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in
            level.render(input: input, output: output)
        }
    }
}

/// The gain shared with the audio thread. A single aligned Float, written by the UI and read by
/// the renderer; `current` belongs to the renderer and ramps towards it to avoid clicks.
nonisolated final class MixerLevel: @unchecked Sendable {
    var target: Float
    private var current: Float

    init(_ gain: Float) {
        target = gain
        current = gain
    }

    func restart() { current = target }

    /// Copies the tapped stereo mix (the last input buffer; any before it are the device's own
    /// inputs) to the first two output channels, applying the gain.
    func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        var outputChannels = 0
        for buffer in outputs {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            outputChannels += Int(buffer.mNumberChannels)
        }
        guard inputs.count > 0 else { return }
        let source = inputs[inputs.count - 1]
        let sourceChannels = Int(source.mNumberChannels)
        guard sourceChannels > 0, let samples = source.mData?.assumingMemoryBound(to: Float32.self) else { return }
        let sourceFrames = Int(source.mDataByteSize) / (sourceChannels * MemoryLayout<Float32>.size)

        let start = current
        let end = target
        var channel = 0
        for buffer in outputs {
            let width = Int(buffer.mNumberChannels)
            defer { channel += width }
            guard width > 0, let out = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
            let frames = min(sourceFrames, Int(buffer.mDataByteSize) / (width * MemoryLayout<Float32>.size))
            guard frames > 0 else { continue }
            let step = (end - start) / Float(frames)
            for offset in 0..<width where channel + offset < 2 {
                let side = min(channel + offset, sourceChannels - 1)
                for frame in 0..<frames {
                    let base = frame * sourceChannels
                    // A mono output gets both sides.
                    let sample = outputChannels == 1 && sourceChannels > 1
                        ? (samples[base] + samples[base + 1]) * 0.5
                        : samples[base + side]
                    out[frame * width + offset] = sample * (start + step * Float(frame + 1))
                }
            }
        }
        current = end
    }
}
