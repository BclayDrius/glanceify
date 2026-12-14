import SwiftUI

/// Widget showing all AI agent sessions currently active or open on this Mac:
/// Antigravity, Claude Code, Studio Director, AutoPublish, Voice Studio, Gemini, ChatGPT, etc.
/// Shows the general purpose (title) of the session and a live summary of what tasks it is performing.
struct AgentsWidget: View {
    let slot: SlotContext
    private var store: AIActivityStore { AIActivityStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let now = ClockModel.shared.now
        let waiting = store.items.filter { $0.state == .waiting }.count
        let working = store.items.filter { $0.state == .working }.count

        let trailingText: String? = {
            if waiting > 0 {
                return loc("\(waiting) waiting on you", "\(waiting) te espera\(waiting == 1 ? "" : "n")")
            } else if working > 0 {
                return loc("\(working) running", "\(working) en curso")
            } else if !store.items.isEmpty {
                return loc("\(store.items.count) active", "\(store.items.count) activos")
            }
            return nil
        }()

        let compactTrailingText: String? = {
            if waiting > 0 { return "!\(waiting)" }
            if working > 0 { return "\(working)" }
            if !store.items.isEmpty { return "\(store.items.count)" }
            return nil
        }()

        WidgetFrame(
            title: loc("AI Agents", "Agentes de IA"),
            trailing: trailingText,
            compactTrailing: compactTrailingText,
            onExpand: { DetailOverlayStore.shared.open(.agents(selectedID: nil)) }
        ) { size in
            if store.items.isEmpty {
                WidgetNotice(text: loc("No AI agents detected right now.", "No se detectaron agentes de IA en este momento."))
            } else {
                list(in: size, now: now)
            }
        }
    }

    private func duration(_ seconds: Double, compact: Bool) -> String {
        let minutes = Int(max(0, seconds) / 60)
        if minutes < 1 { return loc("now", "ahora") }
        if minutes < 60 { return compact ? "\(minutes)m" : "\(minutes)\u{00A0}min" }
        if minutes < 1440 {
            let h = minutes / 60
            let m = minutes % 60
            return compact ? "\(h)h\(m)m" : "\(h)\u{00A0}h \(m)\u{00A0}min"
        }
        return compact ? "\(minutes / 1440)d" : "\(minutes / 1440)\u{00A0}d"
    }

    private func list(in size: CGSize, now: Date) -> some View {
        let scale = state.textScale
        let narrow = size.width < 290

        // Show active/waiting sessions first, then recent finished/idle sessions
        let recent = store.items.filter {
            $0.state == .waiting || $0.state == .working || now.timeIntervalSince($0.since) < 7200 || $0.state == .idle
        }
        let rowSize = WidgetLayout.fittedRowFont(
            in: size, scale: scale, rows: recent.count, lineFactor: 3.15,
            reserved: 1.6, widthFactor: 0.042, minSize: 10.5, maxSize: 15
        )
        let rowHeight = min(rowSize * 2.95, max(32, size.height - rowSize * 1.4))
        let capacity = max(1, Int((size.height - rowSize * 1.35) / (rowHeight + 4)))
        let shown = Array(recent.prefix(capacity))
        let others = store.items.count - shown.count

        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { item in
                row(item, now: now, size: rowSize, narrow: narrow)
                    .frame(height: rowHeight)
                    .transition(.rowIn)
            }
            if shown.isEmpty {
                WidgetNotice(text: loc("Nothing running.", "Nada en curso."))
            }
            Spacer(minLength: 0)
            if others > 0 {
                Text(narrow ? loc("+\(others) in background", "+\(others) en segundo plano") : loc("\(others) more in background", "\(others) más en segundo plano"))
                    .font(Fonts.text(rowSize * 0.8, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.agents(selectedID: nil))
        }
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: store.items)
    }

    private func label(for item: AIAgentItem) -> (text: String, color: RGBA) {
        switch item.state {
        case .waiting:
            let reason = item.waitingFor ?? loc("waiting on you", "te espera")
            return (reason, state.palette.warning)
        case .working:
            return (loc("working", "trabajando"), state.palette.accent)
        case .finished:
            return (loc("done", "listo"), state.palette.success)
        case .idle:
            return (loc("idle", "en reposo"), state.palette.muted)
        }
    }

    private func row(_ item: AIAgentItem, now: Date, size: CGFloat, narrow: Bool) -> some View {
        let status = label(for: item)
        let waiting = item.state == .waiting
        let subtitleText: String = {
            if let activity = item.activity, !activity.isEmpty {
                return activity
            }
            if let firstTask = item.tasks.first {
                return firstTask
            }
            if let context = item.context {
                return context
            }
            return item.origin
        }()

        return HStack(spacing: size * (narrow ? 0.45 : 0.6)) {
            ZStack {
                Circle()
                    .fill(status.color.color.opacity(waiting ? 0.25 : 0.12))
                    .frame(width: size * 1.4, height: size * 1.4)

                Image(systemName: item.source.symbol)
                    .font(.system(size: size * 0.82, weight: .semibold))
                    .foregroundStyle(status.color.color)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: size * 0.3) {
                    Text(item.title)
                        .font(Fonts.text(size, weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    if !narrow {
                        Text("· \(item.origin)")
                            .font(Fonts.text(size * 0.78, weight: 500))
                            .foregroundStyle(state.palette.muted.color.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 4)

                    if !narrow {
                        statusText(status, item: item, size: size)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(subtitleText)
                        .font(Fonts.text(size * 0.8, weight: 500))
                        .foregroundStyle(item.state == .working ? state.palette.foreground.color.opacity(0.85) : state.palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    Spacer(minLength: 4)

                    if narrow {
                        statusText(status, item: item, size: size * 0.88)
                    }

                    Text(duration(now.timeIntervalSince(item.since), compact: narrow))
                        .font(Fonts.mono(size * 0.78, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, size * (narrow ? 0.42 : 0.55))
        .padding(.vertical, size * 0.18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: size * 0.75)
                .fill(waiting ? state.palette.warning.color.opacity(0.16) : state.palette.foreground.color.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.75)
                .strokeBorder(state.palette.warning.color.opacity(waiting ? 0.7 : 0), lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .liquidGlassHover(cornerRadius: size * 0.75)
        .onTapGesture {
            DetailOverlayStore.shared.open(.agents(selectedID: item.id))
        }
    }

    private func statusText(_ status: (text: String, color: RGBA), item: AIAgentItem, size: CGFloat) -> some View {
        Text(status.text)
            .font(Fonts.text(size * 0.82, weight: 600))
            .foregroundStyle(status.color.color)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .truncationMode(.tail)
            .modifier(BumpOnChange(trigger: item.state))
    }
}
