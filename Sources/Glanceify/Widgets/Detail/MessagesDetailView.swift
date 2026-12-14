import SwiftUI

// MARK: - 5. Centro de Mensajes Ampliado

struct MessagesDetailView: View {
    let initialSelectedID: String?
    private var store: MessagesStore { MessagesStore.shared }
    private var state: AppState { AppState.shared }

    @State private var selectedService: MessageService? = nil
    @State private var selectedID: String?

    private var filtered: [UnreadMessage] {
        if let selectedService {
            return store.messages.filter { $0.service == selectedService }
        }
        return store.messages
    }

    var body: some View {
        let now = ClockModel.shared.now
        VStack(spacing: 0) {
            // App filter + Bulk mark read controls
            HStack(spacing: 8) {
                serviceTab(loc("All (\(store.unreadCount()))", "Todos (\(store.unreadCount()))"), active: selectedService == nil) {
                    selectedService = nil
                }
                serviceTab("iMessage (\(store.unreadCount(for: .imessage)))", active: selectedService == .imessage) {
                    selectedService = .imessage
                }
                serviceTab("WhatsApp (\(store.unreadCount(for: .whatsapp)))", active: selectedService == .whatsapp) {
                    selectedService = .whatsapp
                }

                Spacer()

                Menu {
                    Button(loc("Mark all messages as read (General)", "Marcar todos los mensajes como leídos (General)")) {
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
                    Label(loc("Mark as read in bulk", "Marcar como leído en lote"), systemImage: "checklist.checked")
                        .font(Fonts.text(12, weight: 600))
                        .foregroundStyle(state.palette.background.color)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(state.palette.accent.color))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if let svc = selectedService {
                    Button {
                        store.markAllAsRead(service: svc)
                    } label: {
                        Text(loc("Clear \(svc.title)", "Limpiar \(svc.title)"))
                            .font(Fonts.text(12, weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(state.palette.foreground.color.opacity(0.09)))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(state.palette.line.color).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ReplyDraftsSection(mail: false)
                    if filtered.isEmpty {
                        Text(loc("No unread messages in this inbox.", "No hay mensajes sin leer en esta bandeja."))
                            .font(Fonts.text(14, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .padding(18)
                    }
                    ForEach(filtered) { msg in
                        let isSelected = selectedID == msg.id
                        let serviceColor = (msg.service == .imessage ? state.palette.accent : state.palette.success).color
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: msg.service == .imessage ? "message.fill" : "phone.bubble.fill")
                                    .foregroundStyle(serviceColor)
                                Text(msg.group.map { "\(msg.sender) · \($0)" } ?? msg.sender)
                                    .font(Fonts.text(14.5, weight: 650))
                                    .foregroundStyle(state.palette.foreground.color)
                                Text(msg.service.title)
                                    .font(Fonts.mono(10, weight: 600))
                                    .foregroundStyle(serviceColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(serviceColor.opacity(0.15)))
                                if msg.unreadInChat > 1 {
                                    Text(loc("\(msg.unreadInChat) unread", "\(msg.unreadInChat) sin leer"))
                                        .font(Fonts.mono(10, weight: 600))
                                        .foregroundStyle(state.palette.muted.color)
                                }
                                Spacer()
                                Text(Fmt.ago(msg.date, now: now))
                                    .font(Fonts.mono(11, weight: 500))
                                    .foregroundStyle(state.palette.muted.color)
                            }

                            Text(msg.fullText.isEmpty ? msg.text : msg.fullText)
                                .font(Fonts.text(13.5, weight: 450))
                                .foregroundStyle(state.palette.foreground.color.opacity(0.92))
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                Spacer()
                                Button {
                                    store.markAsRead(msg)
                                } label: {
                                    Label(loc("Mark as read", "Marcar como leído"), systemImage: "checkmark.circle")
                                        .font(Fonts.text(12, weight: 600))
                                        .foregroundStyle(state.palette.foreground.color)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))

                                Button {
                                    store.reply(to: msg)
                                } label: {
                                    Label(loc("Reply in \(msg.service.title)", "Responder en \(msg.service.title)"), systemImage: "arrowshape.turn.up.left.fill")
                                        .font(Fonts.text(12, weight: 600))
                                        .foregroundStyle(state.palette.background.color)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(serviceColor))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                            }
                        }
                        .padding(13)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? serviceColor.opacity(0.14) : state.palette.foreground.color.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? serviceColor.opacity(0.6) : state.palette.line.color.opacity(0.5), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { selectedID = msg.id }
                    }
                }
                .padding(18)
            }
        }
        .onAppear { selectedID = initialSelectedID }
    }

    private func serviceTab(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.text(12, weight: 600))
                .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }
}
