import SwiftUI
import AppKit

// MARK: - 2. Pendientes Ampliado

struct TodosDetailView: View {
    let initialSelectedID: String?
    private var planner: PlannerStore { PlannerStore.shared }
    private var ai: AIAgentStore { AIAgentStore.shared }
    private var state: AppState { AppState.shared }

    @State private var selectedID: String?
    @State private var newTitle = ""
    @State private var editTitle = ""
    @State private var editNotes = ""
    @State private var editHasDue = false
    @State private var editDue = Date()
    @State private var editIsPriority = false
    @State private var showCompleted = true

    private var allItems: [TodoItem] {
        planner.todos + (showCompleted ? planner.completedTodos : [])
    }

    private var selectedItem: TodoItem? {
        allItems.first(where: { $0.id == selectedID }) ?? planner.todos.first
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left list column
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField(loc("New to-do…", "Nuevo pendiente…"), text: $newTitle)
                        .textFieldStyle(.plain)
                        .font(Fonts.text(13.5, weight: 500))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(state.palette.foreground.color.opacity(0.08)))
                        .onSubmit { createNewTodo() }

                    Button {
                        createNewTodo()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(state.palette.background.color)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(state.palette.accent.color))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 8) {
                    Button {
                        ai.curateTodosNow()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                            Text(ai.isCuratingTodos ? loc("Reviewing…", "Revisando…") : loc("Review and merge", "Revisar y combinar"))
                                .font(Fonts.text(11.5, weight: 600))
                        }
                        .foregroundStyle(state.palette.accent.color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(state.palette.accent.color.opacity(0.14)))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    .disabled(ai.isCuratingTodos)

                    if !planner.priorityTodos.isEmpty {
                        Button {
                            planner.clearAllPriorities()
                        } label: {
                            Text(loc("Clear priority (\(planner.priorityTodos.count))", "Quitar prioridad (\(planner.priorityTodos.count))"))
                                .font(Fonts.text(11.5, weight: 600))
                                .foregroundStyle(state.palette.warning.color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(state.palette.warning.color.opacity(0.14)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                        .help(loc("Set all priority to-dos back to normal", "Restaurar todos los pendientes prioritarios a normales"))
                    }

                    Spacer(minLength: 4)
                    if let note = ai.lastCurationNote, !note.isEmpty {
                        Text(note)
                            .font(Fonts.text(11, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if planner.todos.isEmpty {
                            Text(loc("No active to-dos.", "No hay pendientes activos."))
                                .font(Fonts.text(13, weight: 500))
                                .foregroundStyle(state.palette.muted.color)
                                .padding(.vertical, 12)
                        }

                        if !planner.priorityTodos.isEmpty {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(loc("PRIORITY (\(planner.priorityTodos.count))", "PRIORITARIOS (\(planner.priorityTodos.count))"))
                                    .font(Fonts.mono(10.5, weight: 650))
                            }
                            .foregroundStyle(state.palette.warning.color)
                            .padding(.top, 2)
                            .padding(.bottom, 1)

                            ForEach(planner.priorityTodos) { item in
                                todoListRow(item)
                                    .draggable(item.id)
                                    .dropDestination(for: String.self) { droppedIDs, _ in
                                        guard let dragged = droppedIDs.first else { return false }
                                        planner.reorderTodo(draggingID: dragged, targetID: item.id)
                                        return true
                                    }
                            }
                        }

                        if !planner.regularTodos.isEmpty {
                            if !planner.priorityTodos.isEmpty {
                                Text(loc("TO-DO (\(planner.regularTodos.count))", "PENDIENTES (\(planner.regularTodos.count))"))
                                    .font(Fonts.mono(10.5, weight: 600))
                                    .foregroundStyle(state.palette.muted.color)
                                    .padding(.top, 8)
                                    .padding(.bottom, 1)
                            }
                            ForEach(planner.regularTodos) { item in
                                todoListRow(item)
                                    .draggable(item.id)
                                    .dropDestination(for: String.self) { droppedIDs, _ in
                                        guard let dragged = droppedIDs.first else { return false }
                                        planner.reorderTodo(draggingID: dragged, targetID: item.id)
                                        return true
                                    }
                            }
                        }

                        if !planner.completedTodos.isEmpty {
                            Button {
                                showCompleted.toggle()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: showCompleted ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(loc("RECENTLY COMPLETED (\(planner.completedTodos.count))", "COMPLETADOS RECIENTES (\(planner.completedTodos.count))"))
                                        .font(Fonts.mono(10.5, weight: 600))
                                }
                                .foregroundStyle(state.palette.muted.color)
                                .padding(.top, 10)
                            }
                            .buttonStyle(.plain)

                            if showCompleted {
                                ForEach(planner.completedTodos) { item in
                                    todoListRow(item)
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: 420)

            Rectangle()
                .fill(state.palette.line.color)
                .frame(width: 1)

            // Right detail / editor column
            VStack(alignment: .leading, spacing: 14) {
                if let current = selectedItem {
                    let isAI = AIAgentStore.isIATagged(current.title)
                    HStack(spacing: 10) {
                        Button {
                            planner.toggleComplete(current.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: current.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(current.isCompleted ? loc("Done", "Completado") : loc("To do", "Pendiente"))
                                    .font(Fonts.text(12.5, weight: 600))
                            }
                            .foregroundStyle(current.isCompleted ? state.palette.success.color : state.palette.accent.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))

                        Button {
                            let next = !current.isPriority
                            editIsPriority = next
                            planner.setPriority(current.id, isPriority: next)
                            planner.markReviewed(current.id)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: current.isPriority ? "exclamationmark.circle.fill" : "exclamationmark.circle")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(loc("Priority", "Prioritario"))
                                    .font(Fonts.text(12.5, weight: 600))
                            }
                            .foregroundStyle(current.isPriority ? state.palette.warning.color : state.palette.muted.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill((current.isPriority ? state.palette.warning.color : state.palette.foreground.color).opacity(current.isPriority ? 0.16 : 0.08)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))

                        if !current.isCompleted {
                            if current.isReviewed {
                                Label(loc("Reviewed", "Revisado"), systemImage: "checkmark.seal")
                                    .font(Fonts.mono(10.5, weight: 500))
                                    .foregroundStyle(state.palette.muted.color)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(state.palette.foreground.color.opacity(0.06)))
                            } else {
                                Button {
                                    planner.markReviewed(current.id)
                                } label: {
                                    Label(loc("Not reviewed", "Sin revisar"), systemImage: "circle.fill")
                                        .font(Fonts.mono(10.5, weight: 600))
                                        .foregroundStyle(state.palette.accent.color)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(state.palette.accent.color.opacity(0.12)))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                                .help(loc("Mark as reviewed", "Marcar como revisado"))
                            }
                        }

                        if isAI {
                            Label(loc("AI", "IA"), systemImage: "sparkles")
                                .font(Fonts.mono(11, weight: 600))
                                .foregroundStyle(state.palette.accent.color)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(state.palette.accent.color.opacity(0.14)))
                        }
                        Spacer()
                        Button(role: .destructive) {
                            let toDelete = current.id
                            planner.delete(toDelete)
                            selectedID = planner.todos.first(where: { $0.id != toDelete })?.id
                        } label: {
                            Label(loc("Delete", "Borrar"), systemImage: "trash")
                                .font(Fonts.text(12, weight: 600))
                                .foregroundStyle(state.palette.danger.color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(state.palette.danger.color.opacity(0.14)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        WidgetLabel(text: loc("Title", "Título"), size: 10.5)
                        TextField(loc("To-do title", "Título del pendiente"), text: $editTitle, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Fonts.text(16, weight: 600))
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.07)))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        WidgetLabel(text: loc("Description / Notes", "Descripción / Notas"), size: 10.5)
                        TextEditor(text: $editNotes)
                            .scrollContentBackground(.hidden)
                            .font(Fonts.text(13.5, weight: 450))
                            .foregroundStyle(state.palette.foreground.color)
                            .padding(8)
                            .frame(minHeight: 140, maxHeight: 200)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.07)))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        WidgetLabel(text: loc("Due date", "Fecha límite"), size: 10.5)
                        HStack(spacing: 8) {
                            Toggle(loc("Set a date", "Programar fecha"), isOn: $editHasDue)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Fonts.text(12.5, weight: 500))
                            if editHasDue {
                                DatePicker("", selection: $editDue, displayedComponents: [.date, .hourAndMinute])
                                    .labelsHidden()
                            }
                            Spacer()
                            Button(loc("Today 6pm", "Hoy 6pm")) {
                                editHasDue = true
                                editDue = ClockModel.calendar.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date()
                            }
                            .buttonStyle(.plain)
                            .font(Fonts.text(12, weight: 500))
                            .foregroundStyle(state.palette.accent.color)
                            Button(loc("Tomorrow", "Mañana")) {
                                editHasDue = true
                                let cal = ClockModel.calendar
                                let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                                editDue = cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
                            }
                            .buttonStyle(.plain)
                            .font(Fonts.text(12, weight: 500))
                            .foregroundStyle(state.palette.accent.color)
                        }
                    }

                    Spacer()

                    HStack {
                        if let due = current.due {
                            Text(loc("Current: \(Fmt.due(due))", "Actual: \(Fmt.due(due))"))
                                .font(Fonts.mono(11.5, weight: 500))
                                .foregroundStyle(state.palette.muted.color)
                        }
                        Spacer()
                        Button {
                            let clean = AIAgentStore.cleanTodoTitle(editTitle)
                            let storedTitle = isAI ? "[IA] \(clean)" : clean
                            planner.updateTodo(
                                id: current.id,
                                title: storedTitle,
                                notes: editNotes,
                                due: editHasDue ? editDue : nil,
                                isPriority: editIsPriority
                            )
                        } label: {
                            Text(loc("Save changes", "Guardar cambios"))
                                .font(Fonts.text(13, weight: 600))
                                .foregroundStyle(state.palette.background.color)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(state.palette.accent.color))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleSM))
                    }
                } else {
                    Text(loc("Select or create a to-do to see its full description.", "Selecciona o crea un pendiente para ver su descripción completa."))
                        .font(Fonts.text(14, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear {
            let startID = initialSelectedID ?? planner.todos.first?.id
            selectTodo(id: startID, markReviewed: initialSelectedID != nil)
        }
        .onChange(of: selectedID) { _, nextID in
            syncEditor(for: nextID)
        }
    }

    private func todoListRow(_ item: TodoItem) -> some View {
        let isSelected = (selectedItem?.id == item.id)
        let isAI = AIAgentStore.isIATagged(item.title)
        let title = AIAgentStore.cleanTodoTitle(item.title)
        let ringColor = item.isCompleted
            ? state.palette.success.color
            : (item.isPriority ? state.palette.warning.color : state.palette.accent.color)

        return HStack(spacing: 8) {
            Button {
                planner.toggleComplete(item.id)
            } label: {
                ZStack {
                    Circle()
                        .strokeBorder(ringColor, lineWidth: 1.6)
                        .frame(width: 17, height: 17)
                    if item.isCompleted {
                        Circle()
                            .fill(state.palette.success.color)
                            .frame(width: 11, height: 11)
                    }
                }
                .contentShape(Rectangle().inset(by: -5))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if !item.isCompleted && !item.isReviewed {
                        Circle()
                            .fill(item.isPriority ? state.palette.warning.color : state.palette.accent.color)
                            .frame(width: 6, height: 6)
                    }
                    Text(title)
                        .font(Fonts.text(13.5, weight: item.isPriority ? 600 : 500))
                        .foregroundStyle(item.isCompleted ? state.palette.muted.color : state.palette.foreground.color)
                        .strikethrough(item.isCompleted)
                        .lineLimit(2)
                    if item.isPriority {
                        Text(loc("PRIORITY", "PRIORITARIO"))
                            .font(Fonts.mono(9, weight: 650))
                            .foregroundStyle(state.palette.warning.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(state.palette.warning.color.opacity(0.16)))
                    }
                    if isAI {
                        Text(loc("AI", "IA"))
                            .font(Fonts.mono(9.5, weight: 600))
                            .foregroundStyle(state.palette.accent.color)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(state.palette.accent.color.opacity(0.14)))
                    }
                }
                if let notes = item.notes, !notes.isEmpty {
                    Text(notes)
                        .font(Fonts.text(11.5, weight: 450))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let due = item.due {
                Text(Fmt.due(due))
                    .font(Fonts.mono(10.5, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isSelected
                    ? state.palette.accent.color.opacity(0.18)
                    : (item.isPriority && !item.isCompleted ? state.palette.warning.color.opacity(0.08) : state.palette.foreground.color.opacity(0.04))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected
                    ? state.palette.accent.color.opacity(0.65)
                    : (item.isPriority && !item.isCompleted ? state.palette.warning.color.opacity(0.32) : Color.clear),
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { selectTodo(id: item.id, markReviewed: true) }
        .liquidGlassHover(cornerRadius: 10)
    }

    private func createNewTodo() {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if planner.addTodo(trimmed) {
            newTitle = ""
        }
    }

    private func selectTodo(id: String?, markReviewed: Bool) {
        selectedID = id
        if markReviewed, let id {
            planner.markReviewed(id)
        }
        syncEditor(for: id)
    }

    private func syncEditor(for id: String?) {
        guard let item = allItems.first(where: { $0.id == id }) ?? planner.todos.first else {
            editTitle = ""
            editNotes = ""
            editHasDue = false
            editIsPriority = false
            return
        }
        editTitle = AIAgentStore.cleanTodoTitle(item.title)
        editNotes = item.notes ?? ""
        editIsPriority = item.isPriority
        if let due = item.due {
            editHasDue = true
            editDue = due
        } else {
            editHasDue = false
            editDue = Date().addingTimeInterval(3600)
        }
    }
}
