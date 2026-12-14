import SwiftUI

// MARK: - Agentes de IA Ampliado

struct AgentsDetailView: View {
    let initialSelectedID: String?
    private var store: AIActivityStore { AIActivityStore.shared }
    private var state: AppState { AppState.shared }
    @State private var filter: FilterState = .all

    enum FilterState: String, CaseIterable, Identifiable {
        case all = "Todos"
        case active = "En curso"
        case waiting = "Te esperan"
        case idle = "En reposo"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return loc("All", "Todos")
            case .active: return loc("Running", "En curso")
            case .waiting: return loc("Waiting", "Te esperan")
            case .idle: return loc("Idle", "En reposo")
            }
        }
    }

    var body: some View {
        let now = ClockModel.shared.now
        let items = filteredItems

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Filter bar & summary counts
                filterBar

                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 28))
                            .foregroundStyle(state.palette.muted.color.opacity(0.6))
                        Text(loc("No agents in this category.", "No hay agentes en esta categoría."))
                            .font(Fonts.text(14, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                }

                ForEach(items) { item in
                    agentCard(item, now: now)
                }
            }
            .padding(20)
        }
    }

    private var filteredItems: [AIAgentItem] {
        switch filter {
        case .all:
            return store.items
        case .active:
            return store.items.filter { $0.state == .working }
        case .waiting:
            return store.items.filter { $0.state == .waiting }
        case .idle:
            return store.items.filter { $0.state == .idle || $0.state == .finished }
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            ForEach(FilterState.allCases) { f in
                let count: Int = {
                    switch f {
                    case .all: return store.items.count
                    case .active: return store.items.filter { $0.state == .working }.count
                    case .waiting: return store.items.filter { $0.state == .waiting }.count
                    case .idle: return store.items.filter { $0.state == .idle || $0.state == .finished }.count
                    }
                }()

                Button {
                    filter = f
                } label: {
                    HStack(spacing: 5) {
                        Text(f.title)
                            .font(Fonts.text(12, weight: filter == f ? 650 : 500))
                        Text("\(count)")
                            .font(Fonts.mono(11, weight: 600))
                            .opacity(filter == f ? 1 : 0.7)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(filter == f ? state.palette.accent.color.opacity(0.2) : state.palette.foreground.color.opacity(0.06))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(filter == f ? state.palette.accent.color.opacity(0.6) : Color.clear, lineWidth: 1)
                    )
                    .foregroundStyle(filter == f ? state.palette.foreground.color : state.palette.muted.color)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private func agentCard(_ item: AIAgentItem, now: Date) -> some View {
        let isSelected = item.id == initialSelectedID
        let waiting = item.state == .waiting

        return VStack(alignment: .leading, spacing: 10) {
            // Header: Source icon, Origin badge, Context, PID, State, Time
            HStack(alignment: .center, spacing: 10) {
                // Source Icon with badge
                ZStack {
                    Circle()
                        .fill(color(for: item.state).opacity(waiting ? 0.25 : 0.12))
                        .frame(width: 30, height: 30)

                    Image(systemName: item.source.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(color(for: item.state))
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.origin)
                            .font(Fonts.mono(12, weight: 650))
                            .foregroundStyle(state.palette.foreground.color)

                        if let context = item.context, !context.isEmpty {
                            Text("· \(context)")
                                .font(Fonts.mono(11, weight: 500))
                                .foregroundStyle(state.palette.muted.color)
                        }

                        if let pid = item.pid {
                            Text("PID \(pid)")
                                .font(Fonts.mono(10, weight: 500))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 4).fill(state.palette.foreground.color.opacity(0.06)))
                                .foregroundStyle(state.palette.muted.color)
                        }
                    }
                }

                Spacer()

                // State Pill
                statusBadge(item)

                Text(Fmt.ago(item.since, now: now))
                    .font(Fonts.mono(11, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }

            // General Purpose Title
            Text(item.title)
                .font(Fonts.text(15, weight: 700))
                .foregroundStyle(state.palette.foreground.color)
                .fixedSize(horizontal: false, vertical: true)

            // Current Activity Highlight (Live Task)
            if let activity = item.activity, !activity.isEmpty {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: item.state == .working ? "bolt.fill" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(item.state == .working ? state.palette.accent.color : state.palette.muted.color)
                        .padding(.top, 2)

                    Text(activity)
                        .font(Fonts.text(13, weight: 500))
                        .foregroundStyle(state.palette.foreground.color.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(item.state == .working ? state.palette.accent.color.opacity(0.10) : state.palette.foreground.color.opacity(0.04))
                )
            }

            // Task List / Checklist / Sub-steps if available
            if !item.tasks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(item.tasks.prefix(6).enumerated()), id: \.offset) { _, task in
                        taskRow(task)
                    }
                    if item.tasks.count > 6 {
                        Text(loc("+ \(item.tasks.count - 6) more task\(item.tasks.count == 7 ? "" : "s")", "+ \(item.tasks.count - 6) tareas más"))
                            .font(Fonts.mono(11, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .padding(.leading, 18)
                    }
                }
                .padding(.top, 2)
            }

            // Callout for waiting prompt/permission
            if let waitingFor = item.waitingFor {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(state.palette.warning.color)
                    Text(loc("Needs attention: \(waitingFor)", "Requiere atención: \(waitingFor)"))
                        .font(Fonts.text(12, weight: 600))
                        .foregroundStyle(state.palette.warning.color)
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? state.palette.accent.color.opacity(0.14) : state.palette.foreground.color.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    waiting ? state.palette.warning.color.opacity(0.6) :
                    isSelected ? state.palette.accent.color.opacity(0.6) :
                    Color.clear,
                    lineWidth: 1.5
                )
        )
    }

    private func taskRow(_ task: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if task.hasPrefix("✓") {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(state.palette.success.color)
                Text(task.dropFirst(2))
                    .font(Fonts.text(12, weight: 450))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
            } else if task.hasPrefix("▸") {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(state.palette.accent.color)
                Text(task.dropFirst(2))
                    .font(Fonts.text(12, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
            } else if task.hasPrefix("○") {
                Image(systemName: "circle")
                    .font(.system(size: 10))
                    .foregroundStyle(state.palette.muted.color)
                Text(task.dropFirst(2))
                    .font(Fonts.text(12, weight: 450))
                    .foregroundStyle(state.palette.muted.color.opacity(0.85))
                    .lineLimit(1)
            } else {
                Circle()
                    .fill(state.palette.muted.color.opacity(0.5))
                    .frame(width: 4, height: 4)
                    .padding(.leading, 3)
                Text(task)
                    .font(Fonts.text(12, weight: 500))
                    .foregroundStyle(state.palette.foreground.color.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    private func statusBadge(_ item: AIAgentItem) -> some View {
        let (text, badgeColor): (String, Color) = {
            switch item.state {
            case .waiting: return (item.waitingFor ?? loc("waiting", "espera"), state.palette.warning.color)
            case .working: return (loc("running", "en curso"), state.palette.accent.color)
            case .finished: return (loc("done", "listo"), state.palette.success.color)
            case .idle: return (loc("idle", "en reposo"), state.palette.muted.color)
            }
        }()

        return HStack(spacing: 4) {
            Circle()
                .fill(badgeColor)
                .frame(width: 6, height: 6)
            Text(text)
                .font(Fonts.text(11, weight: 600))
                .foregroundStyle(badgeColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(badgeColor.opacity(0.12)))
    }

    private func color(for agentState: AgentState) -> Color {
        switch agentState {
        case .waiting: return state.palette.warning.color
        case .working: return state.palette.accent.color
        case .finished: return state.palette.success.color
        case .idle: return state.palette.muted.color
        }
    }
}
