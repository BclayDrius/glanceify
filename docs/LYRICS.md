# Lyrics in the Media widget

How the widget finds lyrics, times them to the voice, adds furigana and an English line, and
follows playback. The code lives in `Sources/Glanceify/Media/` and
`Sources/Glanceify/Widgets/LyricsViews.swift`.

## What it shows

For the song playing now:

- **The line being sung, in the language it is sung in.** For a Japanese song that means kanji and
  kana, never romaji and never a translation.
- **Furigana:** the reading in small kana above each kanji. The `あ` chip switches it on and off.
- **English** under the line. The `EN` chip switches it on and off.
- **Karaoke fill:** each character fills in as it is sung (`KARAOKE`). When only line times are
  known, the fill is spread over the line by syllable count (`SYNC`). Untimed lyrics are spread over
  the whole track (`LYRICS`).

The expanded view lists every line with its reading and translation. Clicking a line jumps playback
there, and `−` / `+` shift that song's lyrics by 0.25 s when a source runs early or late. The shift
is remembered per song.

## Where the lyrics come from

Sources are tried in this order, and the first one that has the song wins
(`LyricsEngine.resolveLyrics`):

| # | Source | What it gives |
|---|--------|---------------|
| 1 | **The video's own captions, in the language the song is sung in** | Line times, the original script, often romaji, and often an English track from the same uploader |
| 2 | YouTube Music | Line-timed lyrics |
| 3 | NetEase Cloud Music | Syllable-timed lyrics (`yrc`), with readings written inline (`集（つど）え`) |
| 4 | LRCLIB | Line-timed LRC, sometimes word-timed (`<mm:ss.xx>` tags) |
| 5 | Plain lyrics from any of the above, Apple Music, or the YouTube Music page | No timing; spread over the track |
| 6 | YouTube's automatic captions | What speech recognition heard, as a last resort |

Lyric sites are searched first with the title the player reports, then with the **video's own
title and channel** from YouTube. A player can report an English title ("Boogie in the Lost
Forest") for a video titled 迷い森のブギー, and lyric sites list the song under its original name.

NetEase and LRCLIB are asked together. NetEase wins when it has syllable timing and its lines fall
where LRCLIB's do (same recording). Requests go out without cookies (`LyricsEngine.session`):
NetEase answers searches that carry its tracking cookie with unrelated songs.

### Picking the original-language caption track

A video can carry many caption tracks: the original plus translations into Chinese, Vietnamese,
English and more. The original is chosen like this (`YouTubeCaptions.pickOriginal`):

1. The track in the language YouTube's speech recognition detected, if there is one.
2. Otherwise the language the **video's own title** is written in (kana means Japanese, hangul
   means Korean). The video's title from YouTube is used, not the one the browser reports: a player
   can report a translated title ("Tiny Little Adiantum" for タイニーリトル・アジアンタム).
   Speech recognition can be badly wrong. It has taken a Japanese song for Russian.
3. If the song's language has no track, nothing is used as lyrics: every track there is a
   translation.

### Captions that carry two lines

Uploaders often write two lines per caption:

| Track | Line 1 | Line 2 |
|-------|--------|--------|
| Japanese | 大好きなジンジャーブレッドのこと | daisuki na jinjaabureddo no koto |
| English | onegai, matte | Please, wait for me, |

A line that is Japanese written in Latin letters is recognised as romaji (`YouTubeCaptions.isRomaji`:
at least 85 % of its words are valid Japanese syllables). In both tracks it is taken out of the text
shown:

- From the **Japanese** track, the kanji line is the lyric and **the romaji becomes the furigana**
  (next section).
- From the **English** track, only the English line is kept as the translation.

Credit captions such as "Romanisation and translation by …" or "字幕: …" are dropped. So are
NetEase credit lines (`{"t":-1,"c":[{"tx":"作曲: "},…]}`) and "instrumental" markers. A song with
only credits shows no lyrics instead of the raw data.

### One video, one set of lyrics

Before the extension reports a tab, the widget may only know the song's title (from macOS
now-playing). It then finds lyrics by searching the title, which can turn up a translation or
another version. Each lyrics entry records which video's captions were actually read
(`TrackLyrics.checkedVideoID`). Once the widget knows the exact YouTube video, it only accepts an
entry built from that video's own captions, so a title search never hides the original-language
subtitles. Lyrics found by searching are never stored under a video's ID.

## Furigana

Readings come from the best source available, in this order:

1. **Readings written into the lyrics**: `飛(と)ばせ` in caption text, `集（つど）え` in NetEase.
   They are moved above the kanji and taken out of the line.
2. **The uploader's romaji** (`JapaneseText.rubyFromRomaji`). The romaji is converted to kana and
   matched against the kanji line: kana must match as written, particles as pronounced (は as わ,
   へ as え, を as お), and every kanji run takes the sounds in between. This gives how the singer
   reads each kanji *in this song*: 行く sung "yuku" gets ゆ, where a dictionary would say い.
   A run of several kanji words (恋全然分) is split into words using the spaces in the romaji and
   the dictionary's word breaks: 恋 こい, 全然 ぜんぜん, 分 わ.
3. **The system's Japanese dictionary** (`CFStringTokenizer`) for every kanji the first two did
   not cover. Okurigana is left out of the reading (騒がせ gives 騒 さわ, not さわがせ).

The reading sits above its kanji in the same karaoke cell, so it fills in with it.

## Translation

1. **The uploader's English captions.** Each English caption is given to the lyric line it overlaps
   most on screen (`YouTubeCaptions.attachTranslations`). Used when at least 40 % of lines get one.
2. **Apple's on-device translation** (`LyricsTranslator`) when the video has no English track.
   This needs the app binary to record the SDK it was built with. SwiftPM stamps the deployment
   target (26.0) instead, and macOS then treats installed language models as missing
   (`notInstalled`). `scripts/build-app.sh` fixes the stamp with `vtool`. It
   starts at the line being sung and fills in a few lines at a time. Repeated lines (choruses) are
   translated once. Nothing leaves the Mac. If the language model is not downloaded, the expanded
   view says where to get it: System Settings › General › Language & Region › Translation Languages.

## Timing to the voice

Line times from captions and lyric sites are often coarse: whole seconds, or shifted for a
different cut of the song. YouTube's automatic captions record **when each word was heard**. When
they exist in the song's language, the lyrics are aligned to them (`LyricsTiming.align`):

1. Lyrics and recognised words are both turned into kana sounds (kanji through their readings).
2. A global alignment (Needleman–Wunsch) matches the two sound streams. Each line may only move
   within a window around its source time: 2.5 s for captions, 4 s for YouTube Music, 8 s for
   lyric sites.
3. Each line that was heard clearly enough is retimed, character by character, between the moments
   its sounds were heard. Stray matches far from the rest of the line are discarded.
4. Lines the recogniser missed move with their neighbours.

Lyrics that are already syllable-timed (NetEase) are not re-timed this way. If the voice shows the
video running consistently ahead or behind that recording, they are shifted as a whole.

Untimed lyrics become timed this way too, when at least 45 % of their lines are heard (the source
then reads e.g. `LRCLIB + voz`).

When automatic captions are missing, wrong (another language) or just "[Music]", lines keep the
source times. The fill inside each line is spread by syllable count.

## Following playback

Lyrics can only be as accurate as the playback position, which comes from:

| Source | Position |
|--------|----------|
| **Media Bridge extension** (Firefox, Chrome) | Exact: the tab's own `currentTime`, playback speed and seeks, pushed whenever it drifts more than 0.25 s |
| Spotify, Apple Music | Exact, from the app |
| macOS now-playing | macOS 26 no longer answers apps directly, so a small helper run through `osascript` reads it. Browsers publish the title and play state but usually not the position: it is counted from when the track appeared, so a seek inside the page is not seen |

Between reports the position is carried forward by the clock at the playback speed. The line
changes exactly when it is due (a one-shot timer at the next line's start), not on the next poll.
Only the line being sung redraws, at 30 fps (15 fps in eco or ambient mode), and nothing redraws
while paused.

When a tab is reported both by the extension and by the estimate, only the extension's copy is
shown (`MediaStore.duplicatesBridgeItem`).

### The Media Bridge extension

The dashboard writes it to `~/Library/Application Support/Glanceify/extension/`:

- **Firefox Developer Edition / Nightly:** open `glanceify-bridge.xpi` with Firefox, or use
  **Install in Firefox** in the expanded media view. Unsigned add-ons must be allowed
  (`xpinstall.signatures.required = false`).
- **Chrome:** load the folder as an unpacked extension.
- **Userscript managers:** `glanceify.user.js`.

It talks only to `127.0.0.1:49872`, a server that runs while the dashboard is visible.

## Checking a song

```bash
GFY_LYRICS_VIDEO=rB7XFQgJHBI swift test --filter LyricsLiveTests
```

This resolves lyrics exactly as the widget does and prints every line with its start time, each
cell with its reading and start time, and the English line. For a track with no video, set
`GFY_LYRICS_VIDEO=-` and pass `GFY_LYRICS_TITLE`, `GFY_LYRICS_ARTIST` and `GFY_LYRICS_SOURCE`.
`GFY_LYRICS_OUT=<file>` writes the report to a file instead.

The offline tests (`swift test --filter LyricsTests`) cover the parsers, readings, romaji,
alignment, caption pairing and position tracking with real lines from the songs above.

## Known limits

- Without the Media Bridge extension, a seek inside the browser page is not seen until the next
  track.
- Automatic captions exist only for some videos and some languages. Without them, timing inside a
  line is estimated.
- Romaji is matched only when it covers the same words as the kanji line. When it does not, the
  dictionary reading is used for that line.
- Apple's translation is literal and takes about 40 s for a whole song, starting at the current
  line.
