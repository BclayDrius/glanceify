import SwiftUI
import AppKit
import EventKit

/// Apple Reminders as the to-do list: one click completes, right-click or a swipe to the left
/// deletes, and the global shortcut adds.
struct TodosWidget: View {
    let slot: SlotContext
    private var planner: PlannerStore { PlannerStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        WidgetFrame(
            title: loc("To-dos", "Pendientes"),
            trailing: planner.todos.isEmpty ? nil : (planner.priorityTodos.isEmpty ? String(planner.todos.count) : "!\(planner.priorityTodos.count) · \(planner.todos.count)"),
            compactTrailing: planner.todos.isEmpty ? nil : String(planner.todos.count),
            onExpand: { DetailOverlayStore.shared.open(.todos(selectedID: nil)) }
        ) { size in
            switch planner.reminderAccess {
            case .unknown:
                WidgetNotice(text: loc("Reading reminders…", "Leyendo recordatorios…"))
            case .notDetermined:
                ActionNotice(text: loc("Reminders access needed.", "Falta permiso para tus Recordatorios."), button: loc("Allow access", "Permitir acceso")) {
                    planner.requestAccess(for: .reminder)
                }
            case .denied:
                ActionNotice(text: loc("No access to Reminders.", "Sin acceso a Recordatorios."), button: loc("Open System Settings", "Abrir Ajustes del Sistema")) {
                    planner.requestAccess(for: .reminder)
                }
            case .granted:
                list(in: size)
            }
        }
    }

    private func list(in size: CGSize) -> some View {
        let scale = state.textScale
        let narrow = size.width < 260
        let wanted = min(planner.todos.count, state.config.widgets.todos.maxItems)
        let headerRows = planner.priorityTodos.isEmpty || planner.regularTodos.isEmpty ? 0 : 2
        let rowSize = WidgetLayout.fittedRowFont(
            in: size, scale: scale, rows: wanted, lineFactor: narrow ? 2.25 : 2.1,
            reserved: 1.6 + CGFloat(headerRows) * 1.15, widthFactor: 0.045, minSize: 10.5, maxSize: 15
        )
        let ultraNarrow = size.width < 200
        let singleRowHeight = rowSize * (narrow ? 2.25 : 2.1)
        let hint = HotKeyCenter.describe(state.config.hotkeys.addTodo)
        let footer = rowSize * 1.4
        let hasPriorities = !planner.priorityTodos.isEmpty
        let hasRegular = !planner.regularTodos.isEmpty
        let headerCount = (hasPriorities ? 1 : 0) + ((hasPriorities && hasRegular) ? 1 : 0)
        let availableHeight = max(singleRowHeight, size.height - footer - CGFloat(headerCount) * (rowSize * 1.15))
        // Room to spare (few items in a tall card): titles get a second line instead of
        // being cut while the card stays empty below.
        let twoLineHeight = rowSize * 4.0
        let titleLines = availableHeight >= twoLineHeight * CGFloat(max(wanted, 1)) ? 2 : 1
        let rowHeight = titleLines == 2 ? twoLineHeight : singleRowHeight
        let capacity = max(1, Int(availableHeight / rowHeight))
        let shown = Array(planner.todos.prefix(min(capacity, state.config.widgets.todos.maxItems)))
        let shownPriority = shown.filter(\.isPriority)
        let shownRegular = shown.filter { !$0.isPriority }
        let hidden = planner.todos.count - shown.count

        return VStack(alignment: .leading, spacing: 2) {
            if planner.todos.isEmpty {
                WidgetNotice(text: loc("Nothing to do.", "Nada pendiente."))
            }
            if !shownPriority.isEmpty {
                sectionHeader(loc("PRIORITY", "PRIORITARIOS"), color: state.palette.warning.color, size: rowSize * 0.66)
                ForEach(shownPriority) { item in
                    TodoRow(item: item, size: rowSize, narrow: narrow, ultraNarrow: ultraNarrow, titleLines: titleLines)
                        .frame(height: rowHeight - 2)
                        .liquidGlassHover(cornerRadius: 7)
                        .transition(.rowIn)
                }
            }
            if !shownRegular.isEmpty {
                if hasPriorities {
                    sectionHeader(loc("TO-DO", "PENDIENTES"), color: state.palette.muted.color, size: rowSize * 0.66)
                        .padding(.top, shownPriority.isEmpty ? 0 : 2)
                }
                ForEach(shownRegular) { item in
                    TodoRow(item: item, size: rowSize, narrow: narrow, ultraNarrow: ultraNarrow, titleLines: titleLines)
                        .frame(height: rowHeight - 2)
                        .liquidGlassHover(cornerRadius: 7)
                        .transition(.rowIn)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button {
                    AppActions.addTodo?()
                } label: {
                    Text(planner.lastError ?? (hidden > 0 ? loc("and \(hidden) more", "y \(hidden) más") : (hint.isEmpty ? loc("Add", "Añadir") : loc("\(hint) to add", "\(hint) para añadir"))))
                        .font(Fonts.text(rowSize * 0.8, weight: 500))
                        .foregroundStyle((planner.lastError == nil ? state.palette.muted : state.palette.danger).color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                if !planner.todos.isEmpty {
                    Button(size.width < 225 ? loc("View", "Ver") : loc("Edit / View", "Editar / Ver")) {
                        DetailOverlayStore.shared.open(.todos(selectedID: planner.todos.first?.id))
                    }
                    .font(Fonts.text(rowSize * 0.78, weight: 500))
                    .foregroundStyle(state.palette.accent.color)
                    .buttonStyle(.plain)
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            if planner.reminderAccess == .granted {
                DetailOverlayStore.shared.open(.todos(selectedID: nil))
            }
        }
        .animation(.easeOut(duration: 0.14), value: planner.todos.map(\.id))
    }

    private func sectionHeader(_ text: String, color: Color, size: CGFloat) -> some View {
        Text(text)
            .font(Fonts.mono(size, weight: 650))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.top, 1)
    }
}

private struct TodoRow: View {
    let item: TodoItem
    let size: CGFloat
    let narrow: Bool
    let ultraNarrow: Bool
    var titleLines = 1
    @State private var isRenaming = false
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool
    private var state: AppState { AppState.shared }

    var body: some View {
        let isAI = AIAgentStore.isIATagged(item.title)
        let displayTitle = AIAgentStore.cleanTodoTitle(item.title)
        let ringColor = item.isCompleted
            ? state.palette.success.color
            : (item.isPriority ? state.palette.warning.color : state.palette.accent.color)
        let notesText = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dueText = item.due.map { Fmt.due($0) }
        let narrowSubtext = [dueText, (notesText?.isEmpty == false ? notesText : nil)].compactMap { $0 }.joined(separator: " · ")

        HStack(spacing: size * (narrow ? 0.42 : 0.55)) {
            Button {
                PlannerStore.shared.toggleComplete(item.id)
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(ringColor, lineWidth: 1.5)
                        .frame(width: size * 1.1, height: size * 1.1)
                    if item.isCompleted {
                        Circle()
                            .fill(state.palette.success.color)
                            .frame(width: size * 0.66, height: size * 0.66)
                    }
                }
                .contentShape(Rectangle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .help(item.isCompleted ? loc("Mark as not done", "Marcar como pendiente") : loc("Complete", "Completar"))

            if isRenaming {
                TextField(loc("Title", "Título"), text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(Fonts.text(size, weight: 500))
                    .foregroundStyle(state.palette.foreground.color)
                    .focused($titleFocused)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 6).fill(state.palette.foreground.color.opacity(0.10)))
                    .onSubmit { commitInlineRename(isAI: isAI) }
                    .onExitCommand { isRenaming = false }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if !item.isCompleted && !item.isReviewed {
                            Circle()
                                .fill(item.isPriority ? state.palette.warning.color : state.palette.accent.color)
                                .frame(width: 5, height: 5)
                                .help(loc("Not yet reviewed", "Pendiente sin revisar"))
                        }
                        Text(displayTitle)
                            .font(Fonts.text(size, weight: item.isPriority ? 600 : 500))
                            .foregroundStyle(item.isCompleted ? state.palette.muted.color : state.palette.foreground.color)
                            .strikethrough(item.isCompleted)
                            .lineLimit(titleLines)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                    }
                    if narrow {
                        if !narrowSubtext.isEmpty {
                            Text(narrowSubtext)
                                .font(Fonts.text(size * 0.72, weight: 450))
                                .foregroundStyle((item.due.map { $0 < Date() } == true ? state.palette.warning : state.palette.muted).color)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    } else if let notesText, !notesText.isEmpty {
                        Text(notesText)
                            .font(Fonts.text(size * 0.72, weight: 450))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    PlannerStore.shared.markReviewed(item.id)
                    DetailOverlayStore.shared.open(.todos(selectedID: item.id))
                }
            }

            if item.isPriority && !isRenaming {
                Text(narrow ? (ultraNarrow ? "!" : "PRI") : loc("PRIORITY", "PRIORITARIO"))
                    .font(Fonts.mono(max(8, size * 0.56), weight: 650))
                    .foregroundStyle(state.palette.warning.color)
                    .padding(.horizontal, narrow ? 4 : 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(state.palette.warning.color.opacity(0.16)))
            }

            if isAI && !isRenaming {
                Text(loc("AI", "IA"))
                    .font(Fonts.mono(max(8, size * 0.6), weight: 600))
                    .foregroundStyle(state.palette.accent.color)
                    .padding(.horizontal, narrow ? 4 : 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(state.palette.accent.color.opacity(0.14)))
            }

            if !narrow, let dueText, let due = item.due, !isRenaming {
                Text(dueText)
                    .font(Fonts.mono(size * 0.76, weight: 500))
                    .foregroundStyle((due < Date() ? state.palette.warning : state.palette.muted).color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, narrow ? 2 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(item.isPriority && !item.isCompleted ? state.palette.warning.color.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .contextMenu {
            Button(loc("View details and notes…", "Ver detalles y descripción…")) {
                PlannerStore.shared.markReviewed(item.id)
                DetailOverlayStore.shared.open(.todos(selectedID: item.id))
            }
            Button(loc("Rename here", "Renombrar aquí")) {
                PlannerStore.shared.markReviewed(item.id)
                beginInlineRename(currentTitle: displayTitle)
            }
            Divider()
            Button(item.isPriority ? loc("Remove from Priority", "Quitar de Prioritarios") : loc("Mark as Priority", "Marcar como Prioritario")) {
                PlannerStore.shared.setPriority(item.id, isPriority: !item.isPriority)
                PlannerStore.shared.markReviewed(item.id)
            }
            if !PlannerStore.shared.priorityTodos.isEmpty {
                Button(loc("Clear all priorities", "Quitar prioridad a todos")) {
                    PlannerStore.shared.clearAllPriorities()
                }
            }
            if !item.isReviewed {
                Button(loc("Mark as reviewed", "Marcar como revisado")) {
                    PlannerStore.shared.markReviewed(item.id)
                }
            }
            Button(item.isCompleted ? loc("Mark as not done", "Marcar como pendiente") : loc("Complete", "Completar")) {
                PlannerStore.shared.toggleComplete(item.id)
            }
            Menu(loc("Change date", "Cambiar fecha")) {
                Button(loc("Today 6:00 PM", "Hoy 6:00 p. m.")) {
                    let due = ClockModel.calendar.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date()
                    PlannerStore.shared.updateTodoDue(id: item.id, due: due)
                }
                Button(loc("Tomorrow", "Mañana")) {
                    let tomorrow = ClockModel.calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                    let due = ClockModel.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
                    PlannerStore.shared.updateTodoDue(id: item.id, due: due)
                }
                Button(loc("Remove date", "Quitar fecha")) {
                    PlannerStore.shared.updateTodoDue(id: item.id, due: nil)
                }
            }
            Button(loc("Move up one", "Subir una posición")) {
                PlannerStore.shared.moveTodo(id: item.id, direction: -1)
            }
            Button(loc("Move down one", "Bajar una posición")) {
                PlannerStore.shared.moveTodo(id: item.id, direction: 1)
            }
            Button(loc("Move to top", "Subir al principio")) {
                PlannerStore.shared.moveTodoToTop(item.id)
            }
            Divider()
            Button(loc("Merge and review to-dos now", "Combinar y revisar pendientes ahora")) {
                AIAgentStore.shared.curateTodosNow()
            }
            Divider()
            Button(loc("Delete", "Borrar"), role: .destructive) {
                PlannerStore.shared.delete(item.id)
            }
        }
    }

    private func beginInlineRename(currentTitle: String) {
        draftTitle = currentTitle
        isRenaming = true
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0 is DashboardWindow })?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            titleFocused = true
        }
    }

    private func commitInlineRename(isAI: Bool) {
        let cleaned = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        isRenaming = false
        guard !cleaned.isEmpty else { return }
        let storedTitle = isAI ? "[IA] \(AIAgentStore.cleanTodoTitle(cleaned))" : AIAgentStore.cleanTodoTitle(cleaned)
        PlannerStore.shared.updateTodo(id: item.id, title: storedTitle, notes: item.notes, due: item.due, isPriority: item.isPriority)
    }
}
