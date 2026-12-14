import Foundation
import Network
import os

nonisolated struct BridgeState: Sendable, Equatable {
    var tabId: String
    var url: String
    var title: String
    var artist: String
    var artworkURL: String
    var playing: Bool
    var volume: Double
    var muted: Bool
    var source: String
    var isVideo: Bool
    var currentTime: Double
    var duration: Double
    var videoID: String
    var domLyrics: String
    var updatedAt: Date
    /// Playback speed of the tab's player (1 = normal).
    var rate: Double = 1
}

nonisolated struct BridgeCommand: Codable, Sendable {
    var type: String
    var tabId: String
    var value: Double?
    var muted: Bool?
}

private nonisolated struct BridgeCommandsEnvelope: Codable, Sendable {
    var commands: [BridgeCommand]
}

/// Loopback HTTP server (`127.0.0.1:49872`) for the browser media extension and userscript.
/// Starts only while the dashboard is visible and writes adaptive event-driven extension assets.
nonisolated final class MediaBridgeServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.glanceify.Glanceify.mediabridge", qos: .utility)
    private let pendingCommandsLock = OSAllocatedUnfairLock<[String: [BridgeCommand]]>(initialState: [:])
    private let bridgeThrottleLock = OSAllocatedUnfairLock<[String: (state: BridgeState, pushedAt: Date)]>(initialState: [:])
    private let listenerLock = OSAllocatedUnfairLock<NWListener?>(initialState: nil)
    private let onStateReceived: @Sendable (String, BridgeState) -> Void

    init(onStateReceived: @escaping @Sendable (String, BridgeState) -> Void) {
        self.onStateReceived = onStateReceived
    }

    func start() {
        listenerLock.withLock { current in
            guard current == nil else { return }
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: 49872)
                let listener = try NWListener(using: params)
                let workQueue = queue
                let cmdLock = pendingCommandsLock
                let throttleLock = bridgeThrottleLock
                let callback = onStateReceived
                listener.newConnectionHandler = { connection in
                    Self.handleBridgeConnection(
                        connection,
                        queue: workQueue,
                        pendingCommandsLock: cmdLock,
                        throttleLock: throttleLock,
                        onStateReceived: callback
                    )
                }
                listener.start(queue: workQueue)
                current = listener
            } catch {
                Diagnostics.log("media bridge failed: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        listenerLock.withLock { current in
            current?.cancel()
            current = nil
        }
    }

    func enqueueCommand(_ cmd: BridgeCommand, forTab tabId: String, replacingType: String? = nil) {
        pendingCommandsLock.withLock { map in
            var list = map[tabId] ?? []
            if let replacingType {
                list.removeAll { $0.type == replacingType }
            }
            list.append(cmd)
            if list.count > 16 {
                list.removeFirst(list.count - 16)
            }
            map[tabId] = list
        }
    }

    // MARK: - HTTP Handling

    private static func handleBridgeConnection(
        _ connection: NWConnection,
        queue: DispatchQueue,
        pendingCommandsLock: OSAllocatedUnfairLock<[String: [BridgeCommand]]>,
        throttleLock: OSAllocatedUnfairLock<[String: (state: BridgeState, pushedAt: Date)]>,
        onStateReceived: @escaping @Sendable (String, BridgeState) -> Void
    ) {
        connection.start(queue: queue)
        receiveHTTPRequest(
            on: connection,
            buffer: Data(),
            pendingCommandsLock: pendingCommandsLock,
            throttleLock: throttleLock,
            onStateReceived: onStateReceived
        )
    }

    private static func receiveHTTPRequest(
        on connection: NWConnection,
        buffer: Data,
        pendingCommandsLock: OSAllocatedUnfairLock<[String: [BridgeCommand]]>,
        throttleLock: OSAllocatedUnfairLock<[String: (state: BridgeState, pushedAt: Date)]>,
        onStateReceived: @escaping @Sendable (String, BridgeState) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var acc = buffer
            if let data { acc.append(data) }
            if let sepRange = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = acc[..<sepRange.lowerBound]
                let headerStr = String(decoding: headerData, as: UTF8.self)
                let contentLength = min(max(parseContentLength(headerStr), 0), 262_144)
                let bodyStart = sepRange.upperBound
                if acc.count - bodyStart >= contentLength {
                    let body = acc[bodyStart..<(bodyStart + contentLength)]
                    dispatchHTTPRequest(
                        header: headerStr,
                        body: Data(body),
                        connection: connection,
                        pendingCommandsLock: pendingCommandsLock,
                        throttleLock: throttleLock,
                        onStateReceived: onStateReceived
                    )
                    return
                }
            }
            if isComplete || error != nil || acc.count > 262_144 {
                connection.cancel()
                return
            }
            receiveHTTPRequest(
                on: connection,
                buffer: acc,
                pendingCommandsLock: pendingCommandsLock,
                throttleLock: throttleLock,
                onStateReceived: onStateReceived
            )
        }
    }

    private static func parseContentLength(_ header: String) -> Int {
        for line in header.split(separator: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let val = lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(val) ?? 0
            }
        }
        return 0
    }

    private static func extractOrigin(from header: String) -> String? {
        for line in header.split(separator: "\r\n") {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if name == "origin" {
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    return val.isEmpty ? nil : val
                }
            }
        }
        return nil
    }

    private static let allowedBridgeHosts: Set<String> = [
        "music.youtube.com",
        "www.youtube.com",
        "www.netflix.com",
        "www.disneyplus.com",
        "www.primevideo.com",
        "www.twitch.tv",
        "kick.com",
        "www.crunchyroll.com",
        "open.spotify.com",
        "soundcloud.com",
        "tv.apple.com",
        "music.apple.com",
    ]

    private static func validatedAllowedOrigin(_ origin: String?) -> (allowed: Bool, headerValue: String?) {
        guard let origin else {
            return (true, "http://127.0.0.1:49872")
        }
        guard let url = URL(string: origin), let scheme = url.scheme?.lowercased() else {
            return (false, nil)
        }
        if scheme == "moz-extension" || scheme == "chrome-extension" || scheme == "safari-web-extension" {
            return (true, origin)
        }
        guard let host = url.host?.lowercased() else {
            return (false, nil)
        }
        if scheme == "http" && (host == "127.0.0.1" || host == "localhost") {
            return (true, origin)
        }
        if scheme == "https" && (allowedBridgeHosts.contains(host) || host.hasSuffix(".paramountplus.com") || host.hasSuffix(".max.com")) {
            return (true, origin)
        }
        return (false, nil)
    }

    private static func dispatchHTTPRequest(
        header: String,
        body: Data,
        connection: NWConnection,
        pendingCommandsLock: OSAllocatedUnfairLock<[String: [BridgeCommand]]>,
        throttleLock: OSAllocatedUnfairLock<[String: (state: BridgeState, pushedAt: Date)]>,
        onStateReceived: @escaping @Sendable (String, BridgeState) -> Void
    ) {
        let originCheck = validatedAllowedOrigin(extractOrigin(from: header))
        guard originCheck.allowed else {
            sendHTTPResponse(status: "403 Forbidden", body: Data("{}".utf8), allowedOrigin: nil, connection: connection)
            return
        }

        let firstLine = header.split(separator: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let rawPath = parts.dropFirst().first.map(String.init) ?? "/"
        let urlComponents = URLComponents(string: "http://127.0.0.1" + rawPath)
        let path = urlComponents?.path ?? rawPath
        let queryTabId = urlComponents?.queryItems?.first(where: { $0.name == "tabId" })?.value

        if method == "OPTIONS" {
            sendHTTPResponse(status: "204 No Content", body: Data(), allowedOrigin: originCheck.headerValue, connection: connection)
            return
        }

        if method == "POST" && path == "/state" {
            var incomingTabId = "default"
            if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                let rawSource = obj["source"] as? String
                let source = rawSource ?? locOffMain("Browser", "Navegador")
                let urlStr = obj["url"] as? String ?? ""
                let tabId = (obj["tabId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (urlStr.isEmpty ? (rawSource ?? "Navegador") : BrowserTabProber.canonicalURL(urlStr))
                incomingTabId = tabId
                let now = Date()
                let incoming = BridgeState(
                    tabId: tabId,
                    url: urlStr,
                    title: obj["title"] as? String ?? "",
                    artist: obj["artist"] as? String ?? "",
                    artworkURL: obj["artwork"] as? String ?? "",
                    playing: (obj["playing"] as? NSNumber)?.boolValue ?? false,
                    volume: min(max((obj["volume"] as? NSNumber)?.doubleValue ?? 1.0, 0), 1),
                    muted: (obj["muted"] as? NSNumber)?.boolValue ?? false,
                    source: source,
                    isVideo: (obj["isVideo"] as? NSNumber)?.boolValue ?? !source.lowercased().contains("music"),
                    currentTime: max(0, (obj["currentTime"] as? NSNumber)?.doubleValue ?? 0),
                    duration: max(0, (obj["duration"] as? NSNumber)?.doubleValue ?? 0),
                    videoID: obj["videoId"] as? String ?? "",
                    domLyrics: obj["domLyrics"] as? String ?? "",
                    updatedAt: now,
                    rate: min(max((obj["rate"] as? NSNumber)?.doubleValue ?? 1, 0.1), 4)
                )
                let shouldNotifyMain: Bool = throttleLock.withLock { map in
                    if let prev = map[tabId] {
                        let elapsed = now.timeIntervalSince(prev.pushedAt)
                        let expectedTime = prev.state.currentTime + (prev.state.playing ? elapsed * prev.state.rate : 0)
                        let changed = prev.state.playing != incoming.playing
                            || prev.state.muted != incoming.muted
                            || abs(prev.state.volume - incoming.volume) > 0.005
                            || prev.state.title != incoming.title
                            || prev.state.artist != incoming.artist
                            || prev.state.artworkURL != incoming.artworkURL
                            || prev.state.source != incoming.source
                            || prev.state.videoID != incoming.videoID
                            || prev.state.domLyrics != incoming.domLyrics
                            || abs(prev.state.rate - incoming.rate) > 0.01
                            || abs(expectedTime - incoming.currentTime) > 0.25
                        guard changed || elapsed >= 2.0 else { return false }
                    }
                    map[tabId] = (incoming, now)
                    return true
                }
                if shouldNotifyMain {
                    onStateReceived(tabId, incoming)
                }
            }
            let commands = drainCommandsPayload(forTab: incomingTabId, lock: pendingCommandsLock)
            sendHTTPResponse(status: "200 OK", body: commands, allowedOrigin: originCheck.headerValue, connection: connection)
            return
        }

        if method == "GET" && path == "/command" {
            let commands = drainCommandsPayload(forTab: queryTabId, lock: pendingCommandsLock)
            sendHTTPResponse(status: "200 OK", body: commands, allowedOrigin: originCheck.headerValue, connection: connection)
            return
        }

        sendHTTPResponse(status: "404 Not Found", body: Data("{}".utf8), allowedOrigin: originCheck.headerValue, connection: connection)
    }

    private static func drainCommandsPayload(
        forTab tabId: String?,
        lock: OSAllocatedUnfairLock<[String: [BridgeCommand]]>
    ) -> Data {
        let cmds: [BridgeCommand] = lock.withLock { map in
            if let tabId, let perTab = map[tabId] {
                map[tabId] = nil
                return perTab
            } else if tabId == nil, let firstKey = map.keys.first {
                let perTab = map[firstKey] ?? []
                map[firstKey] = nil
                return perTab
            }
            return []
        }
        return (try? JSONEncoder().encode(BridgeCommandsEnvelope(commands: cmds))) ?? Data("{\"commands\":[]}".utf8)
    }

    private static func sendHTTPResponse(
        status: String,
        body: Data,
        allowedOrigin: String?,
        connection: NWConnection
    ) {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
        ]
        if let allowedOrigin {
            headerLines.append("Access-Control-Allow-Origin: \(allowedOrigin)")
            headerLines.append("Vary: Origin")
            headerLines.append("Access-Control-Allow-Methods: GET, POST, OPTIONS")
            headerLines.append("Access-Control-Allow-Headers: Content-Type")
        }
        headerLines.append("Connection: close")
        headerLines.append("")
        headerLines.append("")
        var response = Data(headerLines.joined(separator: "\r\n").utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Browser Extension & Userscript Assets

    func writeAssets(to extDir: URL) {
        try? FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)

        let matches = [
            "*://music.youtube.com/*",
            "*://www.youtube.com/*",
            "*://*.paramountplus.com/*",
            "*://www.netflix.com/*",
            "*://www.disneyplus.com/*",
            "*://*.max.com/*",
            "*://www.primevideo.com/*",
            "*://www.twitch.tv/*",
            "*://kick.com/*",
            "*://www.crunchyroll.com/*",
            "*://open.spotify.com/*",
            "*://soundcloud.com/*",
            "*://tv.apple.com/*",
            "*://music.apple.com/*"
        ]
        let matchesJSON = matches.map { "\"\($0)\"" }.joined(separator: ",\n        ")

        // Manifest V3 for Chrome and Firefox alike. The gecko id lets Firefox Developer Edition and
        // Nightly keep it installed; the page script runs in the page's own world to reach the player.
        let manifest = """
        {
          "manifest_version": 3,
          "name": "Glanceify Media Bridge",
          "version": "1.3.0",
          "description": "Sincroniza título, carátula, posición exacta y volumen por pestaña con Glanceify.",
          "browser_specific_settings": {
            "gecko": {
              "id": "media-bridge@glanceify.app",
              "strict_min_version": "128.0"
            }
          },
          "host_permissions": [
            \(matchesJSON),
            "http://127.0.0.1:49872/*"
          ],
          "content_scripts": [
            {
              "matches": [
                \(matchesJSON)
              ],
              "js": ["content.js"],
              "run_at": "document_idle"
            },
            {
              "matches": ["*://music.youtube.com/*", "*://www.youtube.com/*"],
              "js": ["page_bridge.js"],
              "run_at": "document_idle",
              "world": "MAIN"
            }
          ],
          "web_accessible_resources": [
            {
              "resources": ["page_bridge.js"],
              "matches": ["*://music.youtube.com/*", "*://www.youtube.com/*"]
            }
          ]
        }
        """

        let pageBridge = """
        (() => {
          if (window.__dbcPageBridge) return;
          window.__dbcPageBridge = true;
          window.addEventListener("message", (event) => {
            if (event.source !== window || !event.data || event.data.source !== "dbc-ext") return;
            const player = document.getElementById("movie_player");
            if (!player) return;
            const cmd = event.data.cmd;
            if (cmd.type === "setVolume") {
              const pct = Math.round(Math.max(0, Math.min(1, cmd.value)) * 100);
              if (typeof player.setVolume === "function") player.setVolume(pct);
              if (pct > 0 && typeof player.isMuted === "function" && player.isMuted() && typeof player.unMute === "function") {
                player.unMute();
              } else if (pct === 0 && typeof player.mute === "function") {
                player.mute();
              }
              const slider = document.querySelector("#volume-slider, tp-yt-paper-slider#volume-slider");
              if (slider) {
                slider.value = pct;
                slider.dispatchEvent(new Event("input", { bubbles: true }));
                slider.dispatchEvent(new Event("change", { bubbles: true }));
              }
            } else if (cmd.type === "setMuted") {
              if (cmd.muted && typeof player.mute === "function") player.mute();
              if (!cmd.muted && typeof player.unMute === "function") player.unMute();
            } else if (cmd.type === "seek") {
              const sec = Math.max(0, Number(cmd.value) || 0);
              if (typeof player.seekTo === "function") player.seekTo(sec, true);
            }
          });
        })();
        """

        let contentJS = """
        (() => {
          const BRIDGE = "http://127.0.0.1:49872";
          const tabId = (() => {
            try {
              const existing = sessionStorage.getItem("__gfy_tab_id");
              if (existing) return existing;
              const created = (crypto.randomUUID ? crypto.randomUUID() : String(Date.now() + Math.random()));
              sessionStorage.setItem("__gfy_tab_id", created);
              return created;
            } catch (_) {
              return String(Date.now() + Math.random());
            }
          })();

          // Older browsers without main-world content scripts get the page script injected instead.
          try {
            const runtime = (typeof chrome !== "undefined" ? chrome : browser).runtime;
            const version = Number((navigator.userAgent.match(/(?:Chrome|Firefox)\\/(\\d+)/) || [])[1] || 0);
            const hasMainWorld = /Firefox\\//.test(navigator.userAgent) ? version >= 128 : version >= 111;
            if (!hasMainWorld) {
              const s = document.createElement("script");
              s.src = runtime.getURL("page_bridge.js");
              (document.head || document.documentElement).appendChild(s);
            }
          } catch (_) {}

          function pickMedia() {
            const all = Array.from(document.querySelectorAll("video, audio"));
            return all.find(e => !e.paused && e.readyState > 0)
              || all.find(e => e.readyState > 0 || e.currentSrc)
              || all[0];
          }

          function readMetadata() {
            const host = location.hostname;
            const media = pickMedia();
            const playing = media ? !media.paused : false;
            const volume = media ? media.volume : 1;
            const muted = media ? media.muted : false;
            const currentTime = media && Number.isFinite(media.currentTime) ? media.currentTime : 0;
            const duration = media && Number.isFinite(media.duration) ? media.duration : 0;
            const rate = media && Number.isFinite(media.playbackRate) ? media.playbackRate : 1;
            let title = "";
            let artist = "";
            let artwork = "";
            let source = host;
            let isVideo = true;
            let videoId = new URLSearchParams(location.search).get("v") || "";
            let domLyrics = "";

            if (host.includes("music.youtube.com")) {
              source = "YouTube Music";
              isVideo = false;
              title = document.querySelector("ytmusic-player-bar .title")?.textContent?.trim() || "";
              artist = document.querySelector("ytmusic-player-bar .byline")?.textContent?.trim() || "";
              artwork = document.querySelector("ytmusic-player-bar img.image")?.src || "";
              if (!videoId) {
                const link = document.querySelector("ytmusic-player-bar a.ytp-title-link, ytmusic-player-bar .ytp-title-link")?.href || "";
                try { videoId = new URL(link).searchParams.get("v") || ""; } catch (_) {}
              }
              const timedNodes = Array.from(document.querySelectorAll("ytmusic-lyrics-renderer .lyrics-line, ytmusic-timed-lyrics .lyrics-line"));
              if (timedNodes.length) {
                domLyrics = timedNodes.map(n => n.textContent?.trim()).filter(Boolean).join("\\n");
              } else {
                domLyrics = document.querySelector("ytmusic-tab-renderer ytmusic-description-shelf-renderer .description.ytmusic-description-shelf-renderer")?.textContent?.trim() || "";
              }
              if (domLyrics.length > 12000) domLyrics = domLyrics.slice(0, 12000);
            } else if (host.includes("youtube.com")) {
              source = "YouTube";
              title = document.querySelector("h1.ytd-watch-metadata")?.textContent?.trim() || "";
              artist = document.querySelector("#owner #channel-name a")?.textContent?.trim() || "";
            } else if (host.includes("paramountplus.com")) {
              source = "Paramount+";
            } else if (host.includes("netflix.com")) {
              source = "Netflix";
            } else if (host.includes("disneyplus.com")) {
              source = "Disney+";
            } else if (host.includes("max.com")) {
              source = "Max";
            } else if (host.includes("primevideo.com")) {
              source = "Prime Video";
            } else if (host.includes("twitch.tv")) {
              source = "Twitch";
            } else if (host.includes("spotify.com")) {
              source = "Spotify Web";
              isVideo = false;
            } else if (host.includes("soundcloud.com")) {
              source = "SoundCloud";
              isVideo = false;
            } else if (host.includes("music.apple.com")) {
              source = "Apple Music";
              isVideo = false;
            }

            const ms = navigator.mediaSession?.metadata;
            if (ms) {
              if (!title && ms.title) title = ms.title;
              if (!artist && ms.artist) artist = ms.artist;
              if (!artwork && ms.artwork?.length) {
                artwork = ms.artwork[ms.artwork.length - 1].src || "";
              }
            }
            if (!artwork && videoId) {
              artwork = `https://i.ytimg.com/vi/${videoId}/hqdefault.jpg`;
            }
            if (!title) {
              title = document.title
                .replace(/^Watch\\s+/i, "")
                .replace(/\\s+[-|]\\s+(YouTube Music|YouTube|Paramount\\+.*)$/i, "")
                .trim();
            }
            return { tabId, url: location.href, title, artist, artwork, playing, volume, muted, source, isVideo, currentTime, duration, rate, videoId, domLyrics };
          }

          function applyCommand(cmd) {
            const media = pickMedia();
            if (cmd.type === "setVolume") {
              const v = Math.max(0, Math.min(1, Number(cmd.value) || 0));
              if (media) {
                media.volume = v;
                media.muted = v <= 0.001;
              }
              window.postMessage({ source: "dbc-ext", cmd }, "*");
            } else if (cmd.type === "setMuted") {
              if (media) media.muted = !!cmd.muted;
              window.postMessage({ source: "dbc-ext", cmd }, "*");
            } else if (cmd.type === "seek") {
              const sec = Math.max(0, Number(cmd.value) || 0);
              if (media && Number.isFinite(media.duration) && media.duration > 0) {
                media.currentTime = Math.min(sec, media.duration);
              }
              window.postMessage({ source: "dbc-ext", cmd }, "*");
            } else if (cmd.type === "toggle") {
              const btn = document.querySelector("ytmusic-player-bar .play-pause-button, .ytp-play-button, button[aria-label*='Pause'], button[aria-label*='Play']");
              if (btn) btn.click();
              else if (media) { if (media.paused) media.play(); else media.pause(); }
            } else if (cmd.type === "next") {
              const btn = document.querySelector("ytmusic-player-bar .next-button, .ytp-next-button");
              if (btn) btn.click();
            } else if (cmd.type === "previous") {
              const btn = document.querySelector("ytmusic-player-bar .previous-button, .ytp-prev-button");
              if (btn) btn.click();
            }
          }

          let syncTimer = null;
          let syncing = false;
          function isPlayingNow() {
            const media = pickMedia();
            return !!(media && !media.paused);
          }

          function scheduleSync() {
            if (syncTimer) {
              clearTimeout(syncTimer);
              syncTimer = null;
            }
            const playing = isPlayingNow();
            if (document.hidden && !playing) {
              return;
            }
            syncTimer = setTimeout(sync, playing ? 2000 : 6000);
          }

          async function sync() {
            if (syncing) return;
            syncing = true;
            try {
              const state = readMetadata();
              if (state.title) {
                const res = await fetch(`${BRIDGE}/state`, {
                  method: "POST",
                  headers: { "Content-Type": "application/json" },
                  body: JSON.stringify(state)
                });
                const data = await res.json();
                if (Array.isArray(data.commands)) {
                  data.commands.forEach(applyCommand);
                }
              }
            } catch (_) {}
            syncing = false;
            scheduleSync();
          }

          for (const evt of ["play", "pause", "volumechange", "seeked", "ratechange", "loadedmetadata"]) {
            document.addEventListener(evt, (e) => {
              if (e.target instanceof HTMLMediaElement) sync();
            }, true);
          }
          document.addEventListener("visibilitychange", () => {
            if (!document.hidden || isPlayingNow()) sync();
            else scheduleSync();
          });

          sync();
        })();
        """

        let userscript = """
        // ==UserScript==
        // @name         Glanceify Media Bridge
        // @namespace    app.glanceify.Glanceify
        // @version      1.3.0
        // @description  Sincroniza carátula, controles y volumen por pestaña con Glanceify.
        // @match        *://music.youtube.com/*
        // @match        *://www.youtube.com/*
        // @match        *://*.paramountplus.com/*
        // @match        *://www.netflix.com/*
        // @match        *://www.disneyplus.com/*
        // @match        *://*.max.com/*
        // @match        *://www.primevideo.com/*
        // @match        *://www.twitch.tv/*
        // @match        *://kick.com/*
        // @match        *://www.crunchyroll.com/*
        // @match        *://open.spotify.com/*
        // @match        *://soundcloud.com/*
        // @grant        none
        // ==/UserScript==

        \(contentJS)
        """

        try? manifest.write(to: extDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? pageBridge.write(to: extDir.appendingPathComponent("page_bridge.js"), atomically: true, encoding: .utf8)
        try? contentJS.write(to: extDir.appendingPathComponent("content.js"), atomically: true, encoding: .utf8)
        try? userscript.write(to: extDir.appendingPathComponent("glanceify.user.js"), atomically: true, encoding: .utf8)
        packageForFirefox(in: extDir)
    }

    /// Zips the extension into an `.xpi`, the form Firefox installs from a file.
    private func packageForFirefox(in extDir: URL) {
        let package = extDir.appendingPathComponent("glanceify-bridge.xpi")
        try? FileManager.default.removeItem(at: package)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = extDir
        zip.arguments = ["-q", "-X", package.lastPathComponent, "manifest.json", "content.js", "page_bridge.js"]
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        do {
            try zip.run()
            zip.waitUntilExit()
        } catch {
            Diagnostics.log("bridge package failed: \((error as NSError).code)")
        }
    }
}
