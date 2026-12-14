import Foundation
import os

/// Now-playing info for macOS versions that no longer answer `MRMediaRemoteGetNowPlayingInfo`
/// from third-party apps. A small JavaScript-for-Automation helper (run by the system's own
/// `osascript`, which is still allowed to ask) prints one JSON line whenever the info changes.
///
/// Browsers such as Firefox publish the title and the play state but usually not the position,
/// so the position is carried here: a published position wins; otherwise the track is assumed to
/// start when its title first shows up, and pauses are subtracted as they are seen.
nonisolated final class NowPlayingScriptProbe: @unchecked Sendable {
    static let shared = NowPlayingScriptProbe()

    private struct Raw: Sendable {
        var title = ""
        var artist = ""
        var album = ""
        var contentItemID = ""
        var elapsed: Double?
        var duration = 0.0
        var rate = 1.0
        var timestamp: Date?
        var playing = false
        var pid: Int32 = 0
        var bundleID = ""
    }

    private struct State {
        var process: Process?
        var enabled = false
        var directWorks = false
        var buffer = Data()
        var raw: Raw?
        var artwork: Data?
        var onChange: (@Sendable () -> Void)?
        // Dead reckoning.
        var trackTitle = ""
        var base = 0.0
        var baseAt = Date()
        var basePlaying = false
        var lastTimestamp: Date?
        /// When the current title first showed up: the moment this track started.
        var trackStartedAt: Date?
        var lastLaunch = Date.distantPast
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    private let queue = DispatchQueue(label: "app.glanceify.Glanceify.nowplaying", qos: .utility)

    private init() {}

    /// Called while the dashboard is visible; the helper only lives as long as it is wanted.
    func setEnabled(_ enabled: Bool, onChange: (@Sendable () -> Void)? = nil) {
        let toStop: Process? = lock.withLock { state in
            state.enabled = enabled
            if let onChange { state.onChange = onChange }
            guard !enabled else { return nil }
            let running = state.process
            state.process = nil
            state.raw = nil
            return running
        }
        toStop?.terminate()
    }

    /// The direct MediaRemote call answered, so the helper is not needed on this system.
    func noteDirectAccessWorks() {
        let toStop: Process? = lock.withLock { state in
            guard !state.directWorks else { return nil }
            state.directWorks = true
            let running = state.process
            state.process = nil
            state.raw = nil
            return running
        }
        toStop?.terminate()
    }

    /// Same shape as `gfy_media_now_playing_info()`, or nil when nothing is playing.
    func currentInfo(now: Date = Date(), allowLaunch: Bool = true) -> [String: Any]? {
        struct Snapshot: Sendable {
            var raw: Raw
            var elapsed: Double
            var artwork: Data?
            var trackStartedAt: Date?
        }
        let (needsLaunch, snapshot): (Bool, Snapshot?) = lock.withLock { state in
            guard state.enabled, !state.directWorks else { return (false, nil) }
            let launch = allowLaunch && state.process == nil && now.timeIntervalSince(state.lastLaunch) > 5
            if launch { state.lastLaunch = now }
            guard let raw = state.raw, !raw.title.isEmpty else { return (launch, nil) }
            var elapsed = state.base
            if state.basePlaying {
                elapsed += max(0, now.timeIntervalSince(state.baseAt)) * (raw.rate > 0.05 ? raw.rate : 1)
            }
            if raw.duration > 0 { elapsed = min(elapsed, raw.duration) }
            return (launch, Snapshot(raw: raw, elapsed: max(0, elapsed), artwork: state.artwork, trackStartedAt: state.trackStartedAt))
        }
        if needsLaunch {
            queue.async { [self] in launch() }
        }
        guard let snapshot else { return nil }
        let raw = snapshot.raw
        var out: [String: Any] = [
            "title": raw.title,
            "artist": raw.artist,
            "album": raw.album,
            "contentItemID": raw.contentItemID,
            "elapsed": snapshot.elapsed,
            "duration": raw.duration,
            "rate": raw.playing ? max(raw.rate, 0.0) : 0.0,
            "pid": Int(raw.pid),
            "isPlaying": raw.playing,
            "bundleID": raw.bundleID,
        ]
        if let artwork = snapshot.artwork { out["artworkData"] = artwork }
        if let started = snapshot.trackStartedAt { out["trackStartedAt"] = started }
        return out
    }

    // MARK: - Helper process

    private func launch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", Self.script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.consume(data)
        }
        process.terminationHandler = { [weak self] finished in
            self?.lock.withLock { state in
                if state.process === finished { state.process = nil }
            }
        }
        do {
            try process.run()
        } catch {
            Diagnostics.log("now-playing helper failed to start: \((error as NSError).code)")
            return
        }
        let keep = lock.withLock { state -> Bool in
            guard state.enabled, !state.directWorks, state.process == nil else { return false }
            state.process = process
            state.buffer.removeAll()
            return true
        }
        if !keep { process.terminate() }
    }

    private func consume(_ data: Data) {
        let lines: [Data] = lock.withLock { state in
            var complete: [Data] = []
            state.buffer.append(data)
            while let newline = state.buffer.firstIndex(of: 0x0A) {
                complete.append(Data(state.buffer[state.buffer.startIndex..<newline]))
                state.buffer.removeSubrange(state.buffer.startIndex...newline)
            }
            if state.buffer.count > 4_000_000 { state.buffer.removeAll() }
            return complete
        }
        var changed = false
        for line in lines {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if object["hb"] != nil { continue }
            apply(object, now: Date())
            changed = true
        }
        if changed {
            let callback = lock.withLock { $0.onChange }
            callback?()
        }
    }

    private func apply(_ object: [String: Any], now: Date) {
        var raw = Raw()
        raw.title = (object["t"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        raw.artist = object["a"] as? String ?? ""
        raw.album = object["al"] as? String ?? ""
        raw.contentItemID = object["id"] as? String ?? ""
        raw.elapsed = (object["el"] as? NSNumber)?.doubleValue
        raw.duration = (object["du"] as? NSNumber)?.doubleValue ?? 0
        raw.rate = (object["r"] as? NSNumber)?.doubleValue ?? 1
        raw.timestamp = (object["ts"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        raw.playing = (object["p"] as? NSNumber)?.boolValue ?? false
        raw.pid = Int32((object["pid"] as? NSNumber)?.intValue ?? 0)
        raw.bundleID = object["b"] as? String ?? ""
        let artwork = (object["art"] as? String).flatMap { Data(base64Encoded: $0) }

        let update = raw
        lock.withLock { state in
            Self.advance(&state, with: update, now: now)
            if state.raw?.title != update.title { state.artwork = nil }
            if let artwork { state.artwork = artwork }
            state.raw = update
        }
    }

    /// Carries the position across info updates that do not state it.
    private static func advance(_ state: inout State, with raw: Raw, now: Date) {
        // The stamp is when the player last touched its info; it can never be in the future.
        let stamp = raw.timestamp.map { min($0, now) }
        let stampMoved = stamp != nil && stamp != state.lastTimestamp
        defer { state.lastTimestamp = stamp }
        if raw.title != state.trackTitle { state.trackStartedAt = stamp ?? now }

        if let elapsed = raw.elapsed {
            state.trackTitle = raw.title
            state.base = max(0, elapsed)
            state.baseAt = stamp ?? now
            state.basePlaying = raw.playing
            return
        }
        if raw.title != state.trackTitle {
            // New track with no position: it started when its info appeared.
            state.trackTitle = raw.title
            state.base = 0
            state.baseAt = stamp ?? now
            state.basePlaying = raw.playing
            return
        }
        // Same track, info touched again (pause, resume, artwork): keep the position continuous.
        let at = stampMoved ? (stamp ?? now) : now
        if state.basePlaying {
            state.base += max(0, at.timeIntervalSince(state.baseAt)) * (raw.rate > 0.05 ? raw.rate : 1)
        }
        state.baseAt = at
        state.basePlaying = raw.playing
    }

    /// Test hook: feeds one helper line and returns the position it implies at `now`.
    func feedForTesting(_ object: [String: Any], at now: Date) -> Double? {
        lock.withLock { $0.enabled = true }
        apply(object, now: now)
        return currentInfo(now: now, allowLaunch: false)?["elapsed"] as? Double
    }

    private static let script = #"""
    ObjC.import('Foundation');
    function run() {
      const bundle = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
      bundle.load;
      const Request = $.NSClassFromString('MRNowPlayingRequest');
      const out = $.NSFileHandle.fileHandleWithStandardOutput;
      const emit = (text) => out.writeData($(text + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
      if (!Request) { emit('{"t":""}'); return; }
      const P = 'kMRMediaRemoteNowPlayingInfo';
      const str = (info, key) => { const v = info.objectForKey(P + key); return v.isNil() ? '' : String(ObjC.unwrap(v.description)); };
      const num = (info, key) => { const v = info.objectForKey(P + key); return v.isNil() ? null : Number(v.doubleValue); };
      let last = '';
      let lastTitle = null;
      let idle = 0;
      while (true) {
        const state = { t: '' };
        try {
          const item = Request.localNowPlayingItem;
          const info = item.isNil() ? null : item.nowPlayingInfo;
          if (info && !info.isNil()) {
            state.t = str(info, 'Title');
            state.a = str(info, 'Artist');
            state.al = str(info, 'Album');
            state.id = str(info, 'ContentItemIdentifier');
            state.el = num(info, 'ElapsedTime');
            state.du = num(info, 'Duration') || 0;
            const rate = num(info, 'PlaybackRate');
            state.r = rate === null ? 1 : rate;
            const stamp = info.objectForKey(P + 'Timestamp');
            state.ts = stamp.isNil() ? null : Number(stamp.timeIntervalSince1970);
            state.p = !!Request.localIsPlaying;
            try {
              const client = Request.localNowPlayingPlayerPath.client;
              state.pid = Number(client.processIdentifier);
              state.b = String(ObjC.unwrap(client.bundleIdentifier) || '');
            } catch (e) {}
            if (state.t !== lastTitle) {
              try {
                const art = info.objectForKey(P + 'ArtworkData');
                if (!art.isNil() && art.length > 0 && art.length < 1500000) {
                  state.art = String(ObjC.unwrap(art.base64EncodedStringWithOptions(0)));
                }
              } catch (e) {}
            }
          }
        } catch (e) {}
        const art = state.art;
        delete state.art;
        const line = JSON.stringify(state);
        if (line !== last) {
          last = line;
          lastTitle = state.t;
          if (art) state.art = art;
          emit(JSON.stringify(state));
          idle = 0;
        } else if (++idle >= 10) {
          // Writing to a closed pipe ends this helper once the dashboard is gone.
          emit('{"hb":1}');
          idle = 0;
        }
        $.NSThread.sleepForTimeInterval(state.p ? 0.5 : 1.5);
      }
    }
    """#
}
