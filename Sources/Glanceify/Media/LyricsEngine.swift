import Foundation
import NaturalLanguage

/// Single timed or untimed lyric line for a track.
nonisolated struct LyricLine: Equatable, Sendable {
    var time: Double?
    var text: String
    /// When the line stops being sung, if the source says so.
    var end: Double? = nil
    /// English rendering shown under the line.
    var translation: String? = nil
    /// Kanji readings (furigana), from the lyrics themselves or resolved on device.
    var ruby: [RubySpan] = []
    /// Word or syllable timing measured by the source; empty when it only times whole lines.
    var words: [LyricWord] = []
    /// Karaoke cells built by `LyricsTiming`, each with its own start and end.
    var cells: [LyricCell] = []
}

/// Lyrics payload attached to a track, either synced via LRC/timed cues or proportionally divided.
nonisolated struct TrackLyrics: Equatable, Sendable {
    var trackKey: String
    var lines: [LyricLine]
    var isSynced: Bool
    var source: String
    var duration: Double
    var plainText: String? = nil
    /// Language the lyrics are sung in ("ja", "en", "es"…), when it could be told.
    var language: String? = nil
    /// True when the timing inside each line was measured (source or audio), not estimated.
    var isWordSynced: Bool = false
    /// Where the translation lines come from ("YouTube", "Apple"), nil while there are none.
    var translationSource: String? = nil
    /// Why there is no translation, when one was wanted.
    var translationNote: String? = nil
    /// The YouTube video whose own captions were consulted for this entry. Lyrics found by
    /// searching a title must not stand in for a video whose captions were never read.
    var checkedVideoID: String? = nil

    var hasFurigana: Bool {
        lines.contains { line in line.cells.contains { $0.reading != nil } }
    }

    var hasTranslation: Bool {
        lines.contains { !($0.translation ?? "").isEmpty }
    }

    /// Lines appear this long before they are sung, like a karaoke screen does.
    static let leadIn = 0.12

    /// Returns the active lyric index for `elapsed` seconds, or `nil` before the first line starts.
    func activeIndex(at elapsed: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var matched: Int?
        for (idx, line) in lines.enumerated() {
            guard let t = line.time else { continue }
            if t <= elapsed + Self.leadIn {
                matched = idx
            } else {
                break
            }
        }
        return matched
    }
}

nonisolated struct ResolvedLyricsPayload: Sendable {
    var entry: TrackLyrics
    var altTrackKey: String
    var resolvedVideoID: String?
    /// False when the video id was found by searching the title instead of read from the player,
    /// so its captions may belong to a different cut of the song.
    var videoIDIsExact: Bool = true
}

/// Asynchronous lyrics resolver, LRC parser and track metadata normalizer.
///
/// Order: the video's own captions in the language it is sung in, YouTube Music timed lyrics,
/// LRCLIB, NetEase (syllable-timed when it has it), plain lyrics, automatic captions.
/// Whatever wins is then matched against YouTube's word-timed speech recognition so the fill
/// follows the voice, and gets the uploader's English captions as its translation.
nonisolated enum LyricsEngine {
    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    static func supportsLyrics(_ item: MediaItem) -> Bool {
        let s = item.source.lowercased()
        if s.contains("youtube") || s.contains("spotify") || s.contains("música")
            || s.contains("apple music") || s.contains("soundcloud") {
            return true
        }
        return !item.isVideo
    }

    static func trackLyricsKey(title: String, artist: String) -> String {
        let cleaned = cleanTrackMetadata(title: title, artist: artist)
        return "track:\(cleaned.title.lowercased())|\(cleaned.artist.lowercased())"
    }

    static func lyricsKey(for item: MediaItem) -> String {
        if let vid = item.videoID, !vid.isEmpty {
            return "yt:\(vid)"
        }
        return trackLyricsKey(title: item.title, artist: item.artist)
    }

    /// Language of a set of lyric lines: kana means Japanese, otherwise ask the system recogniser.
    static func detectLanguage(of lines: [LyricLine]) -> String? {
        if LyricsTiming.looksJapanese(lines) { return "ja" }
        let sample = lines.prefix(60).map(\.text).joined(separator: "\n")
        guard sample.count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }

    private struct Candidate {
        var lines: [LyricLine]
        var source: String
        var isSynced: Bool
        var hasWordTiming: Bool = false
        var plainText: String? = nil
        var language: String? = nil
        /// How far speech alignment may move a line from the time the source gave it.
        var alignmentWindow: Double? = nil
    }

    static func resolveLyrics(
        trackKey: String,
        altTrackKey: String,
        rawTitle: String,
        rawArtist: String,
        source: String,
        videoID: String?,
        videoIDIsExact: Bool = true,
        knownDuration: Double,
        domLyrics: String,
        checkAppleMusicLocal: Bool
    ) async -> ResolvedLyricsPayload {
        let cleaned = cleanTrackMetadata(title: rawTitle, artist: rawArtist)
        let isYouTubeSource = source.lowercased().contains("youtube")
        var resolvedVid = videoID
        var resolvedIsExact = videoIDIsExact

        // The video's own captions only count when this really is the video being played.
        var captions: CaptionBundle?
        if let vid = videoID, isYouTubeSource, videoIDIsExact {
            captions = await YouTubeCaptions.load(videoID: vid, titleHint: "\(rawTitle) \(rawArtist)")
            if let found = captions, knownDuration > 15, found.duration > 15, abs(found.duration - knownDuration) > 6 {
                captions = nil
            }
        }
        var duration = knownDuration > 0 ? knownDuration : (captions?.duration ?? 0)
        var candidate: Candidate?

        // 1. Captions written by the uploader in the language the song is sung in.
        if let captions, captions.original.count >= 4 {
            candidate = Candidate(
                lines: captions.original.map { cue in
                    // The uploader's romaji gives the readings of this song's kanji.
                    let ruby = cue.romaji.flatMap { JapaneseText.rubyFromRomaji(text: cue.text, romaji: $0) } ?? []
                    return LyricLine(time: cue.start, text: cue.text, end: cue.end, ruby: ruby)
                },
                source: "YouTube CC",
                isSynced: true,
                language: captions.originalLanguage,
                alignmentWindow: 2.5
            )
        }

        // 2. YouTube Music timed lyrics.
        var ytmLyrics: (timedLines: [LyricLine]?, plainText: String)?
        if candidate == nil, resolvedVid != nil || isYouTubeSource {
            if resolvedVid == nil && !cleaned.title.isEmpty {
                let query = cleaned.artist.isEmpty ? cleaned.title : "\(cleaned.title) \(cleaned.artist)"
                resolvedVid = await searchYouTubeMusicVideoID(query: query)
                resolvedIsExact = false
            }
            if let vid = resolvedVid {
                if duration <= 0 {
                    duration = await fetchYouTubeDuration(videoID: vid)
                }
                ytmLyrics = await fetchYouTubeMusicLyrics(videoID: vid)
                if let timed = ytmLyrics?.timedLines, !timed.isEmpty {
                    candidate = Candidate(lines: timed, source: "YouTube Music", isSynced: true, alignmentWindow: 4)
                }
            }
        }

        // 3 + 4. LRCLIB and NetEase Cloud Music, asked together. NetEase wins when it times every
        // syllable and agrees with LRCLIB about where the lines fall (same cut of the song).
        // First with the title the player reports, then with the video's own title: a player can
        // report "Boogie in the Lost Forest" for a video titled 迷い森のブギー, and lyric sites
        // list the song under its original name.
        var lrcMatch: (synced: String, plain: String, duration: Double)?
        var neteaseMatch: (lines: [LyricLine], plain: String, duration: Double, wordTimed: Bool)?
        var identities: [(title: String, artist: String, raw: String)] = [(cleaned.title, cleaned.artist, rawTitle)]
        if let captions, !captions.videoTitle.isEmpty {
            let own = cleanTrackMetadata(title: captions.videoTitle, artist: captions.videoAuthor)
            if !own.title.isEmpty, !titlesRoughlyMatch(own.title, cleaned.title) || own.artist.lowercased() != cleaned.artist.lowercased() {
                identities.append((own.title, own.artist, captions.videoTitle))
            }
        }
        for identity in identities where candidate == nil {
            let durationHint = duration
            async let lrcTask = searchLRCLIB(
                title: identity.title,
                artist: identity.artist,
                rawTitle: identity.raw,
                knownDuration: durationHint
            )
            async let neteaseTask = searchNetEaseLyrics(title: identity.title, artist: identity.artist, knownDuration: durationHint)
            let foundLRC = await lrcTask
            let foundNetEase = await neteaseTask
            if lrcMatch == nil { lrcMatch = foundLRC }
            if neteaseMatch == nil { neteaseMatch = foundNetEase }

            let lrcLines = foundLRC.map { $0.synced.isEmpty ? [] : parseLRC($0.synced) } ?? []
            if let ne = foundNetEase, ne.wordTimed, !ne.lines.isEmpty,
               lrcLines.isEmpty || sameCut(ne.lines, lrcLines) {
                if duration <= 0 { duration = ne.duration }
                candidate = Candidate(lines: ne.lines, source: "NetEase", isSynced: true, hasWordTiming: true, alignmentWindow: 8)
            } else if !lrcLines.isEmpty {
                if duration <= 0 { duration = foundLRC?.duration ?? 0 }
                candidate = Candidate(
                    lines: lrcLines,
                    source: "LRCLIB",
                    isSynced: true,
                    hasWordTiming: lrcLines.contains { !$0.words.isEmpty },
                    alignmentWindow: 8
                )
            } else if let ne = foundNetEase, !ne.lines.isEmpty {
                if duration <= 0 { duration = ne.duration }
                candidate = Candidate(lines: ne.lines, source: "NetEase", isSynced: true, hasWordTiming: ne.wordTimed, alignmentWindow: 8)
            }
        }

        // 5. Untimed lyrics: spread over the track, then pulled onto the voice if it was recognised.
        if candidate == nil {
            var plain: (text: String, source: String)?
            if let ytm = ytmLyrics, !ytm.plainText.isEmpty, isYouTubeSource {
                plain = (ytm.plainText, "YouTube Music")
            } else if let lrc = lrcMatch, !lrc.plain.isEmpty {
                plain = (lrc.plain, "LRCLIB")
            } else if let ne = neteaseMatch, !ne.plain.isEmpty {
                plain = (ne.plain, "NetEase")
            } else if let ytm = ytmLyrics, !ytm.plainText.isEmpty {
                plain = (ytm.plainText, "YouTube Music")
            } else if !domLyrics.isEmpty {
                plain = (domLyrics, "YouTube Music")
            } else if checkAppleMusicLocal,
                      let local = AppleScriptRunner.runSync("tell application \"Music\" to get lyrics of current track"),
                      !local.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                plain = (local, locOffMain("Music", "Música"))
            }
            if let plain {
                let divided = dividePlainLyrics(plain.text, duration: duration)
                if !divided.isEmpty {
                    candidate = Candidate(lines: divided, source: plain.source, isSynced: false, plainText: plain.text)
                }
            }
        }

        // 6. Nothing written anywhere: what YouTube's speech recognition heard.
        if candidate == nil, let captions, captions.speechLines.count >= 6 {
            candidate = Candidate(
                lines: captions.speechLines.map { LyricLine(time: $0.start, text: $0.text, end: $0.end) },
                source: "YouTube (auto)",
                isSynced: true,
                hasWordTiming: true,
                language: captions.speechLanguage
            )
        }

        let checkedVideoID = (isYouTubeSource && videoIDIsExact) ? videoID : nil
        guard var chosen = candidate else {
            return ResolvedLyricsPayload(
                entry: TrackLyrics(trackKey: trackKey, lines: [], isSynced: false, source: "", duration: duration, checkedVideoID: checkedVideoID),
                altTrackKey: altTrackKey,
                resolvedVideoID: resolvedVid,
                videoIDIsExact: resolvedIsExact
            )
        }

        var lines = LyricsTiming.finalize(chosen.lines, duration: duration)
        let language = chosen.language ?? detectLanguage(of: lines)
        var wordSynced = chosen.hasWordTiming

        // Follow the voice: match the lyrics to the words YouTube heard, with their real times.
        if let captions, captions.speech.count >= 12, chosen.source != "YouTube (auto)",
           language == nil || captions.speechLanguage == nil || language == captions.speechLanguage {
            let result = LyricsTiming.align(
                lines, to: captions.speech,
                window: chosen.isSynced ? chosen.alignmentWindow : nil,
                duration: duration
            )
            if chosen.hasWordTiming {
                // Syllable timing measured by the source is finer than anything heard here; the
                // voice only tells whether this video runs ahead of or behind that recording.
                if result.anchoredFraction >= 0.4, let shift = medianShift(from: lines, to: result.lines), abs(shift) > 0.3 {
                    lines = LyricsTiming.shifted(lines, by: shift)
                }
            } else if chosen.isSynced {
                if result.anchoredFraction >= 0.25 {
                    lines = result.lines
                    wordSynced = result.anchoredFraction >= 0.5
                }
            } else if result.anchoredFraction >= 0.45, result.anchoredLines >= 4 {
                lines = result.lines
                chosen.isSynced = true
                chosen.plainText = nil
                chosen.source += " + voz"
                wordSynced = result.anchoredFraction >= 0.6
            }
        }

        // Uploader's English captions as the translation line.
        var translationSource: String?
        if let captions, !captions.english.isEmpty, language != "en", chosen.isSynced {
            let paired = YouTubeCaptions.attachTranslations(captions.english, to: lines, duration: duration)
            if paired.matched * 5 >= lines.count * 2 {
                lines = paired.lines
                translationSource = "YouTube"
            }
        }

        return ResolvedLyricsPayload(
            entry: TrackLyrics(
                trackKey: trackKey,
                lines: lines,
                isSynced: chosen.isSynced,
                source: chosen.source,
                duration: duration,
                plainText: chosen.plainText,
                language: language,
                isWordSynced: wordSynced,
                translationSource: translationSource,
                checkedVideoID: checkedVideoID
            ),
            altTrackKey: altTrackKey,
            resolvedVideoID: resolvedVid,
            videoIDIsExact: resolvedIsExact
        )
    }

    /// Two timed versions of the same lyrics belong to the same recording when their lines start
    /// at about the same moments.
    private static func sameCut(_ a: [LyricLine], _ b: [LyricLine]) -> Bool {
        let bTimes = b.compactMap(\.time)
        guard !bTimes.isEmpty else { return false }
        var gaps: [Double] = []
        for time in a.prefix(12).compactMap(\.time) {
            gaps.append(bTimes.map { abs($0 - time) }.min() ?? .infinity)
        }
        guard gaps.count >= 3 else { return false }
        gaps.sort()
        return gaps[gaps.count / 2] <= 1.2
    }

    /// Typical amount the aligned lines moved, counting only lines that actually moved onto the voice.
    private static func medianShift(from original: [LyricLine], to aligned: [LyricLine]) -> Double? {
        guard original.count == aligned.count else { return nil }
        var shifts: [Double] = []
        for (before, after) in zip(original, aligned) {
            guard let a = before.time, let b = after.time, before.cells != after.cells else { continue }
            shifts.append(b - a)
        }
        guard shifts.count >= 4 else { return nil }
        shifts.sort()
        let median = shifts[shifts.count / 2]
        // Only a consistent offset is a different cut; scattered moves are recognition noise.
        let close = shifts.filter { abs($0 - median) <= 0.6 }.count
        return close * 3 >= shifts.count * 2 ? median : nil
    }

    // MARK: - HTTP Providers

    /// Lyric providers are asked without cookies. NetEase in particular answers a search that
    /// carries its tracking cookie with unrelated songs, which silently broke every lookup after
    /// the first one.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    private static func httpData(request: URLRequest) async -> Data? {
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static func searchLRCLIB(
        title: String,
        artist: String,
        rawTitle: String,
        knownDuration: Double
    ) async -> (synced: String, plain: String, duration: Double)? {
        var queries: [(track: String?, artist: String?, q: String?)] = []
        if !title.isEmpty && !artist.isEmpty {
            queries.append((title, artist, nil))
        }
        if !title.isEmpty {
            queries.append((nil, nil, artist.isEmpty ? title : "\(title) \(artist)"))
            if !artist.isEmpty {
                queries.append((title, nil, nil))
            }
        }
        if queries.isEmpty && !rawTitle.isEmpty {
            queries.append((nil, nil, rawTitle))
        }

        var bestPlain: (synced: String, plain: String, duration: Double)? = nil

        for query in queries {
            var comps = URLComponents(string: "https://lrclib.net/api/search")!
            var items: [URLQueryItem] = []
            if let track = query.track { items.append(URLQueryItem(name: "track_name", value: track)) }
            if let art = query.artist { items.append(URLQueryItem(name: "artist_name", value: art)) }
            if let q = query.q { items.append(URLQueryItem(name: "q", value: q)) }
            comps.queryItems = items
            guard let url = comps.url else { continue }

            var req = URLRequest(url: url, timeoutInterval: 3.5)
            req.cachePolicy = .returnCacheDataElseLoad
            req.setValue("Glanceify/1.0", forHTTPHeaderField: "User-Agent")

            guard let data = await httpData(request: req),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !arr.isEmpty else { continue }

            if let match = pickBestLRCLIBEntry(arr, targetTitle: title, knownDuration: knownDuration) {
                if !match.synced.isEmpty { return match }
                if bestPlain == nil && !match.plain.isEmpty { bestPlain = match }
            }
        }
        return bestPlain
    }

    private static func pickBestLRCLIBEntry(
        _ entries: [[String: Any]],
        targetTitle: String,
        knownDuration: Double
    ) -> (synced: String, plain: String, duration: Double)? {
        var bestScore = -1.0
        var bestResult: (synced: String, plain: String, duration: Double)? = nil

        for entry in entries.prefix(12) {
            if (entry["instrumental"] as? Bool) == true { continue }
            let trackName = (entry["trackName"] as? String) ?? (entry["name"] as? String) ?? ""
            guard targetTitle.isEmpty || titlesRoughlyMatch(targetTitle, trackName) else { continue }

            let synced = (entry["syncedLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let plain = (entry["plainLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !synced.isEmpty || !plain.isEmpty else { continue }

            let dur = (entry["duration"] as? NSNumber)?.doubleValue ?? 0
            if knownDuration > 15 && dur > 15 && abs(dur - knownDuration) > 35 {
                continue
            }

            var score = synced.isEmpty ? 1.0 : 5.0
            if knownDuration > 15 && dur > 15 {
                score += max(0, 2.0 - abs(dur - knownDuration) / 10.0)
            }
            if score > bestScore {
                bestScore = score
                bestResult = (synced, plain, dur)
            }
        }
        return bestResult
    }

    private static func searchNetEaseLyrics(
        title: String,
        artist: String,
        knownDuration: Double
    ) async -> (lines: [LyricLine], plain: String, duration: Double, wordTimed: Bool)? {
        guard !title.isEmpty else { return nil }
        var queries: [String] = []
        if !artist.isEmpty { queries.append("\(title) \(artist)") }
        queries.append(title)

        for query in queries {
            guard let url = URL(string: "https://music.163.com/api/search/get"),
                  let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let body = "s=\(encoded)&type=1&limit=6".data(using: .utf8) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 4.5)
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")

            guard let data = await httpData(request: req),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let songs = (obj["result"] as? [String: Any])?["songs"] as? [[String: Any]],
                  !songs.isEmpty else { continue }

            var ranked: [(id: Int64, duration: Double, score: Double)] = []
            for song in songs {
                guard let id = (song["id"] as? NSNumber)?.int64Value,
                      let name = song["name"] as? String else { continue }
                let lowerName = name.lowercased()
                if lowerName.contains("instrumental") || lowerName.contains("off vocal") || lowerName.contains("karaoke") {
                    continue
                }
                guard titlesRoughlyMatch(title, name) else { continue }
                let dur = ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000.0
                var score = 1.0
                if knownDuration > 15 && dur > 15 {
                    let diff = abs(dur - knownDuration)
                    if diff > 45 { continue }
                    score += max(0, 3.0 - diff / 10.0)
                }
                let artistNames = (song["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                if !artist.isEmpty && artistNames.contains(where: { $0.localizedCaseInsensitiveContains(artist) || artist.localizedCaseInsensitiveContains($0) }) {
                    score += 2.0
                }
                ranked.append((id, dur, score))
            }
            ranked.sort { $0.score > $1.score }

            var plainFallback: (lines: [LyricLine], plain: String, duration: Double, wordTimed: Bool)? = nil
            for cand in ranked.prefix(2) {
                guard let lyricURL = URL(string: "https://music.163.com/api/song/lyric/v1?id=\(cand.id)&cp=false&tv=0&lv=0&rv=0&kv=0&yv=0&ytv=0&yrv=0") else { continue }
                var lReq = URLRequest(url: lyricURL, timeoutInterval: 4.5)
                lReq.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                lReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
                guard let lData = await httpData(request: lReq),
                      let lObj = try? JSONSerialization.jsonObject(with: lData) as? [String: Any] else { continue }

                let rawYrc = ((lObj["yrc"] as? [String: Any])?["lyric"] as? String) ?? ""
                let syllables = parseNetEaseSyllables(rawYrc)
                if syllables.count >= 3 {
                    return (syllables, "", cand.duration, true)
                }

                let rawLrc = (((lObj["lrc"] as? [String: Any])?["lyric"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawLrc.isEmpty else { continue }
                let parsed = parseLRC(rawLrc)
                if parsed.count >= 3 {
                    return (parsed, "", cand.duration, parsed.contains { !$0.words.isEmpty })
                } else if plainFallback == nil {
                    // Often only credits ("作曲: …") or an "instrumental" marker: not lyrics.
                    let plain = cleanPlainLyrics(rawLrc)
                    if !plain.isEmpty {
                        plainFallback = ([], plain, cand.duration, false)
                    }
                }
            }
            if let plainFallback { return plainFallback }
        }
        return nil
    }

    /// NetEase "yrc": `[lineStart,lineDuration](start,duration,0)字(start,duration,0)字…`, all in
    /// milliseconds. Readings come inline as zero-length `（かな）` pieces after their kanji.
    static func parseNetEaseSyllables(_ raw: String) -> [LyricLine] {
        guard !raw.isEmpty,
              let lineRegex = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\](.*)$"#),
              let pieceRegex = try? NSRegularExpression(pattern: #"\((\d+),(\d+),\d+\)((?:(?!\(\d+,\d+,\d+\)).)*)"#) else {
            return []
        }
        var lines: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            guard let head = lineRegex.firstMatch(in: rawLine, range: NSRange(location: 0, length: ns.length)),
                  let lineStartMs = Double(ns.substring(with: head.range(at: 1))),
                  let lineDurationMs = Double(ns.substring(with: head.range(at: 2))) else { continue }
            let body = ns.substring(with: head.range(at: 3))
            let bodyNS = body as NSString

            var text = ""
            var words: [LyricWord] = []
            var ruby: [RubySpan] = []
            var reading: String?
            for piece in pieceRegex.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                guard let startMs = Double(bodyNS.substring(with: piece.range(at: 1))),
                      let durationMs = Double(bodyNS.substring(with: piece.range(at: 2))) else { continue }
                let offset = text.count
                var appended = 0
                for char in bodyNS.substring(with: piece.range(at: 3)) {
                    if reading != nil {
                        if char == "）" || char == ")" {
                            // The reading belongs to the kanji right before it, not to kanji that
                            // already got their own.
                            let chars = Array(text)
                            let floor = ruby.last.map { $0.offset + $0.length } ?? 0
                            var baseStart = chars.count
                            while baseStart > floor, JapaneseText.isKanji(chars[baseStart - 1]) { baseStart -= 1 }
                            if let captured = reading, !captured.isEmpty, baseStart < chars.count {
                                ruby.append(RubySpan(offset: baseStart, length: chars.count - baseStart, reading: captured))
                            }
                            reading = nil
                        } else {
                            reading?.append(char)
                        }
                    } else if (char == "（" || char == "("), let last = text.last, JapaneseText.isKanji(last) {
                        reading = ""
                    } else {
                        text.append(char)
                        appended += 1
                    }
                }
                if appended > 0 {
                    words.append(LyricWord(
                        start: startMs / 1000,
                        end: (startMs + max(durationMs, 0)) / 1000,
                        offset: offset,
                        length: appended
                    ))
                }
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !words.isEmpty else { continue }
            if lineStartMs < 6000 && isMetadataCreditLine(trimmed) { continue }
            lines.append(LyricLine(
                time: lineStartMs / 1000,
                text: text,
                end: (lineStartMs + lineDurationMs) / 1000,
                ruby: ruby,
                words: words
            ))
        }
        return lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }

    private static func searchYouTubeMusicVideoID(query: String) async -> String? {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") else { return nil }
        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241118.01.00",
                    "hl": "es"
                ]
            ],
            "query": query
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 3.5)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let data = await httpData(request: req),
              let text = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #""videoId"\s*:\s*"([a-zA-Z0-9_-]{11})""#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func fetchYouTubeDuration(videoID: String) async -> Double {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else { return 0 }
        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20241118.01.00"
                ]
            ],
            "videoId": videoID
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return 0 }
        var req = URLRequest(url: url, timeoutInterval: 3.5)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let data = await httpData(request: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let details = obj["videoDetails"] as? [String: Any] else { return 0 }
        if let str = details["lengthSeconds"] as? String, let val = Double(str) { return val }
        if let num = details["lengthSeconds"] as? NSNumber { return num.doubleValue }
        return 0
    }

    private static func fetchYouTubeMusicLyrics(videoID: String) async -> (timedLines: [LyricLine]?, plainText: String)? {
        guard let nextURL = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false") else { return nil }
        let nextPayload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241118.01.00",
                    "hl": "es"
                ]
            ],
            "videoId": videoID
        ]
        guard let nextBody = try? JSONSerialization.data(withJSONObject: nextPayload) else { return nil }
        var nextReq = URLRequest(url: nextURL, timeoutInterval: 3.5)
        nextReq.httpMethod = "POST"
        nextReq.httpBody = nextBody
        nextReq.setValue("application/json", forHTTPHeaderField: "Content-Type")

        guard let nextData = await httpData(request: nextReq),
              let nextObj = try? JSONSerialization.jsonObject(with: nextData) as? [String: Any] else { return nil }

        let tabs = (((nextObj["contents"] as? [String: Any])?["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any])?["tabbedRenderer"] as? [String: Any])?["watchNextTabbedResultsRenderer"] as? [String: Any]
        guard let tabArray = tabs?["tabs"] as? [[String: Any]] else { return nil }

        var lyricsBrowseID: String?
        for tab in tabArray {
            let tr = tab["tabRenderer"] as? [String: Any]
            let bid = ((tr?["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
            if let bid, bid.hasPrefix("MPLYt") {
                lyricsBrowseID = bid
                break
            }
        }
        guard let browseID = lyricsBrowseID,
              let browseURL = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false") else { return nil }

        // First try ANDROID_MUSIC for structured lines (and cueRange timestamps when present).
        let androidPayload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "ANDROID_MUSIC",
                    "clientVersion": "7.27.52",
                    "hl": "es"
                ]
            ],
            "browseId": browseID
        ]
        if let androidBody = try? JSONSerialization.data(withJSONObject: androidPayload) {
            var req = URLRequest(url: browseURL, timeoutInterval: 3.5)
            req.httpMethod = "POST"
            req.httpBody = androidBody
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let data = await httpData(request: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let comp = ((((obj["contents"] as? [String: Any])?["elementRenderer"] as? [String: Any])?["newElement"] as? [String: Any])?["type"] as? [String: Any])?["componentType"] as? [String: Any]
                let timedArr = (((comp?["model"] as? [String: Any])?["timedLyricsModel"] as? [String: Any])?["lyricsData"] as? [String: Any])?["timedLyricsData"] as? [[String: Any]]
                if let timedArr, !timedArr.isEmpty {
                    var timedLines: [LyricLine] = []
                    var plainLines: [String] = []
                    for entry in timedArr {
                        let lineText = (entry["lyricLine"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !lineText.isEmpty else { continue }
                        plainLines.append(lineText)
                        if let cue = entry["cueRange"] as? [String: Any],
                           let startMs = (cue["startTimeMilliseconds"] as? NSNumber)?.doubleValue
                            ?? (cue["startTimeMilliseconds"] as? String).flatMap(Double.init) {
                            timedLines.append(LyricLine(time: max(0, startMs / 1000.0), text: lineText))
                        }
                    }
                    if timedLines.count >= 2 && timedLines.count >= plainLines.count / 2 {
                        return (timedLines, plainLines.joined(separator: "\n"))
                    }
                    if !plainLines.isEmpty {
                        return (nil, plainLines.joined(separator: "\n"))
                    }
                }
            }
        }

        // Fallback to WEB_REMIX plain description shelf
        let webPayload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241118.01.00",
                    "hl": "es"
                ]
            ],
            "browseId": browseID
        ]
        if let webBody = try? JSONSerialization.data(withJSONObject: webPayload) {
            var req = URLRequest(url: browseURL, timeoutInterval: 3.5)
            req.httpMethod = "POST"
            req.httpBody = webBody
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let data = await httpData(request: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let sectionContents = ((obj["contents"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]] {
                for item in sectionContents {
                    if let shelf = item["musicDescriptionShelfRenderer"] as? [String: Any],
                       let runs = (shelf["description"] as? [String: Any])?["runs"] as? [[String: Any]] {
                        let text = runs.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty {
                            return (nil, text)
                        }
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Lyrics Parsing, Proportional Sync & Metadata Cleaning

    static func parseLRC(_ raw: String) -> [LyricLine] {
        guard !raw.isEmpty else { return [] }
        var offsetSeconds = 0.0
        if let offsetRegex = try? NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#, options: .caseInsensitive) {
            let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
            if let m = offsetRegex.firstMatch(in: raw, range: nsRange),
               let r = Range(m.range(at: 1), in: raw),
               let ms = Double(raw[r]), abs(ms) <= 1500 {
                // A fine adjustment is honoured. Whole seconds are export leftovers from other
                // players that put the lyrics well ahead of the voice.
                offsetSeconds = ms / 1000.0
            }
        }

        guard let tagRegex = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#) else {
            return []
        }

        var lines: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            let matches = tagRegex.matches(in: line, range: nsRange)
            guard !matches.isEmpty else { continue }

            let rawText = tagRegex.stringByReplacingMatches(in: line, range: nsRange, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let enhanced = parseEnhancedWords(rawText, offsetSeconds: offsetSeconds)
            let text = enhanced.text
            guard !text.isEmpty else { continue }

            for match in matches {
                guard let mRange = Range(match.range(at: 1), in: line),
                      let sRange = Range(match.range(at: 2), in: line),
                      let mins = Double(line[mRange]),
                      let secs = Double(line[sRange]) else { continue }
                var frac = 0.0
                if match.range(at: 3).location != NSNotFound,
                   let fRange = Range(match.range(at: 3), in: line) {
                    let fStr = String(line[fRange])
                    let divisor = pow(10.0, Double(fStr.count))
                    frac = (Double(fStr) ?? 0) / divisor
                }
                let t = max(0.0, mins * 60.0 + secs + frac - offsetSeconds)
                if t < 6.0 && isMetadataCreditLine(text) { continue }
                // Word tags are absolute times, so they only belong to a line stamped once.
                lines.append(LyricLine(time: t, text: text, words: matches.count == 1 ? enhanced.words : []))
            }
        }
        return lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }

    /// Enhanced LRC: `<mm:ss.xx>` before each word gives it its own time.
    private static func parseEnhancedWords(_ raw: String, offsetSeconds: Double) -> (text: String, words: [LyricWord]) {
        guard raw.contains("<"),
              let regex = try? NSRegularExpression(pattern: #"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>"#) else {
            return (raw, [])
        }
        let ns = raw as NSString
        let tags = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !tags.isEmpty else { return (raw, []) }

        var text = ""
        var words: [LyricWord] = []
        var cursor = 0
        var pendingStart: Double?
        func flush(upTo location: Int, nextStart: Double?) {
            var chunk = ns.substring(with: NSRange(location: cursor, length: location - cursor))
            // Tags sit between spaces; keep one.
            if text.isEmpty || text.last?.isWhitespace == true {
                chunk = String(chunk.drop { $0.isWhitespace })
            }
            let offset = text.count
            text += chunk
            let visible = chunk.trimmingCharacters(in: .whitespaces)
            if let start = pendingStart, !visible.isEmpty {
                let end = nextStart.map { max($0, start) } ?? start + 0.4
                words.append(LyricWord(start: start, end: end, offset: offset, length: chunk.count))
            }
        }
        for tag in tags {
            let minutes = Double(ns.substring(with: tag.range(at: 1))) ?? 0
            let seconds = Double(ns.substring(with: tag.range(at: 2))) ?? 0
            var fraction = 0.0
            if tag.range(at: 3).location != NSNotFound {
                let digits = ns.substring(with: tag.range(at: 3))
                fraction = (Double(digits) ?? 0) / pow(10.0, Double(digits.count))
            }
            let time = max(0, minutes * 60 + seconds + fraction - offsetSeconds)
            flush(upTo: tag.range.location, nextStart: time)
            cursor = tag.range.location + tag.range.length
            pendingStart = time
        }
        flush(upTo: ns.length, nextStart: nil)

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed, words.count >= 2 ? words : [])
    }

    private static func isMetadataCreditLine(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = [
            "作词", "作詞", "作曲", "编曲", "編曲", "制作人", "制作", "演唱", "混音", "母带", "和声", "歌",
            "lyricist", "lyrics by", "composer", "composed by", "arranged by",
            "arrangement", "producer", "mixed by", "vocal :"
        ]
        return prefixes.contains { lower.hasPrefix($0) } && (lower.contains(":") || lower.contains("："))
    }

    static func adaptLyricsTiming(
        _ lines: [LyricLine],
        sourceDuration: Double,
        targetDuration: Double
    ) -> [LyricLine] {
        guard sourceDuration > 15, targetDuration > 15, abs(targetDuration - sourceDuration) > 3.0 else {
            return lines
        }
        let ratio = targetDuration / sourceDuration
        guard (0.75...1.30).contains(ratio) else { return lines }
        return lines.map { line in
            LyricLine(time: line.time.map { max(0, $0 * ratio) }, text: line.text)
        }
    }

    /// Lyric text with the provider's machinery removed: NetEase's JSON credit lines
    /// (`{"t":-1,"c":[{"tx":"作曲: "},…]}`), LRC time and tag brackets, credit lines and
    /// "instrumental, enjoy" markers. Empty when nothing singable is left.
    static func cleanPlainLyrics(_ raw: String) -> String {
        let tagPattern = #"\[(?:\d{1,3}:\d{2}(?:[.:]\d{1,3})?|[a-zA-Z#]+:[^\]]*)\]|<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#
        let markers = ["纯音乐，请欣赏", "纯音乐,请欣赏", "此歌曲为没有填词的纯音乐", "instrumental"]
        var kept: [String] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("{"), line.hasSuffix("}") { continue }
            line = line.replacingOccurrences(of: tagPattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !isMetadataCreditLine(line) else { continue }
            let lower = line.lowercased()
            if markers.contains(where: { lower == $0 || lower.hasPrefix($0) }) { continue }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    static func dividePlainLyrics(_ raw: String, duration: Double) -> [LyricLine] {
        let rawLines = cleanPlainLyrics(raw).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawLines.isEmpty else { return [] }

        let effectiveDuration = duration > 12 ? duration : 200.0
        let startPad = min(3.5, effectiveDuration * 0.02)
        let span = max(effectiveDuration * 0.92, 10.0)
        let weights = rawLines.map { Double(max(4, $0.count)) }
        let totalWeight = max(weights.reduce(0, +), 1.0)

        var acc = 0.0
        var result: [LyricLine] = []
        result.reserveCapacity(rawLines.count)
        for (idx, text) in rawLines.enumerated() {
            let t = startPad + span * (acc / totalWeight)
            result.append(LyricLine(time: t, text: text))
            acc += weights[idx]
        }
        return result
    }

    static func cleanTrackMetadata(title: String, artist: String) -> (title: String, artist: String) {
        var cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip browser unread count "(226) " and site suffixes
        cleanTitle = cleanTitle.replacingOccurrences(of: #"^\(\d+\)\s*"#, with: "", options: .regularExpression)
        for suffix in [" - YouTube Music", " - YouTube", " | Spotify", " - Spotify"] {
            if cleanTitle.hasSuffix(suffix) {
                cleanTitle.removeLast(suffix.count)
            }
        }

        // Remove tag-only brackets while keeping artist/title brackets intact
        let tagBracketPattern = #"[\(（\[【][^\]】]*(?:東方ボーカル|東方vocal|東方pv|東方|touhou|vocaloid|utau|subbed|sub\s*esp|english|romaji|kanji|lyrics?|music\s*video|official|oficial|mv|pv|hd|4k|cover|歌ってみた|glitch\s*hop|remix)[^\]】]*[\]】]"#
        cleanTitle = cleanTitle.replacingOccurrences(of: tagBracketPattern, with: " ", options: [.regularExpression, .caseInsensitive])

        // Remove noise parenthetical qualifiers while keeping real song title phrases
        let parenNoisePattern = #"\s*[\(（][^\)）]*(?:official|oficial|music\s*video|lyric\s*video|lyrics?|audio|video|subbed|subs|sub\s*esp|mv|pv|live|remaster|vo:|feat\.|ft\.|bsフジ|ver\.)[^\)）]*[\)）]"#
        cleanTitle = cleanTitle.replacingOccurrences(of: parenNoisePattern, with: " ", options: [.regularExpression, .caseInsensitive])
        cleanTitle = cleanTitle.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // "Title【Artist】" / "[Artist] Title": a bracket that only repeats the artist is not title.
        if !cleanArtist.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"[【\[「『]([^】\]」』]+)[】\]」』]"#) {
            let ns = cleanTitle as NSString
            for match in regex.matches(in: cleanTitle, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let outside = ns.replacingCharacters(in: match.range, with: " ").trimmingCharacters(in: .whitespaces)
                let isArtist = inner.caseInsensitiveCompare(cleanArtist) == .orderedSame
                    || cleanArtist.split(separator: "/").contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(inner) == .orderedSame }
                if isArtist, outside.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                    cleanTitle = outside
                    break
                }
            }
        }

        // Handle "【Artist】【Title】" format when both brackets remain
        if let regex = try? NSRegularExpression(pattern: #"^【([^】]+)】\s*【([^】]+)】$"#),
           let m = regex.firstMatch(in: cleanTitle, range: NSRange(cleanTitle.startIndex..<cleanTitle.endIndex, in: cleanTitle)),
           let r1 = Range(m.range(at: 1), in: cleanTitle),
           let r2 = Range(m.range(at: 2), in: cleanTitle) {
            let a = String(cleanTitle[r1]).trimmingCharacters(in: .whitespaces)
            let t = String(cleanTitle[r2]).trimmingCharacters(in: .whitespaces)
            if !a.isEmpty && !t.isEmpty {
                cleanArtist = a
                cleanTitle = t
            }
        } else {
            cleanTitle = cleanTitle
                .replacingOccurrences(of: "【", with: " ")
                .replacingOccurrences(of: "】", with: " ")
                .replacingOccurrences(of: "[", with: " ")
                .replacingOccurrences(of: "]", with: " ")
                .replacingOccurrences(of: "「", with: " ")
                .replacingOccurrences(of: "」", with: " ")
                .replacingOccurrences(of: "『", with: " ")
                .replacingOccurrences(of: "』", with: " ")
        }

        cleanTitle = cleanTitle
            .replacingOccurrences(of: #"^(?:touhou|東方)\s*(?:pv|mv|vocal|arrangement)\s*[-–—]\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+(?:pv\s*compilation|compilation|full\s*ver\.?|short\s*ver\.?|pv|mv)$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Clean artist: drop "- Topic" and bilingual "/ AltName"
        if cleanArtist.lowercased().hasSuffix(" - topic") {
            cleanArtist = String(cleanArtist.dropLast(" - topic".count))
        }
        if let slash = cleanArtist.range(of: "/") {
            let left = String(cleanArtist[..<slash.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty { cleanArtist = left }
        }
        cleanArtist = cleanArtist.trimmingCharacters(in: .whitespacesAndNewlines)

        // Handle "Song/Circle" suffix in title (common in Japanese doujin music like "OHO・SHI・KA・TSU/森羅万象")
        if let slash = cleanTitle.range(of: "/", options: .backwards) {
            let right = String(cleanTitle[slash.upperBound...]).trimmingCharacters(in: .whitespaces)
            let left = String(cleanTitle[..<slash.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && !right.isEmpty {
                if cleanArtist.isEmpty {
                    cleanArtist = right
                    cleanTitle = left
                } else if right.localizedCaseInsensitiveContains(cleanArtist)
                            || cleanArtist.localizedCaseInsensitiveContains(right) {
                    cleanTitle = left
                }
            }
        }

        // Handle "Artist - Title" embedded in title
        if let sep = cleanTitle.range(of: " - ") {
            let left = String(cleanTitle[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(cleanTitle[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty && !right.isEmpty {
                if cleanArtist.isEmpty || (!cleanTitle.localizedCaseInsensitiveContains(cleanArtist) && left.count <= 40) {
                    cleanArtist = left
                    cleanTitle = right
                } else if left.localizedCaseInsensitiveContains(cleanArtist) || cleanArtist.localizedCaseInsensitiveContains(left) {
                    cleanTitle = right
                } else if right.localizedCaseInsensitiveContains(cleanArtist) || cleanArtist.localizedCaseInsensitiveContains(right) {
                    cleanTitle = left
                }
            }
        }

        return (cleanTitle, cleanArtist)
    }

    static func stripNotificationPrefix(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func strictSameTrack(_ a: String, _ b: String) -> Bool {
        let normA = normalizeMatchString(cleanTrackMetadata(title: a, artist: "").title)
        let normB = normalizeMatchString(cleanTrackMetadata(title: b, artist: "").title)
        guard !normA.isEmpty, !normB.isEmpty else { return false }
        if normA == normB { return true }
        let shorter = min(normA.count, normB.count)
        let longer = max(normA.count, normB.count)
        if shorter >= 6 && longer > 0 && Double(shorter) / Double(longer) >= 0.72 {
            return normA.contains(normB) || normB.contains(normA)
        }
        return false
    }

    static func titlesRoughlyMatch(_ a: String, _ b: String) -> Bool {
        let normA = normalizeMatchString(cleanTrackMetadata(title: a, artist: "").title)
        let normB = normalizeMatchString(cleanTrackMetadata(title: b, artist: "").title)
        guard !normA.isEmpty, !normB.isEmpty else { return false }
        if normA == normB { return true }
        if min(normA.count, normB.count) >= 4 && (normA.contains(normB) || normB.contains(normA)) {
            return true
        }
        let stopWords: Set<Substring> = ["the", "of", "and", "in", "to", "for", "with", "a", "an", "la", "el", "de", "y", "ver", "version", "acoustic", "edit"]
        let tokensA = Set(normA.split(separator: " ").filter { $0.count >= 2 && !stopWords.contains($0) })
        let tokensB = Set(normB.split(separator: " ").filter { $0.count >= 2 && !stopWords.contains($0) })
        guard !tokensA.isEmpty && !tokensB.isEmpty else { return false }
        let overlap = tokensA.intersection(tokensB).count
        return overlap == min(tokensA.count, tokensB.count) || overlap * 3 >= max(tokensA.count, tokensB.count) * 2
    }

    private static func normalizeMatchString(_ value: String) -> String {
        let lower = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let scalars = lower.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(scalars).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
