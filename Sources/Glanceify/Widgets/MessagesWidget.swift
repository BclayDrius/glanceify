import SwiftUI

/// Latest unread messages from iMessage and WhatsApp: sender, first line, how long ago.
struct MessagesWidget: View {
    let slot: SlotContext
    private var store: MessagesStore { MessagesStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let now = ClockModel.shared.now
        let messages = store.messages
        let unread = store.unreadCount()
        WidgetFrame(
            title: loc("Messages", "Mensajes"),
            trailing: unread > 0 ? loc("\(unread) unread", "\(unread) sin leer") : nil,
            compactTrailing: unread > 0 ? "\(unread)" : nil,
            onExpand: { DetailOverlayStore.shared.open(.messages(selectedID: nil)) }
        ) { size in
            if !store.hasLoaded {
                WidgetNotice(text: store.waitingOnSystem
                    ? loc("macOS is asking for permission to read WhatsApp data. Answer the prompt.", "macOS está pidiendo permiso para leer los datos de WhatsApp. Responde al aviso.")
                    : loc("Reading messages…", "Leyendo mensajes…"))
            } else {
                content(messages, in: size, now: now)
            }
        }
    }

    private var needsDiskAccess: [MessageService] {
        store.results.filter { $0.health == .needsFullDiskAccess }.map(\.service)
    }

    /// One line per source that is not healthy.
    private var problems: [String] {
        store.results.compactMap { result in
            switch result.health {
            case .ok, .needsFullDiskAccess: return nil
            case .notInstalled: return loc("\(result.service.title) isn't on this Mac.", "\(result.service.title) no está en esta Mac.")
            case .schemaChanged(let missing): return loc("\(result.service.title) changed its database (\(missing.count) fields); Glanceify needs an update.", "\(result.service.title) cambió su base de datos (\(missing.count) campos); hay que actualizar Glanceify.")
            case .busy: return loc("\(result.service.title) is busy; retrying on its own.", "\(result.service.title) está ocupado; se reintenta solo.")
            }
        }
    }

    @ViewBuilder
    private func content(_ messages: [UnreadMessage], in size: CGSize, now: Date) -> some View {
        let scale = state.textScale
        let rowSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.072, widthFactor: 0.068, minSize: 10.5, maxSize: 16.0)
        let hidden = state.privacyMode
        let narrow = size.width < 225
        let compact = size.width < 260
        let rowHeight = rowSize * (hidden ? 1.7 : 2.85)
        let blocked = needsDiskAccess
        let reserved = (blocked.isEmpty ? 0 : rowSize * 5.2) + CGFloat(problems.count) * rowSize * 1.4 + rowSize * 1.35
        let capacity = max(0, Int((size.height - reserved) / rowHeight))
        let shown = Array(messages.prefix(min(capacity, state.config.widgets.messages.maxItems)))
        let muted = store.results.reduce(0) { $0 + $1.mutedChats }

        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { message in
                MessageRow(message: message, now: now, size: rowSize, hidden: hidden, narrow: narrow, compact: compact)
                    .frame(height: rowHeight - 4)
                    .transition(.rowIn)
            }
            if messages.isEmpty && blocked.count < store.results.count {
                WidgetNotice(text: loc("No unread messages.", "Sin mensajes sin leer."))
            }
            if !blocked.isEmpty {
                ActionNotice(
                    text: loc(
                        "\(blocked.map(\.title).joined(separator: " and ")) need\(blocked.count > 1 ? "" : "s") Full Disk Access. Turn it on and reopen the app.",
                        "\(blocked.map(\.title).joined(separator: " y ")) necesita\(blocked.count > 1 ? "n" : "") Acceso total al disco. Actívalo y reabre la app."
                    ),
                    button: loc("Open System Settings", "Abrir Ajustes del Sistema")
                ) { AppRelauncher.openFullDiskAccessSettings() }
            }
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(Fonts.text(rowSize * 0.82, weight: 500))
                    .foregroundStyle(state.palette.warning.color)
                    .lineLimit(2)
            }
            if store.waitingOnSystem {
                Text(loc("A macOS prompt to read another app is waiting.", "Hay un aviso de macOS pendiente para leer otra app."))
                    .font(Fonts.text(rowSize * 0.82, weight: 500))
                    .foregroundStyle(state.palette.warning.color)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            let extra = messages.count - shown.count
            HStack(spacing: 6) {
                if extra > 0 || muted > 0 {
                    Button {
                        DetailOverlayStore.shared.open(.messages(selectedID: nil))
                    } label: {
                        let mutedText = muted > 0
                            ? (narrow
                                ? loc("\(muted) muted", "\(muted) sil.")
                                : loc("\(muted) muted chat\(muted == 1 ? "" : "s")", "\(muted) chat\(muted == 1 ? "" : "s") silenciado\(muted == 1 ? "" : "s")"))
                            : nil
                        Text([extra > 0 ? loc("and \(extra) more", "y \(extra) más") : nil, mutedText]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(Fonts.text(rowSize * 0.8, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                if !messages.isEmpty {
                    Menu {
                        Button(loc("Mark all as read (General)", "Marcar todos como leídos (General)")) {
                            store.markAllAsRead(service: nil)
                        }
                        Divider()
                        Button(loc("Mark all iMessage as read", "Marcar todo iMessage como leído")) {
                            store.markAllAsRead(service: .imessage)
                        }
                        Button(loc("Mark all WhatsApp as read", "Marcar todo WhatsApp como leído")) {
                            store.markAllAsRead(service: .whatsapp)
                        }
                    } label: {
                        Text(narrow ? loc("Read", "Leídos") : loc("Mark read", "Marcar leídos"))
                            .font(Fonts.text(rowSize * 0.78, weight: 600))
                            .foregroundStyle(state.palette.accent.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .menuStyle(.borderlessButton)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.messages(selectedID: nil))
        }
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: messages)
    }
}

private struct MessageRow: View {
    let message: UnreadMessage
    let now: Date
    let size: CGFloat
    let hidden: Bool
    let narrow: Bool
    let compact: Bool

    @State private var hovering = false
    private var store: MessagesStore { MessagesStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let color = (message.service == .imessage ? state.palette.accent : state.palette.success).color
        let showInlineActions = !narrow || hovering

        HStack(alignment: .top, spacing: size * (narrow ? 0.38 : 0.52)) {
            Image(systemName: message.service == .imessage ? "message.fill" : "phone.bubble.fill")
                .font(.system(size: size * 0.92))
                .foregroundStyle(color)
                .frame(width: size * (narrow ? 1.1 : 1.3))
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: size * 0.3) {
                    Text(message.group.map { "\(message.sender) · \($0)" } ?? message.sender)
                        .font(Fonts.text(size, weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    Spacer(minLength: 3)
                    HStack(spacing: narrow ? 3 : 5) {
                        Text(compact ? Fmt.agoCompact(message.date, now: now) : Fmt.ago(message.date, now: now))
                            .font(Fonts.mono(size * 0.78, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        if showInlineActions {
                            Button {
                                store.reply(to: message)
                            } label: {
                                Image(systemName: "arrowshape.turn.up.left.fill")
                                    .font(.system(size: max(9, size * 0.72), weight: .semibold))
                                    .foregroundStyle(color)
                                    .frame(width: narrow ? 15 : 18, height: 15)
                            }
                            .buttonStyle(.plain)
                            .help(loc("Open chat in \(message.service.title)", "Abrir chat en \(message.service.title)"))

                            Button {
                                store.markAsRead(message)
                            } label: {
                                Image(systemName: "checkmark.circle")
                                    .font(.system(size: max(9, size * 0.76), weight: .semibold))
                                    .foregroundStyle(state.palette.muted.color.opacity(0.85))
                                    .frame(width: narrow ? 15 : 16, height: 15)
                            }
                            .buttonStyle(.plain)
                            .help(loc("Mark as read", "Marcar como leído"))
                        }
                    }
                }
                if !hidden {
                    Text(message.text)
                        .font(Fonts.text(size * 0.9, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, narrow ? 2 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
        .liquidGlassHover(cornerRadius: 7)
        .onHover { hovering = $0 }
        .onTapGesture {
            DetailOverlayStore.shared.open(.messages(selectedID: message.id))
        }
        .contextMenu {
            Button(loc("Reply in \(message.service.title)", "Responder en \(message.service.title)")) {
                store.reply(to: message)
            }
            Button(loc("Expand full message…", "Ampliar mensaje completo…")) {
                DetailOverlayStore.shared.open(.messages(selectedID: message.id))
            }
            Divider()
            Button(loc("Mark as read", "Marcar como leído")) {
                store.markAsRead(message)
            }
            Button(loc("Mark all \(message.service.title) as read", "Marcar todo \(message.service.title) como leído")) {
                store.markAllAsRead(service: message.service)
            }
            Button(loc("Mark all messages as read", "Marcar todos los mensajes como leídos")) {
                store.markAllAsRead(service: nil)
            }
        }
    }
}
