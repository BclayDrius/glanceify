import Foundation
import AppKit
import os
import CBridge

/// Elapsed & total seconds rounded to whole seconds for lightweight UI scrubber updates.
nonisolated struct PlaybackTime: Equatable, Sendable {
    var elapsed: Int
    var duration: Int
}

/// Single controllable media source (browser tab or native player) shown in `MediaWidget`.
nonisolated struct MediaItem: Identifiable, Equatable, Sendable {
    let id: String
    var title: String
    var artist: String
    var source: String
    var isPlaying: Bool
    var volume: Double
    var isMuted: Bool
    var canControlVolume: Bool
    var isVideo: Bool
    var artworkKey: String?
    var videoID: String? = nil
}

/// Live media metadata, thumbnails, playback controls, lyrics, and per-tab / per-app volume
/// for up to five simultaneous sources stacked in `MediaWidget`.
@Observable
final class MediaStore {
    static let shared = MediaStore()
    nonisolated static let maxItems = 5

    private(set) var items: [MediaItem] = []
    private(set) var artworks: [String: NSImage] = [:]
    private(set) var bridgeConnected: Bool = false
    private(set) var lyricsByKey: [String: TrackLyrics] = [:]
    private(set) var activeLyricIndex: [String: Int] = [:]
    private(set) var playbackTimes: [String: PlaybackTime] = [:]
    /// Seconds the lyrics are shifted per track, set by hand when a source runs early or late.
    private(set) var lyricOffsets: [String: Double] = MediaStore.loadLyricOffsets()
    /// Small kana readings above kanji.
    var showFurigana: Bool = UserDefaults.standard.object(forKey: "media.lyrics.furigana") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showFurigana, forKey: "media.lyrics.furigana") }
    }
    /// English line under each lyric line.
    var showTranslation: Bool = UserDefaults.standard.object(forKey: "media.lyrics.translation") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showTranslation, forKey: "media.lyrics.translation") }
    }

    var title: String? { items.first?.title }
    var artist: String? { items.first.flatMap { $0.artist.isEmpty ? nil : $0.artist } }
    var sourceName: String? {
        if items.count > 1 { return "\(items.count)" }
        return items.first?.source
    }
    var artwork: NSImage? { items.first.flatMap { artwork(for: $0) } }
    var isPlaying: Bool { items.first?.isPlaying ?? false }
    var volume: Double { items.first?.volume ?? 1.0 }
    var isMuted: Bool { items.first?.isMuted ?? false }

    func artwork(for item: MediaItem) -> NSImage? {
        guard let key = item.artworkKey else { return nil }
        return artworks[key]
    }

    func lyrics(for item: MediaItem) -> TrackLyrics? {
        guard let entry = cachedLyrics(for: item), !entry.lines.isEmpty else { return nil }
        return entry
    }

    /// The video this item is known to be playing, when its own captions can be read.
    private func exactVideoID(for item: MediaItem) -> String? {
        guard let vid = item.videoID, !vid.isEmpty, !inexactVideoIDs.contains(vid),
              item.source.lowercased().contains("youtube") else { return nil }
        return vid
    }

    /// Cached lyrics for the item. A YouTube video only takes an entry built from its own
    /// captions: one found by searching the title (often another language, or a translation)
    /// would otherwise stand in for the video's original-language subtitles.
    private func cachedLyrics(for item: MediaItem) -> TrackLyrics? {
        let exact = exactVideoID(for: item)
        let keys = [Self.lyricsKey(for: item), Self.trackLyricsKey(title: item.title, artist: item.artist)]
        for key in keys {
            guard let entry = lyricsByKey[key] else { continue }
            if let exact, entry.checkedVideoID != exact { continue }
            return entry
        }
        return nil
    }

    func activeLineIndex(for item: MediaItem) -> Int? {
        activeLyricIndex[item.id]
    }

    /// Playback position right now, to the frame: the last reported position carried forward by
    /// the clock. Not observed, so a view that reads it must redraw on its own (`TimelineView`).
    func preciseElapsed(for item: MediaItem, at date: Date = Date()) -> Double {
        currentElapsed(for: item.id, now: date)
    }

    /// Position on the lyrics' own timeline: playback position plus the per-track correction.
    func lyricClock(for item: MediaItem, at date: Date = Date()) -> Double {
        currentElapsed(for: item.id, now: date) + lyricOffset(for: item)
    }

    /// True when the position is carried by the clock instead of read from the player: a browser
    /// tab without the bridge extension reports its title and play state, not where it is.
    func positionIsEstimated(for item: MediaItem) -> Bool {
        switch itemBackends[item.id] {
        case .firefoxTab, .chromeTab, .safariTab, .mediaRemote:
            return true
        case .bridge, .spotify, .music, .none:
            return false
        }
    }

    /// The bridge package Firefox Developer Edition / Nightly can install, when one is running.
    var firefoxBridgeInstaller: (package: URL, browser: URL)? {
        let package = AppPaths.supportDir.appendingPathComponent("extension/glanceify-bridge.xpi")
        guard FileManager.default.fileExists(atPath: package.path) else { return nil }
        let unsignedFriendly = ["org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            unsignedFriendly.contains($0.bundleIdentifier ?? "")
        }), let url = app.bundleURL else { return nil }
        return (package, url)
    }

    func installFirefoxBridge() {
        guard let installer = firefoxBridgeInstaller else { return }
        NSWorkspace.shared.open([installer.package], withApplicationAt: installer.browser, configuration: NSWorkspace.OpenConfiguration())
    }

    func lyricOffset(for item: MediaItem) -> Double {
        lyricOffsets[Self.lyricsKey(for: item)] ?? 0
    }

    /// Positive values bring the lyrics forward (they were late); zero clears the correction.
    func nudgeLyricOffset(for item: MediaItem, by delta: Double) {
        let key = Self.lyricsKey(for: item)
        let next = delta == 0 ? 0 : min(max((lyricOffsets[key] ?? 0) + delta, -30), 30)
        if abs(next) < 0.01 {
            lyricOffsets.removeValue(forKey: key)
        } else {
            lyricOffsets[key] = (next * 100).rounded() / 100
        }
        if lyricOffsets.count > 200 {
            lyricOffsets = Dictionary(uniqueKeysWithValues: Array(lyricOffsets.suffix(150)))
        }
        UserDefaults.standard.set(lyricOffsets, forKey: "media.lyrics.offsets")
        updatePlaybackProgress()
    }

    private static func loadLyricOffsets() -> [String: Double] {
        (UserDefaults.standard.dictionary(forKey: "media.lyrics.offsets") as? [String: Double]) ?? [:]
    }

    func playbackTime(for item: MediaItem) -> (elapsed: Double, duration: Double) {
        if let t = playbackTimes[item.id] {
            return (Double(t.elapsed), Double(t.duration))
        }
        return (0, 0)
    }

    var musicIntensity: Double {
        let playing = items.filter(\.isPlaying)
        guard !playing.isEmpty else { return 0 }
        let peak = playing.map { $0.isMuted ? 0.14 : max(0.22, $0.volume) }.max() ?? 0.5
        return min(max(peak, 0), 1)
    }

    var musicCadence: Double {
        guard let primary = items.first(where: \.isPlaying),
              let trackLyrics = lyrics(for: primary),
              trackLyrics.duration > 12,
              trackLyrics.lines.count >= 4 else { return 1.0 }
        let linesPerSec = Double(trackLyrics.lines.count) / trackLyrics.duration
        return min(max(linesPerSec / 0.28, 0.72), 1.48)
    }

    var primaryPlayingTrackKey: String? {
        items.first(where: \.isPlaying).map { Self.lyricsKey(for: $0) }
    }

    @ObservationIgnored var onMusicActivityChange: (() -> Void)?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var timerInterval: TimeInterval = 8.0
    @ObservationIgnored private var lyricTimer: Timer?
    @ObservationIgnored private var lyricTimerInterval: TimeInterval = 0
    @ObservationIgnored private var lineBoundaryTimer: Timer?
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "app.glanceify.Glanceify.media", qos: .utility)

    @ObservationIgnored private let prober = BrowserTabProber()
    @ObservationIgnored private lazy var bridgeServer = MediaBridgeServer { tabId, incoming in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let store = MediaStore.shared
                store.bridgeStates[tabId] = incoming
                store.bridgeConnected = true
                if store.isActive && !store.probeInFlight {
                    store.applyProbeResult(ProbeOutput(candidates: [], chromeTabs: nil, safariTabs: nil), cacheOnly: true)
                }
            }
        }
    }

    @ObservationIgnored private var loadingArtworkKeys: Set<String> = []
    @ObservationIgnored private var lyricsInFlightKeys: Set<String> = []
    @ObservationIgnored private var playbackAnchors: [String: PlaybackAnchor] = [:]
    @ObservationIgnored private var translationInFlight: Set<String> = []
    /// Video ids found by searching a title: good for artwork, not for that video's captions.
    @ObservationIgnored private var inexactVideoIDs: Set<String> = []
    @ObservationIgnored private var lastNotifiedMusicState: (playing: Bool, trackKey: String?, intensity: Double, cadence: Double)?
    @ObservationIgnored private var manualSeek: [String: (seconds: Double, at: Date)] = [:]
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var forceSlowAppProbe = false
    @ObservationIgnored private var forceBrowserReprobe = false

    @ObservationIgnored private let youtubeInfoInFlightLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    @ObservationIgnored private let showArtLock = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])
    @ObservationIgnored private let showArtInFlightLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    @ObservationIgnored private var bridgeStates: [String: BridgeState] = [:]
    @ObservationIgnored private var itemBackends: [String: ItemBackend] = [:]
    @ObservationIgnored private var manualVolume: [String: (volume: Double, muted: Bool, at: Date)] = [:]
    @ObservationIgnored private var manualPlayState: [String: (playing: Bool, at: Date)] = [:]
    @ObservationIgnored private var cachedChromeTabs: [BrowserTabCandidate] = []
    @ObservationIgnored private var cachedSafariTabs: [BrowserTabCandidate] = []
    @ObservationIgnored private var cachedSpotify: ResolvedCandidate?
    @ObservationIgnored private var cachedMusic: ResolvedCandidate?
    @ObservationIgnored private var probeInFlight = false

    private struct PlaybackAnchor {
        var trackKey: String
        var elapsed: Double
        var duration: Double
        var updatedAt: Date
        var isPlaying: Bool
        var rate: Double = 1
    }

    private struct ReportedPosition {
        var elapsed: Double
        var duration: Double
        var domLyrics: String?
        /// When `elapsed` was true; a report read later has to be carried forward to now.
        var at: Date
        var rate: Double = 1
        /// Read straight from the player (browser bridge), as opposed to estimated.
        var isExact: Bool = false
    }

    private enum ItemBackend {
        case bridge(tabId: String)
        case spotify
        case music
        case firefoxTab
        case chromeTab(windowIndex: Int, tabIndex: Int, url: String)
        case safariTab(windowIndex: Int, tabIndex: Int, url: String)
        case mediaRemote
    }

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        if Demo.isOn {
            items = [DemoData.mediaItem]
            artworks["demo-art"] = DemoData.artwork
            playbackTimes["demo-media"] = PlaybackTime(elapsed: 74, duration: 214)
            return
        }
        let extDir = AppPaths.supportDir.appendingPathComponent("extension", isDirectory: true)
        bridgeServer.writeAssets(to: extDir)
        if isActive {
            bridgeServer.start()
        }
        NowPlayingScriptProbe.shared.setEnabled(isActive) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = MediaStore.shared
                    guard store.isActive else { return }
                    store.refresh()
                }
            }
        }
        gfy_media_register_notifications {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = MediaStore.shared
                    guard store.isActive else { return }
                    store.refresh()
                }
            }
        }
        refresh()
        scheduleTimer()
    }

    func setActive(_ active: Bool) {
        if Demo.isOn { isActive = active; return }
        guard isActive != active else { return }
        isActive = active
        if active {
            if started {
                bridgeServer.start()
                NowPlayingScriptProbe.shared.setEnabled(true)
                refresh()
                scheduleTimer()
                reconcileLyricTimer()
            }
        } else {
            bridgeServer.stop()
            NowPlayingScriptProbe.shared.setEnabled(false)
            timer?.invalidate()
            timer = nil
            lyricTimer?.invalidate()
            lyricTimer = nil
            lineBoundaryTimer?.invalidate()
            lineBoundaryTimer = nil
        }
    }

    func refreshTimerForEco() {
        if isActive && started {
            scheduleTimer()
        }
    }

    private func desiredTimerInterval() -> TimeInterval {
        let playing = items.contains(where: \.isPlaying)
        let eco = AppState.shared.ecoMode
        let base = playing ? (eco ? 8.0 : 4.0) : (eco ? 16.0 : 8.0)
        return AppState.shared.ambient ? base * 3 : base
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = nil
        guard isActive else { return }
        let interval = desiredTimerInterval()
        timerInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                MediaStore.shared.refresh()
            }
        }
        timer.tolerance = interval * 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func reconcileTimerInterval() {
        guard isActive else { return }
        let desired = desiredTimerInterval()
        if abs(desired - timerInterval) > 0.5 || timer == nil {
            scheduleTimer()
        }
    }

    // MARK: - Per-Item & Default Controls

    func togglePlayPause() {
        guard let first = items.first else { return }
        togglePlayPause(id: first.id)
    }

    func togglePlayPause(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let nextPlaying = !items[idx].isPlaying
        items[idx].isPlaying = nextPlaying
        manualPlayState[id] = (nextPlaying, Date())

        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "toggle", tabId: tabId), forTab: tabId)
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to playpause")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to playpause")
        case .chromeTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{if(e.paused)e.play();else e.pause();});"
            runBrowserTabJS(app: "Google Chrome", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
        case .safariTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{if(e.paused)e.play();else e.pause();});"
            runBrowserTabJS(app: "Safari", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
        case .firefoxTab, .mediaRemote, .none:
            _ = gfy_media_send_command(2) // MRMediaRemoteSendCommand TogglePlayPause
        }
        if var anchor = playbackAnchors[id] {
            anchor.elapsed = currentElapsed(for: id, now: Date())
            anchor.updatedAt = Date()
            anchor.isPlaying = nextPlaying
            playbackAnchors[id] = anchor
        }
        reconcileLyricTimer()
        notifyMusicActivityIfNeeded()
    }

    func nextTrack() {
        guard let first = items.first else { return }
        nextTrack(id: first.id)
    }

    func nextTrack(id: String) {
        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "next", tabId: tabId), forTab: tabId)
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to next track")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to next track")
        default:
            _ = gfy_media_send_command(4) // NextTrack
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated { MediaStore.shared.refresh() }
        }
    }

    func previousTrack() {
        guard let first = items.first else { return }
        previousTrack(id: first.id)
    }

    func previousTrack(id: String) {
        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "previous", tabId: tabId), forTab: tabId)
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to previous track")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to previous track")
        default:
            _ = gfy_media_send_command(5) // PreviousTrack
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MainActor.assumeIsolated { MediaStore.shared.refresh() }
        }
    }

    func seekToProgress(id: String, _ fraction: Double) {
        let clampedFrac = min(max(fraction, 0), 1)
        let dur = playbackAnchors[id]?.duration ?? playbackTimes[id].map { Double($0.duration) } ?? 0
        guard dur > 0 else { return }
        seek(id: id, to: clampedFrac * dur)
    }

    func seekBy(id: String, deltaSeconds: Double) {
        let now = Date()
        let current = currentElapsed(for: id, now: now)
        seek(id: id, to: current + deltaSeconds)
    }

    func seek(id: String, to seconds: Double) {
        let now = Date()
        let dur = playbackAnchors[id]?.duration ?? playbackTimes[id].map { Double($0.duration) } ?? 0
        let clamped = dur > 0 ? min(max(seconds, 0), dur) : max(seconds, 0)
        manualSeek[id] = (clamped, now)

        if var anchor = playbackAnchors[id] {
            anchor.elapsed = clamped
            anchor.updatedAt = now
            playbackAnchors[id] = anchor
        } else if let item = items.first(where: { $0.id == id }) {
            playbackAnchors[id] = PlaybackAnchor(trackKey: Self.lyricsKey(for: item), elapsed: clamped, duration: dur, updatedAt: now, isPlaying: item.isPlaying)
        }
        updatePlaybackProgress(now: now)

        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "seek", tabId: tabId, value: clamped), forTab: tabId, replacingType: "seek")
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to set player position to \(clamped)")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to set player position to \(clamped)")
        case .chromeTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{if(e.duration>0)e.currentTime=\(clamped);});"
            runBrowserTabJS(app: "Google Chrome", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
            _ = gfy_media_seek(clamped)
        case .safariTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{if(e.duration>0)e.currentTime=\(clamped);});"
            runBrowserTabJS(app: "Safari", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
            _ = gfy_media_seek(clamped)
        case .firefoxTab, .mediaRemote, .none:
            _ = gfy_media_seek(clamped)
        }
    }

    func setVolume(_ value: Double) {
        guard let first = items.first else { return }
        setVolume(id: first.id, value)
    }

    func setVolume(id: String, _ value: Double) {
        let clamped = min(max(value, 0), 1)
        let muted = clamped <= 0.001
        manualVolume[id] = (clamped, muted, Date())
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].volume = clamped
            items[idx].isMuted = muted
        }

        let pct = Int((clamped * 100).rounded())
        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "setVolume", tabId: tabId, value: clamped), forTab: tabId, replacingType: "setVolume")
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to set sound volume to \(pct)")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to set sound volume to \(pct)")
        case .chromeTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{e.volume=\(clamped);e.muted=\(muted ? "true" : "false");});"
            runBrowserTabJS(app: "Google Chrome", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
        case .safariTab(let wIdx, let tIdx, let url):
            let js = "document.querySelectorAll('video,audio').forEach(e=>{e.volume=\(clamped);e.muted=\(muted ? "true" : "false");});"
            runBrowserTabJS(app: "Safari", windowIndex: wIdx, tabIndex: tIdx, url: url, js: js)
        case .firefoxTab, .mediaRemote, .none:
            SystemControlsStore.shared.setVolume(clamped)
        }
        notifyMusicActivityIfNeeded()
    }

    func adjustVolume(by delta: Double) {
        guard let first = items.first else { return }
        adjustVolume(id: first.id, by: delta)
    }

    func adjustVolume(id: String, by delta: Double) {
        let current = items.first(where: { $0.id == id })?.volume ?? 1.0
        setVolume(id: id, current + delta)
    }

    func toggleMute() {
        guard let first = items.first else { return }
        toggleMute(id: first.id)
    }

    func toggleMute(id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        if item.isMuted {
            let restore = item.volume > 0.05 ? item.volume : 0.65
            setVolume(id: id, restore)
            switch itemBackends[id] {
            case .firefoxTab, .mediaRemote:
                if SystemControlsStore.shared.isMuted {
                    SystemControlsStore.shared.toggleMute()
                }
            default:
                break
            }
            return
        }

        manualVolume[id] = (item.volume, true, Date())
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].isMuted = true
        }
        switch itemBackends[id] {
        case .bridge(let tabId):
            bridgeServer.enqueueCommand(BridgeCommand(type: "setMuted", tabId: tabId, muted: true), forTab: tabId)
        case .spotify:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Spotify\" to set sound volume to 0")
        case .music:
            forceSlowAppProbe = true
            AppleScriptRunner.runAsync("tell application \"Music\" to set sound volume to 0")
        case .chromeTab(let wIdx, let tIdx, let url):
            runBrowserTabJS(app: "Google Chrome", windowIndex: wIdx, tabIndex: tIdx, url: url, js: "document.querySelectorAll('video,audio').forEach(e=>{e.muted=true;});")
        case .safariTab(let wIdx, let tIdx, let url):
            runBrowserTabJS(app: "Safari", windowIndex: wIdx, tabIndex: tIdx, url: url, js: "document.querySelectorAll('video,audio').forEach(e=>{e.muted=true;});")
        case .firefoxTab, .mediaRemote, .none:
            if !SystemControlsStore.shared.isMuted {
                SystemControlsStore.shared.toggleMute()
            }
        }
        notifyMusicActivityIfNeeded()
    }

    private func runBrowserTabJS(app: String, windowIndex: Int, tabIndex: Int, url: String, js: String) {
        let escapedURL = AppleScriptRunner.escapeString(url)
        let invokeTarget = app == "Google Chrome"
            ? "execute targetTab javascript \"\(js)\""
            : "do JavaScript \"\(js)\" in targetTab"
        let invokeMatch = app == "Google Chrome"
            ? "execute t javascript \"\(js)\""
            : "do JavaScript \"\(js)\" in t"
        let script = """
        tell application "\(app)"
            try
                set targetTab to tab \(tabIndex) of window \(windowIndex)
                if (URL of targetTab) is "\(escapedURL)" then
                    \(invokeTarget)
                    return
                end if
            end try
            repeat with w in windows
                repeat with t in tabs of w
                    if (URL of t) is "\(escapedURL)" then
                        \(invokeMatch)
                        return
                    end if
                end repeat
            end repeat
        end tell
        """
        AppleScriptRunner.runAsync(script)
    }

    // MARK: - Refresh Pipeline

    private func refresh() {
        if Demo.isOn { return }
        let now = Date()
        bridgeStates = bridgeStates.filter { now.timeIntervalSince($0.value.updatedAt) < 12.0 }
        bridgeConnected = !bridgeStates.isEmpty

        guard !probeInFlight else {
            pendingRefresh = true
            applyProbeResult(ProbeOutput(candidates: [], chromeTabs: nil, safariTabs: nil), cacheOnly: true)
            return
        }
        probeInFlight = true
        tickCount += 1
        let currentTick = tickCount

        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(runningApps.compactMap(\.bundleIdentifier))
        let pidToApp: [pid_t: (bundleID: String, name: String)] = Dictionary(
            runningApps.compactMap { app in
                app.bundleIdentifier.map { (app.processIdentifier, ($0, app.localizedName ?? $0)) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let defaultSystemVol = SystemControlsStore.shared.volume
        let defaultSystemMuted = SystemControlsStore.shared.isMuted

        let checkSlowApps = currentTick % 6 == 1 || forceSlowAppProbe
        forceSlowAppProbe = false
        let reprobeBrowsers = forceBrowserReprobe
        forceBrowserReprobe = false
        let spotifyCache = runningBundleIDs.contains("com.spotify.client") ? cachedSpotify : nil
        let musicCache = runningBundleIDs.contains("com.apple.Music") ? cachedMusic : nil

        let chromeCache = cachedChromeTabs
        let safariCache = cachedSafariTabs
        let checkChrome = runningBundleIDs.contains("com.google.Chrome")
            && (currentTick % 5 == 1 || reprobeBrowsers || items.contains { $0.id.hasPrefix("chrome:") && $0.isPlaying })
        let checkSafari = runningBundleIDs.contains("com.apple.Safari")
            && (currentTick % 5 == 1 || reprobeBrowsers || items.contains { $0.id.hasPrefix("safari:") && $0.isPlaying })

        let prober = self.prober
        queue.async {
            let output = prober.probeAllOffMain(
                runningBundleIDs: runningBundleIDs,
                pidToApp: pidToApp,
                defaultSystemVol: defaultSystemVol,
                defaultSystemMuted: defaultSystemMuted,
                checkSlowApps: checkSlowApps,
                cachedSpotify: spotifyCache,
                cachedMusic: musicCache,
                checkChrome: checkChrome,
                cachedChrome: chromeCache,
                checkSafari: checkSafari,
                cachedSafari: safariCache
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = MediaStore.shared
                    store.probeInFlight = false
                    store.applyProbeResult(output, cacheOnly: false)
                    if store.pendingRefresh {
                        store.pendingRefresh = false
                        store.refresh()
                    }
                }
            }
        }
    }

    private func applyProbeResult(_ output: ProbeOutput, cacheOnly: Bool) {
        if !cacheOnly {
            if let chromeTabs = output.chromeTabs { cachedChromeTabs = chromeTabs }
            if let safariTabs = output.safariTabs { cachedSafariTabs = safariTabs }
            cachedSpotify = output.spotifyCandidate
            cachedMusic = output.musicCandidate
        }

        let now = Date()
        bridgeStates = bridgeStates.filter { now.timeIntervalSince($0.value.updatedAt) < 12.0 }
        bridgeConnected = !bridgeStates.isEmpty

        // Keep track of items merged in priority order: Bridge tabs -> Native apps -> Firefox -> Chrome -> Safari -> MediaRemote
        var merged: [MediaItem] = []
        var nextBackends: [String: ItemBackend] = [:]
        var seenCanonicalURLs: Set<String> = []
        var seenTitleSources: Set<String> = []
        var reportedPositions: [String: ReportedPosition] = [:]

        // First add live bridge states (sorted: playing first, most recently updated next)
        let sortedBridge = bridgeStates.values.sorted { lhs, rhs in
            if lhs.playing != rhs.playing { return lhs.playing && !rhs.playing }
            return lhs.updatedAt > rhs.updatedAt
        }
        for bridge in sortedBridge where !bridge.title.isEmpty {
            let id = "bridge:\(bridge.tabId)"
            let vid: String? = bridge.videoID.isEmpty ? BrowserTabProber.extractYouTubeID(from: bridge.url) : bridge.videoID
            var title = bridge.title
            var artist = bridge.artist
            var isVideo = bridge.isVideo
            var duration = bridge.duration

            if isVideo {
                if let vid, !vid.isEmpty, BrowserTabProber.isClassifiableYouTubeURL(bridge.url) {
                    switch prober.youtubeProbeEntry(for: vid) {
                    case .resolved(let info):
                        guard info.isMusic else { continue }
                        isVideo = false
                        if !info.title.isEmpty { title = info.title }
                        if !info.artist.isEmpty { artist = info.artist }
                        if duration <= 0 && info.duration > 0 { duration = info.duration }
                    case .failed(let at):
                        if now.timeIntervalSince(at) >= 20.0 {
                            fetchYouTubeVideoInfoAsync(videoID: vid)
                        }
                        guard BrowserTabProber.isYouTubeMusicPlaylistURL(bridge.url) else { continue }
                        isVideo = false
                    case nil:
                        fetchYouTubeVideoInfoAsync(videoID: vid)
                        continue
                    }
                } else {
                    continue
                }
            } else if let vid, !vid.isEmpty, prober.needsYouTubeInfoFetch(for: vid, now: now) {
                fetchYouTubeVideoInfoAsync(videoID: vid)
            }

            let artURL = bridge.artworkURL.isEmpty ? nil : bridge.artworkURL
            let artKey = artURL.map { "url:\($0)" }
            if let canon = bridge.url.isEmpty ? nil : BrowserTabProber.canonicalURL(bridge.url) {
                seenCanonicalURLs.insert(canon)
            }
            seenTitleSources.insert("\(bridge.source.lowercased())|\(title.lowercased())")

            var vol = bridge.volume
            var muted = bridge.muted
            if let override = manualVolume[id], now.timeIntervalSince(override.at) < 1.5 {
                vol = override.volume
                muted = override.muted
            }
            var playing = bridge.playing
            if let pOverride = manualPlayState[id], now.timeIntervalSince(pOverride.at) < 2.0 {
                playing = pOverride.playing
            }

            let item = MediaItem(
                id: id,
                title: title,
                artist: artist,
                source: bridge.source.isEmpty ? loc("Browser", "Navegador") : bridge.source,
                isPlaying: playing,
                volume: vol,
                isMuted: muted,
                canControlVolume: true,
                isVideo: isVideo,
                artworkKey: artKey,
                videoID: vid
            )
            merged.append(item)
            nextBackends[id] = .bridge(tabId: bridge.tabId)
            reportedPositions[id] = ReportedPosition(
                elapsed: bridge.currentTime,
                duration: duration,
                domLyrics: bridge.domLyrics.isEmpty ? nil : bridge.domLyrics,
                at: bridge.updatedAt,
                rate: bridge.rate,
                isExact: true
            )
            if let artKey, let artURL {
                ensureArtworkLoaded(key: artKey, urlString: artURL)
            }
        }

        if !cacheOnly {
            for vid in output.pendingYouTubeIDs {
                fetchYouTubeVideoInfoAsync(videoID: vid)
            }
            for cand in output.candidates {
                guard !cand.item.isVideo else { continue }
                if let canon = cand.canonicalURL, seenCanonicalURLs.contains(canon) { continue }
                let tsKey = "\(cand.item.source.lowercased())|\(cand.item.title.lowercased())"
                if seenTitleSources.contains(tsKey) { continue }
                if Self.duplicatesBridgeItem(cand.item, kind: cand.kind, bridgeItems: merged) {
                    continue
                }
                if let canon = cand.canonicalURL { seenCanonicalURLs.insert(canon) }
                seenTitleSources.insert(tsKey)

                var item = cand.item
                if let override = manualVolume[item.id], now.timeIntervalSince(override.at) < 2.0 {
                    item.volume = override.volume
                    item.isMuted = override.muted
                }
                if let pOverride = manualPlayState[item.id], now.timeIntervalSince(pOverride.at) < 4.0 {
                    item.isPlaying = pOverride.playing
                }

                // Upgrade artwork key if show poster lookup already resolved
                if let showQuery = cand.showQuery, let key = item.artworkKey {
                    let cached = showArtLock.withLock { $0[showQuery] }
                    if case .some(let maybeURL) = cached, let url = maybeURL {
                        ensureArtworkLoaded(key: key, urlString: url)
                    } else if cached == nil {
                        fetchShowPosterAsync(query: showQuery, artKey: key)
                    }
                } else if let artKey = item.artworkKey, let artData = cand.artworkData, artworks[artKey] == nil {
                    if let img = NSImage(data: artData) {
                        if artworks.count > 40 {
                            let activeKeys = Set(merged.compactMap(\.artworkKey))
                            artworks = artworks.filter { activeKeys.contains($0.key) }
                        }
                        artworks[artKey] = img
                    }
                } else if let artKey = item.artworkKey, let artURL = cand.artworkURL {
                    ensureArtworkLoaded(key: artKey, urlString: artURL)
                }

                // Also kick off non-blocking YouTube player enrichment if applicable
                if let vid = item.videoID, prober.needsYouTubeInfoFetch(for: vid, now: now) {
                    fetchYouTubeVideoInfoAsync(videoID: vid)
                }

                merged.append(item)
                reportedPositions[item.id] = ReportedPosition(elapsed: cand.elapsed, duration: cand.duration, domLyrics: nil, at: now)
                switch cand.kind {
                case .spotify:
                    nextBackends[item.id] = .spotify
                case .music:
                    nextBackends[item.id] = .music
                case .firefoxTab:
                    nextBackends[item.id] = .firefoxTab
                case .chromeTab(let wIdx, let tIdx, let url):
                    nextBackends[item.id] = .chromeTab(windowIndex: wIdx, tabIndex: tIdx, url: url)
                case .safariTab(let wIdx, let tIdx, let url):
                    nextBackends[item.id] = .safariTab(windowIndex: wIdx, tabIndex: tIdx, url: url)
                case .mediaRemote:
                    nextBackends[item.id] = .mediaRemote
                }
            }
        } else {
            // Retain non-bridge items while another probe is in flight
            for existing in items where !existing.id.hasPrefix("bridge:") {
                if !merged.contains(where: { $0.id == existing.id }) {
                    merged.append(existing)
                    if let backend = itemBackends[existing.id] {
                        nextBackends[existing.id] = backend
                    }
                }
            }
        }

        // Order: currently playing first (preserving priority order among ties), up to 5 max
        let ordered = merged.enumerated().sorted { lhs, rhs in
            if lhs.element.isPlaying != rhs.element.isPlaying {
                return lhs.element.isPlaying && !rhs.element.isPlaying
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
        let limited = Array(ordered.prefix(Self.maxItems))
        let keepIds = Set(limited.map(\.id))
        itemBackends = nextBackends.filter { keepIds.contains($0.key) }

        if limited != items {
            items = limited
        }

        updatePlaybackAnchorsAndLyrics(for: limited, reported: reportedPositions, now: now)
        updatePlaybackProgress(now: now)
        reconcileLyricTimer()
        reconcileTimerInterval()
        notifyMusicActivityIfNeeded()
    }

    /// A browser tab or system now-playing entry that the bridge extension already reports.
    /// The bridge reads the tab itself (exact position, the tab's own volume), so the guessed
    /// copy is dropped. Titles alone are not enough: the system gets YouTube's own metadata
    /// ("Signal (feat. Such)", "rejection - Topic") while the bridge may show the cleaned one.
    nonisolated static func duplicatesBridgeItem(
        _ item: MediaItem,
        kind: ResolvedCandidate.Kind,
        bridgeItems: [MediaItem]
    ) -> Bool {
        switch kind {
        case .spotify, .music:
            return false
        case .firefoxTab, .chromeTab, .safariTab, .mediaRemote:
            break
        }
        let bridges = bridgeItems.filter { $0.id.hasPrefix("bridge:") }
        guard !bridges.isEmpty else { return false }
        return bridges.contains { bridge in
            if let a = bridge.videoID, let b = item.videoID, !a.isEmpty, a == b { return true }
            if strictSameTrack(bridge.title, item.title) { return true }
            if !bridge.artist.isEmpty, strictSameTrack("\(bridge.artist) \(bridge.title)", item.title) { return true }
            let cleanedBridge = cleanTrackMetadata(title: bridge.title, artist: bridge.artist).title
            let cleanedItem = cleanTrackMetadata(title: item.title, artist: item.artist).title
            return strictSameTrack(cleanedBridge, cleanedItem)
        }
    }

    // MARK: - Artwork & Metadata Fetching (Non-Blocking)

    private func ensureArtworkLoaded(key: String, urlString: String) {
        guard artworks[key] == nil,
              !loadingArtworkKeys.contains(key),
              let url = URL(string: urlString) else { return }
        loadingArtworkKeys.insert(key)
        var request = URLRequest(url: url, timeoutInterval: 4.0)
        request.cachePolicy = .returnCacheDataElseLoad
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let loadedData = data
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let store = MediaStore.shared
                    store.loadingArtworkKeys.remove(key)
                    guard let loadedData, let image = NSImage(data: loadedData) else { return }
                    if store.artworks.count > 40 {
                        let activeKeys = Set(store.items.compactMap(\.artworkKey))
                        store.artworks = store.artworks.filter { activeKeys.contains($0.key) }
                    }
                    store.artworks[key] = image
                }
            }
        }.resume()
    }

    private func fetchYouTubeVideoInfoAsync(videoID: String) {
        let inFlightLock = youtubeInfoInFlightLock
        let shouldStart = inFlightLock.withLock { inFlight -> Bool in
            if inFlight.contains(videoID) { return false }
            inFlight.insert(videoID)
            return true
        }
        guard shouldStart,
              let url = URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return
        }
        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241118.01.00"
                ]
            ],
            "videoId": videoID
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            _ = inFlightLock.withLock { $0.remove(videoID) }
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 4.0)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let prober = self.prober
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer {
                _ = inFlightLock.withLock { $0.remove(videoID) }
            }
            if let data, let info = BrowserTabProber.parseYouTubePlayerResponse(data, videoID: videoID) {
                prober.youtubeInfoLock.withLock { cache in
                    if cache.count > 96 { cache.removeAll() }
                    cache[videoID] = .resolved(info)
                }
                if info.isMusic {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let store = MediaStore.shared
                            guard store.isActive else { return }
                            store.forceBrowserReprobe = true
                            store.refresh()
                        }
                    }
                }
            } else {
                prober.youtubeInfoLock.withLock { cache in
                    if cache.count > 96 { cache.removeAll() }
                    cache[videoID] = .failed(at: Date())
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let store = MediaStore.shared
                        guard store.isActive else { return }
                        store.forceBrowserReprobe = true
                        store.refresh()
                    }
                }
            }
        }.resume()
    }

    private func fetchShowPosterAsync(query: String, artKey: String) {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        let shouldStart = showArtInFlightLock.withLock { inFlight -> Bool in
            if inFlight.contains(normalized) { return false }
            inFlight.insert(normalized)
            return true
        }
        guard shouldStart,
              let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=tvSeason,movie&limit=3") else {
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 3.5)
        request.cachePolicy = .returnCacheDataElseLoad
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self else { return }
            defer {
                _ = self.showArtInFlightLock.withLock { $0.remove(normalized) }
            }
            var foundURL: String? = nil
            if let data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let results = obj["results"] as? [[String: Any]] {
                for r in results {
                    if let art100 = r["artworkUrl100"] as? String {
                        foundURL = art100.replacingOccurrences(of: "100x100bb", with: "300x300bb")
                        break
                    }
                }
            }
            let resolvedURL = foundURL
            self.showArtLock.withLock { cache in
                if cache.count > 48 { cache.removeAll() }
                cache[normalized] = resolvedURL
            }
            if let resolvedURL {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        MediaStore.shared.ensureArtworkLoaded(key: artKey, urlString: resolvedURL)
                    }
                }
            }
        }.resume()
    }

    // MARK: - Playback Anchors & Lyrics Sync

    private func updatePlaybackAnchorsAndLyrics(
        for activeItems: [MediaItem],
        reported: [String: ReportedPosition],
        now: Date
    ) {
        let oldAnchors = playbackAnchors
        let keepIds = Set(activeItems.map(\.id))
        var nextAnchors: [String: PlaybackAnchor] = [:]
        activeLyricIndex = activeLyricIndex.filter { keepIds.contains($0.key) }
        playbackTimes = playbackTimes.filter { keepIds.contains($0.key) }

        for item in activeItems {
            let trackKey = Self.lyricsKey(for: item)
            let altKey = Self.trackLyricsKey(title: item.title, artist: item.artist)
            let rep = reported[item.id]
            let cachedLyrics = cachedLyrics(for: item)
            let lyricsDuration = cachedLyrics?.duration ?? 0
            let knownDuration = max(rep?.duration ?? 0, lyricsDuration)
            let rate = rep.map { $0.rate > 0.05 ? $0.rate : 1 } ?? 1

            // A report says where playback was at `rep.at`; by now it has moved on.
            var reportedNow: Double?
            if let rep, rep.elapsed > 0.05 {
                let age = max(0, now.timeIntervalSince(rep.at))
                reportedNow = rep.elapsed + (item.isPlaying ? age * rate : 0)
            }

            let carried = oldAnchors[item.id]
                ?? oldAnchors.values.first(where: { $0.trackKey == trackKey || $0.trackKey == altKey })

            if let seek = manualSeek[item.id], now.timeIntervalSince(seek.at) < 2.2 {
                var elapsed = seek.seconds + (item.isPlaying ? max(0, now.timeIntervalSince(seek.at)) * rate : 0)
                let finalDur = max(carried?.duration ?? 0, knownDuration)
                if finalDur > 0 && elapsed > finalDur { elapsed = finalDur }
                nextAnchors[item.id] = PlaybackAnchor(trackKey: trackKey, elapsed: elapsed, duration: finalDur, updatedAt: now, isPlaying: item.isPlaying, rate: rate)
            } else if let existing = carried, (existing.trackKey == trackKey || existing.trackKey == altKey) {
                var elapsed = existing.elapsed
                if existing.isPlaying {
                    elapsed += max(0, now.timeIntervalSince(existing.updatedAt)) * existing.rate
                }
                if let reportedNow, let rep {
                    // The player's own clock is trusted to the tenth; estimates only correct real drift.
                    let tolerance = rep.isExact ? 0.08 : 0.35
                    if existing.elapsed <= 0.1 || abs(reportedNow - elapsed) > tolerance {
                        elapsed = reportedNow
                    }
                }
                let finalDur = max(existing.duration, knownDuration)
                if finalDur > 0 && elapsed > finalDur { elapsed = finalDur }
                nextAnchors[item.id] = PlaybackAnchor(trackKey: trackKey, elapsed: elapsed, duration: finalDur, updatedAt: now, isPlaying: item.isPlaying, rate: rate)
            } else {
                let startElapsed = max(0, reportedNow ?? 0)
                nextAnchors[item.id] = PlaybackAnchor(trackKey: trackKey, elapsed: startElapsed, duration: knownDuration, updatedAt: now, isPlaying: item.isPlaying, rate: rate)
            }

            if Self.supportsLyrics(item) {
                ensureLyricsLoaded(for: item, knownDuration: knownDuration, domLyrics: rep?.domLyrics)
            }
        }
        playbackAnchors = nextAnchors
    }

    private func currentElapsed(for id: String, now: Date) -> Double {
        guard let anchor = playbackAnchors[id] else { return 0 }
        var elapsed = anchor.elapsed
        if anchor.isPlaying {
            elapsed += max(0, now.timeIntervalSince(anchor.updatedAt)) * anchor.rate
        }
        if anchor.duration > 0 && elapsed > anchor.duration {
            elapsed = anchor.duration
        }
        return max(0, elapsed)
    }

    private func updatePlaybackProgress(now: Date = Date()) {
        for item in items {
            let elapsed = currentElapsed(for: item.id, now: now)
            let duration = playbackAnchors[item.id]?.duration ?? 0
            let roundedTime = PlaybackTime(elapsed: Int(elapsed.rounded(.down)), duration: Int(duration.rounded()))
            if playbackTimes[item.id] != roundedTime {
                playbackTimes[item.id] = roundedTime
            }

            guard let trackLyrics = lyrics(for: item) else {
                if activeLyricIndex[item.id] != nil {
                    activeLyricIndex.removeValue(forKey: item.id)
                }
                continue
            }
            let nextIdx = trackLyrics.activeIndex(at: elapsed + (lyricOffsets[Self.lyricsKey(for: item)] ?? 0))
            if activeLyricIndex[item.id] != nextIdx {
                activeLyricIndex[item.id] = nextIdx
            }
        }
        scheduleLineBoundary(now: now)
    }

    /// Wakes up exactly when the next lyric line is due, so lines change on the beat instead of
    /// on the next half-second tick.
    private func scheduleLineBoundary(now: Date) {
        lineBoundaryTimer?.invalidate()
        lineBoundaryTimer = nil
        guard isActive else { return }
        var soonest = Double.infinity
        for item in items where item.isPlaying {
            guard let trackLyrics = lyrics(for: item), trackLyrics.isSynced,
                  let anchor = playbackAnchors[item.id] else { continue }
            let clock = currentElapsed(for: item.id, now: now) + (lyricOffsets[Self.lyricsKey(for: item)] ?? 0)
            guard let due = trackLyrics.lines.first(where: { ($0.time ?? -1) - TrackLyrics.leadIn > clock })?.time else { continue }
            soonest = min(soonest, (due - TrackLyrics.leadIn - clock) / max(anchor.rate, 0.1))
        }
        // Anything further away is picked up by the regular tick, which calls back in here.
        guard soonest < 1.5 else { return }
        let timer = Timer(timeInterval: max(0.01, soonest + 0.004), repeats: false) { _ in
            MainActor.assumeIsolated {
                MediaStore.shared.updatePlaybackProgress()
            }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        lineBoundaryTimer = timer
    }

    private func reconcileLyricTimer() {
        guard isActive && items.contains(where: \.isPlaying) else {
            lyricTimer?.invalidate()
            lyricTimer = nil
            lyricTimerInterval = 0
            return
        }
        let hasLyrics = items.contains { $0.isPlaying && lyrics(for: $0) != nil }
        let desired: TimeInterval = hasLyrics ? 0.5 : 1.0
        guard lyricTimer == nil || abs(desired - lyricTimerInterval) > 0.1 else { return }
        lyricTimer?.invalidate()
        lyricTimerInterval = desired
        let t = Timer(timeInterval: desired, repeats: true) { _ in
            MainActor.assumeIsolated {
                MediaStore.shared.updatePlaybackProgress()
            }
        }
        t.tolerance = desired * 0.25
        RunLoop.main.add(t, forMode: .common)
        lyricTimer = t
    }

    private func notifyMusicActivityIfNeeded() {
        let playing = items.contains(where: \.isPlaying)
        let trackKey = primaryPlayingTrackKey
        let intensity = musicIntensity
        let cadence = musicCadence
        if let prev = lastNotifiedMusicState {
            let samePlaying = prev.playing == playing
            let sameTrack = prev.trackKey == trackKey
            let sameIntensity = abs(prev.intensity - intensity) < 0.08
            let sameCadence = abs(prev.cadence - cadence) < 0.10
            if samePlaying && sameTrack && sameIntensity && sameCadence { return }
        }
        lastNotifiedMusicState = (playing, trackKey, intensity, cadence)
        onMusicActivityChange?()
    }

    // MARK: - Lyrics Engine Forwarding API

    nonisolated static func formatDuration(_ seconds: Double) -> String {
        LyricsEngine.formatDuration(seconds)
    }

    nonisolated static func supportsLyrics(_ item: MediaItem) -> Bool {
        LyricsEngine.supportsLyrics(item)
    }

    nonisolated static func trackLyricsKey(title: String, artist: String) -> String {
        LyricsEngine.trackLyricsKey(title: title, artist: artist)
    }

    nonisolated static func lyricsKey(for item: MediaItem) -> String {
        LyricsEngine.lyricsKey(for: item)
    }

    nonisolated static func parseLRC(_ raw: String) -> [LyricLine] {
        LyricsEngine.parseLRC(raw)
    }

    nonisolated static func adaptLyricsTiming(_ lines: [LyricLine], sourceDuration: Double, targetDuration: Double) -> [LyricLine] {
        LyricsEngine.adaptLyricsTiming(lines, sourceDuration: sourceDuration, targetDuration: targetDuration)
    }

    nonisolated static func dividePlainLyrics(_ raw: String, duration: Double) -> [LyricLine] {
        LyricsEngine.dividePlainLyrics(raw, duration: duration)
    }

    nonisolated static func cleanTrackMetadata(title: String, artist: String) -> (title: String, artist: String) {
        LyricsEngine.cleanTrackMetadata(title: title, artist: artist)
    }

    nonisolated static func stripNotificationPrefix(_ raw: String) -> String {
        LyricsEngine.stripNotificationPrefix(raw)
    }

    nonisolated static func strictSameTrack(_ a: String, _ b: String) -> Bool {
        LyricsEngine.strictSameTrack(a, b)
    }

    nonisolated static func titlesRoughlyMatch(_ a: String, _ b: String) -> Bool {
        LyricsEngine.titlesRoughlyMatch(a, b)
    }

    private func ensureLyricsLoaded(for item: MediaItem, knownDuration: Double, domLyrics: String?) {
        let key = Self.lyricsKey(for: item)
        let altKey = Self.trackLyricsKey(title: item.title, artist: item.artist)
        let trimmedDOM = domLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if let existing = cachedLyrics(for: item) {
            if lyricsByKey[key] == nil { lyricsByKey[key] = existing }
            if !existing.isSynced,
               let rawPlain = existing.plainText,
               !rawPlain.isEmpty,
               knownDuration > 12,
               abs(knownDuration - existing.duration) > 4.0 {
                let redivided = Self.dividePlainLyrics(rawPlain, duration: knownDuration)
                if !redivided.isEmpty {
                    storeLyrics(ResolvedLyricsPayload(
                        entry: TrackLyrics(
                            trackKey: key,
                            lines: redivided,
                            isSynced: false,
                            source: existing.source,
                            duration: knownDuration,
                            plainText: rawPlain
                        ),
                        altTrackKey: altKey,
                        resolvedVideoID: item.videoID
                    ))
                }
            } else if existing.lines.isEmpty && !trimmedDOM.isEmpty {
                let dur = max(knownDuration, existing.duration)
                let lines = Self.dividePlainLyrics(trimmedDOM, duration: dur)
                if !lines.isEmpty {
                    storeLyrics(ResolvedLyricsPayload(
                        entry: TrackLyrics(
                            trackKey: key, lines: lines, isSynced: false,
                            source: "YouTube Music", duration: dur, plainText: trimmedDOM
                        ),
                        altTrackKey: altKey,
                        resolvedVideoID: item.videoID
                    ))
                }
            }
            return
        }

        if !trimmedDOM.isEmpty {
            let lines = Self.dividePlainLyrics(trimmedDOM, duration: knownDuration)
            if !lines.isEmpty {
                storeLyrics(ResolvedLyricsPayload(
                    entry: TrackLyrics(
                        trackKey: key, lines: lines, isSynced: false,
                        source: "YouTube Music", duration: knownDuration, plainText: trimmedDOM
                    ),
                    altTrackKey: altKey,
                    resolvedVideoID: item.videoID
                ))
            }
        }

        // A title lookup already running does not cover a video whose captions are still unread.
        let blockingKeys = exactVideoID(for: item) == nil ? [key, altKey] : [key]
        guard !blockingKeys.contains(where: lyricsInFlightKeys.contains) else { return }
        lyricsInFlightKeys.insert(key)
        lyricsInFlightKeys.insert(altKey)

        let title = item.title
        let artist = item.artist
        let source = item.source
        let videoID = item.videoID
        let videoIDIsExact = videoID.map { !inexactVideoIDs.contains($0) } ?? false
        let backendIsAppleMusic: Bool = {
            if case .music = itemBackends[item.id] { return true }
            return false
        }()

        Task.detached(priority: .utility) {
            let resolved = await LyricsEngine.resolveLyrics(
                trackKey: key,
                altTrackKey: altKey,
                rawTitle: title,
                rawArtist: artist,
                source: source,
                videoID: videoID,
                videoIDIsExact: videoIDIsExact,
                knownDuration: knownDuration,
                domLyrics: trimmedDOM,
                checkAppleMusicLocal: backendIsAppleMusic
            )
            await MainActor.run {
                let store = MediaStore.shared
                store.lyricsInFlightKeys.remove(key)
                store.lyricsInFlightKeys.remove(altKey)
                store.storeLyrics(resolved)
            }
        }
    }

    private func storeLyrics(_ payload: ResolvedLyricsPayload) {
        let entry = payload.entry
        if lyricsByKey.count > 64 {
            let activeKeys = Set(items.flatMap { [Self.lyricsKey(for: $0), Self.trackLyricsKey(title: $0.title, artist: $0.artist)] })
            lyricsByKey = lyricsByKey.filter { activeKeys.contains($0.key) }
        }
        lyricsByKey[entry.trackKey] = entry
        lyricsByKey[payload.altTrackKey] = entry
        if let vid = payload.resolvedVideoID, !vid.isEmpty {
            if !payload.videoIDIsExact {
                if inexactVideoIDs.count > 200 { inexactVideoIDs.removeAll() }
                inexactVideoIDs.insert(vid)
            }
            // Only the video's own captions belong under its id.
            if payload.videoIDIsExact { lyricsByKey["yt:\(vid)"] = entry }
            prober.resolvedVideoLock.withLock { $0[payload.altTrackKey] = vid }
            let artKey = "yt:\(vid)"
            let thumbURL = "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"
            ensureArtworkLoaded(key: artKey, urlString: thumbURL)
            for idx in items.indices {
                let itemAlt = Self.trackLyricsKey(title: items[idx].title, artist: items[idx].artist)
                if itemAlt == payload.altTrackKey {
                    if items[idx].videoID == nil { items[idx].videoID = vid }
                    if items[idx].artworkKey == nil { items[idx].artworkKey = artKey }
                }
            }
        }
        if entry.duration > 0 {
            for (id, anchor) in playbackAnchors where (anchor.trackKey == entry.trackKey || anchor.trackKey == payload.altTrackKey) && entry.duration > anchor.duration {
                playbackAnchors[id]?.duration = entry.duration
            }
        }
        updatePlaybackProgress()
        reconcileLyricTimer()
        notifyMusicActivityIfNeeded()
        translateIfNeeded(entry, keys: [entry.trackKey, payload.altTrackKey] + (payload.resolvedVideoID.map { ["yt:\($0)"] } ?? []))
    }

    // MARK: - Translation

    /// Lyrics that came without an English line get one from the on-device translator, starting
    /// at the line being sung so the translation is there by the time the eye gets to it.
    private func translateIfNeeded(_ entry: TrackLyrics, keys: [String]) {
        guard !entry.lines.isEmpty, !entry.hasTranslation, entry.translationNote == nil,
              let language = entry.language, language != "en",
              !translationInFlight.contains(entry.trackKey) else { return }
        translationInFlight.insert(entry.trackKey)
        let trackKey = entry.trackKey
        let texts = entry.lines.map(\.text)
        let playing = items.first { keys.contains(Self.lyricsKey(for: $0)) }
        let startIndex = playing.flatMap { activeLyricIndex[$0.id] } ?? 0
        Diagnostics.log("lyrics translation start lang=\(language) lines=\(texts.count) from=\(startIndex)")
        Task.detached(priority: .utility) {
            let started = Date()
            let outcome = await LyricsTranslator.translate(texts, from: language, startIndex: startIndex) { partial in
                await MainActor.run {
                    MediaStore.shared.applyTranslations(partial, texts: texts, keys: keys)
                }
            }
            let summary: String
            switch outcome {
            case .translated(let lines): summary = "ok \(lines.filter { !$0.isEmpty }.count)/\(lines.count)"
            case .needsDownload: summary = "needs-download"
            case .unavailable: summary = "unavailable"
            }
            Diagnostics.log("lyrics translation \(summary) in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            await MainActor.run {
                let store = MediaStore.shared
                store.translationInFlight.remove(trackKey)
                store.finishTranslation(outcome, texts: texts, keys: keys)
            }
        }
    }

    private func applyTranslations(_ translated: [String: String], texts: [String], keys: [String]) {
        for key in Set(keys) {
            guard var entry = lyricsByKey[key], entry.lines.map(\.text) == texts else { continue }
            for index in entry.lines.indices {
                guard let english = translated[entry.lines[index].text], !english.isEmpty else { continue }
                // A line that is already English (or a name) needs no second copy of itself.
                let same = english.caseInsensitiveCompare(entry.lines[index].text) == .orderedSame
                entry.lines[index].translation = same ? nil : english
            }
            entry.translationSource = "Apple"
            lyricsByKey[key] = entry
        }
    }

    private func finishTranslation(_ outcome: LyricsTranslator.Outcome, texts: [String], keys: [String]) {
        let note: String
        switch outcome {
        case .translated:
            return
        case .needsDownload:
            note = loc("Download the language in System Settings › General › Language & Region › Translation Languages.", "Descarga el idioma en Ajustes del Sistema › General › Idioma y región › Idiomas de traducción.")
        case .unavailable:
            note = loc("Translation not available for this language.", "Traducción no disponible para este idioma.")
        }
        for key in Set(keys) {
            guard var entry = lyricsByKey[key], entry.lines.map(\.text) == texts else { continue }
            entry.translationNote = note
            lyricsByKey[key] = entry
        }
    }
}
