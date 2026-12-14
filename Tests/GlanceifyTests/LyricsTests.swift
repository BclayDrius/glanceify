import XCTest
@testable import Glanceify

final class LyricsTests: XCTestCase {
    // MARK: - Readings

    func testInlineReadingsBecomeRuby() {
        let result = JapaneseText.stripInlineReadings("飛(と)ばせ躍(おど)らせ三千世界(さんぜんせかい)も")
        XCTAssertEqual(result.text, "飛ばせ躍らせ三千世界も")
        XCTAssertEqual(result.ruby, [
            RubySpan(offset: 0, length: 1, reading: "と"),
            RubySpan(offset: 3, length: 1, reading: "おど"),
            RubySpan(offset: 6, length: 4, reading: "さんぜんせかい"),
        ])
        // Parentheses that are not readings stay.
        XCTAssertEqual(JapaneseText.stripInlineReadings("Hello (world)").text, "Hello (world)")
    }

    func testTokenizerReadingsSkipOkurigana() {
        let spans = JapaneseText.rubySpans(for: "騒がせ夢の果て")
        XCTAssertEqual(spans.map(\.reading), ["さわ", "ゆめ", "は"])
        XCTAssertEqual(spans.map(\.offset), [0, 3, 5])
        XCTAssertTrue(spans.allSatisfy { $0.length == 1 })

        // A reading given by the lyrics wins over the tokenizer.
        let explicit = [RubySpan(offset: 0, length: 2, reading: "あした")]
        XCTAssertEqual(JapaneseText.rubySpans(for: "明日も", explicit: explicit).first?.reading, "あした")
        XCTAssertTrue(JapaneseText.rubySpans(for: "only latin").isEmpty)
    }

    func testOkuriganaAlignment() {
        XCTAssertEqual(
            JapaneseText.alignOkurigana(surface: "取り引き", reading: "とりひき"),
            [RubySpan(offset: 0, length: 1, reading: "と"), RubySpan(offset: 2, length: 1, reading: "ひ")]
        )
        XCTAssertEqual(
            JapaneseText.alignOkurigana(surface: "世界", reading: "せかい"),
            [RubySpan(offset: 0, length: 2, reading: "せかい")]
        )
    }

    func testPhoneticKeyFoldsScripts() {
        XCTAssertEqual(JapaneseText.phoneticKey("ティンパニー"), "ていんぱに")
        XCTAssertEqual(JapaneseText.phoneticKey("夢の世界"), "ゆめのせかい")
        XCTAssertEqual(JapaneseText.phoneticKey("Good Night!"), "goodnight")
    }

    // MARK: - Cells and timing

    func testCellsCoverLineAndStayInsideIt() {
        let lines = LyricsTiming.finalize([
            LyricLine(time: 10, text: "夢(ゆめ)の世界へ go!"),
            LyricLine(time: 14, text: "つぎ"),
        ], duration: 60)
        let first = lines[0]
        XCTAssertEqual(first.text, "夢の世界へ go!")
        XCTAssertEqual(first.cells.map(\.text).joined(), "夢の世界へ go!")
        XCTAssertEqual(first.cells.first?.reading, "ゆめ")
        XCTAssertEqual(first.cells.first?.start ?? -1, 10, accuracy: 0.001)
        XCTAssertLessThanOrEqual(first.cells.last?.end ?? 99, 14)
        for (a, b) in zip(first.cells, first.cells.dropFirst()) {
            XCTAssertLessThanOrEqual(a.start, a.end)
            XCTAssertEqual(a.end, b.start, accuracy: 0.001)
        }
        let cell = first.cells[0]
        XCTAssertEqual(cell.progress(at: cell.start - 1), 0)
        XCTAssertEqual(cell.progress(at: cell.end + 1), 1)
        XCTAssertEqual(cell.progress(at: (cell.start + cell.end) / 2), 0.5, accuracy: 0.01)
    }

    func testNetEaseSyllablesKeepMeasuredTiming() {
        let raw = """
        {"t":0,"c":[{"tx":"作词: "},{"tx":"IOSYS"}]}
        [7130,2690](7130,500,0)集(7630,0,0)（(7630,0,0)つ(7630,0,0)ど(7630,0,0)）(7630,30,0)え(7660,270,0)鬼(7930,0,0)（(7930,0,0)お(7930,0,0)に(7930,0,0)）(7930,80,0)た(8010,90,0)ち
        """
        let parsed = LyricsEngine.parseNetEaseSyllables(raw)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].text, "集え鬼たち")
        XCTAssertEqual(parsed[0].ruby, [
            RubySpan(offset: 0, length: 1, reading: "つど"),
            RubySpan(offset: 2, length: 1, reading: "おに"),
        ])
        let cells = LyricsTiming.finalize(parsed, duration: 240)[0].cells
        XCTAssertEqual(cells.map(\.text), ["集", "え", "鬼", "た", "ち"])
        XCTAssertEqual(cells[0].start, 7.13, accuracy: 0.001)
        XCTAssertEqual(cells[0].end, 7.63, accuracy: 0.001)
        XCTAssertEqual(cells[2].start, 7.66, accuracy: 0.001)
        XCTAssertEqual(cells[4].end, 8.10, accuracy: 0.001)
    }

    func testEnhancedLRCWordTags() {
        let lines = LyricsEngine.parseLRC("[00:10.00] <00:10.00> Hello <00:10.50> big <00:11.20> world")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "Hello big world")
        XCTAssertEqual(lines[0].words.count, 3)
        let cells = LyricsTiming.finalize(lines, duration: 60)[0].cells
        XCTAssertEqual(cells.count, 3)
        XCTAssertEqual(cells[1].start, 10.5, accuracy: 0.01)
        XCTAssertEqual(cells[2].start, 11.2, accuracy: 0.01)
    }

    // MARK: - Captions

    func testCaptionCuesFoldStyledRepeatsAndDropCredits() throws {
        let json = """
        {"events":[
          {"tStartMs":1000,"dDurationMs":500,"segs":[{"utf8":"\\u200b"},{"utf8":"\\u200b Dream World\\u200b "}]},
          {"tStartMs":1500,"dDurationMs":70,"segs":[{"utf8":"Dream World"}]},
          {"tStartMs":1570,"dDurationMs":2000,"segs":[{"utf8":"Dream World"}]},
          {"tStartMs":5000,"dDurationMs":1000,"segs":[{"utf8":"Second\\nline"}]},
          {"tStartMs":9000,"dDurationMs":1000,"segs":[{"utf8":"Subtitle by someone"}]},
          {"tStartMs":0,"dDurationMs":9000,"id":1}
        ]}
        """
        let cues = YouTubeCaptions.parseCues(Data(json.utf8))
        XCTAssertEqual(cues.map(\.text), ["Dream World", "Second line"])
        XCTAssertEqual(cues[0].start, 1.0, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 3.57, accuracy: 0.001)
    }

    func testSpeechTokensCarryWordTimes() {
        let json = """
        {"events":[
          {"tStartMs":920,"dDurationMs":16560,"wWinId":1,"segs":[{"utf8":"[音楽]"}]},
          {"tStartMs":39520,"dDurationMs":8480,"wWinId":1,"segs":[{"utf8":"結局"},{"utf8":"散々","tOffsetMs":519},{"utf8":"夢中","tOffsetMs":1199}]},
          {"tStartMs":43950,"wWinId":1,"aAppend":1,"segs":[{"utf8":"\\n"}]}
        ]}
        """
        let speech = YouTubeCaptions.parseSpeech(Data(json.utf8))
        XCTAssertEqual(speech.tokens.map(\.text), ["結局", "散々", "夢中"])
        XCTAssertEqual(speech.tokens[1].start, 40.039, accuracy: 0.001)
        XCTAssertEqual(speech.tokens[0].end, 40.039, accuracy: 0.001)
        XCTAssertEqual(speech.lines.count, 1)
    }

    func testOriginalTrackIsTheSungLanguage() {
        func track(_ code: String) -> CaptionTrack {
            CaptionTrack(languageCode: code, name: code, isAutoGenerated: false, baseURL: "https://example.invalid/\(code)")
        }
        let manual = [track("zh-Hans"), track("en"), track("ja"), track("vi")]
        XCTAssertEqual(YouTubeCaptions.pickOriginal(manual: manual, spokenLanguage: "ja", titleHint: "")?.languageCode, "ja")
        XCTAssertEqual(YouTubeCaptions.pickOriginal(manual: manual, spokenLanguage: nil, titleHint: "夢のうた")?.languageCode, "ja")
        // Japanese song with only translated subtitles: none of them is the original.
        XCTAssertNil(YouTubeCaptions.pickOriginal(manual: [track("en")], spokenLanguage: "ja", titleHint: "夢のうた"))
        XCTAssertEqual(YouTubeCaptions.pickOriginal(manual: [track("en")], spokenLanguage: "en", titleHint: "A song")?.languageCode, "en")
    }

    func testTranslationsFollowTheLineOnScreen() {
        let lines = LyricsTiming.finalize([
            LyricLine(time: 10, text: "一行目", end: 12),
            LyricLine(time: 12, text: "二行目", end: 15),
        ], duration: 30)
        let cues = [
            CaptionCue(start: 9.8, end: 11.9, text: "First"),
            CaptionCue(start: 12.1, end: 13.0, text: "Second,"),
            CaptionCue(start: 13.0, end: 14.5, text: "continued"),
            CaptionCue(start: 25, end: 27, text: "Credits"),
        ]
        let paired = YouTubeCaptions.attachTranslations(cues, to: lines, duration: 30)
        XCTAssertEqual(paired.lines[0].translation, "First")
        XCTAssertEqual(paired.lines[1].translation, "Second, continued")
        XCTAssertEqual(paired.matched, 2)
    }

    // MARK: - Alignment to the voice

    func testAlignmentMovesLinesOntoTheVoice() {
        // Captions timed on a coarse grid, about half a second late.
        let coarse = LyricsTiming.finalize([
            LyricLine(time: 43.8, text: "やいのやいの 満員御礼", end: 45.8),
            LyricLine(time: 45.8, text: "出囃子に", end: 47.8),
            LyricLine(time: 47.8, text: "よってらっしゃい 見てらっしゃい", end: 49.8),
            LyricLine(time: 49.8, text: "今日も夢の世界", end: 51.8),
        ], duration: 120)
        func token(_ text: String, _ start: Double) -> SpokenToken { SpokenToken(text: text, start: start, end: start + 0.3) }
        let speech = [
            token("やい", 43.24), token("の", 43.60), token("やい", 43.68), token("の", 43.96),
            token("満員", 44.16), token("御礼", 44.80),
            token("出囃子", 45.12), token("に", 46.00),
            token("よっ", 47.00), token("てらっしゃい", 47.28), token("見", 47.84), token("てらっしゃい", 48.00),
            token("今日", 48.76), token("も", 49.12), token("夢", 49.28), token("の", 49.68), token("世界", 49.92),
        ]
        let result = LyricsTiming.align(coarse, to: speech, window: 2.5, duration: 120)
        XCTAssertEqual(result.anchoredLines, 4)
        XCTAssertEqual(result.lines[0].time ?? 0, 43.24, accuracy: 0.05)
        XCTAssertEqual(result.lines[1].time ?? 0, 45.12, accuracy: 0.05)
        XCTAssertEqual(result.lines[2].time ?? 0, 47.00, accuracy: 0.05)
        XCTAssertEqual(result.lines[3].time ?? 0, 48.76, accuracy: 0.05)
        // 見 is heard at 47.84, inside its line.
        let mi = result.lines[2].cells.first { $0.text.hasPrefix("見") }
        XCTAssertEqual(mi?.start ?? 0, 47.84, accuracy: 0.05)
        // No line runs into the next one.
        for (a, b) in zip(result.lines, result.lines.dropFirst()) {
            XCTAssertLessThanOrEqual(a.cells.last?.end ?? 0, (b.time ?? 0) + 0.001)
        }
    }

    func testAlignmentLeavesUnheardLyricsAlone() {
        let lines = LyricsTiming.finalize([
            LyricLine(time: 10, text: "まったく違う言葉"),
            LyricLine(time: 14, text: "聞こえない歌詞"),
        ], duration: 60)
        let speech = (0..<12).map { SpokenToken(text: "ららら", start: 30 + Double($0), end: 30.5 + Double($0)) }
        let result = LyricsTiming.align(lines, to: speech, window: 2.5, duration: 60)
        XCTAssertEqual(result.anchoredLines, 0)
        XCTAssertEqual(result.lines, lines)
    }

    // MARK: - Position without a player clock

    func testNowPlayingPositionIsCarriedAcrossPauses() {
        let probe = NowPlayingScriptProbe.shared
        let t0 = Date(timeIntervalSince1970: 2_000_000_000)
        func info(_ title: String, playing: Bool, stamp: Date, elapsed: Double? = nil) -> [String: Any] {
            var object: [String: Any] = ["t": title, "a": "", "p": playing, "r": 1.0, "ts": stamp.timeIntervalSince1970, "du": 0.0]
            if let elapsed { object["el"] = elapsed }
            return object
        }
        // A new track with no position starts when its info appears.
        XCTAssertEqual(probe.feedForTesting(info("Song A", playing: true, stamp: t0), at: t0.addingTimeInterval(4)) ?? -1, 4, accuracy: 0.01)
        // Paused 20 s in: the position stops there.
        let pausedAt = t0.addingTimeInterval(20)
        XCTAssertEqual(probe.feedForTesting(info("Song A", playing: false, stamp: pausedAt), at: pausedAt.addingTimeInterval(9)) ?? -1, 20, accuracy: 0.01)
        // Resumed 30 s later: it carries on from 20.
        let resumedAt = pausedAt.addingTimeInterval(30)
        XCTAssertEqual(probe.feedForTesting(info("Song A", playing: true, stamp: resumedAt), at: resumedAt.addingTimeInterval(5)) ?? -1, 25, accuracy: 0.01)
        // A published position is taken as it is.
        let seekAt = resumedAt.addingTimeInterval(8)
        XCTAssertEqual(probe.feedForTesting(info("Song A", playing: true, stamp: seekAt, elapsed: 120), at: seekAt.addingTimeInterval(2)) ?? -1, 122, accuracy: 0.01)
        // Next track starts from zero.
        let nextAt = seekAt.addingTimeInterval(60)
        XCTAssertEqual(probe.feedForTesting(info("Song B", playing: true, stamp: nextAt), at: nextAt.addingTimeInterval(1.5)) ?? -1, 1.5, accuracy: 0.01)
        probe.setEnabled(false)
    }
}

extension LyricsTests {
    func testArtistBracketIsNotPartOfTheTitle() {
        let cleaned = MediaStore.cleanTrackMetadata(title: "【東方】Club Ibuki in Break All【IOSYS】", artist: "IOSYS")
        XCTAssertEqual(cleaned.title, "Club Ibuki in Break All")
        XCTAssertEqual(cleaned.artist, "IOSYS")
    }

    func testWholeSecondOffsetTagsAreIgnored() {
        let shifted = MediaStore.parseLRC("[offset:3000]\n[00:07.27]集え鬼たち\n[00:10.04]今夜開店")
        XCTAssertEqual(shifted.first?.time ?? 0, 7.27, accuracy: 0.001)
        let tuned = MediaStore.parseLRC("[offset:500]\n[00:07.27]集え鬼たち\n[00:10.04]今夜開店")
        XCTAssertEqual(tuned.first?.time ?? 0, 6.77, accuracy: 0.001)
    }
}

extension LyricsTests {
    func testBridgeTabIsNotListedTwice() {
        func item(_ id: String, _ title: String, _ artist: String, video: String? = nil) -> MediaItem {
            MediaItem(id: id, title: title, artist: artist, source: "YouTube", isPlaying: true, volume: 1, isMuted: false,
                      canControlVolume: true, isVideo: false, artworkKey: nil, videoID: video)
        }
        let bridge = item("bridge:abc", "Signal", "rejection", video: "yt-LG4sD7tE")
        // Same tab, seen through the session store / system now-playing with YouTube's own metadata.
        XCTAssertTrue(MediaStore.duplicatesBridgeItem(item("ff:1", "Signal (feat. Such)", "rejection - Topic"), kind: .firefoxTab, bridgeItems: [bridge]))
        XCTAssertTrue(MediaStore.duplicatesBridgeItem(item("mr:x", "Other title", "", video: "yt-LG4sD7tE"), kind: .mediaRemote, bridgeItems: [bridge]))
        // A different song, or a native app, stays.
        XCTAssertFalse(MediaStore.duplicatesBridgeItem(item("ff:2", "Usagi Daibakuhatsu", "ShibayanRecords"), kind: .firefoxTab, bridgeItems: [bridge]))
        XCTAssertFalse(MediaStore.duplicatesBridgeItem(item("app:spotify", "Signal", "rejection"), kind: .spotify, bridgeItems: [bridge]))
        XCTAssertFalse(MediaStore.duplicatesBridgeItem(item("ff:1", "Signal", "rejection"), kind: .firefoxTab, bridgeItems: []))
    }
}

extension LyricsTests {
    func testProviderCreditsNeverShowAsLyrics() {
        let creditsOnly = """
        {"t":-1,"c":[{"tx":"作曲: "},{"tx":"Deion Whitfield"}]}
        {"t":0,"c":[{"tx":"作词: "},{"tx":"Someone"}]}
        [00:00.00] 纯音乐，请欣赏
        """
        XCTAssertEqual(LyricsEngine.cleanPlainLyrics(creditsOnly), "")
        XCTAssertTrue(MediaStore.dividePlainLyrics(creditsOnly, duration: 180).isEmpty)

        let mixed = """
        {"t":-1,"c":[{"tx":"作曲: "},{"tx":"ZUN"}]}
        [ar:IOSYS]
        [00:07.27]集え鬼たち
        今夜開店
        """
        XCTAssertEqual(LyricsEngine.cleanPlainLyrics(mixed), "集え鬼たち\n今夜開店")
        // A real lyric that merely starts with 歌 but is not a credit stays.
        XCTAssertEqual(LyricsEngine.cleanPlainLyrics("歌いたい夜"), "歌いたい夜")
    }
}

extension LyricsTests {
    func testRomajiLinesAreDroppedFromCaptions() {
        XCTAssertTrue(YouTubeCaptions.isRomaji("kinou mama ga yonde kureta otogibanashi wa"))
        XCTAssertTrue(YouTubeCaptions.isRomaji("ohime-sama to ouji-sama ga"))
        XCTAssertTrue(YouTubeCaptions.isRomaji("daisuki na jinjaabureddo no koto"))
        XCTAssertFalse(YouTubeCaptions.isRomaji("In the fairy tale mama read to me yesterday"))
        XCTAssertFalse(YouTubeCaptions.isRomaji("shared a happy kiss, but"))
        XCTAssertFalse(YouTubeCaptions.isRomaji("昨日ママが読んでくれた"))

        let json = """
        {"events":[
          {"tStartMs":16000,"dDurationMs":3000,"segs":[{"utf8":"Romanisation and (unofficial) translation by Releska"}]},
          {"tStartMs":42000,"dDurationMs":3900,"segs":[{"utf8":"昨日ママが読んでくれた御伽噺は\\nkinou mama ga yonde kureta otogibanashi wa"}]},
          {"tStartMs":46000,"dDurationMs":2600,"segs":[{"utf8":"ohime-sama to ouji-sama ga\\nThe princess and the prince"}]}
        ]}
        """
        XCTAssertEqual(YouTubeCaptions.parseCues(Data(json.utf8)).map(\.text),
                       ["昨日ママが読んでくれた御伽噺は", "The princess and the prince"])
    }

    func testVideoTitleOutranksAWrongSpeechLanguage() {
        func track(_ code: String) -> CaptionTrack {
            CaptionTrack(languageCode: code, name: code, isAutoGenerated: false, baseURL: "https://example.invalid/\(code)")
        }
        let manual = [track("en"), track("ja"), track("ko")]
        // Speech recognition took a Japanese song for Russian; the title is in kana.
        XCTAssertEqual(YouTubeCaptions.pickOriginal(manual: manual, spokenLanguage: "ru", titleHint: "タイニーリトル・アジアンタム Tiny Little Adiantum")?.languageCode, "ja")
    }
}

extension LyricsTests {
    func testFuriganaFromTheUploadersRomaji() {
        let spans = JapaneseText.rubyFromRomaji(text: "昨日ママが読んでくれた御伽噺は", romaji: "kinou mama ga yonde kureta otogibanashi wa")
        XCTAssertEqual(spans?.map(\.reading), ["きのう", "よ", "おとぎばなし"])
        XCTAssertEqual(spans?.map(\.offset), [0, 5, 11])

        let gingerbread = JapaneseText.rubyFromRomaji(text: "大好きなジンジャーブレッドのこと", romaji: "daisuki na jinjaabureddo no koto")
        XCTAssertEqual(gingerbread?.map(\.reading), ["だいす"])

        let bow = JapaneseText.rubyFromRomaji(text: "彼はぺこりとお辞儀してわたしに訊いた", romaji: "kare wa pekori to ojigi shite watashi ni kiita")
        XCTAssertEqual(bow?.map(\.reading), ["かれ", "じぎ", "き"])

        XCTAssertEqual(JapaneseText.hiragana(fromRomaji: "wakannakute"), "わかんなくて")
        XCTAssertEqual(JapaneseText.hiragana(fromRomaji: "kon'ya"), "こんや")
        let romance = JapaneseText.rubyFromRomaji(text: "私まだ甘い恋全然分かんなくて", romaji: "watashi mada amai koi zenzen wakannakute")
        XCTAssertEqual(romance?.map(\.reading), ["わたし", "あま", "こい", "ぜんぜん", "わ"])

        // Romaji for a different line does not invent readings.
        XCTAssertNil(JapaneseText.rubyFromRomaji(text: "昨日ママが読んでくれた", romaji: "daisuki na koto"))

        // The romaji's readings reach the karaoke cells.
        let line = LyricsTiming.finalize([LyricLine(time: 42, text: "昨日ママが", ruby: spans.map { Array($0.prefix(1)) } ?? [])], duration: 300)[0]
        XCTAssertEqual(line.cells.first?.reading, "きのう")
    }
}
