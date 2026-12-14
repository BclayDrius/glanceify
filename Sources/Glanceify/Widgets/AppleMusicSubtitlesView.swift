import SwiftUI

/// Animated audio waveform bar that pulses when speech is active.
struct LiveWaveformBar: View {
    let isSpeaking: Bool
    let index: Int
    let color: Color

    @State private var phase: CGFloat = 0

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(color)
            .frame(width: 2.5, height: currentHeight)
            .animation(
                isSpeaking
                    ? Animation.easeInOut(duration: 0.28 + Double(index) * 0.08).repeatForever(autoreverses: true)
                    : Animation.easeOut(duration: 0.2),
                value: isSpeaking ? phase : 0
            )
            .onAppear {
                if isSpeaking {
                    phase = 1
                }
            }
            .onChange(of: isSpeaking) { _, speaking in
                phase = speaking ? 1 : 0
            }
    }

    private var currentHeight: CGFloat {
        guard isSpeaking else { return 4 }
        let heights: [CGFloat] = [7, 14, 18, 10]
        let base = heights[index % heights.count]
        return phase == 1 ? base : max(4, base * 0.45)
    }
}

/// Apple Music style synchronized lyric subtitles for Jarvis speech.
/// Carefully sized and wrapped so text never clips or overflows the container horizontally.
struct AppleMusicSubtitlesView: View {
    let sentences: [JarvisSpeechSentence]
    let activeSentenceIndex: Int
    let activeWordIndex: Int
    let isSpeaking: Bool
    let accentColor: Color
    let baseFontSize: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: max(6, baseFontSize * 0.65)) {
                    ForEach(sentences) { sentence in
                        let isActive = sentence.id == activeSentenceIndex
                        let isPast = sentence.id < activeSentenceIndex
                        sentenceView(sentence: sentence, isActive: isActive, isPast: isPast)
                            .id(sentence.id)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.08),
                        .init(color: .black, location: 0.92),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .onChange(of: activeSentenceIndex) { _, next in
                withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) {
                    proxy.scrollTo(next, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func sentenceView(sentence: JarvisSpeechSentence, isActive: Bool, isPast: Bool) -> some View {
        if isActive {
            Text(attributedSentence(sentence))
                .font(Fonts.text(max(11.5, min(baseFontSize * 1.06, 14)), weight: 650))
                .lineSpacing(3.0)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accentColor.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(accentColor.opacity(0.32), lineWidth: 0.85)
                        )
                )
                .animation(.spring(response: 0.35, dampingFraction: 0.75), value: activeWordIndex)
        } else {
            Text(sentence.text)
                .font(Fonts.text(max(10, min(baseFontSize * 0.90, 12)), weight: 500))
                .foregroundStyle(Color.white.opacity(isPast ? 0.45 : 0.28))
                .lineSpacing(2.5)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11)
                .padding(.vertical, 3.5)
                .transition(.opacity)
        }
    }

    private func attributedSentence(_ sentence: JarvisSpeechSentence) -> AttributedString {
        let str = sentence.text
        var attributed = AttributedString(str)
        attributed.foregroundColor = Color.white.opacity(0.40)

        for (wIdx, nsRange) in sentence.wordRanges.enumerated() {
            guard let range = Range(nsRange, in: str) else { continue }
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            let attrRange = lower..<upper

            if wIdx < activeWordIndex {
                attributed[attrRange].foregroundColor = Color.white
            } else if wIdx == activeWordIndex {
                attributed[attrRange].foregroundColor = accentColor
            } else {
                attributed[attrRange].foregroundColor = Color.white.opacity(0.42)
            }
        }
        return attributed
    }
}
