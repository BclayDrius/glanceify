import SwiftUI

/// Upcoming calendar events and AI suggestions (both confirmed and suggested, normal and priority)
/// with 1-click approve/remove controls and adaptive smart reminders.
struct CalendarWidget: View {
    let slot: SlotContext
    private var planner: PlannerStore { PlannerStore.shared }
    private var state: AppState { AppState.shared }
    private var ai: AIAgentStore { AIAgentStore.shared }

    private static let suggestionDateFormatter = DateFormatter()
    private static let shortDayFormatter = DateFormatter()

    /// Points a cached formatter at the current language (Spanish keeps its 24 h pattern).
    private static func refresh(_ formatter: DateFormatter, spanish: String, english: String) {
        let locale = ClockModel.locale
        guard formatter.locale != locale || formatter.dateFormat.isEmpty else { return }
        formatter.locale = locale
        formatter.dateFormat = ClockModel.isSpanish ? spanish : english
    }

    private var trailingBadge: String? {
        guard !planner.events.isEmpty else { return nil }
        let total = planner.events.count
        let prio = planner.priorityEvents.count
        let sug = planner.aiSuggestionEvents.count
        if prio > 0 { return "!\(prio) · \(total)" }
        if sug > 0 { return loc("\(sug) AI · \(total)", "\(sug) IA · \(total)") }
        return String(total)
    }

    var body: some View {
        let now = ClockModel.shared.now
        WidgetFrame(
            title: loc("Calendar", "Calendario"),
            trailing: trailingBadge,
            compactTrailing: planner.events.isEmpty ? nil : String(planner.events.count),
            onExpand: { DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .agenda)) }
        ) { size in
            switch planner.eventAccess {
            case .unknown:
                WidgetNotice(text: loc("Reading calendar…", "Leyendo calendario…"))
            case .notDetermined:
                ActionNotice(text: loc("Calendar access is needed.", "Falta permiso para leer tu calendario."), button: loc("Allow access", "Permitir acceso")) {
                    planner.requestAccess(for: .event)
                }
            case .denied:
                ActionNotice(text: loc("No calendar access.", "Sin acceso al calendario."), button: loc("Open System Settings", "Abrir Ajustes del Sistema")) {
                    planner.requestAccess(for: .event)
                }
            case .granted:
                Group {
                    if planner.events.isEmpty && ai.suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            WidgetNotice(text: loc("Nothing coming up.", "Nada próximo en el calendario."))
                            Text(loc("Click to open Upcoming, Day or Week", "Haz clic para abrir Próximos, Día o Semana"))
                                .font(Fonts.text(11.5 * state.textScale, weight: 500))
                                .foregroundStyle(state.palette.accent.color)
                                .lineLimit(2)
                        }
                    } else if planner.events.isEmpty {
                        suggestionsOnly(in: size)
                    } else {
                        list(in: size, now: now)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture {
                    DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .agenda))
                }
                .contextMenu {
                    Button(loc("Open Upcoming", "Abrir Próximos")) {
                        DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .agenda))
                    }
                    Button(loc("Open Day view", "Abrir vista de Día")) {
                        DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .day))
                    }
                    Button(loc("Open Week view", "Abrir vista de Semana")) {
                        DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .week))
                    }
                }
            }
        }
    }

    private func list(in size: CGSize, now: Date) -> some View {
        let scale = state.textScale
        let rowSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.068, widthFactor: 0.066, minSize: 10.5, maxSize: 15.5)
        let narrow = size.width < 250
        let ultraNarrow = size.width < 200
        let rowHeight = narrow ? rowSize * 2.55 : rowSize * 1.85
        let events = planner.events
        let next = events.first { $0.isToday && !$0.isAllDay } ?? events.first { !$0.isAllDay } ?? events[0]
        let highlightHeight = rowSize * (narrow ? 4.45 : 4.15)
        let fallbackSuggestions = Array(ai.suggestions.prefix(2))
        let suggestionReserve: CGFloat = fallbackSuggestions.isEmpty ? 0 : CGFloat(fallbackSuggestions.count) * (rowSize * 2.35) + 22
        let hasSectionHeaders = events.contains(where: \.isTomorrow) || events.contains(where: { !$0.isToday && !$0.isTomorrow })
        let headerReserve: CGFloat = hasSectionHeaders ? 24 : 0
        let capacity = max(0, Int((size.height - highlightHeight - 10 - suggestionReserve - headerReserve) / rowHeight))
        let limit = min(capacity, state.config.widgets.calendar.maxItems)
        let rest = Array(events.filter { $0.id != next.id }.prefix(limit))
        let hidden = events.count - 1 - rest.count

        return VStack(alignment: .leading, spacing: 5) {
            highlight(next, now: now, size: rowSize, narrow: narrow, ultraNarrow: ultraNarrow)
                .frame(height: highlightHeight)
                .liquidGlassHover(cornerRadius: rowSize * 0.8)
                .contextMenu { eventContextMenu(next) }

            ForEach(Array(rest.enumerated()), id: \.element.id) { index, event in
                let prev = index == 0 ? next : rest[index - 1]
                if event.isTomorrow && !prev.isTomorrow && prev.isToday {
                    WidgetLabel(text: loc("Tomorrow", "Mañana"), size: 10)
                        .padding(.top, 2)
                } else if !event.isToday && !event.isTomorrow && (prev.isToday || prev.isTomorrow) {
                    WidgetLabel(text: loc("Upcoming", "Próximos"), size: 10)
                        .padding(.top, 2)
                }

                row(event, size: rowSize, narrow: narrow, ultraNarrow: ultraNarrow)
                    .liquidGlassHover(cornerRadius: 7)
                    .contextMenu { eventContextMenu(event) }
                    .transition(.rowIn)
            }

            if hidden > 0 {
                Text(narrow ? loc("+\(hidden) more", "+\(hidden) más") : loc("\(hidden) more · see all", "y \(hidden) más · ver todos"))
                    .font(Fonts.text(rowSize * 0.82, weight: 500))
                    .foregroundStyle(state.palette.accent.color)
                    .lineLimit(1)
            }

            if !fallbackSuggestions.isEmpty {
                Spacer(minLength: 2)
                suggestionsSection(fallbackSuggestions, size: rowSize)
            } else {
                Spacer(minLength: 0)
            }
        }
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: events)
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: fallbackSuggestions.map(\.id))
    }

    private func suggestionsOnly(in size: CGSize) -> some View {
        let scale = state.textScale
        let rowSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.068, widthFactor: 0.066, minSize: 10.5, maxSize: 15.5)
        let rowBudget = max(1, Int((size.height - 32) / max(32, rowSize * 2.35)))
        let shown = Array(ai.suggestions.prefix(min(4, rowBudget)))
        return VStack(alignment: .leading, spacing: 6) {
            Text(loc("No events scheduled yet", "Sin eventos programados aún"))
                .font(Fonts.text(rowSize * 0.85, weight: 500))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            suggestionsSection(shown, size: rowSize)
            Spacer(minLength: 0)
        }
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: shown.map(\.id))
    }

    private func suggestionsSection(_ items: [AICalendarSuggestion], size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            WidgetLabel(text: loc("AI suggestions", "Sugerencias IA"), size: 10.5)
            ForEach(items) { suggestion in
                suggestionRow(suggestion, size: size)
                    .transition(.rowIn)
            }
        }
    }

    private func suggestionRow(_ suggestion: AICalendarSuggestion, size: CGFloat) -> some View {
        let btnSide = max(17, size * 1.25)
        return HStack(spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: max(8.5, size * 0.72), weight: .semibold))
                    .foregroundStyle(suggestion.isPriority ? state.palette.warning.color : state.palette.accent.color)

                VStack(alignment: .leading, spacing: 1) {
                    Text(suggestion.title)
                        .font(Fonts.text(size * 0.88, weight: 500))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Text(suggestionSubtitle(suggestion))
                        .font(Fonts.text(size * 0.7, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.calendar(selectedEventID: nil, mode: .agenda))
            }

            Button {
                ai.addSuggestionToCalendar(suggestion.id)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: max(8.5, size * 0.68), weight: .semibold))
                    .foregroundStyle(state.palette.accent.color)
                    .frame(width: btnSide, height: btnSide)
                    .background(Circle().fill(state.palette.accent.color.opacity(0.16)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true, alwaysGlass: true)
            .help(loc("Add to calendar", "Agregar al calendario"))

            Button {
                ai.dismissSuggestion(suggestion.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: max(8, size * 0.64), weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: btnSide, height: btnSide)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.06)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true, alwaysGlass: true)
            .help(loc("Dismiss suggestion", "Quitar sugerencia"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(state.palette.foreground.color.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            (suggestion.isPriority ? state.palette.warning.color : state.palette.accent.color).opacity(0.28),
                            style: StrokeStyle(lineWidth: 0.8, dash: [4, 3])
                        )
                )
        )
    }

    private func suggestionSubtitle(_ suggestion: AICalendarSuggestion) -> String {
        var parts: [String] = []
        if let date = AIAgentStore.parseSuggestionDate(suggestion.dateISO) {
            let fmt = Self.suggestionDateFormatter
            Self.refresh(fmt, spanish: "EEE d, HH:mm", english: "EEE d, h:mm a")
            fmt.timeZone = ClockModel.timeZone
            fmt.calendar = ClockModel.calendar
            parts.append(fmt.string(from: date))
        }
        let origin = suggestion.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = suggestion.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !origin.isEmpty && !reason.isEmpty {
            parts.append("\(origin) · \(reason)")
        } else if !reason.isEmpty {
            parts.append(reason)
        } else if !origin.isEmpty {
            parts.append(origin)
        }
        return parts.joined(separator: " — ")
    }

    private func shortDayLabel(_ date: Date) -> String {
        let fmt = Self.shortDayFormatter
        Self.refresh(fmt, spanish: "EEE d", english: "EEE d")
        fmt.calendar = ClockModel.calendar
        fmt.timeZone = ClockModel.timeZone
        return fmt.string(from: date)
    }

    private func highlightScheduleLine(_ event: AgendaEvent, compactTime: Bool) -> String {
        let rangeText: String
        if event.isAllDay {
            rangeText = loc("all day", "todo el día")
        } else if compactTime {
            rangeText = "\(Fmt.timeCompact(event.start))–\(Fmt.timeCompact(event.end))"
        } else {
            rangeText = "\(Fmt.time(event.start)) – \(Fmt.time(event.end))"
        }
        if event.isToday { return rangeText }
        if event.isTomorrow { return loc("tomorrow · \(rangeText)", "mañana · \(rangeText)") }
        return "\(shortDayLabel(event.start)) · \(rangeText)"
    }

    private func timeText(_ event: AgendaEvent, compactTime: Bool) -> String {
        let timePart = event.isAllDay ? loc("all day", "todo el día") : (compactTime ? Fmt.timeCompact(event.start) : Fmt.time(event.start))
        if event.isToday || event.isTomorrow {
            return timePart
        }
        return "\(shortDayLabel(event.start)) · \(timePart)"
    }

    private func highlight(_ event: AgendaEvent, now: Date, size: CGFloat, narrow: Bool, ultraNarrow: Bool) -> some View {
        let untilStart = event.start.timeIntervalSince(now)
        let badge: String? = event.isAllDay ? nil : (untilStart <= 0 ? loc("now", "ahora") : (untilStart < 3600 ? Fmt.countdown(untilStart) : nil))
        let barColor = event.isPriority
            ? state.palette.warning.color
            : (event.isAISuggestion ? state.palette.accent.color : event.calendarColor.color)
        let btnSide = max(16, size * 1.2)

        return HStack(spacing: size * (narrow ? 0.42 : 0.55)) {
            RoundedRectangle(cornerRadius: 2)
                .fill(barColor)
                .frame(width: narrow ? 3 : 4)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(event.displayTitle)
                        .font(Fonts.text(size * (narrow ? 1.08 : 1.18), weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
                        }

                    if !narrow {
                        if event.isPriority {
                            miniPill(loc("PRIORITY", "PRIORITARIO"), color: state.palette.warning.color, size: size * 0.54)
                        }
                        if event.isAISuggestion {
                            miniPill(loc("SUGGESTED", "SUGERENCIA"), color: state.palette.accent.color, size: size * 0.54)
                        } else if event.isAIAdded {
                            miniPill(loc("AI", "IA"), color: state.palette.accent.color, size: size * 0.54)
                        }
                    }

                    Spacer(minLength: 2)

                    if narrow {
                        highlightActionButtons(event, side: btnSide, iconSize: size)
                    }
                }

                HStack(spacing: 4) {
                    Text(highlightScheduleLine(event, compactTime: ultraNarrow))
                        .font(Fonts.mono(size * (narrow ? 0.82 : 0.86), weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                    if narrow {
                        if event.isPriority {
                            miniPill("!", color: state.palette.warning.color, size: size * 0.54)
                        }
                        if event.isAISuggestion {
                            miniPill("SUG", color: state.palette.accent.color, size: size * 0.54)
                        } else if event.isAIAdded {
                            miniPill(loc("AI", "IA"), color: state.palette.accent.color, size: size * 0.54)
                        }
                    }
                    if !event.alarmMinutesBefore.isEmpty {
                        Image(systemName: "bell.fill")
                            .font(.system(size: max(8, size * 0.6)))
                            .foregroundStyle(event.isPriority ? state.palette.warning.color : state.palette.muted.color)
                    }
                    if narrow, let badge {
                        Spacer(minLength: 2)
                        Text(badge)
                            .font(Fonts.mono(size * 0.78, weight: 600))
                            .foregroundStyle(state.palette.background.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(state.palette.accent.color))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !narrow {
                if let badge {
                    Text(badge)
                        .font(Fonts.mono(size * 0.9, weight: 600))
                        .foregroundStyle(state.palette.background.color)
                        .padding(.horizontal, size * 0.52)
                        .padding(.vertical, size * 0.22)
                        .background(Capsule().fill(state.palette.accent.color))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .modifier(BumpOnChange(trigger: untilStart <= 0))
                }
                highlightActionButtons(event, side: btnSide, iconSize: size)
            }
        }
        .padding(size * (narrow ? 0.45 : 0.55))
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: size * 0.8)
                .fill(event.isPriority ? state.palette.warning.color.opacity(0.10) : state.palette.foreground.color.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.8)
                .strokeBorder(
                    event.isAISuggestion
                        ? state.palette.accent.color.opacity(0.45)
                        : (event.isPriority ? state.palette.warning.color.opacity(0.32) : Color.clear),
                    style: event.isAISuggestion
                        ? StrokeStyle(lineWidth: 0.9, dash: [4, 3])
                        : StrokeStyle(lineWidth: 0.9)
                )
        )
    }

    @ViewBuilder
    private func highlightActionButtons(_ event: AgendaEvent, side: CGFloat, iconSize: CGFloat) -> some View {
        if event.isAISuggestion {
            Button {
                ai.approveCalendarSuggestion(event)
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: max(8.5, iconSize * 0.62), weight: .bold))
                    .foregroundStyle(state.palette.success.color)
                    .frame(width: side, height: side)
                    .background(Circle().fill(state.palette.success.color.opacity(0.16)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .help(loc("Confirm suggestion", "Confirmar sugerencia"))
        }

        if event.isAIAdded || event.isAISuggestion {
            Button {
                ai.removeCalendarEvent(event)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: max(8, iconSize * 0.58), weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
                    .frame(width: side, height: side)
                    .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .help(loc("Remove from calendar", "Quitar del calendario"))
        }
    }

    @ViewBuilder
    private func row(_ event: AgendaEvent, size: CGFloat, narrow: Bool, ultraNarrow: Bool) -> some View {
        let btnSide = max(15, size * 1.1)
        if narrow {
            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    rowIndicator(event, size: size)
                    Text(event.displayTitle)
                        .font(Fonts.text(size * 0.94, weight: event.isPriority ? 600 : 500))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
                        }
                    Spacer(minLength: 2)
                    highlightActionButtons(event, side: btnSide, iconSize: size * 0.92)
                }
                HStack(spacing: 4) {
                    Text(timeText(event, compactTime: ultraNarrow))
                        .font(Fonts.mono(size * 0.78, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if event.isPriority {
                        miniPill("!", color: state.palette.warning.color, size: size * 0.54)
                    }
                    if event.isAISuggestion {
                        miniPill("SUG", color: state.palette.accent.color, size: size * 0.54)
                    } else if event.isAIAdded {
                        miniPill(loc("AI", "IA"), color: state.palette.accent.color, size: size * 0.54)
                    }
                    if !event.alarmMinutesBefore.isEmpty {
                        Image(systemName: "bell.fill")
                            .font(.system(size: max(7.5, size * 0.54)))
                            .foregroundStyle(event.isPriority ? state.palette.warning.color : state.palette.muted.color)
                    }
                }
                .padding(.leading, size * 0.72)
                .contentShape(Rectangle())
                .onTapGesture {
                    DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(event.isPriority ? state.palette.warning.color.opacity(0.06) : Color.clear)
            )
        } else {
            HStack(spacing: size * 0.42) {
                HStack(spacing: size * 0.45) {
                    rowIndicator(event, size: size)
                    Text(timeText(event, compactTime: false))
                        .font(Fonts.mono(size * 0.82, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(event.displayTitle)
                        .font(Fonts.text(size * 0.95, weight: event.isPriority ? 600 : 500))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
                }

                if event.isPriority {
                    miniPill(loc("PRIO.", "PRIOR."), color: state.palette.warning.color, size: size * 0.54)
                }
                if event.isAISuggestion {
                    miniPill("SUG.", color: state.palette.accent.color, size: size * 0.54)
                } else if event.isAIAdded {
                    miniPill(loc("AI", "IA"), color: state.palette.accent.color, size: size * 0.54)
                }

                if !event.alarmMinutesBefore.isEmpty {
                    Image(systemName: "bell.fill")
                        .font(.system(size: max(8, size * 0.56)))
                        .foregroundStyle(event.isPriority ? state.palette.warning.color : state.palette.muted.color)
                }

                highlightActionButtons(event, side: max(18, size * 1.15), iconSize: size)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(event.isPriority ? state.palette.warning.color.opacity(0.06) : Color.clear)
            )
        }
    }

    @ViewBuilder
    private func rowIndicator(_ event: AgendaEvent, size: CGFloat) -> some View {
        if event.isAISuggestion {
            Image(systemName: "sparkles")
                .font(.system(size: max(8.5, size * 0.62), weight: .semibold))
                .foregroundStyle(event.isPriority ? state.palette.warning.color : state.palette.accent.color)
                .frame(width: size * 0.55)
        } else {
            Circle()
                .fill(event.isPriority ? state.palette.warning.color : event.calendarColor.color)
                .frame(width: size * 0.42, height: size * 0.42)
        }
    }

    private func miniPill(_ text: String, color: Color, size: CGFloat) -> some View {
        Text(text)
            .font(Fonts.mono(max(7.5, size), weight: 650))
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .lineLimit(1)
    }

    @ViewBuilder
    private func eventContextMenu(_ event: AgendaEvent) -> some View {
        Button(loc("View / Edit event…", "Ver / Editar evento…")) {
            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
        }
        Button(loc("Open Upcoming", "Abrir Próximos")) {
            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .agenda))
        }
        Button(loc("Day view", "Vista de Día")) {
            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .day))
        }
        Button(loc("Week view", "Vista de Semana")) {
            DetailOverlayStore.shared.open(.calendar(selectedEventID: event.id, mode: .week))
        }
        Divider()
        if event.isAISuggestion {
            Button(loc("Confirm suggestion", "Confirmar sugerencia")) {
                ai.approveCalendarSuggestion(event)
            }
        }
        Button(event.isPriority ? loc("Remove from Priority", "Quitar de Prioritarios") : loc("Mark as Priority", "Marcar como Prioritario")) {
            _ = planner.setEventPriority(id: event.id, isPriority: !event.isPriority)
        }
        Menu(loc("Quick move", "Mover rápido")) {
            Button("-30 min") { _ = planner.shiftEvent(id: event.id, byMinutes: -30) }
            Button("+30 min") { _ = planner.shiftEvent(id: event.id, byMinutes: 30) }
            Button(loc("+1 hour", "+1 hora")) { _ = planner.shiftEvent(id: event.id, byMinutes: 60) }
            Button(loc("Tomorrow", "Mañana")) {
                if let tomorrow = ClockModel.calendar.date(byAdding: .day, value: 1, to: event.start) {
                    _ = planner.moveEventToDay(id: event.id, day: tomorrow)
                }
            }
        }
        Divider()
        Button(loc("Remove event", "Quitar evento"), role: .destructive) {
            ai.removeCalendarEvent(event)
        }
    }
}
