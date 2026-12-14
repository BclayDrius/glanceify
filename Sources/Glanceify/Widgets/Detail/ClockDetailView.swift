import SwiftUI
import AppKit

// MARK: - 1. Informe Unificado de Inteligencia Artificial & Enfoque

struct ClockDetailView: View {
    private var state: AppState { AppState.shared }
    private var model: ClockModel { ClockModel.shared }
    private var ai: AIAgentStore { AIAgentStore.shared }
    private var activity: AIActivityStore { AIActivityStore.shared }
    private var planner: PlannerStore { PlannerStore.shared }

    @State private var timerRemainingSeconds = 25 * 60
    @State private var timerTotalSeconds = 25 * 60
    @State private var timerRunning = false
    @State private var ticker: Timer?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let parts = ClockModel.calendar.dateComponents([.hour, .minute, .second], from: now)
            let hour24 = parts.hour ?? 0
            let hour12 = (hour24 + 11) % 12 + 1
            let period = hour24 < 12 ? loc("AM", "a. m.") : loc("PM", "p. m.")
            let clockText = String(format: "%d:%02d:%02d", hour12, parts.minute ?? 0, parts.second ?? 0)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    // Top Header: Live Time, Date, and Global Actions
                    topHeader(clockText: clockText, period: period, now: now)

                    // Section 1: Jarvis Executive Briefing & Live Speech
                    jarvisBriefingSection

                    // Section 2: Structure & Daily Priorities
                    dayStructureAndPrioritiesSection

                    // Section 3: Live AI Activity & Environment Insights
                    liveAIActivitySection

                    // Section 4: Focus Timer & World Clocks
                    focusAndWorldClocksSection(now: now)
                }
                .padding(22)
            }
        }
        .onDisappear { stopTimer() }
    }

    // MARK: - Header

    private func topHeader(clockText: String, period: String, now: Date) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(clockText)
                        .font(Fonts.mono(36, weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                    Text(period)
                        .font(Fonts.mono(16, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                }
                Text(model.dateLine)
                    .font(Fonts.text(14, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }

            Spacer()

            // Quick actions
            HStack(spacing: 8) {
                pillButton(ai.isSpeakingJarvis ? loc("Mute", "Silenciar") : (ai.isScanning ? loc("Updating…", "Actualizando…") : loc("Listen (Jarvis UK)", "Escuchar (Jarvis UK)")), active: ai.isSpeakingJarvis) {
                    if ai.isSpeakingJarvis {
                        ai.stopJarvisSpeech()
                    } else {
                        ai.requestFreshSummaryAndSpeak(flipCard: false)
                    }
                }

                pillButton(ai.isScanning ? loc("Updating…", "Actualizando…") : loc("Refresh AI", "Actualizar IA"), active: false) {
                    ai.requestFreshSummaryAndSpeak(flipCard: false)
                }

                Button {
                    DetailOverlayStore.shared.close()
                    ai.setClockSummaryVisible(!ai.isShowingClockSummary, speak: false)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.counterclockwise")
                        Text(ai.isShowingClockSummary ? loc("Show Clock on card", "Ver Reloj en tarjeta") : loc("Show Brief on card", "Ver Resumen en tarjeta"))
                    }
                    .font(Fonts.text(12, weight: 600))
                    .foregroundStyle(state.palette.background.color)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(state.palette.accent.color))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                .liquidGlassHover(isCapsule: true)
            }
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Section 1: Jarvis Executive Briefing

    private var jarvisBriefingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(0..<4, id: \.self) { i in
                        LiveWaveformBar(isSpeaking: ai.isSpeakingJarvis, index: i, color: state.palette.accent.color)
                    }
                }
                .frame(width: 16, height: 16)

                WidgetLabel(text: loc("Executive Brief · Jarvis", "Informe Ejecutivo · Jarvis"), size: 12)

                if !ai.activeBackend.isEmpty {
                    Text(ai.activeBackend)
                        .font(Fonts.mono(10.5, weight: 600))
                        .foregroundStyle(state.palette.accent.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(state.palette.accent.color.opacity(0.12)))
                }

                Spacer()

                if ai.isScanning {
                    Text(loc("UPDATING…", "ACTUALIZANDO…"))
                        .font(Fonts.mono(10, weight: 700))
                        .foregroundStyle(state.palette.accent.color)
                } else if ai.isWaitingForBatchChanges {
                    Text(loc("PENDING CHANGES (\(ai.pendingTodoBatchCount))", "CAMBIOS PENDIENTES (\(ai.pendingTodoBatchCount))"))
                        .font(Fonts.mono(10, weight: 700))
                        .foregroundStyle(state.palette.warning.color)
                } else if ai.isSpeakingJarvis {
                    Text(loc("PLAYING", "REPRODUCIENDO"))
                        .font(Fonts.mono(10, weight: 700))
                        .foregroundStyle(state.palette.accent.color)
                }
            }

            if !ai.currentFocus.isEmpty {
                Text(ai.currentFocus)
                    .font(Fonts.text(16, weight: 700))
                    .foregroundStyle(state.palette.foreground.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let summaryBody = ai.isScanning
                ? loc("Analyzing to-dos, calendar, email and recent Mac activity…", "Analizando pendientes, calendario, correos y actividad reciente en el Mac…")
                : (ai.morningSummary.isEmpty ? (ai.lastStatusNote ?? loc("Generate a fresh report with Jarvis.", "Genera un informe actualizado con Jarvis.")) : ai.morningSummary)

            Text(summaryBody)
                .font(Fonts.text(13.5, weight: 450))
                .lineSpacing(3)
                .foregroundStyle(state.palette.foreground.color.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)

            // Subtitle transcript if speaking
            if !ai.currentSpeechSentences.isEmpty && ai.isSpeakingJarvis {
                VStack(alignment: .leading, spacing: 6) {
                    WidgetLabel(text: loc("Live voice transcript", "Transcripción de voz en vivo"), size: 10.5)
                    AppleMusicSubtitlesView(
                        sentences: ai.currentSpeechSentences,
                        activeSentenceIndex: ai.activeSentenceIndex,
                        activeWordIndex: ai.activeWordIndex,
                        isSpeaking: ai.isSpeakingJarvis,
                        accentColor: state.palette.accent.color,
                        baseFontSize: 13
                    )
                    .frame(height: 90)
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(state.palette.accent.color.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(state.palette.accent.color.opacity(0.24), lineWidth: 0.85)
        )
    }

    // MARK: - Section 2: Structure & Daily Priorities

    private var dayStructureAndPrioritiesSection: some View {
        HStack(alignment: .top, spacing: 14) {
            // Day Structure
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(state.palette.accent.color)
                    WidgetLabel(text: loc("Suggested plan for today", "Estructura sugerida del día"), size: 11)
                }

                if ai.effectiveDayStructure.isEmpty {
                    Text(loc("No suggested blocks right now.", "No hay bloques sugeridos en este momento."))
                        .font(Fonts.text(12, weight: 450))
                        .foregroundStyle(state.palette.muted.color)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(ai.effectiveDayStructure.enumerated()), id: \.offset) { _, step in
                            HStack(alignment: .top, spacing: 7) {
                                Circle()
                                    .fill(state.palette.accent.color)
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                Text(step)
                                    .font(Fonts.text(12.5, weight: 500))
                                    .foregroundStyle(state.palette.foreground.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(state.palette.line.color, lineWidth: 0.75))

            // Priority Todos & Suggestions
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(state.palette.warning.color)
                    WidgetLabel(text: loc("Priority to-dos", "Pendientes prioritarios"), size: 11)
                    Spacer()
                    Text("\(planner.priorityTodos.count)")
                        .font(Fonts.mono(11, weight: 600))
                        .foregroundStyle(state.palette.warning.color)
                }

                let todos = Array(planner.priorityTodos.prefix(4))
                if todos.isEmpty {
                    Text(loc("No high-priority to-dos today.", "No hay pendientes con prioridad alta hoy."))
                        .font(Fonts.text(12, weight: 450))
                        .foregroundStyle(state.palette.muted.color)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(todos) { item in
                            HStack(spacing: 7) {
                                Button {
                                    PlannerStore.shared.toggleComplete(item.id)
                                } label: {
                                    Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(item.isCompleted ? state.palette.success.color : state.palette.warning.color)
                                }
                                .buttonStyle(.plain)

                                Text(AIAgentStore.cleanTodoTitle(item.title))
                                    .font(Fonts.text(12.5, weight: 500))
                                    .foregroundStyle(state.palette.foreground.color.opacity(item.isCompleted ? 0.45 : 0.95))
                                    .strikethrough(item.isCompleted)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                // Calendar Suggestions
                let calendarSuggestions = Array(planner.aiSuggestionEvents.prefix(3))
                if !calendarSuggestions.isEmpty || !ai.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        WidgetLabel(text: loc("Calendar suggestions", "Sugerencias de calendario"), size: 10)
                            .padding(.top, 4)

                        ForEach(calendarSuggestions) { ev in
                            HStack(spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(ev.isPriority ? state.palette.warning.color : state.palette.accent.color)
                                    Text(ev.displayTitle)
                                        .font(Fonts.text(11.5, weight: 500))
                                        .lineLimit(1)
                                    if ev.isPriority {
                                        Text(loc("PRIO.", "PRIOR."))
                                            .font(Fonts.mono(8.5, weight: 650))
                                            .foregroundStyle(state.palette.warning.color)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(state.palette.warning.color.opacity(0.15)))
                                    }
                                    Spacer(minLength: 4)
                                    Text(Fmt.due(ev.start))
                                        .font(Fonts.mono(10, weight: 500))
                                        .foregroundStyle(state.palette.muted.color)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    DetailOverlayStore.shared.open(.calendar(selectedEventID: ev.id, mode: .day))
                                }

                                Button {
                                    ai.approveCalendarSuggestion(ev)
                                } label: {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(state.palette.success.color)
                                        .frame(width: 19, height: 19)
                                        .background(Circle().fill(state.palette.success.color.opacity(0.16)))
                                }
                                .buttonStyle(.plain)
                                .help(loc("Confirm suggestion", "Confirmar sugerencia"))

                                Button {
                                    ai.removeCalendarEvent(ev)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(state.palette.muted.color)
                                        .frame(width: 19, height: 19)
                                        .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                                .help(loc("Remove from calendar", "Quitar del calendario"))
                            }
                        }

                        ForEach(ai.suggestions.prefix(2)) { sug in
                            HStack(spacing: 6) {
                                Image(systemName: "calendar.badge.plus")
                                    .font(.system(size: 11))
                                    .foregroundStyle(sug.isPriority ? state.palette.warning.color : state.palette.accent.color)
                                Text(sug.title)
                                    .font(Fonts.text(11.5, weight: 500))
                                    .lineLimit(1)
                                Spacer()
                                Button(loc("Add", "Añadir")) {
                                    ai.addSuggestionToCalendar(sug.id)
                                }
                                .font(Fonts.text(10.5, weight: 600))
                                .buttonStyle(.plain)
                                .foregroundStyle(state.palette.accent.color)
                                Button {
                                    ai.dismissSuggestion(sug.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(state.palette.muted.color)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(state.palette.line.color, lineWidth: 0.75))
        }
    }

    // MARK: - Section 3: Live AI Activity & Environment Insights

    private var liveAIActivitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(state.palette.accent.color)
                WidgetLabel(text: loc("AI agents running on this Mac", "Agentes de IA activos en el sistema"), size: 11)
                Spacer()
                Text(loc("\(activity.items.count) found", "\(activity.items.count) detectados"))
                    .font(Fonts.mono(11, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }

            if activity.items.isEmpty {
                Text(loc("No AI sessions running right now.", "No hay sesiones de IA en ejecución en este momento."))
                    .font(Fonts.text(12, weight: 450))
                    .foregroundStyle(state.palette.muted.color)
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(activity.items.prefix(4))) { item in
                        HStack(spacing: 6) {
                            Image(systemName: item.source.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(item.state == .waiting ? state.palette.warning.color : state.palette.accent.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(Fonts.text(11.5, weight: 600))
                                    .foregroundStyle(state.palette.foreground.color)
                                    .lineLimit(1)
                                Text(item.origin)
                                    .font(Fonts.mono(10, weight: 500))
                                    .foregroundStyle(state.palette.muted.color)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(state.palette.foreground.color.opacity(0.04)))
                    }
                }
            }

            // Night observations if present
            if !ai.nightObservations.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(state.palette.accent.color)
                    Text(ai.nightObservations.last?.summary ?? "")
                        .font(Fonts.text(12, weight: 450))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(2)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(state.palette.line.color, lineWidth: 0.75))
    }

    // MARK: - Section 4: Focus Timer & World Clocks

    private func focusAndWorldClocksSection(now: Date) -> some View {
        HStack(alignment: .top, spacing: 14) {
            // Pomodoro Focus Timer
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    WidgetLabel(text: loc("Focus timer", "Temporizador de enfoque"), size: 11)
                    Spacer()
                    Text(formatTimer(timerRemainingSeconds))
                        .font(Fonts.mono(20, weight: 650))
                        .foregroundStyle(timerRunning ? state.palette.accent.color : state.palette.foreground.color)
                }
                HStack(spacing: 6) {
                    ForEach([5, 10, 25, 45], id: \.self) { mins in
                        pillButton("\(mins) m", active: timerTotalSeconds == mins * 60 && !timerRunning) {
                            stopTimer()
                            timerTotalSeconds = mins * 60
                            timerRemainingSeconds = mins * 60
                        }
                    }
                    Spacer()
                    pillButton(timerRunning ? loc("Pause", "Pausar") : loc("Start", "Iniciar"), active: timerRunning) {
                        if timerRunning { pauseTimer() } else { startTimer() }
                    }
                    pillButton(loc("Reset", "Reiniciar"), active: false) {
                        stopTimer()
                        timerRemainingSeconds = timerTotalSeconds
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(state.palette.line.color, lineWidth: 0.75))

            // World Clocks
            HStack(spacing: 8) {
                worldClockChip(title: "Local", tz: ClockModel.timeZone.identifier, now: now)
                worldClockChip(title: "UTC", tz: "UTC", now: now)
                worldClockChip(title: loc("London", "Londres"), tz: "Europe/London", now: now)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func worldClockChip(title: String, tz: String, now: Date) -> some View {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: tz) ?? .current
        let parts = cal.dateComponents([.hour, .minute], from: now)
        let formatted = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(Fonts.mono(9.5, weight: 600))
                .foregroundStyle(state.palette.muted.color)
            Text(formatted)
                .font(Fonts.mono(18, weight: 650))
                .foregroundStyle(state.palette.foreground.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(state.palette.line.color, lineWidth: 0.6))
    }

    private func pillButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.text(11.5, weight: 600))
                .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        .liquidGlassHover(isCapsule: true)
    }

    private func formatTimer(_ total: Int) -> String {
        String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func startTimer() {
        stopTimer()
        timerRunning = true
        let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if timerRemainingSeconds > 0 {
                    timerRemainingSeconds -= 1
                } else {
                    stopTimer()
                    NSSound.beep()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func pauseTimer() {
        ticker?.invalidate()
        ticker = nil
        timerRunning = false
    }

    private func stopTimer() {
        ticker?.invalidate()
        ticker = nil
        timerRunning = false
    }
}
