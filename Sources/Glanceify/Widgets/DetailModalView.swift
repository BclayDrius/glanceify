import SwiftUI
import AppKit

/// Fullscreen Liquid Glass overlay shown whenever any widget or item is clicked for detail.
struct DetailModalOverlay: View {
    private var overlay: DetailOverlayStore { DetailOverlayStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        ZStack {
            if let route = overlay.activeRoute {
                Color.black.opacity(0.42)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { overlay.close() }
                    .transition(.opacity)

                DetailModalCard(route: route)
                    .padding(.horizontal, 36)
                    .padding(.vertical, 32)
                    .transition(
                        state.reducedMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .modifier(
                                    active: ZoomFromWidgetModifier(offset: overlay.sourceOffset, scale: 0.45, opacity: 0),
                                    identity: ZoomFromWidgetModifier(offset: .zero, scale: 1.0, opacity: 1)
                                ),
                                removal: .opacity.combined(with: .scale(scale: 0.94))
                            )
                    )
            }
        }
    }
}

private struct ZoomFromWidgetModifier: ViewModifier {
    let offset: CGSize
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .offset(offset)
            .opacity(opacity)
    }
}

private struct DetailModalCard: View {
    let route: DetailRoute
    private var overlay: DetailOverlayStore { DetailOverlayStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let dimensions = modalSize(for: route)
        VStack(spacing: 0) {
            modalHeader
            Rectangle()
                .fill(state.palette.line.color)
                .frame(height: 1)
            modalBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: dimensions.width, maxHeight: dimensions.height)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        // System Liquid Glass (edge light and shadow included), tinted dark enough for long text.
        .glassEffect(
            (state.config.appearance.glass.isClear ? Glass.clear : .regular).tint(state.palette.surface.color.opacity(0.72)),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    private func modalSize(for route: DetailRoute) -> (width: CGFloat, height: CGFloat) {
        switch route {
        case .clock: return (780, 600)
        case .fanControl: return (660, 520)
        case .peripherals: return (1020, 690)
        case .media: return (760, 540)
        case .agents: return (780, 560)
        case .todos: return (920, 620)
        case .calendar: return (1080, 680)
        case .mail: return (900, 640)
        case .messages: return (960, 650)
        case .activityMonitor: return (960, 650)
        }
    }

    private var headerMeta: (title: String, icon: String, subtitle: String) {
        switch route {
        case .clock: return (loc("AI Briefing & Focus", "Informe de IA & Enfoque"), "sparkles", ClockModel.shared.dateLine)
        case .todos:
            let prioCount = PlannerStore.shared.priorityTodos.count
            let totalCount = PlannerStore.shared.todos.count
            let sub = prioCount > 0 ? loc("\(prioCount) priority · \(totalCount) to-dos", "\(prioCount) prioritarios · \(totalCount) pendientes") : loc("\(totalCount) to-dos", "\(totalCount) pendientes")
            return (loc("To-dos", "Pendientes"), "checklist", sub)
        case .calendar:
            let total = PlannerStore.shared.events.count
            let sugCount = PlannerStore.shared.aiSuggestionEvents.count
            let prioCount = PlannerStore.shared.priorityEvents.count
            var parts: [String] = []
            if sugCount > 0 { parts.append(loc("\(sugCount) AI suggestion\(sugCount == 1 ? "" : "s")", "\(sugCount) sugerencia\(sugCount == 1 ? "" : "s") IA")) }
            if prioCount > 0 { parts.append(loc("\(prioCount) priority", "\(prioCount) prioritario\(prioCount == 1 ? "" : "s")")) }
            if total > 0 { parts.append(loc("\(total) upcoming", "\(total) próximo\(total == 1 ? "" : "s")")) }
            let sub = parts.isEmpty ? loc("Upcoming, day and week · quick controls", "Próximos, día y semana · controles rápidos") : parts.joined(separator: " · ")
            return (loc("Calendar", "Calendario"), "calendar", sub)
        case .mail: return (loc("Mail", "Correos"), "envelope.fill", loc("\(MailStore.shared.unreadTotal) unread", "\(MailStore.shared.unreadTotal) sin leer"))
        case .messages: return (loc("Messages", "Mensajes"), "bubble.left.and.bubble.right.fill", loc("\(MessagesStore.shared.unreadCount()) unread", "\(MessagesStore.shared.unreadCount()) sin leer"))
        case .activityMonitor: return (loc("Activity Monitor", "Monitor de Actividades"), "waveform.path.ecg", loc("Processes, resources and sensors", "Procesos, recursos y sensores"))
        case .fanControl: return (loc("Fans", "Ventiladores"), "wind", loc("SMC control by RPM and thermal curve", "Control SMC por RPM y curva térmica"))
        case .peripherals:
            let store = PeripheralsStore.shared
            let total = store.devices.count
            let off = store.offCount
            let sub = off > 0
                ? loc("\(total) devices · \(off) off", "\(total) dispositivos · \(off) apagados")
                : loc("\(total) devices · ports, lights and audio", "\(total) dispositivos · puertos, luces y audio")
            return (loc("Peripherals", "Periféricos"), "cable.connector", sub)
        case .agents:
            let count = AIActivityStore.shared.items.count
            let active = AIActivityStore.shared.items.filter { $0.state == .working || $0.state == .waiting }.count
            let subtitle = active > 0 ? loc("\(active) active · \(count) found", "\(active) activos · \(count) detectados") : loc("\(count) sessions", "\(count) sesiones")
            return (loc("AI Agents", "Agentes de IA"), "sparkles", subtitle)
        case .media: return (loc("Media", "Multimedia"), "music.note", loc("\(MediaStore.shared.items.count) active", "\(MediaStore.shared.items.count) activos"))
        }
    }

    private var modalHeader: some View {
        let meta = headerMeta
        return HStack(spacing: 12) {
            Image(systemName: meta.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(state.palette.accent.color)
                .frame(width: 30, height: 30)
                .background(Circle().fill(state.palette.accent.color.opacity(0.16)))

            VStack(alignment: .leading, spacing: 1) {
                Text(meta.title.uppercased())
                    .font(Fonts.mono(13, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                Text(meta.subtitle)
                    .font(Fonts.text(12, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }

            Spacer(minLength: 8)

            Button {
                overlay.close()
            } label: {
                HStack(spacing: 5) {
                    Text("Esc")
                        .font(Fonts.mono(10.5, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(state.palette.foreground.color)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(isCapsule: true, alwaysGlass: true)
            .help(loc("Close (Esc)", "Cerrar (Esc)"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var modalBody: some View {
        switch route {
        case .clock:
            ClockDetailView()
        case .todos(let selectedID):
            TodosDetailView(initialSelectedID: selectedID)
        case .calendar(let selectedEventID, let mode):
            CalendarDetailView(initialEventID: selectedEventID, initialMode: mode)
        case .mail(let selectedID):
            MailDetailView(initialSelectedID: selectedID)
        case .messages(let selectedID):
            MessagesDetailView(initialSelectedID: selectedID)
        case .activityMonitor(let tab):
            ActivityMonitorDetailView(initialTab: tab)
        case .fanControl:
            FanControlDetailView()
        case .peripherals:
            PeripheralsDetailView()
        case .agents(let selectedID):
            AgentsDetailView(initialSelectedID: selectedID)
        case .media(let selectedID):
            MediaDetailView(initialSelectedID: selectedID)
        }
    }
}
