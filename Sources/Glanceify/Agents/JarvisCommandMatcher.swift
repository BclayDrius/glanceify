import Foundation

/// Finds a spoken command in what the recogniser heard.
///
/// Speech recognition mishears short commands, more so over music: "shut up" comes back as
/// "shot up", "thank you" as "think you", "shh" as "shhh" or "sh". So every hypothesis the
/// recogniser offers is checked, only its last few words count (the rest is older talk), runs
/// of repeated letters are collapsed ("shhhh" = "sh", "shoosh" = "shosh"), and longer phrases
/// may be off by a letter or two. Short words must match exactly, so "top" is never "stop".
nonisolated enum JarvisCommandMatcher {
    struct Match: Equatable {
        let command: JarvisVoiceCommand
        /// The command phrase that matched.
        let phrase: String
        /// What was actually heard.
        let heard: String
        /// Letters that differ (0 = exact).
        let distance: Int
    }

    static let phrases: [(phrase: String, command: JarvisVoiceCommand)] = [
        // Quiet, now.
        ("shut up", .silence), ("shut it", .silence), ("shut", .silence),
        ("shush", .silence), ("shoosh", .silence), ("shh", .silence), ("sh", .silence),
        ("hush", .silence), ("shoes", .silence), ("shoe", .silence), ("quiet", .silence), ("be quiet", .silence),
        ("stop", .silence), ("stop it", .silence), ("okay stop", .silence),
        ("enough", .silence), ("that's enough", .silence), ("silence", .silence),
        ("that will do", .silence), ("that's all", .silence),
        ("cállate", .silence), ("callate", .silence), ("calla", .silence),
        ("silencio", .silence), ("basta", .silence), ("ya basta", .silence),
        // Thanks.
        ("thank you", .thanks), ("thanks", .thanks), ("thank you jarvis", .thanks),
        ("thanks jarvis", .thanks), ("cheers", .thanks), ("gracias", .thanks),
        ("muchas gracias", .thanks),
    ]

    /// Hints for the recogniser so these come back spelt as above.
    static var contextualStrings: [String] {
        phrases.map(\.phrase) + ["Shh", "Shush", "Shoosh", "Hush"]
    }

    /// The best command in the last `window` words of any hypothesis. `echo` is what Jarvis is
    /// saying right now: a phrase found there is a leak of its own voice, not a command.
    static func match(_ hypotheses: [String], echo: String = "", window: Int = 6) -> Match? {
        let echoWords = " " + normalize(echo).joined(separator: " ") + " "
        var best: Match?
        for hypothesis in hypotheses {
            let words = Array(normalize(hypothesis).suffix(window))
            guard !words.isEmpty else { continue }
            for entry in phrases {
                if echoWords.contains(" \(entry.phrase) ") { continue }
                let target = entry.phrase.split(separator: " ").map(String.init)
                guard words.count >= target.count else { continue }
                for start in 0...(words.count - target.count) {
                    let heard = Array(words[start..<(start + target.count)])
                    guard let distance = distance(heard, target) else { continue }
                    // Jarvis's own words leaking through ("stop at once" is not "stop it").
                    if echoWords.contains(" \(heard.joined(separator: " ")) ") { continue }
                    let candidate = Match(command: entry.command, phrase: entry.phrase,
                                          heard: heard.joined(separator: " "), distance: distance)
                    // Prefer exact, then longer phrases ("shut up" over "shut").
                    if best == nil || isBetter(candidate, than: best!) { best = candidate }
                }
            }
        }
        return best
    }

    /// Lower-case words, letters and apostrophes only.
    static func normalize(_ text: String) -> [String] {
        let kept = text.lowercased().unicodeScalars.map {
            CharacterSet.letters.contains($0) || $0 == "'" ? Character($0) : " "
        }
        return String(kept).split(separator: " ").map(String.init)
    }

    /// "shhhh" → "sh", "shoosh" → "shosh": shushing is spelt every which way.
    static func collapse(_ word: String) -> String {
        var out = ""
        for character in word where character != out.last { out.append(character) }
        return out
    }

    private static func isBetter(_ a: Match, than b: Match) -> Bool {
        if a.distance != b.distance { return a.distance < b.distance }
        return a.phrase.count > b.phrase.count
    }

    /// Edit distance between two equally long word lists, or nil when too different.
    private static func distance(_ heard: [String], _ target: [String]) -> Int? {
        let a = heard.map(collapse).joined(separator: " ")
        let b = target.map(collapse).joined(separator: " ")
        if a == b { return 0 }
        // Short commands must be exact; longer ones may be off by one or two letters.
        let allowed = b.count >= 9 ? 2 : (b.count >= 6 ? 1 : 0)
        guard allowed > 0, abs(a.count - b.count) <= allowed else { return nil }
        let d = levenshtein(Array(a), Array(b))
        return d <= allowed ? d : nil
    }

    private static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(b.count, 1) where !b.isEmpty {
                current[j] = min(previous[j] + 1, current[j - 1] + 1,
                                 previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}
