import SwiftUI
import AppKit

/// Active media sources stacked (up to 5) with artwork, metadata, individual playback controls,
/// individual volume bars, and vertical scrolling when multiple sources overlap.
struct MediaWidget: View {
    let slot: SlotContext
    private var store: MediaStore { MediaStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let compactSource: String? = {
            if store.items.count > 1 { return "\(store.items.count)" }
            guard let src = store.sourceName else { return nil }
            return src.count > 12 ? String(src.prefix(10)) + "…" : src
        }()

        WidgetFrame(
            title: loc("Media", "Multimedia"),
            trailing: store.sourceName,
            compactTrailing: compactSource,
            onExpand: { DetailOverlayStore.shared.open(.media(selectedID: nil)) }
        ) { size in
            if store.items.isEmpty {
                WidgetNotice(text: loc("Nothing playing.", "Nada reproduciéndose."))
            } else if store.items.count == 1, let only = store.items.first {
                singlePlayer(item: only, in: size)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.items) { item in
                            MediaItemCard(
                                item: item,
                                artwork: store.artwork(for: item),
                                cardWidth: size.width,
                                textScale: state.textScale
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.bottom, 2)
                }
                .scrollIndicators(.automatic)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func singlePlayer(item: MediaItem, in size: CGSize) -> some View {
        let scale = state.textScale
        let wide = size.width >= 320 && size.height < size.width * 0.72
        let titleSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.08, widthFactor: 0.062, minSize: 11, maxSize: 17)
        let artistSize = max(9.5, titleSize * 0.82)
        let spacing = max(5, min(size.width, size.height) * 0.04)
        let trackLyrics = store.lyrics(for: item)
        let activeIdx = store.activeLineIndex(for: item)
        let showsLyricsBelow = trackLyrics != nil && (wide ? size.height >= 170 : size.height >= 225)
        let overlayLyrics = (!showsLyricsBelow) ? trackLyrics : nil
        let compactBars = size.width < 220
        let buttonSize = min(max(min(size.width, size.height) * 0.14, 22), 32)
        let showVolume = size.height >= 115

        if wide {
            let artSide = min(size.height * 0.88, size.width * 0.34)
            HStack(alignment: .center, spacing: spacing * 1.1) {
                artworkView(
                    image: store.artwork(for: item),
                    isVideo: item.isVideo,
                    side: artSide,
                    overlayLyrics: overlayLyrics,
                    overlayIndex: activeIdx
                )
                VStack(alignment: .leading, spacing: spacing * 0.5) {
                    trackMeta(item: item, titleSize: titleSize, artistSize: artistSize)
                    if showsLyricsBelow, let trackLyrics {
                        LiveLyricsBox(
                            item: item,
                            lyrics: trackLyrics,
                            compact: size.height < 205,
                            fontSize: max(10, artistSize * 0.90)
                        )
                        .frame(maxHeight: .infinity, alignment: .top)
                        .clipped()
                    } else {
                        Spacer(minLength: 0)
                    }
                    transportControls(item: item, scale: buttonSize)
                        .layoutPriority(1)
                    seekBar(item: item, fontSize: max(9, artistSize * 0.80))
                        .layoutPriority(1)
                    if showVolume {
                        volumeBar(item: item, fontSize: max(9.5, artistSize * 0.85), compact: compactBars)
                            .layoutPriority(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.media(selectedID: item.id))
            }
        } else {
            let artSide = min(max(size.height * 0.30, 44), min(size.width * 0.32, 86))
            VStack(alignment: .leading, spacing: spacing * 0.6) {
                HStack(alignment: .center, spacing: spacing) {
                    artworkView(
                        image: store.artwork(for: item),
                        isVideo: item.isVideo,
                        side: artSide,
                        overlayLyrics: overlayLyrics,
                        overlayIndex: activeIdx
                    )
                    trackMeta(item: item, titleSize: titleSize, artistSize: artistSize)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if showsLyricsBelow, let trackLyrics {
                    LiveLyricsBox(
                        item: item,
                        lyrics: trackLyrics,
                        compact: size.height < 255,
                        fontSize: max(10, artistSize * 0.90)
                    )
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipped()
                } else {
                    Spacer(minLength: 0)
                }
                transportControls(item: item, scale: buttonSize)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
                seekBar(item: item, fontSize: max(9, artistSize * 0.80))
                    .layoutPriority(1)
                if showVolume {
                    volumeBar(item: item, fontSize: max(9.5, artistSize * 0.85), compact: compactBars)
                        .layoutPriority(1)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.media(selectedID: item.id))
            }
        }
    }

    @ViewBuilder
    private func artworkView(
        image: NSImage?,
        isVideo: Bool,
        side: CGFloat,
        overlayLyrics: TrackLyrics?,
        overlayIndex: Int?
    ) -> some View {
        let radius = max(8, min(14, side * 0.16))
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(state.palette.foreground.color.opacity(0.08))
                .frame(width: side, height: side)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            } else {
                Image(systemName: isVideo ? "play.tv.fill" : "music.note")
                    .font(.system(size: side * 0.36, weight: .medium))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: side, height: side)
            }
            if let overlayLyrics, let lineText = activeDisplayLine(lyrics: overlayLyrics, activeIdx: overlayIndex) {
                LinearGradient(
                    colors: [.clear, Color.black.opacity(0.55), Color.black.opacity(0.86)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: side, height: side * 0.62)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))

                Text(lineText)
                    .font(Fonts.text(max(8.5, min(11, side * 0.125)) * state.textScale, weight: 650))
                    .foregroundStyle(Color.white.opacity(overlayIndex == nil ? 0.78 : 0.96))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.leading)
                    .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 5)
                    .frame(width: side, alignment: .leading)
                    .animation(Motion.curve(Motion.easeOut, duration: Motion.micro), value: overlayIndex)
            }
        }
        .frame(width: side, height: side)
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(state.palette.line.color, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.media(selectedID: nil))
        }
    }

    private func activeDisplayLine(lyrics: TrackLyrics, activeIdx: Int?) -> String? {
        if let idx = activeIdx, lyrics.lines.indices.contains(idx) {
            return lyrics.lines[idx].text
        }
        if let first = lyrics.lines.first {
            return "♪ \(first.text)"
        }
        return nil
    }

    private func trackMeta(item: MediaItem, titleSize: CGFloat, artistSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(Fonts.text(titleSize, weight: 600))
                .foregroundStyle(state.palette.foreground.color)
                .lineLimit(2)
                .truncationMode(.tail)
            if !item.artist.isEmpty {
                Text(item.artist)
                    .font(Fonts.text(artistSize, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.media(selectedID: item.id))
        }
    }

    private func transportControls(item: MediaItem, scale buttonSize: CGFloat) -> some View {
        HStack(spacing: buttonSize * 0.55) {
            controlButton(icon: "backward.end.fill", size: buttonSize * 0.82, filled: false) {
                store.previousTrack(id: item.id)
            }
            controlButton(icon: item.isPlaying ? "pause.fill" : "play.fill", size: buttonSize, filled: true) {
                store.togglePlayPause(id: item.id)
            }
            controlButton(icon: "forward.end.fill", size: buttonSize * 0.82, filled: false) {
                store.nextTrack(id: item.id)
            }
        }
    }

    private func controlButton(icon: String, size: CGFloat, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(filled ? state.palette.background.color : state.palette.foreground.color)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(filled ? state.palette.accent.color : state.palette.foreground.color.opacity(0.10))
                )
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
    }

    private func seekBar(item: MediaItem, fontSize: CGFloat) -> some View {
        let pos = store.playbackTime(for: item)
        return MediaSeekBar(
            elapsed: pos.elapsed,
            duration: pos.duration,
            fontSize: fontSize,
            onSeekFraction: { store.seekToProgress(id: item.id, $0) },
            onSeekDelta: { store.seekBy(id: item.id, deltaSeconds: $0) }
        )
    }

    private func volumeBar(item: MediaItem, fontSize: CGFloat, compact: Bool) -> some View {
        ScrollableControlBar(
            icon: item.isMuted || item.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill",
            label: "",
            value: item.volume,
            height: compact ? 10 : 12,
            fontSize: fontSize,
            muted: item.isMuted,
            compact: compact,
            onIconClick: { store.toggleMute(id: item.id) },
            onScrollDelta: { store.adjustVolume(id: item.id, by: $0) },
            onSet: { store.setVolume(id: item.id, $0) }
        )
    }
}

/// Compact stacked media card rendered when 2...5 sources are active at the same time.
private struct MediaItemCard: View {
    let item: MediaItem
    let artwork: NSImage?
    let cardWidth: CGFloat
    let textScale: CGFloat

    private var store: MediaStore { MediaStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let compact = cardWidth < 230
        let artSide: CGFloat = compact ? 28 : (cardWidth < 270 ? 34 : 40)
        let titleSize: CGFloat = min(max(cardWidth * 0.045, 11), 14.5) * textScale
        let subSize: CGFloat = max(9.5, titleSize * 0.82)
        let btnSize: CGFloat = compact ? 19 : 23

        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(alignment: .center, spacing: compact ? 5 : 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(state.palette.foreground.color.opacity(0.08))
                    if let artwork {
                        Image(nsImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: artSide, height: artSide)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } else {
                        Image(systemName: item.isVideo ? "play.tv.fill" : "music.note")
                            .font(.system(size: artSide * 0.42, weight: .medium))
                            .foregroundStyle(state.palette.muted.color)
                    }
                }
                .frame(width: artSide, height: artSide)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(state.palette.line.color, lineWidth: 0.75)
                )

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(item.isPlaying ? state.palette.accent.color : state.palette.muted.color.opacity(0.5))
                            .frame(width: 5, height: 5)
                        Text(item.source.uppercased())
                            .font(Fonts.text(max(8.5, subSize * 0.82), weight: 600))
                            .foregroundStyle(item.isPlaying ? state.palette.accent.color : state.palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(item.title)
                        .font(Fonts.text(titleSize, weight: 600))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if !item.artist.isEmpty {
                        Text(item.artist)
                            .font(Fonts.text(subSize, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .layoutPriority(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: compact ? 3 : 5) {
                    compactButton(icon: "backward.end.fill", size: btnSize * 0.86, filled: false) {
                        store.previousTrack(id: item.id)
                    }
                    compactButton(icon: item.isPlaying ? "pause.fill" : "play.fill", size: btnSize, filled: true) {
                        store.togglePlayPause(id: item.id)
                    }
                    compactButton(icon: "forward.end.fill", size: btnSize * 0.86, filled: false) {
                        store.nextTrack(id: item.id)
                    }
                }
            }

            if item.isPlaying, let trackLyrics = store.lyrics(for: item) {
                let activeIdx = store.activeLineIndex(for: item)
                let lineIdx = activeIdx ?? 0
                if trackLyrics.lines.indices.contains(lineIdx) {
                    HStack(spacing: 5) {
                        Image(systemName: trackLyrics.isSynced ? "waveform" : "music.note")
                            .font(.system(size: max(9, subSize * 0.85), weight: .semibold))
                            .foregroundStyle(state.palette.accent.color)
                        Text(activeIdx == nil ? "♪ \(trackLyrics.lines[lineIdx].text)" : trackLyrics.lines[lineIdx].text)
                            .font(Fonts.text(max(10, subSize * 0.96), weight: 550))
                            .foregroundStyle(activeIdx == nil ? state.palette.muted.color : state.palette.foreground.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(state.palette.foreground.color.opacity(0.05))
                    )
                }
            }

            let pos = store.playbackTime(for: item)
            MediaSeekBar(
                elapsed: pos.elapsed,
                duration: pos.duration,
                fontSize: max(9, subSize * 0.84),
                onSeekFraction: { store.seekToProgress(id: item.id, $0) },
                onSeekDelta: { store.seekBy(id: item.id, deltaSeconds: $0) }
            )

            ScrollableControlBar(
                icon: item.isMuted || item.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: "",
                value: item.volume,
                height: 10,
                fontSize: max(9.5, subSize * 0.9),
                muted: item.isMuted,
                compact: compact,
                onIconClick: { store.toggleMute(id: item.id) },
                onScrollDelta: { store.adjustVolume(id: item.id, by: $0) },
                onSet: { store.setVolume(id: item.id, $0) }
            )
        }
        .padding(compact ? 6 : 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(state.palette.foreground.color.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(state.palette.line.color.opacity(0.65), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.media(selectedID: item.id))
        }
    }

    private func compactButton(icon: String, size: CGFloat, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(filled ? state.palette.background.color : state.palette.foreground.color)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(filled ? state.palette.accent.color : state.palette.foreground.color.opacity(0.10))
                )
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
    }
}

/// Interactive timeline scrubber bar with tabular `m:ss` timestamps and circular playhead thumb.
struct MediaSeekBar: View {
    let elapsed: Double
    let duration: Double
    var fontSize: CGFloat = 10.5
    let onSeekFraction: (Double) -> Void
    let onSeekDelta: (Double) -> Void

    private var state: AppState { AppState.shared }

    var body: some View {
        let hasDuration = duration > 1
        let progress = hasDuration ? min(max(elapsed / duration, 0), 1) : 0
        let elapsedText = MediaStore.formatDuration(elapsed)
        let totalText = hasDuration ? MediaStore.formatDuration(duration) : "--:--"

        HStack(spacing: 4) {
            Text(elapsedText)
                .font(Fonts.mono(fontSize, weight: 500))
                .monospacedDigit()
                .foregroundStyle(state.palette.foreground.color.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            GeometryReader { proxy in
                let w = max(proxy.size.width, 1)
                let trackH: CGFloat = 3.5
                let knobSize: CGFloat = 9
                let fillW = w * CGFloat(progress)
                let knobX = min(max(fillW - knobSize / 2, 0), max(0, w - knobSize))

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(state.palette.foreground.color.opacity(0.16))
                        .frame(height: trackH)
                    if hasDuration {
                        Capsule(style: .continuous)
                            .fill(state.palette.accent.color)
                            .frame(width: max(progress > 0.005 ? trackH : 0, fillW), height: trackH)
                        Circle()
                            .fill(state.palette.accent.color)
                            .frame(width: knobSize, height: knobSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(state.palette.background.color.opacity(0.75), lineWidth: 1.2)
                            )
                            .offset(x: knobX)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .overlay {
                    if hasDuration {
                        ScrollWheelArea(
                            onDelta: { delta in onSeekDelta(delta * 45.0) },
                            onSet: { ratio in onSeekFraction(ratio) }
                        )
                    }
                }
            }
            .frame(height: 14)

            Text(totalText)
                .font(Fonts.mono(fontSize, weight: 500))
                .monospacedDigit()
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 2)
    }
}
