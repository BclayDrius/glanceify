import Foundation

/// Reading (furigana) attached to a run of characters of a lyric line. Offsets count `Character`s.
nonisolated struct RubySpan: Equatable, Sendable {
    var offset: Int
    var length: Int
    var reading: String
}

/// Kana / kanji classification, inline-reading extraction ("漢字(かんじ)") and on-device
/// kanji readings through the system Japanese tokenizer. No network, no dictionaries bundled.
nonisolated enum JapaneseText {
    static func isKanji(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x2A6DF,
             0x3005, 0x3006, 0x30F5, 0x30F6:
            return true
        default:
            return false
        }
    }

    static func isHiragana(_ scalar: Unicode.Scalar) -> Bool {
        (0x3041...0x309F).contains(scalar.value)
    }

    static func isKatakana(_ scalar: Unicode.Scalar) -> Bool {
        (0x30A0...0x30FF).contains(scalar.value) || (0xFF66...0xFF9F).contains(scalar.value)
    }

    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        isHiragana(scalar) || isKatakana(scalar)
    }

    static func isKanji(_ char: Character) -> Bool {
        char.unicodeScalars.contains(where: isKanji)
    }

    static func isKana(_ char: Character) -> Bool {
        char.unicodeScalars.contains(where: isKana)
    }

    /// Ideographs and kana are sung one per beat, so each one is its own karaoke cell.
    static func isCJK(_ char: Character) -> Bool {
        char.unicodeScalars.contains { isKanji($0) || isKana($0) || (0xAC00...0xD7AF).contains($0.value) }
    }

    static func containsKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isKanji)
    }

    static func kanaCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + (isKana($1) ? 1 : 0) }
    }

    /// Katakana to hiragana; everything else untouched.
    static func toHiragana(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if (0x30A1...0x30F6).contains(scalar.value), let shifted = Unicode.Scalar(scalar.value - 0x60) {
                out.append(shifted)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: - Inline readings

    private static let inlineReadingRegex = try? NSRegularExpression(
        pattern: #"([\p{Han}々〆ヵヶ]+)[\(（]([\p{Hiragana}\p{Katakana}ー]+)[\)）]"#
    )

    /// "飛(と)ばせ" becomes "飛ばせ" plus a ruby span, so the reading can sit above the kanji
    /// instead of breaking the line.
    static func stripInlineReadings(_ text: String) -> (text: String, ruby: [RubySpan]) {
        guard let regex = inlineReadingRegex, text.contains(where: { $0 == "(" || $0 == "（" }) else {
            return (text, [])
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (text, []) }

        var cleaned = ""
        var ruby: [RubySpan] = []
        var cursor = 0
        for match in matches {
            let whole = match.range
            let base = ns.substring(with: match.range(at: 1))
            let reading = ns.substring(with: match.range(at: 2))
            cleaned += ns.substring(with: NSRange(location: cursor, length: whole.location - cursor))
            let offset = cleaned.count
            cleaned += base
            ruby.append(RubySpan(offset: offset, length: base.count, reading: reading))
            cursor = whole.location + whole.length
        }
        cleaned += ns.substring(from: cursor)
        return (cleaned, ruby)
    }

    // MARK: - Readings

    /// A stretch of a line with an optional reading. Offsets count `Character`s.
    struct Segment: Equatable, Sendable {
        var offset: Int
        var length: Int
        var text: String
        var reading: String?
    }

    /// Readings for every kanji run of `text`. `explicit` spans (taken from the lyrics themselves)
    /// win over the tokenizer, which is only asked about what they leave uncovered.
    static func rubySpans(for text: String, explicit: [RubySpan] = []) -> [RubySpan] {
        guard containsKanji(text) else { return explicit }
        let chars = Array(text)
        var covered = [Bool](repeating: false, count: chars.count)
        for span in explicit {
            for i in span.offset..<min(span.offset + span.length, chars.count) where i >= 0 {
                covered[i] = true
            }
        }

        var spans = explicit
        for token in tokenize(text) {
            let range = token.offset..<min(token.offset + token.length, chars.count)
            guard !range.isEmpty, containsKanji(token.text) else { continue }
            if range.contains(where: { covered[$0] }) { continue }
            for piece in alignOkurigana(surface: token.text, reading: token.reading) {
                spans.append(RubySpan(offset: token.offset + piece.offset, length: piece.length, reading: piece.reading))
            }
        }
        return spans.sorted { $0.offset < $1.offset }
    }

    /// Hiragana reading of the whole text (kanji resolved, katakana folded), used to match sung
    /// syllables against speech recognition. Latin letters are lowercased; everything else is dropped.
    static func phoneticKey(_ text: String, ruby: [RubySpan]? = nil) -> String {
        let chars = Array(text)
        let spans = ruby ?? rubySpans(for: text)
        var out = ""
        var index = 0
        var spanIterator = spans.makeIterator()
        var nextSpan = spanIterator.next()
        while index < chars.count {
            if let span = nextSpan, span.offset == index {
                out += normalizedKana(span.reading)
                index += max(span.length, 1)
                nextSpan = spanIterator.next()
                continue
            }
            if let span = nextSpan, span.offset < index {
                nextSpan = spanIterator.next()
                continue
            }
            out += normalizedKana(String(chars[index]))
            index += 1
        }
        return out
    }

    /// Folds kana variants that sound alike so recognition and lyrics compare equal.
    static func normalizedKana(_ text: String) -> String {
        var out = ""
        for scalar in toHiragana(text.lowercased()).unicodeScalars {
            switch scalar.value {
            case 0x3041...0x3096:
                switch scalar {
                case "ぁ": out.append("あ")
                case "ぃ": out.append("い")
                case "ぅ": out.append("う")
                case "ぇ": out.append("え")
                case "ぉ": out.append("お")
                case "ゃ": out.append("や")
                case "ゅ": out.append("ゆ")
                case "ょ": out.append("よ")
                case "っ": continue
                case "を": out.append("お")
                case "づ": out.append("ず")
                case "ぢ": out.append("じ")
                default: out.unicodeScalars.append(scalar)
                }
            case 0x30FC:
                continue
            default:
                if CharacterSet.alphanumerics.contains(scalar) {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    // MARK: - Readings from romaji

    /// Hiragana for a romaji line ("kinou mama ga" → "きのう まま が").
    static func hiragana(fromRomaji romaji: String) -> String? {
        // "n'" and "nn" are ん followed by the next syllable; the system transform would read
        // "nn" as a doubled consonant (わかっなくて for "wakannakute").
        let cleaned = romaji.lowercased()
            .replacingOccurrences(of: #"n['’]"#, with: "ん", options: .regularExpression)
            .replacingOccurrences(of: "nn", with: "んn")
            .replacingOccurrences(of: #"[-’']"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "ā", with: "aa").replacingOccurrences(of: "ī", with: "ii")
            .replacingOccurrences(of: "ū", with: "uu").replacingOccurrences(of: "ē", with: "ee")
            .replacingOccurrences(of: "ō", with: "ou").replacingOccurrences(of: "ô", with: "ou")
        let mutable = NSMutableString(string: cleaned)
        guard CFStringTransform(mutable, nil, kCFStringTransformLatinHiragana, false) else { return nil }
        let out = mutable as String
        // Anything still Latin did not convert cleanly.
        return out.unicodeScalars.contains(where: { CharacterSet.lowercaseLetters.contains($0) && $0.isASCII }) ? nil : out
    }

    /// Readings for the kanji of `text` taken from the uploader's romaji of the same line. These
    /// are how the singer reads them in this song (names, poetic readings), which a dictionary
    /// cannot know. Returns nil when the romaji does not line up with the text.
    static func rubyFromRomaji(text: String, romaji: String) -> [RubySpan]? {
        guard containsKanji(text), let kana = hiragana(fromRomaji: romaji) else { return nil }

        // The romaji as comparable sounds, remembering where each one came from in `kana`.
        let kanaChars = Array(kana)
        var heard = ""
        var heardSource: [Int] = []
        for (index, char) in kanaChars.enumerated() {
            for folded in normalizedKana(String(char)) {
                heard.append(folded)
                heardSource.append(index)
            }
        }
        guard !heard.isEmpty else { return nil }

        // The text as a pattern: kana must be heard as written (particles as pronounced), every
        // kanji run captures what was sung there, everything else is silent.
        let chars = Array(text)
        var pattern = "^"
        var groups: [(offset: Int, length: Int)] = []
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if isKanji(char) {
                let start = index
                while index < chars.count, isKanji(chars[index]) { index += 1 }
                groups.append((start, index - start))
                pattern += "(.+?)"
                continue
            }
            if isKana(char) {
                switch toHiragana(String(char)) {
                case "は": pattern += "(?:は|わ)"
                case "へ": pattern += "(?:へ|え)"
                case "ー": pattern += "[あいうえお]?"
                default:
                    pattern += NSRegularExpression.escapedPattern(for: normalizedKana(String(char)))
                }
            }
            index += 1
        }
        pattern += "$"
        guard !groups.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: heard, range: NSRange(location: 0, length: (heard as NSString).length)),
              match.numberOfRanges == groups.count + 1 else { return nil }

        // Map each captured stretch back to the hiragana as written (small kana and っ intact).
        let heardUTF16 = Array(heard.utf16)
        func characterIndex(utf16 offset: Int) -> Int {
            String(utf16CodeUnits: Array(heardUTF16[0..<offset]), count: offset).count
        }
        let dictionary = rubySpans(for: text)
        var spans: [RubySpan] = []
        for (g, group) in groups.enumerated() {
            let range = match.range(at: g + 1)
            guard range.location != NSNotFound, range.length > 0 else { return nil }
            let first = characterIndex(utf16: range.location)
            let last = characterIndex(utf16: range.location + range.length) - 1
            guard first <= last, last < heardSource.count else { return nil }
            let from = heardSource[first]
            var to = heardSource[last]
            // Fold back the っ / small kana the comparison skipped at the edges.
            while to + 1 < kanaChars.count, "ゃゅょぁぃぅぇぉ".contains(kanaChars[to + 1]) { to += 1 }
            let spaced = String(kanaChars[from...to]).trimmingCharacters(in: .whitespaces)
            let reading = spaced.replacingOccurrences(of: " ", with: "")
            guard !reading.isEmpty, reading.count <= group.length * 5 else { return nil }
            spans.append(contentsOf: splitRun(group, reading: reading, spaced: spaced, dictionary: dictionary))
        }
        return spans
    }

    /// Several kanji words in a row ("恋全然分" read "こい ぜんぜん わ") get one reading each:
    /// the dictionary says where the words break, the romaji's spaces or the dictionary's own
    /// readings say which sounds go to which word.
    private static func splitRun(
        _ group: (offset: Int, length: Int),
        reading: String,
        spaced: String,
        dictionary: [RubySpan]
    ) -> [RubySpan] {
        let whole = [RubySpan(offset: group.offset, length: group.length, reading: reading)]
        guard group.length > 1 else { return whole }
        let parts = dictionary.filter { $0.offset >= group.offset && $0.offset + $0.length <= group.offset + group.length }
        guard parts.count > 1, parts.map(\.length).reduce(0, +) == group.length else { return whole }

        let pieces = spaced.split(separator: " ").map(String.init)
        if pieces.count == parts.count {
            return zip(parts, pieces).map { RubySpan(offset: $0.offset, length: $0.length, reading: $1) }
        }
        if parts.map(\.reading).joined() == reading {
            return parts
        }
        return whole
    }

    private struct Token {
        var offset: Int
        var length: Int
        var text: String
        var reading: String
    }

    private static func tokenize(_ text: String) -> [Token] {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }

        // UTF-16 offset -> Character offset, because the tokenizer speaks UTF-16.
        var charIndexForUTF16 = [Int](repeating: 0, count: ns.length + 1)
        var utf16Pos = 0
        var charPos = 0
        for char in text {
            let width = char.utf16.count
            for k in 0..<width { charIndexForUTF16[utf16Pos + k] = charPos }
            utf16Pos += width
            charPos += 1
        }
        charIndexForUTF16[ns.length] = charPos

        guard let tokenizer = CFStringTokenizerCreate(
            nil, ns, CFRangeMake(0, ns.length), kCFStringTokenizerUnitWordBoundary,
            Locale(identifier: "ja") as CFLocale
        ) else { return [] }

        var tokens: [Token] = []
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.length > 0, range.location >= 0, range.location + range.length <= ns.length else { continue }
            let surface = ns.substring(with: NSRange(location: range.location, length: range.length))
            guard containsKanji(surface),
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  !latin.isEmpty else { continue }
            let mutable = NSMutableString(string: latin)
            guard CFStringTransform(mutable, nil, kCFStringTransformLatinHiragana, false) else { continue }
            let reading = (mutable as String).replacingOccurrences(of: "~", with: "")
            guard !reading.isEmpty, reading.unicodeScalars.allSatisfy({ isHiragana($0) || $0.value == 0x30FC }) else { continue }
            let start = charIndexForUTF16[range.location]
            let end = charIndexForUTF16[range.location + range.length]
            tokens.append(Token(offset: start, length: end - start, text: surface, reading: reading))
        }
        return tokens
    }

    /// Splits a token reading over its kanji runs: 騒がせ / さわがせ gives 騒 = さわ, leaving the
    /// trailing kana without a (redundant) reading. Falls back to one span over the whole token.
    static func alignOkurigana(surface: String, reading: String) -> [RubySpan] {
        let chars = Array(surface)
        var groups: [(offset: Int, length: Int)] = []
        var pattern = "^"
        var index = 0
        while index < chars.count {
            if isKana(chars[index]) {
                let literal = toHiragana(String(chars[index]))
                pattern += literal == "ー" ? "." : NSRegularExpression.escapedPattern(for: literal)
                index += 1
            } else {
                let start = index
                while index < chars.count, !isKana(chars[index]) { index += 1 }
                groups.append((start, index - start))
                pattern += "(.+?)"
            }
        }
        pattern += "$"

        let whole = [RubySpan(offset: 0, length: chars.count, reading: reading)]
        guard !groups.isEmpty else { return [] }
        guard groups.count < chars.count || groups[0].length < chars.count,
              let regex = try? NSRegularExpression(pattern: pattern) else { return whole }
        let ns = reading as NSString
        guard let match = regex.firstMatch(in: reading, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == groups.count + 1 else { return whole }

        var spans: [RubySpan] = []
        for (g, group) in groups.enumerated() {
            let range = match.range(at: g + 1)
            guard range.location != NSNotFound, range.length > 0 else { return whole }
            let groupText = String(chars[group.offset..<(group.offset + group.length)])
            guard containsKanji(groupText) else { continue }
            spans.append(RubySpan(offset: group.offset, length: group.length, reading: ns.substring(with: range)))
        }
        return spans.isEmpty ? whole : spans
    }
}
