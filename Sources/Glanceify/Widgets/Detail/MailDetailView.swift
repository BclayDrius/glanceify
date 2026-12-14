import SwiftUI

// MARK: - 4. Bandeja de Correos Ampliada

struct MailDetailView: View {
    let initialSelectedID: String?
    private var store: MailStore { MailStore.shared }
    private var state: AppState { AppState.shared }

    @State private var selectedAccount: String? = nil

    private var filteredItems: [MailItem] {
        if let acc = selectedAccount {
            return store.items.filter { $0.account == acc }
        }
        return store.items
    }

    var body: some View {
        let now = ClockModel.shared.now
        VStack(spacing: 0) {
            // Top bar with accounts filter and bulk mark read
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterPill(loc("All (\(store.unreadTotal))", "Todas (\(store.unreadTotal))"), active: selectedAccount == nil) {
                            selectedAccount = nil
                        }
                        ForEach(store.groups, id: \.email) { group in
                            let label = group.email.replacingOccurrences(of: "@gmail.com", with: "")
                            filterPill("\(label) (\(group.unread))", active: selectedAccount == group.email) {
                                selectedAccount = group.email
                            }
                        }
                    }
                }

                if let acc = selectedAccount {
                    Button {
                        store.openAccountInBrowser(acc)
                    } label: {
                        Label(loc("Open inbox", "Abrir bandeja"), systemImage: "safari")
                            .font(Fonts.text(12, weight: 600))
                            .foregroundStyle(state.palette.foreground.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))

                    Button {
                        store.markAccountAsRead(acc)
                    } label: {
                        Label(loc("Mark account as read", "Marcar cuenta como leída"), systemImage: "checkmark.circle")
                            .font(Fonts.text(12, weight: 600))
                            .foregroundStyle(state.palette.background.color)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(state.palette.accent.color))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                } else {
                    Button {
                        store.markAllAsRead()
                    } label: {
                        Label(loc("Mark all as read", "Marcar todo como leído"), systemImage: "checkmark.circle.fill")
                            .font(Fonts.text(12, weight: 600))
                            .foregroundStyle(state.palette.background.color)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(state.palette.accent.color))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(state.palette.line.color).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ReplyDraftsSection(mail: true)
                    if filteredItems.isEmpty {
                        Text(loc("No unread mail in this view.", "Sin correos sin leer en esta vista."))
                            .font(Fonts.text(14, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .padding(18)
                    }
                    ForEach(filteredItems) { item in
                        let starred = store.isStarred(item)
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(item.sender)
                                        .font(Fonts.text(14, weight: 650))
                                        .foregroundStyle(state.palette.foreground.color)
                                    Text(item.account)
                                        .font(Fonts.mono(10.5, weight: 500))
                                        .foregroundStyle(state.palette.accent.color)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(state.palette.accent.color.opacity(0.14)))
                                    Spacer()
                                    if item.date > .distantPast {
                                        Text(Fmt.ago(item.date, now: now))
                                            .font(Fonts.mono(11, weight: 500))
                                            .foregroundStyle(state.palette.muted.color)
                                    }
                                }
                                Text(item.subject)
                                    .font(Fonts.text(13.5, weight: 500))
                                    .foregroundStyle(state.palette.foreground.color.opacity(0.92))
                                if !item.snippet.isEmpty {
                                    Text(item.snippet)
                                        .font(Fonts.text(12, weight: 450))
                                        .foregroundStyle(state.palette.muted.color)
                                        .lineLimit(3)
                                }
                            }

                            HStack(spacing: 6) {
                                Button {
                                    store.toggleStar(item)
                                } label: {
                                    Image(systemName: starred ? "star.fill" : "star")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(starred ? state.palette.warning.color : state.palette.muted.color)
                                        .frame(width: 30, height: 30)
                                        .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                                .help(loc("Flag / Star", "Marcar / Destacar"))

                                Button {
                                    store.markAsRead(item)
                                } label: {
                                    Image(systemName: "envelope.open.fill")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(state.palette.foreground.color)
                                        .frame(width: 30, height: 30)
                                        .background(Circle().fill(state.palette.foreground.color.opacity(0.08)))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                                .help(loc("Mark as read", "Marcar como leído"))

                                Button {
                                    store.openInBrowser(item)
                                } label: {
                                    Image(systemName: "safari.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(state.palette.background.color)
                                        .frame(width: 30, height: 30)
                                        .background(Circle().fill(state.palette.accent.color))
                                }
                                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                                .help(loc("Open in browser", "Abrir en el navegador"))
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
                        .contentShape(Rectangle())
                        .onTapGesture { store.openInBrowser(item) }
                        .liquidGlassHover(cornerRadius: 12)
                    }
                }
                .padding(18)
            }
        }
        .onAppear {
            if let initialSelectedID,
               let match = store.items.first(where: { $0.id == initialSelectedID }) {
                selectedAccount = match.account
            }
        }
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.text(12, weight: 600))
                .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }
}
