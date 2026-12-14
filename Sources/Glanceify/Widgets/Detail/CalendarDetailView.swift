import SwiftUI

// MARK: - 3. Calendario Estilo Apple Calendar (Próximos / Día / Semana)

struct CalendarDetailView: View {
    let initialEventID: String?
    let initialMode: CalendarViewMode

    private enum CalendarFilter: String, CaseIterable, Identifiable {
        case all = "Todos"
        case confirmed = "Confirmados"
        case suggestions = "Sugerencias IA"
        case priority = "Prioritarios"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: loc("All", "Todos")
            case .confirmed: loc("Confirmed", "Confirmados")
            case .suggestions: loc("AI suggestions", "Sugerencias IA")
            case .priority: loc("Priority", "Prioritarios")
            }
        }
    }

    private static func modeLabel(_ mode: CalendarViewMode) -> String {
        switch mode {
        case .agenda: loc("Upcoming", "Próximos")
        case .day: loc("Day", "Día")
        case .week: loc("Week", "Semana")
        }
    }

    private var planner: PlannerStore { PlannerStore.shared }
    private var ai: AIAgentStore { AIAgentStore.shared }
    private var state: AppState { AppState.shared }

    @State private var mode: CalendarViewMode = .agenda
    @State private var filter: CalendarFilter = .all
    @State private var anchorDate = Date()
    @State private var selectedEventID: String?
    @State private var creatingNew = false
    @State private var intervalEvents: [AgendaEvent] = []
    @State private var showOtherDaySuggestions = true
    @State private var captureText = ""

    @State private var formTitle = ""
    @State private var formStart = Date()
    @State private var formEnd = Date().addingTimeInterval(3600)
    @State private var formNotes = ""
    @State private var formIsPriority = false
    @State private var formIsAISuggestion = false
    @State private var formIsAIAdded = false
    @State private var formUseSmartReminders = true
    @State private var formAlarmMinutes: [Int] = []

    private static let dayHeaderFormatter = DateFormatter()
    private static let agendaDayFormatter = DateFormatter()
    private static let shortDayFormatter = DateFormatter()
    private static let weekDayFormatter = DateFormatter()
    private static let monthRangeFormatter = DateFormatter()

    /// Points a cached formatter at the current language: Spanish keeps its exact pattern,
    /// English uses the locale's own ordering for the template.
    private static func refresh(_ f: DateFormatter, spanish: String, englishTemplate: String) {
        let locale = ClockModel.locale
        guard f.locale != locale || f.dateFormat.isEmpty else { return }
        f.locale = locale
        if ClockModel.isSpanish {
            f.dateFormat = spanish
        } else {
            f.setLocalizedDateFormatFromTemplate(englishTemplate)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(state.palette.line.color).frame(height: 1)
            filterBar
            Rectangle().fill(state.palette.line.color).frame(height: 1)
            captureBar
            Rectangle().fill(state.palette.line.color).frame(height: 1)
            HStack(spacing: 0) {
                Group {
                    switch mode {
                    case .agenda:
                        agendaView
                    case .day:
                        dayView
                    case .week:
                        weekView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle().fill(state.palette.line.color).frame(width: 1)

                inspectorPane
                    .frame(width: 325)
            }
        }
        .onAppear {
            mode = initialMode
            if let initialEventID,
               let match = planner.events.first(where: { $0.id == initialEventID || $0.rawIdentifier == initialEventID }) {
                anchorDate = match.start
                loadEventIntoForm(match)
            } else if initialMode == .agenda, let first = planner.events.first {
                anchorDate = first.start
                loadEventIntoForm(first)
            } else {
                startNewEvent(on: anchorDate, hour: 9)
            }
            reloadIntervalEvents(selectFirstIfNeeded: selectedEventID == nil && !creatingNew || initialEventID == nil)
        }
        .onChange(of: mode) { _, newMode in
            if newMode != .agenda {
                reloadIntervalEvents(selectFirstIfNeeded: false)
            }
        }
        .onChange(of: anchorDate) { _, _ in
            if mode != .agenda {
                reloadIntervalEvents(selectFirstIfNeeded: false)
            }
        }
        .onChange(of: ai.captureState) { _, newState in
            // The text only goes away once it is safely on the calendar.
            if case .done = newState { captureText = "" }
        }
        .onChange(of: planner.calendarRevision) { _, _ in
            if mode != .agenda {
                reloadIntervalEvents(selectFirstIfNeeded: false)
            }
            syncSelectedEventIfNeeded()
        }
    }

    // MARK: - Toolbar & Filter Strip

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("", selection: $mode) {
                ForEach(CalendarViewMode.allCases, id: \.self) { m in
                    Text(Self.modeLabel(m)).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 250)

            if mode == .agenda {
                Text(loc("Next \(PlannerStore.upcomingWindowDays) days", "Próximos \(PlannerStore.upcomingWindowDays) días"))
                    .font(Fonts.text(14.5, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
            } else {
                HStack(spacing: 6) {
                    navBtn(icon: "chevron.left") { shiftAnchor(-1) }
                    Button(loc("Today", "Hoy")) { anchorDate = Date() }
                        .font(Fonts.text(12.5, weight: 600))
                        .foregroundStyle(state.palette.foreground.color)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    navBtn(icon: "chevron.right") { shiftAnchor(1) }
                }

                Text(headerRangeTitle)
                    .font(Fonts.text(15, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                let nextHour = ClockModel.calendar.component(.hour, from: Date()) + 1
                startNewEvent(on: anchorDate, hour: nextHour)
            } label: {
                Label(loc("New event", "Nuevo evento"), systemImage: "plus")
                    .font(Fonts.text(12.5, weight: 600))
                    .foregroundStyle(state.palette.background.color)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(state.palette.accent.color))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var filterSourceEvents: [AgendaEvent] {
        mode == .agenda ? planner.events : intervalEvents
    }

    private func filterCount(for option: CalendarFilter) -> Int {
        let base = filterSourceEvents
        switch option {
        case .all: return base.count
        case .confirmed: return base.filter { !$0.isAISuggestion }.count
        case .suggestions: return base.filter(\.isAISuggestion).count
        case .priority: return base.filter(\.isPriority).count
        }
    }

    private func matchesFilter(_ event: AgendaEvent) -> Bool {
        switch filter {
        case .all: return true
        case .confirmed: return !event.isAISuggestion
        case .suggestions: return event.isAISuggestion
        case .priority: return event.isPriority
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(CalendarFilter.allCases) { option in
                let selected = filter == option
                let count = filterCount(for: option)
                let tint: Color = switch option {
                case .all: state.palette.foreground.color
                case .confirmed: state.palette.success.color
                case .suggestions: state.palette.accent.color
                case .priority: state.palette.warning.color
                }
                Button {
                    filter = option
                } label: {
                    HStack(spacing: 5) {
                        if option == .suggestions {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                        } else if option == .priority {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        Text(option.label)
                            .font(Fonts.text(11.5, weight: selected ? 650 : 500))
                        Text("\(count)")
                            .font(Fonts.mono(10.5, weight: 600))
                            .opacity(0.85)
                    }
                    .foregroundStyle(selected ? state.palette.background.color : (option == .all ? state.palette.foreground.color : tint))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule().fill(
                            selected
                                ? (option == .all ? state.palette.accent.color : tint)
                                : tint.opacity(option == .all ? 0.08 : 0.13)
                        )
                    )
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            }
            Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    // MARK: - Capture Box (free text -> AI -> calendar)

    private func submitCapture() {
        ai.captureDump(captureText)
    }

    private var captureBar: some View {
        let working = ai.captureState == .working
        let canSend = !working && !captureText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(
                    loc("Dump anything here: a pasted chat, an invite, loose plans… the AI puts it on the calendar",
                        "Suelta aquí lo que sea: un chat pegado, una invitación, planes sueltos… la IA lo pone en el calendario"),
                    text: $captureText,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .font(Fonts.text(13.5, weight: 500))
                .foregroundStyle(state.palette.foreground.color)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.08)))
                .disabled(working)
                .onSubmit { submitCapture() }
                .onChange(of: captureText) { _, _ in
                    if case .working = ai.captureState { return }
                    if !captureText.isEmpty { ai.clearCaptureState() }
                }

                Button {
                    submitCapture()
                } label: {
                    HStack(spacing: 6) {
                        if working {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold))
                        }
                        Text(working ? loc("Reading…", "Leyendo…") : loc("Add with AI", "Agregar con IA"))
                            .font(Fonts.text(12.5, weight: 600))
                    }
                    .foregroundStyle(state.palette.background.color)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7.5)
                    .background(Capsule().fill(state.palette.accent.color.opacity(canSend || working ? 1 : 0.4)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
                .disabled(!canSend)
            }

            HStack(alignment: .top, spacing: 10) {
                captureStatusText
                Spacer(minLength: 8)
                aiHealthLabel
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var captureStatusText: some View {
        switch ai.captureState {
        case .idle:
            Text(loc("Return to send. It can take up to a minute.", "Enter para enviar. Puede tardar hasta un minuto."))
                .font(Fonts.text(11, weight: 450))
                .foregroundStyle(state.palette.muted.color)
        case .working:
            Text(loc("The AI is reading your text…", "La IA está leyendo tu texto…"))
                .font(Fonts.text(11, weight: 500))
                .foregroundStyle(state.palette.accent.color)
        case .done(let message):
            Text(message)
                .font(Fonts.text(11.5, weight: 550))
                .foregroundStyle(state.palette.success.color)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message)
                .font(Fonts.text(11.5, weight: 550))
                .foregroundStyle(state.palette.warning.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Says plainly whether the hourly AI scan is alive, so a silent failure can't hide.
    private var aiHealthLabel: some View {
        let text: String
        let tint: Color
        if ai.isScanning {
            text = loc("AI scanning now…", "IA escaneando ahora…")
            tint = state.palette.accent.color
        } else if ai.lastScanSucceeded == false {
            text = loc("AI scan failing", "El escaneo de IA está fallando") + (ai.lastStatusNote.map { ": \($0)" } ?? "")
            tint = state.palette.warning.color
        } else if ai.lastScanSucceeded == true, let at = ai.lastScanAt {
            text = loc("AI working · last scan \(Fmt.time(at)) via \(ai.activeBackend)", "IA funcionando · último escaneo \(Fmt.time(at)) con \(ai.activeBackend)")
            tint = state.palette.success.color
        } else {
            text = loc("AI has not scanned yet", "La IA aún no ha escaneado")
            tint = state.palette.muted.color
        }
        return Button {
            ai.scanNow()
        } label: {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(text)
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(tint)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
            }
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        .disabled(ai.isScanning)
        .help(loc("Scan now", "Escanear ahora"))
    }

    private func navBtn(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(state.palette.foreground.color)
                .frame(width: 28, height: 26)
                .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    private var headerRangeTitle: String {
        let cal = ClockModel.calendar
        let tz = ClockModel.timeZone
        if mode == .day {
            let fmt = Self.dayHeaderFormatter
            Self.refresh(fmt, spanish: "EEEE d 'de' MMMM yyyy", englishTemplate: "EEEEMMMMdyyyy")
            fmt.calendar = cal
            fmt.timeZone = tz
            let text = fmt.string(from: anchorDate)
            return text.prefix(1).uppercased() + text.dropFirst()
        } else {
            let days = weekDays(containing: anchorDate)
            guard let first = days.first, let last = days.last else { return "" }
            let fmt = Self.monthRangeFormatter
            Self.refresh(fmt, spanish: "d MMM", englishTemplate: "MMMd")
            fmt.calendar = cal
            fmt.timeZone = tz
            return "\(fmt.string(from: first)) – \(fmt.string(from: last))"
        }
    }

    // MARK: - Agenda View (Próximos)

    private var agendaView: some View {
        let cal = ClockModel.calendar
        let filtered = planner.events.filter(matchesFilter)
        var dayBuckets: [(day: Date, events: [AgendaEvent])] = []
        for ev in filtered {
            let dayStart = cal.startOfDay(for: ev.start)
            if let lastIdx = dayBuckets.indices.last, cal.isDate(dayBuckets[lastIdx].day, inSameDayAs: dayStart) {
                dayBuckets[lastIdx].events.append(ev)
            } else {
                dayBuckets.append((day: dayStart, events: [ev]))
            }
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !ai.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        WidgetLabel(text: loc("AI suggestions not yet synced (\(ai.suggestions.count))", "Sugerencias IA pendientes de sincronizar (\(ai.suggestions.count))"), size: 10.5)
                        ForEach(ai.suggestions) { sug in
                            unsyncedSuggestionCard(sug)
                        }
                    }
                    .padding(.bottom, 4)
                }

                if dayBuckets.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(emptyAgendaMessage)
                            .font(Fonts.text(13, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                        if filter != .all && !planner.events.isEmpty {
                            Button(loc("Show all events (\(planner.events.count))", "Mostrar todos los eventos (\(planner.events.count))")) {
                                filter = .all
                            }
                            .font(Fonts.text(12, weight: 600))
                            .foregroundStyle(state.palette.accent.color)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 10)
                } else {
                    ForEach(dayBuckets, id: \.day) { bucket in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text(agendaDayHeading(bucket.day))
                                    .font(Fonts.mono(11, weight: 650))
                                    .foregroundStyle(
                                        cal.isDateInToday(bucket.day)
                                            ? state.palette.accent.color
                                            : state.palette.muted.color
                                    )
                                Text("\(bucket.events.count)")
                                    .font(Fonts.mono(10, weight: 600))
                                    .foregroundStyle(state.palette.muted.color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(state.palette.foreground.color.opacity(0.07)))
                                Spacer()
                                Button {
                                    anchorDate = bucket.day
                                    startNewEvent(on: bucket.day, hour: 9)
                                } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(state.palette.muted.color)
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(state.palette.foreground.color.opacity(0.07)))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                                .help(loc("Schedule on this day", "Agendar en este día"))

                                Button(loc("View day", "Ver día")) {
                                    anchorDate = bucket.day
                                    mode = .day
                                }
                                .font(Fonts.text(11, weight: 600))
                                .foregroundStyle(state.palette.accent.color)
                                .buttonStyle(.plain)
                            }

                            ForEach(bucket.events) { ev in
                                eventCard(ev, compact: false)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private var emptyAgendaMessage: String {
        switch filter {
        case .all:
            return loc(
                "No events or suggestions in the next \(PlannerStore.upcomingWindowDays) days. Click + New event to schedule.",
                "Sin eventos ni sugerencias en los próximos \(PlannerStore.upcomingWindowDays) días. Haz clic en + Nuevo evento para agendar."
            )
        case .confirmed:
            return loc("No confirmed events coming up.", "No hay eventos confirmados próximos.")
        case .suggestions:
            return loc("No AI suggestions awaiting approval.", "No hay sugerencias de IA pendientes de aprobación.")
        case .priority:
            return loc("No priority events coming up.", "No hay eventos prioritarios próximos.")
        }
    }

    private func agendaDayHeading(_ date: Date) -> String {
        let cal = ClockModel.calendar
        let fmt = Self.agendaDayFormatter
        Self.refresh(fmt, spanish: "EEEE d 'de' MMMM", englishTemplate: "EEEEMMMMd")
        fmt.calendar = cal
        fmt.timeZone = ClockModel.timeZone
        let formatted = fmt.string(from: date).uppercased()
        if cal.isDateInToday(date) { return loc("TODAY · \(formatted)", "HOY · \(formatted)") }
        if cal.isDateInTomorrow(date) { return loc("TOMORROW · \(formatted)", "MAÑANA · \(formatted)") }
        return formatted
    }

    private func unsyncedSuggestionCard(_ sug: AICalendarSuggestion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(sug.isPriority ? state.palette.warning.color : state.palette.accent.color)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(sug.title)
                        .font(Fonts.text(13, weight: 600))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                    if sug.isPriority {
                        badgePill(loc("PRIORITY", "PRIORITARIO"), color: state.palette.warning.color)
                    }
                }
                Text("\(sug.dateISO) · \(sug.reason)")
                    .font(Fonts.text(11, weight: 450))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button {
                ai.addSuggestionToCalendar(sug.id)
            } label: {
                Text(loc("Add", "Agregar"))
                    .font(Fonts.text(11, weight: 600))
                    .foregroundStyle(state.palette.background.color)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(state.palette.accent.color))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            Button {
                ai.dismissSuggestion(sug.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(state.palette.foreground.color.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(state.palette.accent.color.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
        )
    }

    // MARK: - Day View

    private var dayView: some View {
        let cal = ClockModel.calendar
        let dayEvents = eventsForDay(anchorDate)
        let allDay = dayEvents.filter(\.isAllDay)
        let timed = dayEvents.filter { !$0.isAllDay }
        let otherDaySuggestions = planner.events.filter {
            ($0.isAISuggestion || ($0.isAIAdded && $0.isPriority)) && !cal.isDate($0.start, inSameDayAs: anchorDate)
        }

        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !otherDaySuggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showOtherDaySuggestions.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showOtherDaySuggestions ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(state.palette.accent.color)
                                Text(loc("AI suggestions and priorities on other days (\(otherDaySuggestions.count))", "Sugerencias y prioritarios IA en otros días (\(otherDaySuggestions.count))"))
                                    .font(Fonts.mono(10.5, weight: 650))
                                Spacer()
                            }
                            .foregroundStyle(state.palette.foreground.color)
                        }
                        .buttonStyle(.plain)

                        if showOtherDaySuggestions {
                            ForEach(otherDaySuggestions.prefix(4)) { ev in
                                otherDaySuggestionBannerRow(ev)
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(state.palette.accent.color.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(state.palette.accent.color.opacity(0.24), lineWidth: 0.8)
                    )
                }

                if !allDay.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        WidgetLabel(text: loc("All day", "Todo el día"), size: 10.5)
                        ForEach(allDay) { ev in
                            eventCard(ev, compact: false)
                        }
                    }
                    .padding(.bottom, 4)
                }

                if timed.isEmpty && allDay.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(filter == .all
                             ? loc("Clear day. Click + New event or pick an hour below to schedule.", "Día despejado. Haz clic en + Nuevo evento o elige una hora abajo para agendar rápido.")
                             : loc("No events match the filter on this day.", "No hay eventos que coincidan con el filtro en este día."))
                            .font(Fonts.text(13, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(timed) { ev in
                        eventCard(ev, compact: false)
                    }
                }

                WidgetLabel(text: loc("Quick schedule by hour", "Agendar por hora rápida"), size: 10.5)
                    .padding(.top, 8)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                    ForEach(7..<23, id: \.self) { hour in
                        Button {
                            startNewEvent(on: anchorDate, hour: hour)
                        } label: {
                            Text(String(format: "%02d:00", hour))
                                .font(Fonts.mono(11.5, weight: 500))
                                .foregroundStyle(state.palette.foreground.color)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(state.palette.foreground.color.opacity(0.06)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        .liquidGlassHover(cornerRadius: 8)
                    }
                }
            }
            .padding(18)
        }
    }

    private func otherDaySuggestionBannerRow(_ ev: AgendaEvent) -> some View {
        let fmt = Self.shortDayFormatter
        Self.refresh(fmt, spanish: "EEE d MMM", englishTemplate: "EEEMMMd")
        fmt.calendar = ClockModel.calendar
        fmt.timeZone = ClockModel.timeZone
        let dayLabel = fmt.string(from: ev.start)
        let timeLabel = ev.isAllDay ? loc("all day", "todo el día") : Fmt.time(ev.start)

        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("\(dayLabel) · \(timeLabel)")
                    .font(Fonts.mono(10.5, weight: 600))
                    .foregroundStyle(state.palette.accent.color)
                    .fixedSize()
                Text(ev.displayTitle)
                    .font(Fonts.text(12, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
                if ev.isPriority {
                    badgePill(loc("PRIORITY", "PRIORITARIO"), color: state.palette.warning.color)
                }
                if ev.isAISuggestion {
                    badgePill(loc("SUGGESTED", "SUGERENCIA"), color: state.palette.accent.color)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                anchorDate = ev.start
                loadEventIntoForm(ev)
            }

            if ev.isAISuggestion {
                Button {
                    approveEventFromCard(ev)
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(state.palette.success.color)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(state.palette.success.color.opacity(0.16)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                .help(loc("Confirm suggestion", "Confirmar sugerencia"))
            }

            Button {
                removeEventFromCard(ev)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .help(loc("Remove from calendar", "Quitar del calendario"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
    }

    // MARK: - Week View

    private var weekView: some View {
        let days = weekDays(containing: anchorDate)
        let cal = ClockModel.calendar
        return HStack(spacing: 8) {
            ForEach(days, id: \.self) { day in
                let isToday = cal.isDateInToday(day)
                let isSelected = cal.isDate(day, inSameDayAs: anchorDate)
                let dayEvents = eventsForDay(day)

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        anchorDate = day
                        if creatingNew {
                            let h = cal.component(.hour, from: formStart)
                            startNewEvent(on: day, hour: h)
                        }
                    } label: {
                        let dayFmt: DateFormatter = {
                            let fmt = Self.weekDayFormatter
                            Self.refresh(fmt, spanish: "EEE d", englishTemplate: "EEEd")
                            fmt.calendar = cal
                            fmt.timeZone = ClockModel.timeZone
                            return fmt
                        }()
                        HStack {
                            Text(dayFmt.string(from: day).uppercased())
                                .font(Fonts.mono(11, weight: isToday ? 700 : 500))
                                .foregroundStyle(isToday ? state.palette.accent.color : state.palette.foreground.color)
                            Spacer()
                            Button {
                                anchorDate = day
                                startNewEvent(on: day, hour: 9)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(state.palette.muted.color)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? state.palette.accent.color.opacity(0.20) : state.palette.foreground.color.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            if dayEvents.isEmpty {
                                Text(loc("No events", "Sin eventos"))
                                    .font(Fonts.text(11, weight: 450))
                                    .foregroundStyle(state.palette.muted.color.opacity(0.7))
                                    .padding(.horizontal, 4)
                            }
                            ForEach(dayEvents) { ev in
                                eventCard(ev, compact: true)
                                    .draggable(ev.id)
                            }
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(state.palette.foreground.color.opacity(isToday ? 0.06 : 0.03))
                )
                .dropDestination(for: String.self) { dropped, _ in
                    guard let evID = dropped.first else { return false }
                    if planner.moveEventToDay(id: evID, day: day) {
                        anchorDate = day
                    }
                    return true
                }
            }
        }
        .padding(14)
    }

    // MARK: - Event Card (Shared across Próximos / Día / Semana)

    private func eventCard(_ ev: AgendaEvent, compact: Bool) -> some View {
        let selected = !creatingNew && (selectedEventID == ev.id || selectedEventID == ev.rawIdentifier)
        let barColor = ev.isPriority
            ? state.palette.warning.color
            : (ev.isAISuggestion ? state.palette.accent.color : ev.calendarColor.color)
        let bgFill = selected
            ? state.palette.accent.color.opacity(0.20)
            : (ev.isPriority ? state.palette.warning.color.opacity(0.09) : state.palette.foreground.color.opacity(0.06))
        let strokeColor = selected
            ? state.palette.accent.color.opacity(0.75)
            : (ev.isAISuggestion
                ? state.palette.accent.color.opacity(0.45)
                : (ev.isPriority ? state.palette.warning.color.opacity(0.35) : ev.calendarColor.color.opacity(0.25)))

        return HStack(spacing: compact ? 5 : 8) {
            HStack(spacing: compact ? 6 : 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(barColor)
                    .frame(width: 4)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if ev.isAISuggestion {
                            Image(systemName: "sparkles")
                                .font(.system(size: compact ? 9.5 : 11, weight: .semibold))
                                .foregroundStyle(ev.isPriority ? state.palette.warning.color : state.palette.accent.color)
                        }
                        Text(ev.displayTitle)
                            .font(Fonts.text(compact ? 11.5 : 14, weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                            .lineLimit(compact ? 2 : 1)
                        if !compact {
                            if ev.isPriority {
                                badgePill(loc("PRIORITY", "PRIORITARIO"), color: state.palette.warning.color)
                            }
                            if ev.isAISuggestion {
                                badgePill(loc("AI SUGGESTION", "SUGERENCIA IA"), color: state.palette.accent.color)
                            } else if ev.isAIAdded {
                                badgePill(loc("AI", "IA"), color: state.palette.accent.color)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text(ev.isAllDay ? loc("All day", "Todo el día") : "\(Fmt.time(ev.start)) – \(Fmt.time(ev.end))")
                            .font(Fonts.mono(compact ? 9.5 : 11.5, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)

                        if !compact, !ev.alarmMinutesBefore.isEmpty {
                            HStack(spacing: 3) {
                                Image(systemName: "bell.fill")
                                    .font(.system(size: 9))
                                Text(CalendarIntelligence.alarmSummary(ev.alarmMinutesBefore, compact: true))
                                    .font(Fonts.mono(10, weight: 500))
                            }
                            .foregroundStyle(ev.isPriority ? state.palette.warning.color : state.palette.accent.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill((ev.isPriority ? state.palette.warning.color : state.palette.accent.color).opacity(0.13)))
                        }
                    }

                    if !compact, !ev.displayNotes.isEmpty {
                        Text(ev.displayNotes)
                            .font(Fonts.text(11.5, weight: 450))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 2)
            }
            .contentShape(Rectangle())
            .onTapGesture { loadEventIntoForm(ev) }

            if ev.isAISuggestion {
                Button {
                    approveEventFromCard(ev)
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: compact ? 9 : 11, weight: .bold))
                        .foregroundStyle(state.palette.success.color)
                        .frame(width: compact ? 20 : 26, height: compact ? 20 : 26)
                        .background(Circle().fill(state.palette.success.color.opacity(0.16)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                .help(loc("Confirm suggestion", "Confirmar sugerencia"))
            }

            Button {
                removeEventFromCard(ev)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: compact ? 8.5 : 10.5, weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: compact ? 20 : 26, height: compact ? 20 : 26)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.07)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .help(loc("Remove from calendar", "Quitar del calendario"))
        }
        .padding(compact ? 7 : 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bgFill))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    strokeColor,
                    style: ev.isAISuggestion && !selected
                        ? StrokeStyle(lineWidth: 1, dash: [5, 3])
                        : StrokeStyle(lineWidth: 1)
                )
        )
        .liquidGlassHover(cornerRadius: 10)
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Fonts.mono(9.5, weight: 650))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .fixedSize()
    }

    // MARK: - Inspector Pane

    private var previewAlarmMinutes: [Int] {
        guard formUseSmartReminders else { return [] }
        return CalendarIntelligence.smartAlarmMinutes(
            start: formStart,
            end: formEnd,
            isAllDay: false,
            title: formTitle,
            notes: formNotes,
            isPriority: formIsPriority,
            isAISuggestion: formIsAISuggestion
        )
    }

    private var inspectorPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    WidgetLabel(text: creatingNew ? loc("New event", "Nuevo evento") : loc("Edit event", "Editar evento"), size: 11)
                    Spacer()
                    if !creatingNew && formIsAISuggestion {
                        badgePill(loc("AI SUGGESTION", "SUGERENCIA IA"), color: state.palette.accent.color)
                    } else if !creatingNew && formIsAIAdded {
                        badgePill(loc("AI", "IA"), color: state.palette.accent.color)
                    }
                }

                if !creatingNew, let evID = selectedEventID {
                    HStack(spacing: 8) {
                        if formIsAISuggestion {
                            Button {
                                if let match = findEvent(id: evID) {
                                    approveEventFromCard(match)
                                } else if planner.approveSuggestionEvent(id: evID) {
                                    formIsAISuggestion = false
                                    formIsAIAdded = true
                                    formAlarmMinutes = previewAlarmMinutes
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(loc("Approve", "Aprobar"))
                                        .font(Fonts.text(12, weight: 600))
                                }
                                .foregroundStyle(state.palette.success.color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5.5)
                                .background(Capsule().fill(state.palette.success.color.opacity(0.16)))
                            }
                            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        }

                        Button {
                            let next = !formIsPriority
                            formIsPriority = next
                            _ = planner.setEventPriority(id: evID, isPriority: next)
                            patchIntervalEventPriority(id: evID, isPriority: next)
                            formAlarmMinutes = previewAlarmMinutes
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: formIsPriority ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(loc("Priority", "Prioritario"))
                                    .font(Fonts.text(12, weight: 600))
                            }
                            .foregroundStyle(formIsPriority ? state.palette.warning.color : state.palette.muted.color)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(
                                Capsule().fill(
                                    (formIsPriority ? state.palette.warning.color : state.palette.foreground.color)
                                        .opacity(formIsPriority ? 0.16 : 0.08)
                                )
                            )
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    }
                } else {
                    Button {
                        formIsPriority.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: formIsPriority ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                                .font(.system(size: 12, weight: .semibold))
                            Text(loc("Mark as Priority", "Marcar como Prioritario"))
                                .font(Fonts.text(12, weight: 600))
                        }
                        .foregroundStyle(formIsPriority ? state.palette.warning.color : state.palette.muted.color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule().fill(
                                (formIsPriority ? state.palette.warning.color : state.palette.foreground.color)
                                    .opacity(formIsPriority ? 0.16 : 0.08)
                            )
                        )
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(loc("Title", "Título")).font(Fonts.text(11.5, weight: 500)).foregroundStyle(state.palette.muted.color)
                    TextField(loc("Event name", "Nombre del evento"), text: $formTitle)
                        .textFieldStyle(.plain)
                        .font(Fonts.text(14, weight: 600))
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(state.palette.foreground.color.opacity(0.08)))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(loc("Start", "Inicio")).font(Fonts.text(11.5, weight: 500)).foregroundStyle(state.palette.muted.color)
                    DatePicker("", selection: $formStart, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                    Text(loc("End", "Fin")).font(Fonts.text(11.5, weight: 500)).foregroundStyle(state.palette.muted.color)
                    DatePicker("", selection: $formEnd, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                }

                if !creatingNew, let evID = selectedEventID {
                    VStack(alignment: .leading, spacing: 6) {
                        WidgetLabel(text: loc("Quick move", "Mover rápido"), size: 10)
                        HStack(spacing: 6) {
                            quickShiftChip("-1 h") {
                                formStart = formStart.addingTimeInterval(-3600)
                                formEnd = formEnd.addingTimeInterval(-3600)
                                _ = planner.shiftEvent(id: evID, byMinutes: -60)
                                formAlarmMinutes = previewAlarmMinutes
                            }
                            quickShiftChip("-30 m") {
                                formStart = formStart.addingTimeInterval(-1800)
                                formEnd = formEnd.addingTimeInterval(-1800)
                                _ = planner.shiftEvent(id: evID, byMinutes: -30)
                                formAlarmMinutes = previewAlarmMinutes
                            }
                            quickShiftChip("+30 m") {
                                formStart = formStart.addingTimeInterval(1800)
                                formEnd = formEnd.addingTimeInterval(1800)
                                _ = planner.shiftEvent(id: evID, byMinutes: 30)
                                formAlarmMinutes = previewAlarmMinutes
                            }
                            quickShiftChip("+1 h") {
                                formStart = formStart.addingTimeInterval(3600)
                                formEnd = formEnd.addingTimeInterval(3600)
                                _ = planner.shiftEvent(id: evID, byMinutes: 60)
                                formAlarmMinutes = previewAlarmMinutes
                            }
                        }
                        HStack(spacing: 6) {
                            quickShiftChip(loc("Tomorrow", "Mañana")) {
                                let tomorrow = ClockModel.calendar.date(byAdding: .day, value: 1, to: formStart) ?? formStart
                                _ = planner.moveEventToDay(id: evID, day: tomorrow)
                                formStart = tomorrow
                                formEnd = ClockModel.calendar.date(byAdding: .day, value: 1, to: formEnd) ?? formEnd
                                anchorDate = tomorrow
                                formAlarmMinutes = previewAlarmMinutes
                            }
                            quickShiftChip(loc("+1 week", "+1 semana")) {
                                let nextWeek = ClockModel.calendar.date(byAdding: .day, value: 7, to: formStart) ?? formStart
                                _ = planner.moveEventToDay(id: evID, day: nextWeek)
                                formStart = nextWeek
                                formEnd = ClockModel.calendar.date(byAdding: .day, value: 7, to: formEnd) ?? formEnd
                                anchorDate = nextWeek
                                formAlarmMinutes = previewAlarmMinutes
                            }
                        }
                    }
                }

                // Smart Adaptive Reminders Section
                VStack(alignment: .leading, spacing: 7) {
                    Toggle(isOn: $formUseSmartReminders) {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(formIsPriority ? state.palette.warning.color : state.palette.accent.color)
                            Text(loc("Smart reminders", "Recordatorios inteligentes"))
                                .font(Fonts.text(12, weight: 600))
                                .foregroundStyle(state.palette.foreground.color)
                        }
                    }
                    .toggleStyle(.switch)

                    let shownAlarms = formUseSmartReminders ? previewAlarmMinutes : []
                    if shownAlarms.isEmpty {
                        Text(formUseSmartReminders
                             ? loc("No pending alerts (event is past or under way).", "Sin avisos pendientes (el evento ya pasó o está en curso).")
                             : loc("Reminders off for this event.", "Recordatorios desactivados para este evento."))
                            .font(Fonts.text(11, weight: 450))
                            .foregroundStyle(state.palette.muted.color)
                    } else {
                        Text(CalendarIntelligence.smartAlarmDescription(
                            title: formTitle,
                            notes: formNotes,
                            isAllDay: false,
                            isPriority: formIsPriority,
                            isAISuggestion: formIsAISuggestion,
                            count: shownAlarms.count
                        ))
                        .font(Fonts.text(11, weight: 500))
                        .foregroundStyle(state.palette.muted.color)

                        HStack(spacing: 6) {
                            ForEach(shownAlarms, id: \.self) { mins in
                                HStack(spacing: 4) {
                                    Image(systemName: "bell.fill")
                                        .font(.system(size: 8.5))
                                    Text(CalendarIntelligence.formatAlarmOffset(mins, compact: false))
                                        .font(Fonts.mono(10, weight: 600))
                                }
                                .foregroundStyle(formIsPriority ? state.palette.warning.color : state.palette.accent.color)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule().fill((formIsPriority ? state.palette.warning.color : state.palette.accent.color).opacity(0.14))
                                )
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))

                VStack(alignment: .leading, spacing: 5) {
                    Text(loc("Notes", "Notas")).font(Fonts.text(11.5, weight: 500)).foregroundStyle(state.palette.muted.color)
                    TextEditor(text: $formNotes)
                        .scrollContentBackground(.hidden)
                        .font(Fonts.text(12.5, weight: 450))
                        .padding(8)
                        .frame(minHeight: 76, maxHeight: 120)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(state.palette.foreground.color.opacity(0.08)))
                }

                HStack(spacing: 8) {
                    Button {
                        saveForm()
                    } label: {
                        Text(creatingNew ? loc("Create event", "Crear evento") : loc("Save", "Guardar"))
                            .font(Fonts.text(13, weight: 600))
                            .foregroundStyle(state.palette.background.color)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(state.palette.accent.color))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))

                    if !creatingNew, let evID = selectedEventID {
                        Button(role: .destructive) {
                            if let match = findEvent(id: evID) {
                                removeEventFromCard(match)
                            } else {
                                _ = planner.deleteEvent(id: evID)
                                intervalEvents.removeAll { $0.id == evID || $0.rawIdentifier == evID }
                                selectedEventID = nil
                                startNewEvent(on: anchorDate, hour: 9)
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(state.palette.danger.color)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(state.palette.danger.color.opacity(0.15)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        .help(loc("Remove from calendar", "Quitar del calendario"))
                    }
                }
            }
            .padding(18)
        }
    }

    private func quickShiftChip(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Fonts.mono(10.5, weight: 600))
                .foregroundStyle(state.palette.foreground.color)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    // MARK: - Actions & Helpers

    private func visibleInterval() -> DateInterval {
        let cal = ClockModel.calendar
        if mode == .day {
            let start = cal.startOfDay(for: anchorDate)
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            return DateInterval(start: start, end: end)
        } else {
            let days = weekDays(containing: anchorDate)
            let start = cal.startOfDay(for: days.first ?? anchorDate)
            let lastStart = cal.startOfDay(for: days.last ?? anchorDate)
            let end = cal.date(byAdding: .day, value: 1, to: lastStart) ?? lastStart.addingTimeInterval(86_400)
            return DateInterval(start: start, end: end)
        }
    }

    private func reloadIntervalEvents(selectFirstIfNeeded: Bool) {
        let interval = visibleInterval()
        let currentDay = anchorDate
        planner.fetchEvents(forInterval: interval) { fetched in
            intervalEvents = fetched
            if selectFirstIfNeeded, creatingNew, formTitle.isEmpty,
               let first = eventsForDay(currentDay).first {
                loadEventIntoForm(first)
            }
        }
    }

    private func shiftAnchor(_ delta: Int) {
        let step = mode == .day ? delta : delta * 7
        anchorDate = ClockModel.calendar.date(byAdding: .day, value: step, to: anchorDate) ?? anchorDate
    }

    private func weekDays(containing date: Date) -> [Date] {
        var cal = ClockModel.calendar
        cal.firstWeekday = 2 // Lunes
        let start = cal.dateInterval(of: .weekOfYear, for: date)?.start ?? cal.startOfDay(for: date)
        return (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
    }

    private func eventsForDay(_ date: Date) -> [AgendaEvent] {
        let cal = ClockModel.calendar
        let start = cal.startOfDay(for: date)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return [] }
        return intervalEvents.filter { $0.end > start && $0.start < end && matchesFilter($0) }
    }

    private func findEvent(id: String) -> AgendaEvent? {
        let raw = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        return planner.events.first(where: { $0.id == id || $0.rawIdentifier == raw })
            ?? intervalEvents.first(where: { $0.id == id || $0.rawIdentifier == raw })
    }

    private func syncSelectedEventIfNeeded() {
        guard !creatingNew, let id = selectedEventID, let updated = findEvent(id: id) else { return }
        formIsPriority = updated.isPriority
        formIsAISuggestion = updated.isAISuggestion
        formIsAIAdded = updated.isAIAdded
        formAlarmMinutes = updated.alarmMinutesBefore
    }

    private func patchIntervalEventPriority(id: String, isPriority: Bool) {
        let raw = id.split(separator: "|", maxSplits: 1).first.map(String.init) ?? id
        if let idx = intervalEvents.firstIndex(where: { $0.id == id || $0.rawIdentifier == raw }) {
            intervalEvents[idx].isPriority = isPriority
        }
    }

    private func approveEventFromCard(_ ev: AgendaEvent) {
        ai.approveCalendarSuggestion(ev)
        if let idx = intervalEvents.firstIndex(where: { $0.id == ev.id || $0.rawIdentifier == ev.rawIdentifier }) {
            intervalEvents[idx].isAISuggestion = false
            intervalEvents[idx].isAIAdded = true
            intervalEvents[idx].title = ev.displayTitle
        }
        if selectedEventID == ev.id || selectedEventID == ev.rawIdentifier {
            formIsAISuggestion = false
            formIsAIAdded = true
            formAlarmMinutes = previewAlarmMinutes
        }
    }

    private func removeEventFromCard(_ ev: AgendaEvent) {
        ai.removeCalendarEvent(ev)
        intervalEvents.removeAll { $0.id == ev.id || $0.rawIdentifier == ev.rawIdentifier }
        if selectedEventID == ev.id || selectedEventID == ev.rawIdentifier {
            if let next = (mode == .agenda ? planner.events : intervalEvents).first {
                loadEventIntoForm(next)
            } else {
                startNewEvent(on: anchorDate, hour: 9)
            }
        }
    }

    private func loadEventIntoForm(_ ev: AgendaEvent) {
        creatingNew = false
        selectedEventID = ev.id
        formTitle = ev.displayTitle
        formStart = ev.start
        formEnd = ev.end
        formNotes = ev.displayNotes
        formIsPriority = ev.isPriority
        formIsAISuggestion = ev.isAISuggestion
        formIsAIAdded = ev.isAIAdded
        formAlarmMinutes = ev.alarmMinutesBefore
        formUseSmartReminders = !ev.alarmMinutesBefore.isEmpty || ev.isAIAdded || ev.start > Date()
    }

    private func startNewEvent(on date: Date, hour: Int) {
        creatingNew = true
        selectedEventID = nil
        formTitle = ""
        let clampedHour = min(max(hour, 0), 22)
        let start = ClockModel.calendar.date(bySettingHour: clampedHour, minute: 0, second: 0, of: date) ?? date
        formStart = start
        formEnd = start.addingTimeInterval(3600)
        formNotes = ""
        formIsPriority = false
        formIsAISuggestion = false
        formIsAIAdded = false
        formUseSmartReminders = true
        formAlarmMinutes = []
    }

    private func saveForm() {
        if creatingNew {
            guard planner.addEvent(
                title: formTitle,
                start: formStart,
                end: formEnd,
                notes: formNotes,
                isPriority: formIsPriority,
                useSmartReminders: formUseSmartReminders
            ) else { return }
            creatingNew = false
            anchorDate = formStart
        } else if let id = selectedEventID {
            _ = planner.updateEvent(
                id: id,
                title: formTitle,
                start: formStart,
                end: formEnd,
                notes: formNotes,
                isPriority: formIsPriority,
                isAISuggestion: formIsAISuggestion,
                isAIAdded: formIsAIAdded,
                useSmartReminders: formUseSmartReminders
            )
            anchorDate = formStart
        }
    }
}
