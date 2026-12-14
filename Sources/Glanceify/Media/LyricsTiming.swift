import Foundation

/// Measured timing of a stretch of a lyric line, as given by the source (word or syllable level).
/// Offsets count `Character`s of the line text.
nonisolated struct LyricWord: Equatable, Sendable {
    var start: Double
    var end: Double
    var offset: Int
    var length: Int
}

/// Smallest unit the karaoke fill sweeps across: one kana, one kanji run with its reading,
/// or one Latin word. `start`/`end` are seconds in the track.
nonisolated struct LyricCell: Equatable, Sendable, Identifiable {
    var id: Int
    var text: String
    var reading: String?
    var start: Double
    var end: Double

    /// 0 before the cell is sung, 1 once it is over, in between while it is being sung.
    func progress(at time: Double) -> Double {
        if time >= end { return 1 }
        if time <= start { return 0 }
        let span = end - start
        return span > 0.0001 ? min(max((time - start) / span, 0), 1) : 1
    }
}

/// A word (or syllable) heard at a known time, e.g. from YouTube's automatic captions.
nonisolated struct SpokenToken: Equatable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// Turns lyric lines into karaoke cells and gives every cell a start and end time: measured
/// when the source has word timing, matched against speech recognition when that is available,
/// and otherwise spread over the line by how many syllables each cell takes to sing.
nonisolated enum LyricsTiming {
    private static let trailingMarks: Set<Character> = [
        "ゃ", "ゅ", "ょ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "っ", "ゎ",
        "ャ", "ュ", "ョ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ッ", "ヮ", "ー", "〜", "～",
        "、", "。", "，", "．", "！", "？", "!", "?", ",", ".", "…", "‥", "・", ":", ";", "：", "；",
        "」", "』", "）", ")", "】", "］", "]", "＞", ">", "》", "〉", "”", "\"", "’", "'", "♪", "♡", "★", "☆",
    ]
    private static let openingMarks: Set<Character> = [
        "「", "『", "（", "(", "【", "［", "[", "＜", "<", "《", "〈", "“", "‘",
    ]
    private static let moraMarks: Set<Character> = ["っ", "ッ", "ー", "〜", "～"]

    /// Japanese when the lyrics carry kana; that is what separates them from Chinese.
    static func looksJapanese(_ lines: [LyricLine]) -> Bool {
        var kana = 0
        for line in lines {
            kana += JapaneseText.kanaCount(line.text)
            if kana >= 6 { return true }
        }
        return false
    }

    /// Cleans inline readings out of the text, resolves kanji readings and builds timed cells.
    static func finalize(_ lines: [LyricLine], duration: Double, japanese: Bool? = nil) -> [LyricLine] {
        let isJapanese = japanese ?? looksJapanese(lines)
        var prepared = lines.map { prepare($0, japanese: isJapanese) }
        for index in prepared.indices {
            let nextStart = nextLineStart(after: index, in: prepared, duration: duration)
            prepared[index] = timed(prepared[index], nextStart: nextStart)
        }
        return prepared
    }

    private static func nextLineStart(after index: Int, in lines: [LyricLine], duration: Double) -> Double? {
        guard let start = lines[index].time else { return nil }
        for later in lines[(index + 1)...] {
            if let t = later.time, t > start + 0.01 { return t }
        }
        return duration > start ? duration : nil
    }

    private static func prepare(_ line: LyricLine, japanese: Bool) -> LyricLine {
        var out = line
        if out.cells.isEmpty {
            let stripped = JapaneseText.stripInlineReadings(out.text)
            if !stripped.ruby.isEmpty, out.words.isEmpty {
                out.text = stripped.text
                out.ruby = stripped.ruby
            }
            if japanese {
                out.ruby = JapaneseText.rubySpans(for: out.text, explicit: out.ruby)
            }
        }
        return out
    }

    // MARK: - Cells

    private struct CellSpec {
        var offset: Int
        var length: Int
        var text: String
        var reading: String?
        var weight: Double
    }

    private static func cellSpecs(for line: LyricLine) -> [CellSpec] {
        let chars = Array(line.text)
        var rubyAt: [Int: RubySpan] = [:]
        for span in line.ruby where span.offset >= 0 && span.length > 0 && span.offset + span.length <= chars.count {
            rubyAt[span.offset] = span
        }

        var specs: [CellSpec] = []
        var pendingPrefix = ""
        var pendingPrefixOffset = 0
        var index = 0

        func open(offset: Int, length: Int, text: String, reading: String?, weight: Double) {
            let start = pendingPrefix.isEmpty ? offset : pendingPrefixOffset
            specs.append(CellSpec(
                offset: start,
                length: offset + length - start,
                text: pendingPrefix + text,
                reading: reading,
                weight: weight
            ))
            pendingPrefix = ""
        }

        while index < chars.count {
            let char = chars[index]
            if let span = rubyAt[index] {
                let text = String(chars[index..<(index + span.length)])
                open(offset: index, length: span.length, text: text, reading: span.reading,
                     weight: Double(max(1, span.reading.count)))
                index += span.length
            } else if char.isWhitespace {
                if specs.isEmpty {
                    index += 1
                    continue
                }
                specs[specs.count - 1].text.append(" ")
                specs[specs.count - 1].length += 1
                specs[specs.count - 1].weight += 0.5
                index += 1
            } else if trailingMarks.contains(char), !specs.isEmpty, pendingPrefix.isEmpty {
                specs[specs.count - 1].text.append(char)
                specs[specs.count - 1].length += 1
                specs[specs.count - 1].weight += moraMarks.contains(char) ? 1 : 0.3
                index += 1
            } else if openingMarks.contains(char) {
                if pendingPrefix.isEmpty { pendingPrefixOffset = index }
                pendingPrefix.append(char)
                index += 1
            } else if JapaneseText.isCJK(char) {
                open(offset: index, length: 1, text: String(char), reading: nil, weight: 1)
                index += 1
            } else {
                let start = index
                var word = ""
                while index < chars.count {
                    let c = chars[index]
                    if c.isWhitespace || JapaneseText.isCJK(c) || rubyAt[index] != nil { break }
                    if index > start, trailingMarks.contains(c) || openingMarks.contains(c) { break }
                    word.append(c)
                    index += 1
                }
                open(offset: start, length: index - start, text: word, reading: nil, weight: syllableWeight(word))
            }
        }
        if !pendingPrefix.isEmpty, !specs.isEmpty {
            specs[specs.count - 1].text += pendingPrefix
            specs[specs.count - 1].length += pendingPrefix.count
        }
        return specs
    }

    /// Rough syllable count of a Latin-script word (vowel groups), never below one.
    private static func syllableWeight(_ word: String) -> Double {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "á", "é", "í", "ó", "ú", "ü", "ä", "ö"]
        var groups = 0
        var inGroup = false
        for c in word.lowercased() {
            if vowels.contains(c) {
                if !inGroup { groups += 1 }
                inGroup = true
            } else {
                inGroup = false
            }
        }
        return Double(max(1, groups))
    }

    private static func timed(_ line: LyricLine, nextStart: Double?) -> LyricLine {
        var out = line
        let specs = cellSpecs(for: line)
        guard let start = line.time, !specs.isEmpty else {
            out.cells = specs.enumerated().map {
                LyricCell(id: $0.offset, text: $0.element.text, reading: $0.element.reading, start: 0, end: 0)
            }
            return out
        }

        if !line.words.isEmpty {
            let words = line.words.sorted { $0.offset < $1.offset }
            var cells: [LyricCell] = []
            var previousEnd = start
            for (i, spec) in specs.enumerated() {
                var cellStart = startTime(ofCharacter: spec.offset, words: words) ?? previousEnd
                var cellEnd = endTime(ofCharacter: spec.offset + spec.length, words: words) ?? cellStart
                cellStart = max(cellStart, previousEnd)
                cellEnd = max(cellEnd, cellStart)
                cells.append(LyricCell(id: i, text: spec.text, reading: spec.reading, start: cellStart, end: cellEnd))
                previousEnd = cellEnd
            }
            out.cells = cells
            out.end = cells.last?.end
            return out
        }

        let span = sungSpan(start: start, declaredEnd: line.end, nextStart: nextStart,
                            weight: specs.reduce(0) { $0 + $1.weight })
        out.cells = spread(specs, from: start, to: start + span)
        out.end = start + span
        return out
    }

    /// How long a line is actually sung: up to the next line, unless that leaves a pause far
    /// longer than its syllables could fill (an instrumental break).
    private static func sungSpan(start: Double, declaredEnd: Double?, nextStart: Double?, weight: Double) -> Double {
        let slowest = weight * 0.42 + 0.35
        var limit = slowest
        if let nextStart, nextStart > start { limit = min(limit, (nextStart - start) * 0.96) }
        if let declaredEnd, declaredEnd > start { limit = min(limit, max(declaredEnd - start, 0.35)) }
        if nextStart == nil, declaredEnd == nil { limit = min(limit, max(1.2, weight * 0.2)) }
        return max(limit, 0.2)
    }

    private static func spread(_ specs: [CellSpec], from start: Double, to end: Double) -> [LyricCell] {
        let total = max(specs.reduce(0) { $0 + $1.weight }, 0.001)
        var acc = 0.0
        var cells: [LyricCell] = []
        cells.reserveCapacity(specs.count)
        for (i, spec) in specs.enumerated() {
            let cellStart = start + (end - start) * (acc / total)
            acc += spec.weight
            let cellEnd = start + (end - start) * (acc / total)
            cells.append(LyricCell(id: i, text: spec.text, reading: spec.reading, start: cellStart, end: cellEnd))
        }
        return cells
    }

    private static func startTime(ofCharacter offset: Int, words: [LyricWord]) -> Double? {
        for word in words {
            if offset < word.offset { return word.start }
            if offset < word.offset + word.length {
                let fraction = Double(offset - word.offset) / Double(max(word.length, 1))
                return word.start + (word.end - word.start) * fraction
            }
        }
        return words.last?.end
    }

    private static func endTime(ofCharacter offset: Int, words: [LyricWord]) -> Double? {
        var result: Double?
        for word in words {
            if offset <= word.offset { break }
            if offset >= word.offset + word.length {
                result = word.end
            } else {
                let fraction = Double(offset - word.offset) / Double(max(word.length, 1))
                result = word.start + (word.end - word.start) * fraction
            }
        }
        return result
    }

    /// Moves whole lines, with everything inside them, by the same amount.
    static func shifted(_ lines: [LyricLine], by delta: Double) -> [LyricLine] {
        lines.map { line in
            var out = line
            out.time = line.time.map { max(0, $0 + delta) }
            out.end = line.end.map { max(0, $0 + delta) }
            out.words = line.words.map {
                LyricWord(start: max(0, $0.start + delta), end: max(0, $0.end + delta), offset: $0.offset, length: $0.length)
            }
            out.cells = line.cells.map {
                LyricCell(id: $0.id, text: $0.text, reading: $0.reading, start: max(0, $0.start + delta), end: max(0, $0.end + delta))
            }
            return out
        }
    }

    // MARK: - Alignment against speech

    struct AlignmentResult: Sendable {
        var lines: [LyricLine]
        /// Share of singable lines whose timing now comes from the audio itself.
        var anchoredFraction: Double
        var anchoredLines: Int
    }

    private struct LyricSound {
        var line: Int
        var position: Int
        var char: Character
    }

    /// Matches the syllables of the lyrics against recognised speech and retimes every line (and
    /// every cell inside it) to when it was actually heard. `window` bounds how far a line may move
    /// from the time it already has; `nil` means the lines have no usable timing yet.
    static func align(_ lines: [LyricLine], to speech: [SpokenToken], window: Double?, duration: Double) -> AlignmentResult {
        let unchanged = AlignmentResult(lines: lines, anchoredFraction: 0, anchoredLines: 0)
        guard !lines.isEmpty, speech.count >= 4 else { return unchanged }

        // Lyrics as one stream of sounds, remembering which line and where in it each one sits.
        var sounds: [LyricSound] = []
        var cellSoundRanges: [[Range<Int>]] = []
        var soundCounts: [Int] = []
        for (lineIndex, line) in lines.enumerated() {
            var ranges: [Range<Int>] = []
            var position = 0
            for cell in line.cells {
                let key = JapaneseText.normalizedKana(cell.reading ?? cell.text)
                let start = position
                for char in key {
                    sounds.append(LyricSound(line: lineIndex, position: position, char: char))
                    position += 1
                }
                ranges.append(start..<position)
            }
            cellSoundRanges.append(ranges)
            soundCounts.append(position)
        }

        // Speech as one stream of sounds with a time each.
        var heard: [Character] = []
        var heardTimes: [Double] = []
        for token in speech {
            let key = Array(JapaneseText.phoneticKey(token.text))
            guard !key.isEmpty else { continue }
            let span = min(max(token.end - token.start, 0.05), 1.6)
            for (k, char) in key.enumerated() {
                heard.append(char)
                heardTimes.append(token.start + span * Double(k) / Double(key.count))
            }
        }

        let n = sounds.count
        let m = heard.count
        guard n >= 8, m >= 8, n * m <= 14_000_000 else { return unchanged }

        // Per lyric sound, the time range it may be matched in.
        var allowedLow = [Double](repeating: -.infinity, count: n)
        var allowedHigh = [Double](repeating: .infinity, count: n)
        if let window {
            for i in 0..<n {
                let lineIndex = sounds[i].line
                guard let start = lines[lineIndex].time else { continue }
                var end = start + 6
                if let next = lines[(lineIndex + 1)...].first(where: { ($0.time ?? -1) > start })?.time {
                    end = min(max(next, start + 1), start + 14)
                }
                allowedLow[i] = start - window
                allowedHigh[i] = end + window
            }
        }

        // Needleman-Wunsch: two score rows plus a move matrix for the traceback.
        let matchScore: Int32 = 3
        let mismatchScore: Int32 = -2
        let gapScore: Int32 = -1
        var previous = [Int32](repeating: 0, count: m + 1)
        var current = [Int32](repeating: 0, count: m + 1)
        var moves = [UInt8](repeating: 0, count: (n + 1) * (m + 1))
        for j in 1...m {
            previous[j] = Int32(j) * gapScore
            moves[j] = 2
        }
        for i in 1...n {
            current[0] = Int32(i) * gapScore
            moves[i * (m + 1)] = 1
            let sound = sounds[i - 1].char
            let low = allowedLow[i - 1]
            let high = allowedHigh[i - 1]
            let rowBase = i * (m + 1)
            for j in 1...m {
                let time = heardTimes[j - 1]
                let isMatch = sound == heard[j - 1] && time >= low && time <= high
                let diagonal = previous[j - 1] + (isMatch ? matchScore : mismatchScore)
                let up = previous[j] + gapScore
                let left = current[j - 1] + gapScore
                if diagonal >= up && diagonal >= left {
                    current[j] = diagonal
                    moves[rowBase + j] = isMatch ? 3 : 0
                } else if up >= left {
                    current[j] = up
                    moves[rowBase + j] = 1
                } else {
                    current[j] = left
                    moves[rowBase + j] = 2
                }
            }
            swap(&previous, &current)
        }

        // Traceback: collect (position in line, heard time) anchors per line.
        var anchors = [[(position: Double, time: Double)]](repeating: [], count: lines.count)
        var i = n
        var j = m
        while i > 0 || j > 0 {
            let move = moves[i * (m + 1) + j]
            switch move {
            case 3:
                let sound = sounds[i - 1]
                anchors[sound.line].append((Double(sound.position), heardTimes[j - 1]))
                i -= 1
                j -= 1
            case 0:
                i -= 1
                j -= 1
            case 1:
                i -= 1
            default:
                j -= 1
            }
        }

        // Retime the lines that were heard clearly enough.
        var out = lines
        var anchoredFlags = [Bool](repeating: false, count: lines.count)
        var singable = 0
        var anchoredCount = 0
        var deltas: [(line: Int, delta: Double)] = []
        var lowerBound = -Double.infinity

        for lineIndex in lines.indices {
            let count = soundCounts[lineIndex]
            guard count > 0 else { continue }
            singable += 1
            // A two-syllable line matches by chance too easily to move it far on its own.
            if count < 5, (window ?? .infinity) > 3 { continue }
            let lineAnchors = consistentAnchors(Array(anchors[lineIndex].reversed()), near: lines[lineIndex].time)
            let needed = max(2, Int((Double(count) * 0.34).rounded(.up)))
            guard lineAnchors.count >= min(needed, count) else { continue }

            let first = lineAnchors[0]
            let last = lineAnchors[lineAnchors.count - 1]
            var pairRates: [Double] = []
            for k in 1..<lineAnchors.count where lineAnchors[k].position > lineAnchors[k - 1].position {
                pairRates.append((lineAnchors[k].time - lineAnchors[k - 1].time)
                    / (lineAnchors[k].position - lineAnchors[k - 1].position))
            }
            pairRates.sort()
            let rate = pairRates.isEmpty ? 0.18 : min(max(pairRates[pairRates.count / 2], 0.07), 0.35)
            func time(at position: Double) -> Double {
                if position <= first.position { return first.time - (first.position - position) * rate }
                if position >= last.position { return last.time + (position - last.position) * rate }
                for k in 1..<lineAnchors.count where position <= lineAnchors[k].position {
                    let a = lineAnchors[k - 1]
                    let b = lineAnchors[k]
                    guard b.position > a.position else { return b.time }
                    return a.time + (b.time - a.time) * (position - a.position) / (b.position - a.position)
                }
                return last.time
            }

            var cells = out[lineIndex].cells
            var previousEnd = max(time(at: 0), lowerBound)
            for (c, range) in cellSoundRanges[lineIndex].enumerated() {
                var cellStart = range.isEmpty ? previousEnd : time(at: Double(range.lowerBound))
                var cellEnd = range.isEmpty ? previousEnd : time(at: Double(range.upperBound))
                cellStart = max(cellStart, previousEnd)
                cellEnd = max(cellEnd, cellStart)
                cells[c].start = cellStart
                cells[c].end = cellEnd
                previousEnd = cellEnd
            }
            guard let firstCell = cells.first, let lastCell = cells.last else { continue }
            if let original = lines[lineIndex].time { deltas.append((lineIndex, firstCell.start - original)) }
            out[lineIndex].cells = cells
            out[lineIndex].time = max(0, firstCell.start)
            out[lineIndex].end = lastCell.end
            anchoredFlags[lineIndex] = true
            anchoredCount += 1
            lowerBound = first.time + 0.05
        }

        guard anchoredCount > 0 else { return unchanged }

        // Lines the recogniser missed follow their neighbours.
        let sortedDeltas = deltas.map(\.delta).sorted()
        let globalDelta = sortedDeltas.isEmpty ? 0 : sortedDeltas[sortedDeltas.count / 2]
        let trackEnd = duration > 0 ? duration : Double.infinity
        var index = 0
        while index < lines.count {
            guard !anchoredFlags[index] else {
                index += 1
                continue
            }
            var runEnd = index
            while runEnd < lines.count, !anchoredFlags[runEnd] { runEnd += 1 }
            let run = index..<runEnd
            let floor = index > 0 ? (out[index - 1].time ?? 0) + 0.05 : 0
            let ceiling = runEnd < lines.count ? (out[runEnd].time ?? trackEnd) : trackEnd

            if run.allSatisfy({ lines[$0].time != nil }) {
                let nearby = deltas.filter { $0.line >= index - 3 && $0.line <= runEnd + 2 }.map(\.delta).sorted()
                let delta = nearby.isEmpty ? globalDelta : nearby[nearby.count / 2]
                var previous = floor
                for k in run {
                    guard let original = lines[k].time else { continue }
                    var moved = lines[k]
                    let latest = max(previous, ceiling - 0.25 * Double(runEnd - k))
                    moved.time = min(max(original + delta, previous), latest)
                    moved.end = lines[k].end.map { $0 + delta }
                    out[k] = moved
                    previous = (moved.time ?? previous) + 0.05
                }
            } else {
                let from = index > 0 ? (out[index - 1].end ?? floor) : max(0, min(ceiling, trackEnd) - 4 * Double(run.count))
                let to = ceiling.isFinite ? max(ceiling, from) : from + 4 * Double(run.count)
                let weights = run.map { max(1.0, Double(soundCounts[$0])) }
                let total = weights.reduce(0, +)
                var acc = 0.0
                for (offset, k) in run.enumerated() {
                    var moved = lines[k]
                    moved.time = from + (to - from) * (acc / total)
                    acc += weights[offset]
                    moved.end = from + (to - from) * (acc / total)
                    out[k] = moved
                }
            }
            index = runEnd
        }

        // A line ends where the next one starts: starts were heard, ends are only estimated.
        for lineIndex in out.indices {
            let start = out[lineIndex].time ?? 0
            let nextStart = out[(lineIndex + 1)...].first(where: { ($0.time ?? -1) > start + 0.01 })?.time
            let limit = nextStart ?? trackEnd
            if anchoredFlags[lineIndex] {
                for c in out[lineIndex].cells.indices {
                    out[lineIndex].cells[c].start = min(out[lineIndex].cells[c].start, limit)
                    out[lineIndex].cells[c].end = min(out[lineIndex].cells[c].end, limit)
                }
                out[lineIndex].end = out[lineIndex].cells.last?.end
            } else {
                if let declared = out[lineIndex].end { out[lineIndex].end = min(declared, limit) }
                out[lineIndex] = timed(out[lineIndex], nextStart: limit.isFinite ? limit : nil)
            }
        }

        return AlignmentResult(
            lines: out,
            anchoredFraction: singable > 0 ? Double(anchoredCount) / Double(singable) : 0,
            anchoredLines: anchoredCount
        )
    }

    /// Drops matches that sit far from the rest of the line: a syllable matched to the same sound
    /// in a neighbouring line would otherwise stretch this one across the gap.
    private static func consistentAnchors(
        _ anchors: [(position: Double, time: Double)],
        near expected: Double?
    ) -> [(position: Double, time: Double)] {
        guard anchors.count > 1 else { return anchors }
        var clusters: [[(position: Double, time: Double)]] = [[anchors[0]]]
        for k in 1..<anchors.count {
            let gap = anchors[k].time - anchors[k - 1].time
            let allowed = max(1.8, 0.6 * (anchors[k].position - anchors[k - 1].position))
            if gap > allowed {
                clusters.append([anchors[k]])
            } else {
                clusters[clusters.count - 1].append(anchors[k])
            }
        }
        guard clusters.count > 1 else { return anchors }
        return clusters.max { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            guard let expected else { return lhs[0].time > rhs[0].time }
            return abs(lhs[0].time - expected) > abs(rhs[0].time - expected)
        } ?? anchors
    }
}
