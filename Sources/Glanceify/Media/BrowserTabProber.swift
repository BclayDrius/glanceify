import Foundation
import Compression
import os
import CBridge

nonisolated struct YouTubeVideoInfo: Sendable, Equatable {
    var title: String
    var artist: String
    var thumbURL: String
    var duration: Double
    var isMusic: Bool
    var isLive: Bool
}

nonisolated enum YouTubeProbeEntry: Sendable {
    case resolved(YouTubeVideoInfo)
    case failed(at: Date)
}

nonisolated struct BrowserTabCandidate: Sendable {
    var id: String
    var url: String
    var title: String
    var artist: String
    var source: String
    var isVideo: Bool
    var windowIndex: Int
    var tabIndex: Int
    var isSelected: Bool
    var lastAccessed: Int64
    var videoID: String?
    var showQuery: String?
    var artworkURL: String?
    var artworkKey: String?
    var duration: Double = 0
}

nonisolated struct NowPlayingSnapshot: Sendable {
    var title: String
    var artist: String
    var album: String
    var contentItemID: String
    var elapsed: Double
    var duration: Double
    var rate: Double
    var pid: pid_t
    var isPlaying: Bool
    var bundleID: String?
    var appName: String?
    var artworkData: Data?
    /// When this track became the playing one, when the source can tell.
    var trackStartedAt: Date? = nil
}

nonisolated struct ResolvedCandidate: Sendable {
    enum Kind: Sendable {
        case spotify
        case music
        case firefoxTab
        case chromeTab(windowIndex: Int, tabIndex: Int, url: String)
        case safariTab(windowIndex: Int, tabIndex: Int, url: String)
        case mediaRemote
    }
    var kind: Kind
    var item: MediaItem
    var artworkURL: String?
    var artworkData: Data?
    var showQuery: String?
    var canonicalURL: String?
    var elapsed: Double = 0
    var duration: Double = 0
}

nonisolated struct ProbeOutput: Sendable {
    var candidates: [ResolvedCandidate]
    var chromeTabs: [BrowserTabCandidate]?
    var safariTabs: [BrowserTabCandidate]?
    var spotifyCandidate: ResolvedCandidate?
    var musicCandidate: ResolvedCandidate?
    var pendingYouTubeIDs: [String] = []
}

/// Probes native players (Spotify, Apple Music), browser media tabs (Firefox sessionstore,
/// Chrome, Safari), and MediaRemote Now Playing entirely off the main thread.
nonisolated final class BrowserTabProber: @unchecked Sendable {
    private nonisolated struct RecoveryCache: Sendable {
        var path: String
        var modifiedAt: Date
        var fileSize: UInt64
        var tabs: [FirefoxRawTab]
    }

    private nonisolated struct FirefoxRawTab: Sendable {
        var url: String
        var rawTitle: String
        var lastAccessed: Int64
        var windowIndex: Int
        var tabIndex: Int
        var isSelected: Bool
    }

    let resolvedVideoLock = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    let youtubeInfoLock = OSAllocatedUnfairLock<[String: YouTubeProbeEntry]>(initialState: [:])
    private let recoveryCacheLock = OSAllocatedUnfairLock<RecoveryCache?>(initialState: nil)
    /// Titles the player announced for a video whose tab is titled differently (YouTube shows a
    /// translated title to the system while the tab keeps the original), keyed by video id or URL.
    private let titleAliasLock = OSAllocatedUnfairLock<[String: Set<String>]>(initialState: [:])

    func youtubeProbeEntry(for videoID: String) -> YouTubeProbeEntry? {
        youtubeInfoLock.withLock { $0[videoID] }
    }

    func needsYouTubeInfoFetch(for videoID: String, now: Date = Date()) -> Bool {
        switch youtubeProbeEntry(for: videoID) {
        case .resolved:
            return false
        case .failed(let at):
            return now.timeIntervalSince(at) >= 20.0
        case nil:
            return true
        }
    }

    /// Picks the playing tab by matching `nowPlayingTitle` first so background audio never
    /// overwrites a paused foreground tab's title/artwork, falling back to `isSelected`.
    static func playingTabIndex(
        in tabs: [BrowserTabCandidate],
        nowPlayingTitle: String?,
        isAudioActive: Bool
    ) -> Int? {
        guard isAudioActive, !tabs.isEmpty else { return nil }
        if let npTitle = nowPlayingTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !npTitle.isEmpty {
            let cleanedNP = LyricsEngine.stripNotificationPrefix(npTitle)
            if let matched = tabs.firstIndex(where: { tab in
                LyricsEngine.strictSameTrack(tab.title, cleanedNP)
                || (!tab.artist.isEmpty && LyricsEngine.strictSameTrack("\(tab.artist) \(tab.title)", cleanedNP))
            }) {
                return matched
            }
        }
        return tabs.firstIndex(where: \.isSelected) ?? 0
    }

    private static func nowPlayingTargetIndex(
        in tabs: [BrowserTabCandidate],
        nowPlaying: NowPlayingSnapshot?,
        playingIndex: Int?
    ) -> Int? {
        guard !tabs.isEmpty else { return nil }
        if let playingIndex { return playingIndex }
        if let npTitle = nowPlaying?.title.trimmingCharacters(in: .whitespacesAndNewlines), !npTitle.isEmpty {
            let cleanedNP = LyricsEngine.stripNotificationPrefix(npTitle)
            if let matched = tabs.firstIndex(where: { tab in
                LyricsEngine.strictSameTrack(tab.title, cleanedNP)
                || (!tab.artist.isEmpty && LyricsEngine.strictSameTrack("\(tab.artist) \(tab.title)", cleanedNP))
            }) {
                return matched
            }
        }
        return tabs.firstIndex(where: \.isSelected) ?? 0
    }

    func probeAllOffMain(
        runningBundleIDs: Set<String>,
        pidToApp: [pid_t: (bundleID: String, name: String)],
        defaultSystemVol: Double,
        defaultSystemMuted: Bool,
        checkSlowApps: Bool,
        cachedSpotify: ResolvedCandidate?,
        cachedMusic: ResolvedCandidate?,
        checkChrome: Bool,
        cachedChrome: [BrowserTabCandidate],
        checkSafari: Bool,
        cachedSafari: [BrowserTabCandidate]
    ) -> ProbeOutput {
        let activePids = Set((gfy_audio_active_output_pids() as? [NSNumber] ?? []).map { pid_t($0.intValue) })
        var activeBundleIDs = Set<String>()
        for pid in activePids {
            if let info = pidToApp[pid] {
                activeBundleIDs.insert(info.bundleID)
            } else {
                let rpid = gfy_responsible_pid(pid)
                if rpid > 0, let info = pidToApp[rpid] {
                    activeBundleIDs.insert(info.bundleID)
                }
            }
        }

        var candidates: [ResolvedCandidate] = []
        var pendingYouTubeIDs: [String] = []
        let nowPlaying = probeMediaRemote(pidToApp: pidToApp)
        var matchedNowPlaying = false

        // 1. Native Spotify (throttled when idle in background)
        var freshSpotify: ResolvedCandidate? = nil
        if runningBundleIDs.contains("com.spotify.client") {
            let activeSpotify = activeBundleIDs.contains("com.spotify.client") || nowPlaying?.bundleID == "com.spotify.client"
            if activeSpotify || checkSlowApps || cachedSpotify == nil {
                if let info = probeSpotify() {
                    let artKey = info.artworkURL.map { "url:\($0)" }
                    let item = MediaItem(
                        id: "app:spotify",
                        title: info.title,
                        artist: info.artist,
                        source: "Spotify",
                        isPlaying: info.playing,
                        volume: info.volume,
                        isMuted: info.volume <= 0.001,
                        canControlVolume: true,
                        isVideo: false,
                        artworkKey: artKey
                    )
                    let cand = ResolvedCandidate(
                        kind: .spotify, item: item, artworkURL: info.artworkURL, showQuery: nil,
                        canonicalURL: nil, elapsed: info.elapsed, duration: info.duration
                    )
                    freshSpotify = cand
                    candidates.append(cand)
                    if nowPlaying?.bundleID == "com.spotify.client" { matchedNowPlaying = true }
                }
            } else if let cachedSpotify {
                freshSpotify = cachedSpotify
                candidates.append(cachedSpotify)
                if nowPlaying?.bundleID == "com.spotify.client" { matchedNowPlaying = true }
            }
        }

        // 2. Native Apple Music (throttled when idle in background)
        var freshMusic: ResolvedCandidate? = nil
        if runningBundleIDs.contains("com.apple.Music") {
            let activeMusic = activeBundleIDs.contains("com.apple.Music") || nowPlaying?.bundleID == "com.apple.Music"
            if activeMusic || checkSlowApps || cachedMusic == nil {
                if let info = probeAppleMusic() {
                    let npArt = (nowPlaying?.bundleID == "com.apple.Music") ? nowPlaying?.artworkData : nil
                    let artKey = npArt != nil ? "mr:\(info.title)|\(info.artist)" : nil
                    let item = MediaItem(
                        id: "app:music",
                        title: info.title,
                        artist: info.artist,
                        source: locOffMain("Music", "Música"),
                        isPlaying: info.playing,
                        volume: info.volume,
                        isMuted: info.volume <= 0.001,
                        canControlVolume: true,
                        isVideo: false,
                        artworkKey: artKey
                    )
                    let cand = ResolvedCandidate(
                        kind: .music, item: item, artworkURL: nil, artworkData: npArt, showQuery: nil,
                        canonicalURL: nil, elapsed: info.elapsed, duration: info.duration
                    )
                    freshMusic = cand
                    candidates.append(cand)
                    if nowPlaying?.bundleID == "com.apple.Music" { matchedNowPlaying = true }
                }
            } else if let cachedMusic {
                freshMusic = cachedMusic
                candidates.append(cachedMusic)
                if nowPlaying?.bundleID == "com.apple.Music" { matchedNowPlaying = true }
            }
        }

        // 3. Firefox / Firefox Developer Edition open media tabs (zero-config via mtime-cached session store)
        let firefoxRunning = runningBundleIDs.contains { $0.hasPrefix("org.mozilla.") }
        let firefoxAudio = activeBundleIDs.contains { $0.hasPrefix("org.mozilla.") }
        let firefoxNowPlaying = (nowPlaying?.bundleID?.hasPrefix("org.mozilla.") == true) ? nowPlaying : nil
        if firefoxRunning {
            let tabs = probeFirefoxMediaTabs(pendingYouTubeIDs: &pendingYouTubeIDs)
            let isAudioActive = firefoxAudio || (firefoxNowPlaying?.isPlaying == true)
            let playingIndex = Self.playingTabIndex(in: tabs, nowPlayingTitle: firefoxNowPlaying?.title, isAudioActive: isAudioActive)
            let npTargetIndex = Self.nowPlayingTargetIndex(in: tabs, nowPlaying: firefoxNowPlaying, playingIndex: playingIndex)
            for (idx, tab) in tabs.enumerated() {
                let res = makeBrowserCandidate(
                    tab: tab,
                    kind: .firefoxTab,
                    isPlaying: playingIndex == idx,
                    nowPlaying: firefoxNowPlaying,
                    useNowPlaying: npTargetIndex == idx,
                    defaultSystemVol: defaultSystemVol,
                    defaultSystemMuted: defaultSystemMuted,
                    tabsReadAt: recoveryCacheLock.withLock { $0?.modifiedAt }
                )
                candidates.append(res.candidate)
                if res.matchedNowPlaying { matchedNowPlaying = true }
            }
        }

        // 4. Google Chrome open media tabs (throttled when idle)
        var freshChromeTabs: [BrowserTabCandidate]? = nil
        let chromeRunning = runningBundleIDs.contains("com.google.Chrome")
        let chromeAudio = activeBundleIDs.contains("com.google.Chrome")
        let chromeNowPlaying = (nowPlaying?.bundleID == "com.google.Chrome") ? nowPlaying : nil
        if chromeRunning {
            let tabs: [BrowserTabCandidate]
            if checkChrome || chromeAudio || chromeNowPlaying != nil {
                tabs = probeChromeMediaTabs(pendingYouTubeIDs: &pendingYouTubeIDs)
                freshChromeTabs = tabs
            } else {
                tabs = cachedChrome
            }
            let isAudioActive = chromeAudio || (chromeNowPlaying?.isPlaying == true)
            let playingIdx = Self.playingTabIndex(in: tabs, nowPlayingTitle: chromeNowPlaying?.title, isAudioActive: isAudioActive)
            let npTargetIndex = Self.nowPlayingTargetIndex(in: tabs, nowPlaying: chromeNowPlaying, playingIndex: playingIdx)
            for (idx, tab) in tabs.enumerated() {
                let res = makeBrowserCandidate(
                    tab: tab,
                    kind: .chromeTab(windowIndex: tab.windowIndex, tabIndex: tab.tabIndex, url: tab.url),
                    isPlaying: playingIdx == idx,
                    nowPlaying: chromeNowPlaying,
                    useNowPlaying: npTargetIndex == idx,
                    defaultSystemVol: defaultSystemVol,
                    defaultSystemMuted: defaultSystemMuted
                )
                candidates.append(res.candidate)
                if res.matchedNowPlaying { matchedNowPlaying = true }
            }
        } else if !cachedChrome.isEmpty {
            freshChromeTabs = []
        }

        // 5. Safari open media tabs (throttled when idle)
        var freshSafariTabs: [BrowserTabCandidate]? = nil
        let safariRunning = runningBundleIDs.contains("com.apple.Safari")
        let safariAudio = activeBundleIDs.contains("com.apple.Safari")
        let safariNowPlaying = (nowPlaying?.bundleID == "com.apple.Safari") ? nowPlaying : nil
        if safariRunning {
            let tabs: [BrowserTabCandidate]
            if checkSafari || safariAudio || safariNowPlaying != nil {
                tabs = probeSafariMediaTabs(pendingYouTubeIDs: &pendingYouTubeIDs)
                freshSafariTabs = tabs
            } else {
                tabs = cachedSafari
            }
            let isAudioActive = safariAudio || (safariNowPlaying?.isPlaying == true)
            let playingIdx = Self.playingTabIndex(in: tabs, nowPlayingTitle: safariNowPlaying?.title, isAudioActive: isAudioActive)
            let npTargetIndex = Self.nowPlayingTargetIndex(in: tabs, nowPlaying: safariNowPlaying, playingIndex: playingIdx)
            for (idx, tab) in tabs.enumerated() {
                let res = makeBrowserCandidate(
                    tab: tab,
                    kind: .safariTab(windowIndex: tab.windowIndex, tabIndex: tab.tabIndex, url: tab.url),
                    isPlaying: playingIdx == idx,
                    nowPlaying: safariNowPlaying,
                    useNowPlaying: npTargetIndex == idx,
                    defaultSystemVol: defaultSystemVol,
                    defaultSystemMuted: defaultSystemMuted
                )
                candidates.append(res.candidate)
                if res.matchedNowPlaying { matchedNowPlaying = true }
            }
        } else if !cachedSafari.isEmpty {
            freshSafariTabs = []
        }

        // 6. MediaRemote fallback (catches YouTube Music root/PWA, Arc, Brave, desktop players, etc.)
        if let np = nowPlaying, !np.title.isEmpty, !matchedNowPlaying {
            let source = Self.friendlySourceName(bundleID: np.bundleID, appName: np.appName)
            let cleanTitle = LyricsEngine.stripNotificationPrefix(np.title)
            let cachedVid = resolvedVideoLock.withLock { $0[LyricsEngine.trackLyricsKey(title: cleanTitle, artist: np.artist)] }
            let artKey: String? = cachedVid.map { "yt:\($0)" } ?? (np.artworkData != nil ? "mr:\(np.title)|\(np.artist)" : nil)
            let artURL: String? = cachedVid.map { "https://i.ytimg.com/vi/\($0)/hqdefault.jpg" }
            let item = MediaItem(
                id: "mr:\(np.bundleID ?? String(np.pid))",
                title: cleanTitle,
                artist: np.artist,
                source: source,
                isPlaying: np.isPlaying,
                volume: defaultSystemVol,
                isMuted: defaultSystemMuted,
                canControlVolume: true,
                isVideo: false,
                artworkKey: artKey,
                videoID: cachedVid
            )
            candidates.append(ResolvedCandidate(
                kind: .mediaRemote,
                item: item,
                artworkURL: artURL,
                artworkData: artURL == nil ? np.artworkData : nil,
                showQuery: nil,
                canonicalURL: nil,
                elapsed: np.elapsed,
                duration: np.duration
            ))
        }

        return ProbeOutput(
            candidates: candidates,
            chromeTabs: freshChromeTabs,
            safariTabs: freshSafariTabs,
            spotifyCandidate: freshSpotify,
            musicCandidate: freshMusic,
            pendingYouTubeIDs: pendingYouTubeIDs
        )
    }

    private func makeBrowserCandidate(
        tab: BrowserTabCandidate,
        kind: ResolvedCandidate.Kind,
        isPlaying: Bool,
        nowPlaying: NowPlayingSnapshot?,
        useNowPlaying: Bool,
        defaultSystemVol: Double,
        defaultSystemMuted: Bool,
        tabsReadAt: Date? = nil
    ) -> (candidate: ResolvedCandidate, matchedNowPlaying: Bool) {
        var title = tab.title
        var artist = tab.artist
        var videoID = tab.videoID
        var artKey = tab.artworkKey
        var artURL = tab.artworkURL
        var artData: Data? = nil
        var elapsed = 0.0
        var duration = tab.duration
        var matched = false
        var staleOverride = false

        if useNowPlaying, let np = nowPlaying, !np.title.isEmpty {
            matched = true
            elapsed = np.elapsed
            if np.duration > 0 { duration = np.duration }
            var sameTrack = LyricsEngine.strictSameTrack(tab.title, np.title)
                || (!tab.artist.isEmpty && LyricsEngine.strictSameTrack("\(tab.artist) \(tab.title)", np.title))
            if !sameTrack {
                // A different title is not always a different track: YouTube hands the system a
                // translated title while the tab keeps the original one. The tab list is only
                // behind when it was last written before this track started.
                let aliasKey = tab.videoID ?? Self.canonicalURL(tab.url)
                let announced = np.title.lowercased()
                if titleAliasLock.withLock({ $0[aliasKey]?.contains(announced) == true }) {
                    sameTrack = true
                } else if let started = np.trackStartedAt, let tabsReadAt,
                          tabsReadAt.timeIntervalSince(started) > 2 {
                    titleAliasLock.withLock { aliases in
                        if aliases.count > 200 { aliases.removeAll() }
                        aliases[aliasKey, default: []].insert(announced)
                    }
                    sameTrack = true
                }
            }
            if !sameTrack {
                // Browser sessionstore lags ~15s behind skips; override immediately from MediaRemote.
                staleOverride = true
                duration = np.duration
                title = LyricsEngine.stripNotificationPrefix(np.title)
                if !np.artist.isEmpty { artist = np.artist }
                let lookupKey = LyricsEngine.trackLyricsKey(title: title, artist: artist)
                let cachedVid = resolvedVideoLock.withLock { $0[lookupKey] }
                videoID = cachedVid
                if let cachedVid {
                    artKey = "yt:\(cachedVid)"
                    artURL = "https://i.ytimg.com/vi/\(cachedVid)/hqdefault.jpg"
                } else if let data = np.artworkData {
                    artData = data
                    artURL = nil
                    artKey = "mr:\(np.title)|\(np.artist)"
                } else {
                    artURL = nil
                    artKey = nil
                }
            } else if artist.isEmpty && !np.artist.isEmpty {
                artist = np.artist
            }
        }

        let item = MediaItem(
            id: tab.id,
            title: title,
            artist: artist,
            source: tab.source,
            isPlaying: isPlaying,
            volume: defaultSystemVol,
            isMuted: defaultSystemMuted,
            canControlVolume: true,
            isVideo: tab.isVideo,
            artworkKey: artKey,
            videoID: videoID
        )
        let candidate = ResolvedCandidate(
            kind: kind,
            item: item,
            artworkURL: artURL,
            artworkData: artData,
            showQuery: staleOverride ? nil : tab.showQuery,
            canonicalURL: staleOverride ? nil : Self.canonicalURL(tab.url),
            elapsed: elapsed,
            duration: duration
        )
        return (candidate, matched)
    }

    // MARK: - Firefox Session Multi-Tab Detection (mtime-cached)

    private func probeFirefoxMediaTabs(pendingYouTubeIDs: inout [String]) -> [BrowserTabCandidate] {
        let profilesDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Firefox/Profiles")
        guard let profiles = try? FileManager.default.contentsOfDirectory(
            at: profilesDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return [] }

        var bestFile: (url: URL, mtime: Date, size: UInt64)?
        for profile in profiles {
            let backups = profile.appendingPathComponent("sessionstore-backups")
            for name in ["recovery.jsonlz4", "previous.jsonlz4"] {
                let candidate = backups.appendingPathComponent(name)
                guard let vals = try? candidate.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = vals.contentModificationDate else { continue }
                let size = UInt64(vals.fileSize ?? 0)
                if bestFile == nil || mtime > bestFile!.mtime {
                    bestFile = (candidate, mtime, size)
                }
                break
            }
        }

        guard let file = bestFile else { return [] }

        let cachedRaw: [FirefoxRawTab]? = recoveryCacheLock.withLock { cache in
            guard let cache,
                  cache.path == file.url.path,
                  cache.modifiedAt == file.mtime,
                  cache.fileSize == file.size else { return nil }
            return cache.tabs
        }

        let rawTabs: [FirefoxRawTab]
        if let cachedRaw {
            rawTabs = cachedRaw
        } else {
            guard let data = try? Data(contentsOf: file.url),
                  data.count > 12,
                  let decoded = decompressMozLZ4(data),
                  let json = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any],
                  let windows = json["windows"] as? [[String: Any]] else { return [] }

            var parsed: [FirefoxRawTab] = []
            for (wIdx, window) in windows.enumerated() {
                let selectedOneBased = (window["selected"] as? Int) ?? -1
                for (tZeroIdx, tab) in (window["tabs"] as? [[String: Any]] ?? []).enumerated() {
                    let entries = tab["entries"] as? [[String: Any]] ?? []
                    let idx = (tab["index"] as? Int ?? entries.count) - 1
                    guard idx >= 0 && idx < entries.count else { continue }
                    let entry = entries[idx]
                    guard let url = entry["url"] as? String else { continue }
                    let rawTitle = entry["title"] as? String ?? ""
                    guard Self.isMediaURL(url, rawTitle: rawTitle) else { continue }
                    let accessed = (tab["lastAccessed"] as? NSNumber)?.int64Value ?? 0
                    let tOneBased = tZeroIdx + 1
                    parsed.append(FirefoxRawTab(
                        url: url,
                        rawTitle: rawTitle,
                        lastAccessed: accessed,
                        windowIndex: wIdx + 1,
                        tabIndex: tOneBased,
                        isSelected: tOneBased == selectedOneBased
                    ))
                }
            }
            let immutableParsed = parsed
            recoveryCacheLock.withLock {
                $0 = RecoveryCache(path: file.url.path, modifiedAt: file.mtime, fileSize: file.size, tabs: immutableParsed)
            }
            rawTabs = immutableParsed
        }

        let orderedRawTabs = rawTabs.sorted { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected && !rhs.isSelected }
            return lhs.lastAccessed > rhs.lastAccessed
        }

        var candidates = orderedRawTabs.compactMap { tab in
            buildTabCandidate(
                browserPrefix: "ff",
                url: tab.url,
                rawTitle: tab.rawTitle,
                lastAccessed: tab.lastAccessed,
                windowIndex: tab.windowIndex,
                tabIndex: tab.tabIndex,
                isSelected: tab.isSelected,
                pendingYouTubeIDs: &pendingYouTubeIDs
            )
        }

        candidates.sort { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected && !rhs.isSelected }
            return lhs.lastAccessed > rhs.lastAccessed
        }
        var seen: Set<String> = []
        candidates = candidates.filter { cand in
            let canon = Self.canonicalURL(cand.url)
            if seen.contains(canon) { return false }
            seen.insert(canon)
            return true
        }
        return Array(candidates.prefix(MediaStore.maxItems))
    }

    // MARK: - Chrome & Safari Tab Detection

    private func probeChromeMediaTabs(pendingYouTubeIDs: inout [String]) -> [BrowserTabCandidate] {
        let script = """
        tell application "Google Chrome"
            if (count of windows) is 0 then return ""
            set out to ""
            set wIdx to 0
            repeat with w in windows
                set wIdx to wIdx + 1
                set activeIdx to active tab index of w
                set tIdx to 0
                repeat with t in tabs of w
                    set tIdx to tIdx + 1
                    set selFlag to "0"
                    if tIdx = activeIdx then set selFlag to "1"
                    set out to out & wIdx & "\t" & tIdx & "\t" & selFlag & "\t" & (URL of t) & "\t" & (title of t) & "\n"
                end repeat
            end repeat
            return out
        end tell
        """
        return parseAppleScriptTabs(
            browserPrefix: "chrome",
            rawOutput: AppleScriptRunner.runSync(script),
            pendingYouTubeIDs: &pendingYouTubeIDs
        )
    }

    private func probeSafariMediaTabs(pendingYouTubeIDs: inout [String]) -> [BrowserTabCandidate] {
        let script = """
        tell application "Safari"
            if (count of windows) is 0 then return ""
            set out to ""
            set wIdx to 0
            repeat with w in windows
                set wIdx to wIdx + 1
                set curTab to current tab of w
                set tIdx to 0
                repeat with t in tabs of w
                    set tIdx to tIdx + 1
                    set selFlag to "0"
                    try
                        if t is curTab then set selFlag to "1"
                    end try
                    set out to out & wIdx & "\t" & tIdx & "\t" & selFlag & "\t" & (URL of t) & "\t" & (name of t) & "\n"
                end repeat
            end repeat
            return out
        end tell
        """
        return parseAppleScriptTabs(
            browserPrefix: "safari",
            rawOutput: AppleScriptRunner.runSync(script),
            pendingYouTubeIDs: &pendingYouTubeIDs
        )
    }

    private func parseAppleScriptTabs(
        browserPrefix: String,
        rawOutput: String?,
        pendingYouTubeIDs: inout [String]
    ) -> [BrowserTabCandidate] {
        guard let rawOutput, !rawOutput.isEmpty else { return [] }
        var rows: [(wIdx: Int, tIdx: Int, isSelected: Bool, url: String, rawTitle: String, order: Int64)] = []
        for line in rawOutput.split(separator: "\n") {
            let cols = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 5 else { continue }
            let wIdx = Int(cols[0]) ?? 1
            let tIdx = Int(cols[1]) ?? 1
            let isSelected = cols[2] == "1"
            let url = cols[3]
            let rawTitle = cols[4]
            guard Self.isMediaURL(url, rawTitle: rawTitle) else { continue }
            rows.append((wIdx, tIdx, isSelected, url, rawTitle, Int64(rows.count * -1)))
        }
        rows.sort { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected && !rhs.isSelected }
            return lhs.order > rhs.order
        }
        var candidates: [BrowserTabCandidate] = []
        for row in rows {
            if let cand = buildTabCandidate(
                browserPrefix: browserPrefix,
                url: row.url,
                rawTitle: row.rawTitle,
                lastAccessed: row.order,
                windowIndex: row.wIdx,
                tabIndex: row.tIdx,
                isSelected: row.isSelected,
                pendingYouTubeIDs: &pendingYouTubeIDs
            ) {
                candidates.append(cand)
            }
        }
        candidates.sort { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected && !rhs.isSelected }
            return lhs.lastAccessed > rhs.lastAccessed
        }
        var seen: Set<String> = []
        let deduped = candidates.filter { cand in
            let canon = Self.canonicalURL(cand.url)
            if seen.contains(canon) { return false }
            seen.insert(canon)
            return true
        }
        return Array(deduped.prefix(MediaStore.maxItems))
    }

    // MARK: - Media Site Matching & Title Normalization

    static func isYouTubeShortsURL(_ urlString: String) -> Bool {
        guard let components = URLComponents(string: urlString),
              let host = components.host?.lowercased(),
              host.contains("youtube.com") else { return false }
        let path = components.path.lowercased()
        return path == "/shorts" || path.hasPrefix("/shorts/")
    }

    static func isClassifiableYouTubeURL(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
              let components = URLComponents(string: urlString),
              let host = components.host?.lowercased() else { return false }
        let isYouTubeHost = host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
        guard isYouTubeHost,
              !host.contains("music.youtube.com"),
              !isYouTubeShortsURL(urlString) else { return false }
        return extractYouTubeID(from: urlString) != nil
    }

    static func isYouTubeMusicPlaylistURL(_ urlString: String) -> Bool {
        guard let components = URLComponents(string: urlString),
              let list = components.queryItems?.first(where: { $0.name == "list" })?.value else {
            return false
        }
        return list.hasPrefix("RD") || list.hasPrefix("OLAK5uy_")
    }

    static func isYouTubeMusicClassification(musicVideoType: String?, category: String?) -> Bool {
        if let mvt = musicVideoType?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !mvt.isEmpty {
            if mvt.contains("PODCAST") { return false }
            if mvt.hasPrefix("MUSIC_VIDEO_TYPE_") { return true }
        }
        if let cat = category?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           cat == "music" || cat == "música" {
            return true
        }
        return false
    }

    static func parseYouTubePlayerResponse(_ data: Data, videoID: String) -> YouTubeVideoInfo? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videoDetails = obj["videoDetails"] as? [String: Any] else {
            return nil
        }
        let title = (videoDetails["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var artist = (videoDetails["author"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if artist.lowercased().hasSuffix(" - topic") {
            artist = String(artist.dropLast(" - topic".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let isLive = (videoDetails["isLiveContent"] as? Bool) ?? false
        let rawDuration: Double
        if let str = videoDetails["lengthSeconds"] as? String, let val = Double(str) {
            rawDuration = val
        } else if let num = videoDetails["lengthSeconds"] as? NSNumber {
            rawDuration = num.doubleValue
        } else {
            rawDuration = 0
        }
        let duration = (isLive || rawDuration <= 0 || rawDuration > 43200) ? 0 : rawDuration
        let musicVideoType = videoDetails["musicVideoType"] as? String
        let microformat = obj["microformat"] as? [String: Any]
        let category = (microformat?["microformatDataRenderer"] as? [String: Any])?["category"] as? String
            ?? (microformat?["playerMicroformatRenderer"] as? [String: Any])?["category"] as? String
        let isMusic = isYouTubeMusicClassification(musicVideoType: musicVideoType, category: category)
        let thumbURL = "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
        return YouTubeVideoInfo(
            title: title,
            artist: artist,
            thumbURL: thumbURL,
            duration: duration,
            isMusic: isMusic,
            isLive: isLive
        )
    }

    static func isMediaURL(_ urlString: String, rawTitle: String) -> Bool {
        let lower = urlString.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
              let components = URLComponents(string: urlString),
              let host = components.host?.lowercased() else { return false }
        let path = components.path.lowercased()

        if host.contains("music.youtube.com") {
            if extractYouTubeID(from: urlString) != nil || path.contains("/watch") { return true }
            let t = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !t.isEmpty && t != "youtube music"
        }
        if Self.isClassifiableYouTubeURL(urlString) {
            return true
        }
        if host.contains("open.spotify.com") {
            return path.contains("/track/") || path.contains("/album/") || path.contains("/playlist/") || path.contains("/episode/") || path.contains("/show/")
        }
        if host.contains("soundcloud.com") {
            let segs = path.split(separator: "/")
            return segs.count >= 2 && !["discover", "feed", "search", "you"].contains(segs[0])
        }
        if host.contains("music.apple.com") {
            return path.contains("/album/") || path.contains("/playlist/") || path.contains("/song/")
        }
        // Excluir otros sitios de video (Netflix, Prime, Twitch, etc.) para que no se muestren en el widget.
        return false
    }

    private static func queueYouTubeFetch(_ videoID: String, into pendingYouTubeIDs: inout [String]) {
        if !pendingYouTubeIDs.contains(videoID) && pendingYouTubeIDs.count < 8 {
            pendingYouTubeIDs.append(videoID)
        }
    }

    private func buildTabCandidate(
        browserPrefix: String,
        url: String,
        rawTitle: String,
        lastAccessed: Int64,
        windowIndex: Int,
        tabIndex: Int,
        isSelected: Bool,
        pendingYouTubeIDs: inout [String]
    ) -> BrowserTabCandidate? {
        guard let components = URLComponents(string: url),
              let host = components.host?.lowercased() else { return nil }
        let canon = Self.canonicalURL(url)
        let id = "\(browserPrefix):\(canon)"

        if let vid = Self.extractYouTubeID(from: url) {
            let isYTMusic = host.contains("music.youtube.com")
            let entry = youtubeProbeEntry(for: vid)
            let now = Date()

            if isYTMusic {
                let source = "YouTube Music"
                let artKey = "yt:\(vid)"
                let (parsedTitle, parsedArtist) = Self.parseYouTubeTitle(rawTitle, sourceFallback: source)
                if case .resolved(let info) = entry {
                    return BrowserTabCandidate(
                        id: id, url: url,
                        title: !info.title.isEmpty ? info.title : parsedTitle,
                        artist: !info.artist.isEmpty ? info.artist : parsedArtist,
                        source: source, isVideo: false,
                        windowIndex: windowIndex, tabIndex: tabIndex, isSelected: isSelected,
                        lastAccessed: lastAccessed, videoID: vid, showQuery: nil,
                        artworkURL: info.thumbURL, artworkKey: artKey, duration: info.duration
                    )
                }
                if needsYouTubeInfoFetch(for: vid, now: now) {
                    Self.queueYouTubeFetch(vid, into: &pendingYouTubeIDs)
                }
                return BrowserTabCandidate(
                    id: id, url: url, title: parsedTitle, artist: parsedArtist, source: source,
                    isVideo: false, windowIndex: windowIndex, tabIndex: tabIndex, isSelected: isSelected,
                    lastAccessed: lastAccessed, videoID: vid, showQuery: nil,
                    artworkURL: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg", artworkKey: artKey
                )
            }

            guard Self.isClassifiableYouTubeURL(url) else { return nil }
            let source = "YouTube"
            let artKey = "yt:\(vid)"
            let (parsedTitle, parsedArtist) = Self.parseYouTubeTitle(rawTitle, sourceFallback: source)

            switch entry {
            case .resolved(let info):
                guard info.isMusic else { return nil }
                return BrowserTabCandidate(
                    id: id, url: url,
                    title: !info.title.isEmpty ? info.title : parsedTitle,
                    artist: !info.artist.isEmpty ? info.artist : parsedArtist,
                    source: source, isVideo: false,
                    windowIndex: windowIndex, tabIndex: tabIndex, isSelected: isSelected,
                    lastAccessed: lastAccessed, videoID: vid, showQuery: nil,
                    artworkURL: info.thumbURL, artworkKey: artKey, duration: info.duration
                )
            case .failed(let at):
                if now.timeIntervalSince(at) >= 20.0 {
                    Self.queueYouTubeFetch(vid, into: &pendingYouTubeIDs)
                }
                guard Self.isYouTubeMusicPlaylistURL(url) else { return nil }
                return BrowserTabCandidate(
                    id: id, url: url, title: parsedTitle, artist: parsedArtist, source: source,
                    isVideo: false, windowIndex: windowIndex, tabIndex: tabIndex, isSelected: isSelected,
                    lastAccessed: lastAccessed, videoID: vid, showQuery: nil,
                    artworkURL: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg", artworkKey: artKey
                )
            case nil:
                Self.queueYouTubeFetch(vid, into: &pendingYouTubeIDs)
                return nil
            }
        }

        let (source, isVideo) = Self.classifySite(host: host)
        guard !isVideo else { return nil }
        let cleaned = Self.stripSiteSuffix(rawTitle, source: source)
        let title = cleaned.isEmpty ? source : cleaned
        return BrowserTabCandidate(
            id: id, url: url, title: title, artist: "", source: source,
            isVideo: false, windowIndex: windowIndex, tabIndex: tabIndex, isSelected: isSelected,
            lastAccessed: lastAccessed, videoID: nil, showQuery: nil,
            artworkURL: nil, artworkKey: nil
        )
    }

    private static func classifySite(host: String) -> (source: String, isVideo: Bool) {
        if host.contains("music.youtube.com") { return ("YouTube Music", false) }
        if host.contains("youtube.com") || host == "youtu.be" { return ("YouTube", true) }
        if host.contains("paramountplus.com") { return ("Paramount+", true) }
        if host.contains("netflix.com") { return ("Netflix", true) }
        if host.contains("disneyplus.com") { return ("Disney+", true) }
        if host.contains("max.com") || host.contains("hbomax.com") { return ("Max", true) }
        if host.contains("primevideo.com") || host.contains("amazon.") { return ("Prime Video", true) }
        if host.contains("twitch.tv") { return ("Twitch", true) }
        if host.contains("kick.com") { return ("Kick", true) }
        if host.contains("crunchyroll.com") { return ("Crunchyroll", true) }
        if host.contains("vimeo.com") { return ("Vimeo", true) }
        if host.contains("spotify.com") { return ("Spotify Web", false) }
        if host.contains("soundcloud.com") { return ("SoundCloud", false) }
        if host.contains("tv.apple.com") { return ("Apple TV+", true) }
        if host.contains("music.apple.com") { return ("Apple Music", false) }
        return (host, true)
    }

    private static func parseParamountTitle(_ rawTitle: String, url: String) -> (title: String, artist: String, showQuery: String?) {
        var s = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffixRange = s.range(of: #"\s+[-|]\s+Paramount\+.*$"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(suffixRange)
        }
        for prefix in ["Watch ", "Ver "] {
            if s.lowercased().hasPrefix(prefix.lowercased()) {
                s.removeFirst(prefix.count)
                break
            }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)

        let tokens = s.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        if tokens.count >= 2, tokens[0].caseInsensitiveCompare(tokens[1]) == .orderedSame {
            s = tokens.count == 2 ? String(tokens[0]) : "\(tokens[0]) \(tokens[2])"
        }

        let pattern = #"^(.+?)\s+(?:Season|Temporada)\s+(\d+)\s+(?:Episode|Episodio)\s+(\d+)(?::\s*(.+))?$"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
            let nsRange = NSRange(s.startIndex..<s.endIndex, in: s)
            if let match = regex.firstMatch(in: s, range: nsRange),
               let showRange = Range(match.range(at: 1), in: s),
               let seasonRange = Range(match.range(at: 2), in: s),
               let epRange = Range(match.range(at: 3), in: s) {
                let show = String(s[showRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                let season = String(s[seasonRange])
                let ep = String(s[epRange])
                var subtitle = "T\(season) E\(ep)"
                if match.range(at: 4).location != NSNotFound,
                   let epTitleRange = Range(match.range(at: 4), in: s) {
                    let epTitle = String(s[epTitleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !epTitle.isEmpty { subtitle += " · \(epTitle)" }
                }
                return (show, subtitle, show)
            }
        }

        let isLive = url.lowercased().contains("/live") || s.lowercased().contains("ufc")
        let fallbackQuery: String? = s.uppercased().hasPrefix("UFC") ? "UFC" : (s.isEmpty ? nil : s)
        return (s.isEmpty ? "Paramount+" : s, isLive ? "En vivo" : "", fallbackQuery)
    }

    private static func parseYouTubeTitle(_ rawTitle: String, sourceFallback: String) -> (String, String) {
        var s = rawTitle
        if let range = s.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        for suffix in [" - YouTube Music", " - YouTube"] {
            if s.hasSuffix(suffix) { s.removeLast(suffix.count) }
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return (sourceFallback, "") }
        if let sep = s.range(of: " - ") {
            let left = String(s[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(s[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && !right.isEmpty {
                return (right, left)
            }
        }
        return (s, "")
    }

    private static func stripSiteSuffix(_ rawTitle: String, source: String) -> String {
        var s = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        for sep in [" - ", " | ", " — ", " · "] {
            let suffix = sep + source
            if s.lowercased().hasSuffix(suffix.lowercased()) {
                s.removeLast(suffix.count)
                break
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canonicalURL(_ raw: String) -> String {
        if let vid = extractYouTubeID(from: raw) {
            let isMusic = raw.lowercased().contains("music.youtube.com")
            return isMusic ? "ytm:\(vid)" : "yt:\(vid)"
        }
        guard var components = URLComponents(string: raw) else { return raw.lowercased() }
        components.fragment = nil
        return (components.string ?? raw).lowercased()
    }

    static func extractYouTubeID(from urlString: String) -> String? {
        guard let components = URLComponents(string: urlString) else { return nil }
        if let v = components.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty {
            return v
        }
        let host = components.host?.lowercased() ?? ""
        let pathParts = components.path.split(separator: "/").map(String.init)
        if host == "youtu.be", let id = pathParts.first, !id.isEmpty {
            return id
        }
        if host.contains("youtube.com"), pathParts.count >= 2,
           ["live", "shorts", "embed"].contains(pathParts[0].lowercased()) {
            return pathParts[1]
        }
        return nil
    }

    private func decompressMozLZ4(_ data: Data) -> Data? {
        let magic = Data("mozLz40\0".utf8)
        guard data.count > 12, data.prefix(8) == magic else { return nil }
        let size = Int(data[8]) | (Int(data[9]) << 8) | (Int(data[10]) << 16) | (Int(data[11]) << 24)
        guard size > 0, size < 64 * 1024 * 1024 else { return nil }
        var out = Data(count: size)
        let decodedCount = out.withUnsafeMutableBytes { dst in
            data.dropFirst(12).withUnsafeBytes { src in
                guard let dstBase = dst.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstBase, size, srcBase, data.count - 12, nil, COMPRESSION_LZ4_RAW)
            }
        }
        guard decodedCount > 0 else { return nil }
        return out.prefix(decodedCount)
    }

    // MARK: - MediaRemote, Spotify & Apple Music

    private func probeMediaRemote(pidToApp: [pid_t: (bundleID: String, name: String)]) -> NowPlayingSnapshot? {
        // Newer macOS versions refuse the direct call to third-party apps; the scripted probe
        // asks through the system's own automation host instead.
        let dict: [String: Any]
        if let direct = gfy_media_now_playing_info() as? [String: Any] {
            NowPlayingScriptProbe.shared.noteDirectAccessWorks()
            dict = direct
        } else if let scripted = NowPlayingScriptProbe.shared.currentInfo() {
            dict = scripted
        } else {
            return nil
        }
        let title = (dict["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = (dict["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (dict["album"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let contentItemID = (dict["contentItemID"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let elapsed = (dict["elapsed"] as? NSNumber)?.doubleValue ?? 0
        let duration = (dict["duration"] as? NSNumber)?.doubleValue ?? 0
        let rate = (dict["rate"] as? NSNumber)?.doubleValue ?? 0
        let rawPid = pid_t((dict["pid"] as? NSNumber)?.intValue ?? 0)
        let isPlaying = (dict["isPlaying"] as? NSNumber)?.boolValue ?? (rate > 0.01)
        let artworkData = dict["artworkData"] as? Data

        var appInfo = pidToApp[rawPid]
        if appInfo == nil && rawPid > 0 {
            let rpid = gfy_responsible_pid(rawPid)
            if rpid > 0 { appInfo = pidToApp[rpid] }
        }
        if appInfo == nil, let bundleID = dict["bundleID"] as? String, !bundleID.isEmpty {
            appInfo = pidToApp.values.first { $0.bundleID == bundleID } ?? (bundleID, bundleID)
        }
        return NowPlayingSnapshot(
            title: title,
            artist: artist,
            album: album,
            contentItemID: contentItemID,
            elapsed: elapsed,
            duration: duration,
            rate: rate,
            pid: rawPid,
            isPlaying: isPlaying,
            bundleID: appInfo?.bundleID,
            appName: appInfo?.name,
            artworkData: artworkData,
            trackStartedAt: dict["trackStartedAt"] as? Date
        )
    }

    private func probeSpotify() -> (title: String, artist: String, artworkURL: String?, playing: Bool, volume: Double, elapsed: Double, duration: Double)? {
        let script = """
        tell application "Spotify"
            set st to player state as string
            if st is "stopped" then return ""
            return st & "\n" & (name of current track) & "\n" & (artist of current track) & "\n" & (artwork url of current track) & "\n" & (sound volume as string) & "\n" & (player position as string) & "\n" & ((duration of current track) as string)
        end tell
        """
        guard let raw = AppleScriptRunner.runSync(script), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 5 else { return nil }
        let playing = parts[0] == "playing"
        let vol = (Double(parts[4]) ?? 100) / 100.0
        let elapsed = parts.count > 5 ? (Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0) : 0
        let rawDur = parts.count > 6 ? (Double(parts[6].replacingOccurrences(of: ",", with: ".")) ?? 0) : 0
        let duration = rawDur > 2000 ? rawDur / 1000.0 : rawDur
        return (parts[1], parts[2], parts[3].isEmpty ? nil : parts[3], playing, min(max(vol, 0), 1), max(0, elapsed), max(0, duration))
    }

    private func probeAppleMusic() -> (title: String, artist: String, playing: Bool, volume: Double, elapsed: Double, duration: Double)? {
        let script = """
        tell application "Music"
            set st to player state as string
            if st is "stopped" then return ""
            return st & "\n" & (name of current track) & "\n" & (artist of current track) & "\n" & (sound volume as string) & "\n" & (player position as string) & "\n" & ((duration of current track) as string)
        end tell
        """
        guard let raw = AppleScriptRunner.runSync(script), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else { return nil }
        let playing = parts[0] == "playing"
        let vol = (Double(parts[3]) ?? 100) / 100.0
        let elapsed = parts.count > 4 ? (Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0) : 0
        let duration = parts.count > 5 ? (Double(parts[5].replacingOccurrences(of: ",", with: ".")) ?? 0) : 0
        return (parts[1], parts[2], playing, min(max(vol, 0), 1), max(0, elapsed), max(0, duration))
    }

    private static func friendlySourceName(bundleID: String?, appName: String?) -> String {
        switch bundleID {
        case "com.spotify.client": return "Spotify"
        case "com.apple.Music": return locOffMain("Music", "Música")
        case "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition": return "YouTube Music"
        case "com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser", "com.brave.Browser":
            return locOffMain("Browser", "Navegador")
        default:
            if let appName, !appName.isEmpty { return appName }
            return locOffMain("Media", "Multimedia")
        }
    }
}
