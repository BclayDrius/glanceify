import SwiftUI
import AppKit
import os

/// Current time in the configured or system time zone, published once per minute (and on wake or clock changes).
@Observable
final class ClockModel {
    static let shared = ClockModel()

    private(set) var now = Date()
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    @ObservationIgnored nonisolated private static let configuredTimeZoneLock = OSAllocatedUnfairLock<String?>(initialState: nil)

    nonisolated static var configuredTimeZoneIdentifier: String? {
        get { configuredTimeZoneLock.withLock { $0 } }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            configuredTimeZoneLock.withLock { $0 = (trimmed?.isEmpty == false) ? trimmed : nil }
        }
    }

    nonisolated static var timeZone: TimeZone {
        if let id = configuredTimeZoneIdentifier, let configured = TimeZone(identifier: id) {
            return configured
        }
        return .current
    }

    @ObservationIgnored nonisolated private static let languageLock = OSAllocatedUnfairLock<String>(initialState: "en")

    /// "en" (default) or "es"; drives dates, AM/PM and the clock faces' words.
    nonisolated static var language: String {
        get { languageLock.withLock { $0 } }
        set { languageLock.withLock { $0 = newValue == "es" ? "es" : "en" } }
    }

    nonisolated static var isSpanish: Bool { language == "es" }

    nonisolated static var locale: Locale { Locale(identifier: isSpanish ? "es_PE" : "en_US") }

    nonisolated static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return calendar
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter
    }()

    private init() {
        schedule()
        let refresh: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { ClockModel.shared.refresh() }
        }
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: refresh))
        observers.append(NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: refresh))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh))
    }

    func updateLanguage(_ identifier: String) {
        Self.language = identifier
        refresh()
    }

    func updateTimeZone(_ identifier: String) {
        Self.configuredTimeZoneIdentifier = identifier
        refresh()
    }

    private func refresh() {
        Self.dateFormatter.timeZone = Self.timeZone
        Self.dateFormatter.calendar = Self.calendar
        if Self.dateFormatter.locale != Self.locale {
            Self.dateFormatter.locale = Self.locale
            Self.dateFormatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        }
        now = Date()
        schedule()
    }

    /// One timer aimed at the next minute boundary; no per-second work.
    private func schedule() {
        timer?.invalidate()
        let next = Self.calendar.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime)
            ?? Date().addingTimeInterval(60)
        let timer = Timer(fire: next.addingTimeInterval(0.02), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { ClockModel.shared.refresh() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var hour: Int {
        let hour24 = Self.calendar.component(.hour, from: now)
        return (hour24 + 11) % 12 + 1
    }

    var minute: Int { Self.calendar.component(.minute, from: now) }

    /// "AM" / "PM"; in Spanish "a. m." / "p. m." with a non-breaking space, as written in Peru.
    var period: String {
        let morning = Self.calendar.component(.hour, from: now) < 12
        if Self.isSpanish { return morning ? "a.\u{00A0}m." : "p.\u{00A0}m." }
        return morning ? "AM" : "PM"
    }

    /// e.g. "Saturday, November 14" / "Sábado, 14 de noviembre".
    var dateLine: String {
        let text = Self.dateFormatter.string(from: now)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

// MARK: - 3D Flip Card Container

struct Flip3DCard<Front: View, Back: View>: View {
    let isFlipped: Bool
    let reducedMotion: Bool
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back

    var body: some View {
        ZStack {
            front()
                .opacity(isFlipped ? 0 : 1)
                .rotation3DEffect(
                    .degrees(isFlipped ? 180 : 0),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: 0.7
                )
                .allowsHitTesting(!isFlipped)

            back()
                .opacity(isFlipped ? 1 : 0)
                .rotation3DEffect(
                    .degrees(isFlipped ? 0 : -180),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: 0.7
                )
                .allowsHitTesting(isFlipped)
        }
        .animation(
            reducedMotion ? .none : .spring(response: 0.65, dampingFraction: 0.78),
            value: isFlipped
        )
    }
}

/// The clock: 12-hour time with a. m./p. m., date underneath.
/// Features a direct 1-click button to flip to the Jarvis AI summary card,
/// plus an expand button for the full unified AI Report window.
struct ClockWidget: View {
    let slot: SlotContext
    private var model: ClockModel { ClockModel.shared }
    private var state: AppState { AppState.shared }
    private var ai: AIAgentStore { AIAgentStore.shared }
    private var planner: PlannerStore { PlannerStore.shared }

    /// Advance width of a Geist Mono glyph, in ems.
    private static let glyphAdvance: CGFloat = 0.6
    /// Visible height of a line of digits relative to the font size.
    private static let digitHeight: CGFloat = 0.78

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            Flip3DCard(
                isFlipped: ai.isShowingClockSummary,
                reducedMotion: state.reducedMotion
            ) {
                clockFace(in: size)
            } back: {
                daySummaryView(in: size)
            }
        }
    }

    @ViewBuilder
    private func clockFace(in size: CGSize) -> some View {
        let face = currentFace
        ZStack(alignment: .topTrailing) {
            faceView(face, in: size)
                .frame(width: size.width, height: size.height)
                .id(face)
                .transition(state.reducedMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                .animation(state.reducedMotion ? Motion.reducedFade : Motion.spring(Motion.springSoft), value: face)

            // Direct 1-click buttons: "Resumen IA" and "Informe"
            clockFaceControls(in: size)
        }
    }

    /// The fixed face, or the one whose turn it is in the rotation (changes on minute ticks only).
    private var currentFace: ClockFaceID {
        let settings = state.config.widgets.clock
        let fixed = ClockFaceID(rawValue: settings.face) ?? .digital
        guard settings.rotate else { return fixed }
        let list = settings.rotation.compactMap(ClockFaceID.init(rawValue:))
        guard list.count > 1 else { return list.first ?? fixed }
        let bucket = Int(ClockFaceKit.localMinutes / max(1, settings.rotateMinutes))
        return list[bucket % list.count]
    }

    @ViewBuilder
    private func faceView(_ face: ClockFaceID, in size: CGSize) -> some View {
        let isVertical = slot.variant == "vertical"
        switch face {
        case .digital:
            if isVertical { vertical(in: size) } else { horizontal(in: size) }
        case .burbujas:
            BubbleClockFace(size: size, vertical: isVertical || size.height > size.width * 1.1)
        case .analogico:
            GlassAnalogFace(size: size, vertical: isVertical)
        case .palabras:
            WordClockFace(size: size, vertical: isVertical)
        case .flip:
            FlipClockFace(size: size, vertical: isVertical)
        case .anillos:
            RingsClockFace(size: size, vertical: isVertical)
        }
    }

    private func clockFaceControls(in size: CGSize) -> some View {
        let pad = max(8, min(size.width, size.height) * 0.05)
        let compactBtn = slot.variant == "vertical" || size.width < 380 || size.height < 160
        return HStack(spacing: compactBtn ? 4 : 6) {
            Button {
                ai.requestFreshSummaryAndSpeak(flipCard: true)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: compactBtn ? 9.5 : 10, weight: .semibold))
                    Text(compactBtn ? loc("AI", "IA") : loc("AI Brief", "Resumen IA"))
                        .font(Fonts.text(compactBtn ? 10.5 : 11, weight: 600))
                        .lineLimit(1)
                }
                .foregroundStyle(state.palette.accent.color)
                .padding(.horizontal, compactBtn ? 7.5 : 10)
                .padding(.vertical, compactBtn ? 4 : 4.5)
                .background(
                    Capsule()
                        .fill(state.palette.accent.color.opacity(0.14))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(state.palette.accent.color.opacity(0.32), lineWidth: 0.75)
                )
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true)
            .help(loc("See the AI brief and hear Jarvis", "Ver resumen de IA y escuchar a Jarvis"))

            Button {
                DetailOverlayStore.shared.open(.clock)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: compactBtn ? 9 : 9.5, weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: compactBtn ? 22 : 24, height: compactBtn ? 22 : 24)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.06)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true)
            .help(loc("Open the full AI report", "Abrir informe completo de IA"))
        }
        .padding(.top, pad * 0.7)
        .padding(.trailing, pad * 0.7)
    }

    /// One view per digit, so only the digits that change move.
    private func digits(_ value: Int, pad: Bool, size: CGFloat) -> some View {
        let characters = Array(pad ? String(format: "%02d", value) : String(value))
        return HStack(spacing: 0) {
            ForEach(characters.indices, id: \.self) { index in
                RollingGlyph(
                    text: String(characters[index]),
                    font: ClockType.pro(size, .light),
                    color: state.palette.foreground.color,
                    travel: size * 0.1
                )
                .frame(width: size * (Self.glyphAdvance - 0.03), height: size * Self.digitHeight)
            }
        }
    }

    /// Width of the widest time ("12:59") in ems, so the digits never resize through the day.
    private static let timeEms: CGFloat = 4 * (glyphAdvance - 0.03) + 0.36

    private func timeRow(size: CGFloat) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 0) {
            digits(model.hour, pad: false, size: size)
            separator(size: size)
            digits(model.minute, pad: true, size: size)
        }
    }

    private func horizontal(in size: CGSize) -> some View {
        let pad = min(size.width, size.height) * 0.08
        let dateSize = min(max(size.height * 0.105, 20), 44) * state.textScale
        let width = size.width - pad * 2
        let height = size.height - pad * 2

        let periodRatio: CGFloat = 0.24
        let inlineEms = Self.timeEms + 0.14 + 5 * Self.glyphAdvance * periodRatio
        let rowHeight = height - dateSize * 1.9
        let inlineSize = min(width / inlineEms, rowHeight / Self.digitHeight)
        let stackedSize = min(width / Self.timeEms, (rowHeight - dateSize * 1.75) / Self.digitHeight)
        let stacked = stackedSize > inlineSize * 1.12

        return VStack(spacing: dateSize * 0.55) {
            if stacked {
                timeRow(size: max(24, stackedSize))
                periodLabel(size: dateSize * 1.2)
                dateLabel(size: dateSize)
            } else {
                HStack(alignment: .lastTextBaseline, spacing: inlineSize * 0.14) {
                    timeRow(size: max(24, inlineSize))
                    periodLabel(size: max(24, inlineSize) * periodRatio)
                }
                dateLabel(size: dateSize)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func vertical(in size: CGSize) -> some View {
        let pad = size.width * 0.1
        let dateSize = min(max(size.width * 0.085, 20), 34) * state.textScale
        let periodSize = dateSize * 1.5
        let widthLimit = (size.width - pad * 2) / (2 * Self.glyphAdvance)
        let heightLimit = (size.height - pad * 2 - periodSize * 1.6 - dateSize * 3.4) / (2 * Self.digitHeight + 0.12)
        let digitSize = max(24, min(widthLimit, heightLimit))

        return VStack(spacing: 0) {
            digits(model.hour, pad: false, size: digitSize)
            digits(model.minute, pad: true, size: digitSize)
                .padding(.top, digitSize * 0.12)
            periodLabel(size: periodSize)
                .padding(.top, periodSize * 0.5)
            dateLabel(size: dateSize, twoLines: true)
                .padding(.top, dateSize * 0.9)
                .padding(.horizontal, pad)
        }
        .frame(width: size.width, height: size.height)
    }

    private func separator(size: CGFloat) -> some View {
        Text(":")
            .font(ClockType.pro(size, .ultraLight))
            .foregroundStyle(state.palette.muted.color)
            .fixedSize()
            .frame(width: size * 0.36, height: size * Self.digitHeight)
    }

    private func periodLabel(size: CGFloat) -> some View {
        Text(model.period)
            .font(ClockType.rounded(size, .semibold))
            .foregroundStyle(state.palette.accent.color)
            .contentTransition(.opacity)
            .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: model.period)
            .lineLimit(1)
            .fixedSize()
    }

    private func dateLabel(size: CGFloat, twoLines: Bool = false) -> some View {
        Text(twoLines ? model.dateLine.replacingOccurrences(of: ", ", with: ",\n") : model.dateLine)
            .font(ClockType.pro(size, .medium))
            .foregroundStyle(state.palette.muted.color)
            .multilineTextAlignment(.center)
            .lineLimit(twoLines ? 2 : 1)
            .minimumScaleFactor(0.6)
            .contentTransition(.opacity)
            .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: model.dateLine)
    }

    // MARK: - Futuristic Liquid Glass Jarvis Day Summary

    @ViewBuilder
    private func daySummaryView(in size: CGSize) -> some View {
        let pads = WidgetLayout.framePadding(for: size)
        let isVertical = slot.variant == "vertical" || size.width < 340 || size.height > size.width * 1.1
        let textSize = WidgetLayout.adaptiveRowFont(in: size, scale: state.textScale, heightFactor: isVertical ? 0.05 : 0.055, widthFactor: 0.032, minSize: 10.5, maxSize: isVertical ? 15 : 17)
        let spacing = max(4, min(size.height * 0.028, 8))
        let stackHeader = size.width < 470
        let compactHeader = size.width < 340
        let isPriorityAlert: Bool = {
            if case .priorityAlert = ai.activeBriefingKind { return true }
            return false
        }()
        let alertColor = isPriorityAlert ? state.palette.warning.color : state.palette.accent.color

        VStack(alignment: .leading, spacing: spacing) {
            summaryHeader(textSize: textSize, stacked: stackHeader, compactControls: compactHeader, isPriority: isPriorityAlert, color: alertColor)

            if ai.isScanning && !ai.isSpeakingJarvis {
                updatingSummaryBody(textSize: textSize, color: alertColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if !ai.currentSpeechSentences.isEmpty {
                AppleMusicSubtitlesView(
                    sentences: ai.currentSpeechSentences,
                    activeSentenceIndex: ai.activeSentenceIndex,
                    activeWordIndex: ai.activeWordIndex,
                    isSpeaking: ai.isSpeakingJarvis,
                    accentColor: alertColor,
                    baseFontSize: textSize
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    ai.pauseAutoReturn()
                }
            } else {
                if !isVertical && size.width >= 480 && size.height >= 155 {
                    HStack(alignment: .top, spacing: spacing * 1.2) {
                        briefingBubble(textSize: textSize, lineLimit: 4)
                            .frame(maxWidth: size.width * 0.44, maxHeight: .infinity, alignment: .topLeading)
                        dayPlanList(textSize: textSize, availableHeight: max(60, size.height - pads.vertical * 2 - 44))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                } else {
                    briefingBubble(textSize: textSize, lineLimit: isVertical ? 4 : 2)
                    dayPlanList(
                        textSize: textSize,
                        availableHeight: max(48, size.height - pads.vertical * 2 - (isVertical ? 145 : 108))
                    )
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if ai.isScanning {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: max(9, textSize * 0.75), weight: .semibold))
                            .foregroundStyle(alertColor)
                            .symbolEffect(.pulse, isActive: true)
                        Text(loc("Updating AI brief…", "Actualizando resumen IA…"))
                            .font(Fonts.mono(max(9.5, textSize * 0.78), weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                            .lineLimit(1)
                    }
                } else if ai.isWaitingForBatchChanges {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: max(9, textSize * 0.75), weight: .semibold))
                            .foregroundStyle(state.palette.warning.color)
                        Text(loc("To-do changes (\(ai.pendingTodoBatchCount)) · updating soon…", "Cambios en pendientes (\(ai.pendingTodoBatchCount)) · actualizando en breve…"))
                            .font(Fonts.mono(max(9.5, textSize * 0.78), weight: 600))
                            .foregroundStyle(state.palette.warning.color)
                            .lineLimit(1)
                    }
                } else if ai.autoReturnSecondsRemaining > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: max(9, textSize * 0.75), weight: .semibold))
                            .foregroundStyle(alertColor)
                            .symbolEffect(.pulse, isActive: true)
                        Text(loc("Back to clock in \(ai.autoReturnSecondsRemaining)s…", "Volviendo al reloj en \(ai.autoReturnSecondsRemaining)s…"))
                            .font(Fonts.mono(max(9.5, textSize * 0.78), weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(alertColor.opacity(0.14)))
                    .onTapGesture {
                        ai.pauseAutoReturn()
                    }
                } else {
                    Text(loc("Tap Clock to go back", "Toca Reloj para volver"))
                        .font(Fonts.text(max(9.5, textSize * 0.78), weight: 500))
                        .foregroundStyle(state.palette.muted.color.opacity(0.85))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isPriorityAlert {
                    Text(loc("PRIORITY", "PRIORITARIO"))
                        .font(Fonts.mono(max(8.5, textSize * 0.72), weight: 700))
                        .foregroundStyle(state.palette.warning.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(state.palette.warning.color.opacity(0.18)))
                } else if !ai.activeBackend.isEmpty {
                    Text(ai.activeBackend)
                        .font(Fonts.mono(max(9, textSize * 0.75), weight: 500))
                        .foregroundStyle(state.palette.accent.color)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, pads.horizontal)
        .padding(.vertical, pads.vertical)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func summaryHeader(textSize: CGFloat, stacked: Bool, compactControls: Bool, isPriority: Bool, color: Color) -> some View {
        let titleBadge = HStack(spacing: 5) {
            if isPriority {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: max(11, textSize * 0.95), weight: .bold))
                    .foregroundStyle(color)
                    .symbolEffect(.pulse, isActive: true)
                Text(compactControls ? loc("ALERT", "ALERTA") : loc("JARVIS · ALERT", "JARVIS · ALERTA"))
                    .font(Fonts.mono(max(9.5, textSize * 0.82), weight: 700))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                HStack(spacing: 2) {
                    ForEach(0..<4, id: \.self) { i in
                        LiveWaveformBar(isSpeaking: ai.isSpeakingJarvis, index: i, color: color)
                    }
                }
                .frame(width: 13, height: 13)
                Text(compactControls ? "JARVIS" : loc("JARVIS · BRIEF", "JARVIS · RESUMEN"))
                    .font(Fonts.mono(max(9.5, textSize * 0.82), weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text("\(model.hour):\(String(format: "%02d", model.minute)) \(model.period)")
                .font(Fonts.mono(max(9.5, textSize * 0.8), weight: 500))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }

        let controlsRow = HStack(spacing: compactControls ? 4 : 6) {
            if ai.jarvisListenState != .off {
                JarvisListeningBadge(state: ai.jarvisListenState, compact: compactControls, textSize: textSize, color: color)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            Button {
                ai.toggleJarvisSpeech()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: ai.isSpeakingJarvis ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.system(size: max(8.5, textSize * 0.76), weight: .semibold))
                    Text(ai.isSpeakingJarvis ? (compactControls ? "Stop" : loc("Mute", "Silenciar")) : (compactControls ? loc("Voice", "Voz") : "Jarvis UK"))
                        .font(Fonts.text(max(9.5, textSize * 0.78), weight: 500))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(state.palette.foreground.color)
                .padding(.horizontal, compactControls ? 7 : 9)
                .padding(.vertical, 3.5)
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true, alwaysGlass: true)
            .help(loc("Play or stop Jarvis voice", "Escuchar o detener voz Jarvis"))

            Button {
                DetailOverlayStore.shared.open(.clock)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: max(8, textSize * 0.72), weight: .semibold))
                    Text(compactControls ? "Info" : loc("Report", "Informe"))
                        .font(Fonts.text(max(9.5, textSize * 0.76), weight: 500))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(state.palette.foreground.color)
                .padding(.horizontal, compactControls ? 6.5 : 8)
                .padding(.vertical, 3.5)
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true, alwaysGlass: true)
            .help(loc("Open the full AI report", "Abrir informe completo de IA"))

            Button {
                ai.cancelAutoReturn()
                ai.setClockSummaryVisible(false)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: max(8.5, textSize * 0.74), weight: .semibold))
                    Text(loc("Clock", "Reloj"))
                        .font(Fonts.text(max(9.5, textSize * 0.78), weight: 600))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(state.palette.background.color)
                .padding(.horizontal, compactControls ? 7 : 9)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(color))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .help(loc("Flip back to the clock", "Girar y volver al reloj"))
        }

        if stacked {
            VStack(alignment: .leading, spacing: 5) {
                titleBadge
                controlsRow
            }
        } else {
            HStack(spacing: 8) {
                titleBadge
                Spacer(minLength: 4)
                controlsRow
            }
        }
    }

    private func updatingSummaryBody(textSize: CGFloat, color: Color) -> some View {
        let activeCount = planner.todos.count
        let completedCount = planner.completedTodos.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: max(13, textSize * 1.1), weight: .semibold))
                    .foregroundStyle(color)
                    .symbolEffect(.pulse, isActive: true)
                Text(loc("Updating brief with your current to-dos…", "Actualizando resumen con tus pendientes actuales…"))
                    .font(Fonts.text(max(11.5, textSize * 0.96), weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(2)
            }

            Text(loc("Reviewing \(activeCount) active to-do\(activeCount == 1 ? "" : "s") and \(completedCount) recently completed, plus your calendar and email.", "Revisando \(activeCount) pendiente\(activeCount == 1 ? "" : "s") activo\(activeCount == 1 ? "" : "s") y \(completedCount) completado\(completedCount == 1 ? "" : "s") reciente\(completedCount == 1 ? "" : "s") junto con tu agenda y correos."))
                .font(Fonts.text(max(10.5, textSize * 0.86), weight: 450))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(color.opacity(0.26), lineWidth: 0.75)
                )
        )
    }

    private func briefingBubble(textSize: CGFloat, lineLimit: Int) -> some View {
        let headline = ai.currentFocus.isEmpty ? loc("Structuring today’s priorities", "Estructurando prioridades del día") : ai.currentFocus
        let summaryBody = ai.isScanning
            ? loc("Analyzing to-dos, calendar, email and recent activity…", "Analizando pendientes, calendario, correos y actividad reciente…")
            : (ai.morningSummary.isEmpty ? (ai.lastStatusNote ?? loc("Click refresh to generate a new brief.", "Haz clic en actualizar para generar un nuevo resumen.")) : ai.morningSummary)

        return VStack(alignment: .leading, spacing: 4) {
            Text(headline)
                .font(Fonts.text(max(11, textSize * 0.94), weight: 600))
                .foregroundStyle(state.palette.accent.color)
                .lineLimit(1)
            Text(summaryBody)
                .font(Fonts.text(max(10.5, textSize * 0.88), weight: 500))
                .foregroundStyle(state.palette.foreground.color.opacity(0.94))
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.84)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(state.palette.accent.color.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(state.palette.accent.color.opacity(0.24), lineWidth: 0.75)
                )
        )
    }

    private func dayPlanList(textSize: CGFloat, availableHeight: CGFloat) -> some View {
        let rowHeight = max(18, textSize * 1.65)
        let totalSlots = max(0, Int(availableHeight / rowHeight))
        let todos = totalSlots == 0 ? [] : Array(planner.todos.prefix(max(1, (totalSlots + 1) / 2)))
        let remainingSlots = max(0, totalSlots - todos.count)
        let blocks = Array(ai.effectiveDayStructure.prefix(remainingSlots))

        return VStack(alignment: .leading, spacing: 4) {
            if !blocks.isEmpty {
                WidgetLabel(text: loc("Suggested plan", "Estructura sugerida"), size: 10)
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, step in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.palette.accent.color)
                            .frame(width: 5, height: 5)
                        Text(step)
                            .font(Fonts.text(max(10, textSize * 0.86), weight: 500))
                            .foregroundStyle(state.palette.foreground.color.opacity(0.92))
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .frame(height: rowHeight * 0.88, alignment: .leading)
                }
            }

            if !todos.isEmpty {
                WidgetLabel(text: loc("Today’s to-dos", "Pendientes del día"), size: 10)
                    .padding(.top, blocks.isEmpty ? 0 : 2)
                ForEach(todos) { item in
                    let isAI = AIAgentStore.isIATagged(item.title)
                    let displayTitle = AIAgentStore.cleanTodoTitle(item.title)
                    HStack(spacing: 6) {
                        Button {
                            PlannerStore.shared.toggleComplete(item.id)
                        } label: {
                            Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(item.isCompleted ? state.palette.success.color : state.palette.muted.color)
                        }
                        .buttonStyle(.plain)

                        if isAI {
                            Text(loc("AI", "IA"))
                                .font(Fonts.mono(max(8.5, textSize * 0.72), weight: 700))
                                .foregroundStyle(state.palette.accent.color)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 0.5)
                                .background(RoundedRectangle(cornerRadius: 3).fill(state.palette.accent.color.opacity(0.18)))
                        }

                        Text(displayTitle)
                            .font(Fonts.text(max(10, textSize * 0.86), weight: 500))
                            .foregroundStyle(state.palette.foreground.color.opacity(item.isCompleted ? 0.45 : 0.92))
                            .strikethrough(item.isCompleted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .frame(height: rowHeight * 0.88, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shows that Jarvis can hear you: a pulsing microphone while it listens, "Te oí" once it
/// caught you talking.
private struct JarvisListeningBadge: View {
    let state: JarvisListenState
    let compact: Bool
    let textSize: CGFloat
    let color: Color
    private var appState: AppState { AppState.shared }

    var body: some View {
        let heard = state == .heard
        HStack(spacing: 4) {
            Image(systemName: heard ? "waveform" : "mic.fill")
                .font(.system(size: max(8.5, textSize * 0.74), weight: .semibold))
                .symbolEffect(.pulse, isActive: !heard && !appState.reducedMotion)
            if !compact {
                Text(heard ? loc("Heard you", "Te oí") : loc("Listening", "Te escucho"))
                    .font(Fonts.text(max(9.5, textSize * 0.76), weight: 600))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(heard ? appState.palette.background.color : color)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(heard ? color : color.opacity(0.16)))
        .help(loc("While Jarvis speaks you can say “thank you”, “shut up” or “cállate”; if you talk, it stops.", "Mientras Jarvis habla puedes decir «thank you», «shut up» o «cállate»; si hablas, se calla."))
    }
}
