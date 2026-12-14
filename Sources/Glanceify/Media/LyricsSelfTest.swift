import Foundation

/// Resolves lyrics the way the widget does and renders every line with its timing, readings and
/// translation as text. Used by the live test (`GFY_LYRICS_VIDEO=<id> swift test --filter Live`).
nonisolated enum LyricsSelfTest {
    static func report(videoID: String?, title: String, artist: String, source: String) async -> String {
        let started = Date()
        let payload = await LyricsEngine.resolveLyrics(
            trackKey: videoID.map { "yt:\($0)" } ?? "track:test",
            altTrackKey: "track:test",
            rawTitle: title,
            rawArtist: artist,
            source: source,
            videoID: videoID,
            knownDuration: 0,
            domLyrics: "",
            checkAppleMusicLocal: false
        )
        var lyrics = payload.entry
        var out: [String] = []
        out.append("source=\(lyrics.source) synced=\(lyrics.isSynced) wordSynced=\(lyrics.isWordSynced) lang=\(lyrics.language ?? "?") lines=\(lyrics.lines.count) duration=\(lyrics.duration) translation=\(lyrics.translationSource ?? "-") took=\(String(format: "%.1f", Date().timeIntervalSince(started)))s")

        if !lyrics.hasTranslation, let language = lyrics.language, language != "en" {
            let translationStart = Date()
            let outcome = await LyricsTranslator.translate(lyrics.lines.map(\.text), from: language) { partial in
                print("translation: +\(partial.count) lines at \(String(format: "%.1f", Date().timeIntervalSince(translationStart)))s")
            }
            switch outcome {
            case .translated(let texts):
                for index in lyrics.lines.indices where index < texts.count && !texts[index].isEmpty {
                    lyrics.lines[index].translation = texts[index]
                }
                out.append("translation=Apple (on device)")
            case .needsDownload:
                out.append("translation: language model not downloaded")
            case .unavailable:
                out.append("translation: unavailable")
            }
        }

        for line in lyrics.lines {
            let start = line.time.map { String(format: "%7.2f", $0) } ?? "   --  "
            let end = line.end.map { String(format: "%7.2f", $0) } ?? "   --  "
            out.append("\(start) →\(end)  \(line.text)")
            let cells = line.cells.map { cell -> String in
                let reading = cell.reading.map { "(\($0))" } ?? ""
                return "\(cell.text)\(reading)@\(String(format: "%.2f", cell.start))"
            }
            out.append("           \(cells.joined(separator: " "))")
            if let translation = line.translation, !translation.isEmpty {
                out.append("           EN: \(translation)")
            }
        }
        return out.joined(separator: "\n")
    }
}
