import SwiftUI

// MARK: - 9. Multimedia Ampliado

struct MediaDetailView: View {
    let initialSelectedID: String?
    private var media: MediaStore { MediaStore.shared }
    private var controls: SystemControlsStore { SystemControlsStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "hifispeaker.fill")
                        .foregroundStyle(state.palette.accent.color)
                    Menu {
                        ForEach(controls.audioDevices) { device in
                            Button {
                                controls.selectAudioDevice(device.id)
                            } label: {
                                if device.isDefault { Label(device.name, systemImage: "checkmark") } else { Text(device.name) }
                            }
                        }
                    } label: {
                        Text(loc("Output: \(controls.currentAudioDevice?.name ?? "System")", "Salida: \(controls.currentAudioDevice?.name ?? "Sistema")"))
                            .font(Fonts.text(13, weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                    }
                    .menuStyle(.borderlessButton)
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))

                if media.items.isEmpty {
                    Text(loc("No media sources playing.", "No hay fuentes multimedia reproduciéndose."))
                        .font(Fonts.text(14, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                } else {
                    ForEach(media.items) { item in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 16) {
                                if let art = media.artwork(for: item) {
                                    Image(nsImage: art)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 84, height: 84)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                } else {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(state.palette.foreground.color.opacity(0.08))
                                        .frame(width: 84, height: 84)
                                        .overlay(Image(systemName: item.isVideo ? "play.tv.fill" : "music.note").font(.system(size: 28)).foregroundStyle(state.palette.muted.color))
                                }

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.source.uppercased())
                                        .font(Fonts.mono(10.5, weight: 600))
                                        .foregroundStyle(state.palette.accent.color)
                                    Text(item.title)
                                        .font(Fonts.text(15, weight: 650))
                                        .foregroundStyle(state.palette.foreground.color)
                                    if !item.artist.isEmpty {
                                        Text(item.artist)
                                            .font(Fonts.text(13, weight: 500))
                                            .foregroundStyle(state.palette.muted.color)
                                    }

                                    let pos = media.playbackTime(for: item)
                                    MediaSeekBar(
                                        elapsed: pos.elapsed,
                                        duration: pos.duration,
                                        fontSize: 11,
                                        onSeekFraction: { media.seekToProgress(id: item.id, $0) },
                                        onSeekDelta: { media.seekBy(id: item.id, deltaSeconds: $0) }
                                    )

                                    HStack(spacing: 12) {
                                        transportBtn("backward.end.fill") { media.previousTrack(id: item.id) }
                                        transportBtn(item.isPlaying ? "pause.fill" : "play.fill", filled: true) { media.togglePlayPause(id: item.id) }
                                        transportBtn("forward.end.fill") { media.nextTrack(id: item.id) }

                                        ScrollableControlBar(
                                            icon: item.isMuted || item.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                            label: "",
                                            value: item.volume,
                                            height: 14,
                                            fontSize: 12,
                                            muted: item.isMuted,
                                            onIconClick: { media.toggleMute(id: item.id) },
                                            onScrollDelta: { media.adjustVolume(id: item.id, by: $0) },
                                            onSet: { media.setVolume(id: item.id, $0) }
                                        )
                                    }
                                }
                            }

                            if let trackLyrics = media.lyrics(for: item) {
                                DetailLyricsView(
                                    item: item,
                                    lyrics: trackLyrics,
                                    maxHeight: media.items.count == 1 ? 380 : 190
                                )
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
                    }
                }
            }
            .padding(20)
        }
    }

    private func transportBtn(_ icon: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(filled ? state.palette.background.color : state.palette.foreground.color)
                .frame(width: 32, height: 32)
                .background(Circle().fill(filled ? state.palette.accent.color : state.palette.foreground.color.opacity(0.09)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }
}
