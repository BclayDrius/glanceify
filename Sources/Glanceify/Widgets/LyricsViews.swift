import SwiftUI

/// Lays karaoke cells out left to right and wraps them like text. Rows past `maxRows` are
/// pushed out of the bounds, where the caller clips them.
struct LyricFlowLayout: Layout {
    var rowSpacing: CGFloat = 2
    var maxRows: Int = .max

    private struct Arrangement {
        var origins: [CGPoint]
        var size: CGSize
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> Arrangement {
        var origins: [CGPoint] = []
        origins.reserveCapacity(subviews.count)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var row = 0
        var widest: CGFloat = 0
        var usedHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width + 0.5 {
                row += 1
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }
            if row >= maxRows {
                origins.append(CGPoint(x: 0, y: 100_000))
                continue
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x)
            usedHeight = y + rowHeight
        }
        return Arrangement(origins: origins, size: CGSize(width: min(widest, width), height: usedHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() {
            let origin = arrangement.origins[index]
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                anchor: .topLeading,
                proposal: .unspecified
            )
        }
    }
}

/// One lyric line as karaoke cells: the sung part in `sung`, the rest in `pending`, the cell
/// being sung filled from the left. With `showFurigana`, kanji carry their reading above.
struct KaraokeLineView: View {
    let line: LyricLine
    /// Position on the lyric timeline; nil draws the whole line with `fill`.
    var clock: Double? = nil
    /// Fill used when there is no clock: 1 draws everything as sung, 0 as pending.
    var fill: Double = 1
    let fontSize: CGFloat
    var weight: CGFloat = 650
    var showFurigana: Bool = true
    var maxRows: Int = .max
    let sung: Color
    let pending: Color

    var body: some View {
        if line.cells.isEmpty {
            Text(line.text)
                .font(Fonts.text(fontSize, weight: weight))
                .foregroundStyle(fill >= 1 ? sung : pending)
                .lineLimit(maxRows == .max ? nil : maxRows)
        } else {
            let hasRuby = showFurigana && line.cells.contains { $0.reading != nil }
            LyricFlowLayout(rowSpacing: hasRuby ? 1 : 2, maxRows: maxRows) {
                ForEach(line.cells) { cell in
                    KaraokeCellView(
                        text: cell.text,
                        reading: hasRuby ? (cell.reading ?? "") : nil,
                        progress: clock.map { cell.progress(at: $0) } ?? fill,
                        fontSize: fontSize,
                        weight: weight,
                        sung: sung,
                        pending: pending
                    )
                    .equatable()
                }
            }
        }
    }
}

private struct KaraokeCellView: View, Equatable {
    let text: String
    /// nil hides the reading row; empty keeps its height so all cells share one baseline.
    let reading: String?
    let progress: Double
    let fontSize: CGFloat
    let weight: CGFloat
    let sung: Color
    let pending: Color

    var body: some View {
        VStack(spacing: 0) {
            if let reading {
                Text(reading.isEmpty ? " " : reading)
                    .font(Fonts.text(max(6.5, fontSize * 0.5), weight: 500))
                    .foregroundStyle(progress > 0 ? sung.opacity(0.9) : pending)
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(text)
                .font(Fonts.text(fontSize, weight: weight))
                .foregroundStyle(progress >= 1 ? sung : pending)
                .lineLimit(1)
                .fixedSize()
                .overlay(alignment: .leading) {
                    if progress > 0, progress < 1 {
                        GeometryReader { proxy in
                            Text(text)
                                .font(Fonts.text(fontSize, weight: weight))
                                .foregroundStyle(sung)
                                .lineLimit(1)
                                .fixedSize()
                                .frame(width: proxy.size.width * progress, alignment: .leading)
                                .clipped()
                        }
                    }
                }
        }
    }
}

/// A karaoke line that follows playback on its own: it redraws at display rate while the track
/// plays and not at all while it is paused, so only the line being sung costs anything.
struct LiveKaraokeLine: View {
    let item: MediaItem
    let line: LyricLine
    let animated: Bool
    let fontSize: CGFloat
    var weight: CGFloat = 650
    var maxRows: Int = .max
    let sung: Color
    let pending: Color

    private var store: MediaStore { MediaStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let showFurigana = store.showFurigana
        if animated {
            // Read so a seek or an offset change while paused still redraws the fill.
            let _ = store.playbackTimes[item.id]
            let _ = store.lyricOffsets
            let interval = (state.ecoMode || state.ambient) ? 1.0 / 15.0 : 1.0 / 30.0
            TimelineView(.animation(minimumInterval: interval, paused: !item.isPlaying)) { context in
                KaraokeLineView(
                    line: line,
                    clock: store.lyricClock(for: item, at: item.isPlaying ? context.date : Date()),
                    fontSize: fontSize,
                    weight: weight,
                    showFurigana: showFurigana,
                    maxRows: maxRows,
                    sung: sung,
                    pending: pending
                )
            }
        } else {
            KaraokeLineView(
                line: line, fontSize: fontSize, weight: weight, showFurigana: showFurigana,
                maxRows: maxRows, sung: sung, pending: pending
            )
        }
    }
}

/// Small pill that switches a lyric display option on and off.
struct LyricToggleChip: View {
    let label: String
    let isOn: Bool
    var fontSize: CGFloat = 9
    let help: String
    let action: () -> Void

    private var state: AppState { AppState.shared }

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(Fonts.text(fontSize, weight: 650))
                .foregroundStyle(isOn ? state.palette.background.color : state.palette.muted.color)
                .padding(.horizontal, fontSize * 0.55)
                .padding(.vertical, fontSize * 0.16)
                .background(
                    Capsule(style: .continuous)
                        .fill(isOn ? state.palette.accent.color : state.palette.foreground.color.opacity(0.10))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
        .help(help)
    }
}

/// The lyric box of the single-player widget: the line being sung as karaoke with its reading,
/// its English translation under it and, when there is room, the line that comes next.
struct LiveLyricsBox: View {
    let item: MediaItem
    let lyrics: TrackLyrics
    let compact: Bool
    let fontSize: CGFloat

    private var store: MediaStore { MediaStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let activeIdx = store.activeLineIndex(for: item)
        let currentIdx = activeIdx ?? 0
        let hasActive = activeIdx != nil && lyrics.lines.indices.contains(currentIdx)
        let current = lyrics.lines.indices.contains(currentIdx) ? lyrics.lines[currentIdx] : nil
        let next = lyrics.lines.indices.contains(currentIdx + 1) ? lyrics.lines[currentIdx + 1] : nil
        let translation = store.showTranslation ? (current?.translation ?? "") : ""

        VStack(alignment: .leading, spacing: compact ? 2 : 3) {
            header
            if let current {
                ViewThatFits(in: .vertical) {
                    lines(current: current, hasActive: hasActive, translation: translation, next: compact ? nil : next,
                          rows: compact ? 1 : 2, translationRows: compact ? 1 : 2)
                    lines(current: current, hasActive: hasActive, translation: translation, next: nil,
                          rows: 1, translationRows: 1)
                    lines(current: current, hasActive: hasActive, translation: "", next: nil,
                          rows: 1, translationRows: 1)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, compact ? 5 : 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(state.palette.foreground.color.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(state.palette.line.color.opacity(0.55), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var header: some View {
        let chip = max(8, fontSize * 0.68)
        return HStack(spacing: 5) {
            Image(systemName: lyrics.isSynced ? "waveform" : "quote.bubble")
                .font(.system(size: max(8.5, fontSize * 0.72), weight: .semibold))
                .foregroundStyle(state.palette.accent.color)
            Text(lyrics.isSynced ? (lyrics.isWordSynced ? "KARAOKE" : "SYNC") : loc("LYRICS", "LETRA"))
                .font(Fonts.mono(chip, weight: 600))
                .foregroundStyle(state.palette.accent.color)
                .lineLimit(1)
            Spacer(minLength: 0)
            if lyrics.hasFurigana {
                LyricToggleChip(label: "あ", isOn: store.showFurigana, fontSize: chip,
                                help: loc("Show the reading (furigana) above the kanji", "Mostrar la lectura (furigana) sobre los kanji")) {
                    store.showFurigana.toggle()
                }
            }
            if lyrics.hasTranslation {
                LyricToggleChip(label: "EN", isOn: store.showTranslation, fontSize: chip,
                                help: loc("Show the English translation", "Mostrar la traducción al inglés")) {
                    store.showTranslation.toggle()
                }
            }
        }
    }

    private func lines(
        current: LyricLine, hasActive: Bool, translation: String, next: LyricLine?,
        rows: Int, translationRows: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            if hasActive {
                LiveKaraokeLine(
                    item: item,
                    line: current,
                    animated: lyrics.isSynced,
                    fontSize: fontSize,
                    maxRows: rows,
                    sung: state.palette.foreground.color,
                    pending: state.palette.foreground.color.opacity(0.36)
                )
            } else {
                KaraokeLineView(
                    line: current, fill: 0, fontSize: fontSize, weight: 500,
                    showFurigana: store.showFurigana, maxRows: rows,
                    sung: state.palette.foreground.color, pending: state.palette.muted.color
                )
            }
            if !translation.isEmpty {
                Text(translation)
                    .font(Fonts.text(max(9, fontSize * 0.86), weight: 500))
                    .foregroundStyle(state.palette.accent.color.opacity(0.92))
                    .lineLimit(translationRows)
                    .truncationMode(.tail)
            }
            if let next, !next.text.isEmpty {
                Text(next.text)
                    .font(Fonts.text(max(9, fontSize * 0.84), weight: 450))
                    .foregroundStyle(state.palette.muted.color.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Full lyrics in the expanded view: every line with its reading and translation, the current
/// one filling as it is sung. Tapping a line jumps playback to it.
struct DetailLyricsView: View {
    let item: MediaItem
    let lyrics: TrackLyrics
    let maxHeight: CGFloat

    private var store: MediaStore { MediaStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let activeIdx = store.activeLineIndex(for: item)
        let offset = store.lyricOffset(for: item)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: lyrics.isSynced ? "waveform" : "quote.bubble")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(state.palette.accent.color)
                Text(title)
                    .font(Fonts.mono(10, weight: 600))
                    .foregroundStyle(state.palette.accent.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if lyrics.isSynced {
                    offsetControl(offset)
                }
                if lyrics.hasFurigana {
                    LyricToggleChip(label: "ふりがな", isOn: store.showFurigana, fontSize: 10,
                                    help: loc("Show the reading (furigana) above the kanji", "Mostrar la lectura (furigana) sobre los kanji")) {
                        store.showFurigana.toggle()
                    }
                }
                if lyrics.hasTranslation {
                    LyricToggleChip(label: "EN", isOn: store.showTranslation, fontSize: 10,
                                    help: loc("Show the English translation", "Mostrar la traducción al inglés")) {
                        store.showTranslation.toggle()
                    }
                }
            }

            if lyrics.isSynced, store.positionIsEstimated(for: item) {
                estimatedPositionNote
            }

            if let note = lyrics.translationNote, !lyrics.hasTranslation {
                Text(note)
                    .font(Fonts.text(11, weight: 450))
                    .foregroundStyle(state.palette.muted.color)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { idx, line in
                            row(line: line, index: idx, activeIdx: activeIdx)
                                .id(idx)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: maxHeight)
                .onChange(of: activeIdx) { _, next in
                    guard let next else { return }
                    withAnimation(Motion.curve(Motion.easeOut, duration: Motion.short)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
                .onAppear {
                    if let activeIdx { proxy.scrollTo(activeIdx, anchor: .center) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
    }

    /// Without the bridge extension a browser tab does not say where playback is, so the lyrics
    /// run on an estimate that a seek inside the page can throw off.
    private var estimatedPositionNote: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "clock.badge.questionmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(state.palette.muted.color)
            Text(loc("Estimated position: the browser doesn’t report the exact second. With the bridge extension the lyrics follow the player instantly, even when you skip.", "Posición estimada: el navegador no informa el segundo exacto. Con la extensión puente la letra sigue al reproductor al instante, incluso al adelantar."))
                .font(Fonts.text(11, weight: 450))
                .foregroundStyle(state.palette.muted.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if store.firefoxBridgeInstaller != nil {
                Button {
                    store.installFirefoxBridge()
                } label: {
                    Text(loc("Install in Firefox", "Instalar en Firefox"))
                        .font(Fonts.text(11, weight: 650))
                        .foregroundStyle(state.palette.background.color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(state.palette.accent.color))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
                .help(loc("Opens the Glanceify Media Bridge extension installer in Firefox", "Abre el instalador de la extensión Glanceify Media Bridge en Firefox"))
            }
        }
    }

    private var title: String {
        var parts = [lyrics.isSynced ? (lyrics.isWordSynced ? "KARAOKE" : loc("SYNCED LYRICS", "LETRA SINCRONIZADA")) : loc("LYRICS (AUTO SYNC)", "LETRA (SYNC AUTO)")]
        if !lyrics.source.isEmpty { parts.append(lyrics.source.uppercased()) }
        if let translation = lyrics.translationSource { parts.append("EN: \(translation.uppercased())") }
        return parts.joined(separator: " · ")
    }

    private func offsetControl(_ offset: Double) -> some View {
        HStack(spacing: 3) {
            offsetButton("minus", help: loc("Lyrics are early: delay them 0.25 s", "La letra va adelantada: retrasarla 0,25 s")) {
                store.nudgeLyricOffset(for: item, by: -0.25)
            }
            Button {
                store.nudgeLyricOffset(for: item, by: 0)
            } label: {
                Text(offset == 0 ? "±0 s" : String(format: "%+.2f s", offset))
                    .font(Fonts.mono(9.5, weight: 600))
                    .monospacedDigit()
                    .foregroundStyle(offset == 0 ? state.palette.muted.color : state.palette.foreground.color)
                    .frame(minWidth: 44)
            }
            .buttonStyle(.plain)
            .help(loc("Manual lyrics offset for this song; click to reset to 0", "Ajuste manual de la letra para esta canción; clic para volver a 0"))
            offsetButton("plus", help: loc("Lyrics are late: move them 0.25 s earlier", "La letra va atrasada: adelantarla 0,25 s")) {
                store.nudgeLyricOffset(for: item, by: 0.25)
            }
        }
    }

    private func offsetButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(state.palette.foreground.color)
                .frame(width: 18, height: 18)
                .background(Circle().fill(state.palette.foreground.color.opacity(0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
        .help(help)
    }

    @ViewBuilder
    private func row(line: LyricLine, index: Int, activeIdx: Int?) -> some View {
        let isCurrent = index == activeIdx
        let isPast = activeIdx.map { index < $0 } ?? false
        let translation = store.showTranslation ? (line.translation ?? "") : ""
        VStack(alignment: .leading, spacing: 1) {
            if isCurrent {
                LiveKaraokeLine(
                    item: item,
                    line: line,
                    animated: lyrics.isSynced,
                    fontSize: 15,
                    sung: state.palette.foreground.color,
                    pending: state.palette.foreground.color.opacity(0.36)
                )
            } else {
                KaraokeLineView(
                    line: line,
                    fontSize: 13,
                    weight: 480,
                    showFurigana: store.showFurigana,
                    sung: state.palette.muted.color.opacity(isPast ? 0.62 : 0.9),
                    pending: state.palette.muted.color
                )
            }
            if !translation.isEmpty {
                Text(translation)
                    .font(Fonts.text(isCurrent ? 12.5 : 11.5, weight: isCurrent ? 550 : 450))
                    .foregroundStyle(isCurrent
                        ? state.palette.accent.color
                        : state.palette.muted.color.opacity(isPast ? 0.45 : 0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isCurrent ? 5 : 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isCurrent ? state.palette.accent.color.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if let time = line.time {
                store.seek(id: item.id, to: max(0, time - store.lyricOffset(for: item)))
            }
        }
    }
}
