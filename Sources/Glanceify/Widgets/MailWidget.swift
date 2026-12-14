import SwiftUI

/// Unread Gmail, account by account: each address with the mail that arrived for it.
struct MailWidget: View {
    let slot: SlotContext
    private var store: MailStore { MailStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let now = ClockModel.shared.now
        WidgetFrame(
            title: loc("Mail", "Correos"),
            trailing: store.unreadTotal > 0 ? loc("\(store.unreadTotal) unread", "\(store.unreadTotal) sin leer") : nil,
            compactTrailing: store.unreadTotal > 0 ? "\(store.unreadTotal)" : nil,
            onExpand: { DetailOverlayStore.shared.open(.mail(selectedID: nil)) }
        ) { size in
            if let problem = store.sourceProblem {
                ActionNotice(text: problem, button: loc("Open Settings", "Abrir Ajustes")) { AppActions.openSettings?() }
            } else if !store.isConfigured {
                ActionNotice(text: loc("Google OAuth client needed to read Gmail.", "Falta el cliente OAuth de Google para leer Gmail."), button: loc("Open Settings", "Abrir Ajustes")) {
                    AppActions.openSettings?()
                }
            } else if !store.usesCheckerPlus && state.config.widgets.mail.accounts.isEmpty {
                ActionNotice(text: store.connectError ?? (store.connecting ? loc("Waiting for you to authorize in the browser…", "Esperando a que autorices en el navegador…") : loc("No Gmail account connected.", "Ninguna cuenta de Gmail conectada.")),
                             button: store.connecting ? loc("Cancel", "Cancelar") : loc("Connect Gmail", "Conectar Gmail")) {
                    if store.connecting { store.cancelConnect() } else { store.connect() }
                }
            } else if !store.hasLoaded {
                WidgetNotice(text: loc("Reading mail…", "Leyendo correos…"))
            } else if store.groups.isEmpty {
                WidgetNotice(text: loc("No mail accounts.", "Ninguna cuenta de correo."))
            } else {
                list(in: size, now: now)
            }
        }
    }

    private enum Line: Identifiable {
        case account(CheckerPlusAccount)
        case mail(MailItem)
        case note(String)

        var id: String {
            switch self {
            case .account(let account): return "a|" + account.email
            case .mail(let item): return "m|" + item.id
            case .note(let text): return "n|" + text
            }
        }
    }

    /// Accounts with unread mail first, each followed by its mail; quiet accounts after them,
    /// one line each, for as long as there is room.
    private func lines(capacity: Double, mailHeight: Double) -> [Line] {
        var result: [Line] = []
        var used = 0.0
        let busy = store.groups.filter { $0.unread > 0 }.sorted { $0.unread > $1.unread }
        let quiet = store.groups.filter { $0.unread == 0 }
        var hiddenAccounts = 0
        for account in busy {
            guard used + 1 + mailHeight <= capacity else {
                hiddenAccounts += 1
                continue
            }
            result.append(.account(account))
            used += 1
            for item in account.items {
                guard used + mailHeight <= capacity - (busy.count > 1 ? 1 : 0) else { break }
                result.append(.mail(item))
                used += mailHeight
            }
        }
        var quietShown = 0
        for account in quiet where used + 1 <= capacity - 1 {
            result.append(.account(account))
            used += 1
            quietShown += 1
        }
        let rest = hiddenAccounts + quiet.count - quietShown
        if rest > 0 {
            result.append(.note(hiddenAccounts > 0
                ? loc("and \(rest) more account\(rest == 1 ? "" : "s")", "y \(rest) cuenta\(rest == 1 ? "" : "s") más")
                : loc("\(rest) more account\(rest == 1 ? "" : "s") up to date", "\(rest) cuenta\(rest == 1 ? "" : "s") más al día")))
        }
        return result
    }

    private func shortAddress(_ email: String) -> String {
        email.hasSuffix("@gmail.com") ? String(email.dropLast(10)) : email
    }

    private func list(in size: CGSize, now: Date) -> some View {
        let scale = state.textScale
        let rowSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.068, widthFactor: 0.064, minSize: 10.5, maxSize: 15.5)
        let unit = rowSize * 1.62
        let hidden = state.privacyMode
        let narrow = size.width < 235
        let compact = size.width < 275
        let ultraNarrow = size.width < 210
        let problems = store.usesCheckerPlus ? [] : store.accountProblems.values.sorted()
        let capacity = Double((size.height - CGFloat(problems.count) * unit) / unit)
        let rows = lines(capacity: capacity, mailHeight: hidden ? 1 : 1.75)

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { line in
                switch line {
                case .account(let account):
                    HStack(spacing: rowSize * 0.4) {
                        Circle()
                            .fill((account.hasError ? state.palette.warning : account.unread > 0 ? state.palette.accent : state.palette.muted.opacity(0.5)).color)
                            .frame(width: rowSize * 0.44, height: rowSize * 0.44)
                        Text(shortAddress(account.email))
                            .font(Fonts.text(rowSize * 0.9, weight: account.unread > 0 ? 650 : 500))
                            .foregroundStyle((account.unread > 0 ? state.palette.foreground : state.palette.muted).color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        Spacer(minLength: 4)
                        let statusStr = account.hasError
                            ? (ultraNarrow ? "offline" : loc("offline", "sin conexión"))
                            : (account.unread > 0 ? String(account.unread) : (ultraNarrow ? "✓" : loc("up to date", "al día")))
                        Text(statusStr)
                            .font(Fonts.mono(rowSize * 0.78, weight: 500))
                            .foregroundStyle((account.hasError ? state.palette.warning : account.unread > 0 ? state.palette.accent : state.palette.muted).color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(height: unit)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
                    .contentShape(Rectangle())
                    .liquidGlassHover(cornerRadius: 6)
                    .onTapGesture {
                        DetailOverlayStore.shared.open(.mail(selectedID: account.items.first?.id))
                    }
                    .contextMenu {
                        Button(loc("Open account in browser", "Abrir cuenta en el navegador")) {
                            store.openAccountInBrowser(account.email)
                        }
                        if account.unread > 0 {
                            Button(loc("Mark account as read", "Marcar cuenta como leída")) {
                                store.markAccountAsRead(account.email)
                            }
                        }
                        Button(loc("Expand mail…", "Ampliar correos…")) {
                            DetailOverlayStore.shared.open(.mail(selectedID: account.items.first?.id))
                        }
                    }
                case .mail(let item):
                    MailItemRow(item: item, rowSize: rowSize, unit: unit, hidden: hidden, narrow: narrow, compact: compact, now: now)
                        .transition(.rowIn)
                case .note(let text):
                    Text(text)
                        .font(Fonts.text(rowSize * 0.82, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.tail)
                        .frame(height: unit)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            DetailOverlayStore.shared.open(.mail(selectedID: nil))
                        }
                }
            }
            ForEach(problems, id: \.self) { problem in
                Text(problem)
                    .font(Fonts.text(rowSize * 0.82, weight: 500))
                    .foregroundStyle(state.palette.warning.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(height: unit)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture {
            DetailOverlayStore.shared.open(.mail(selectedID: nil))
        }
        .animation(Motion.curve(Motion.easeOut, duration: Motion.short), value: store.items)
    }
}

private struct MailItemRow: View {
    let item: MailItem
    let rowSize: CGFloat
    let unit: CGFloat
    let hidden: Bool
    let narrow: Bool
    let compact: Bool
    let now: Date

    @State private var hovering = false
    private var store: MailStore { MailStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let starred = store.isStarred(item)
        let showInlineActions = !narrow || hovering

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: rowSize * 0.3) {
                if starred {
                    Image(systemName: "star.fill")
                        .font(.system(size: max(8.5, rowSize * 0.68)))
                        .foregroundStyle(state.palette.warning.color)
                }
                Text(item.sender)
                    .font(Fonts.text(rowSize, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 3)
                HStack(spacing: narrow ? 3 : 4) {
                    if item.date > .distantPast {
                        Text(compact ? Fmt.agoCompact(item.date, now: now) : Fmt.ago(item.date, now: now))
                            .font(Fonts.mono(rowSize * 0.76, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    if showInlineActions {
                        Button {
                            store.toggleStar(item)
                        } label: {
                            Image(systemName: starred ? "star.fill" : "star")
                                .font(.system(size: max(9, rowSize * 0.68), weight: .semibold))
                                .foregroundStyle((starred ? state.palette.warning : state.palette.muted).color.opacity(starred ? 1 : 0.72))
                                .frame(width: narrow ? 14 : 16, height: 15)
                        }
                        .buttonStyle(.plain)
                        .help(loc("Flag / Star", "Marcar / Destacar"))

                        Button {
                            store.markAsRead(item)
                        } label: {
                            Image(systemName: "envelope.open")
                                .font(.system(size: max(9, rowSize * 0.68), weight: .semibold))
                                .foregroundStyle(state.palette.accent.color.opacity(0.85))
                                .frame(width: narrow ? 14 : 16, height: 15)
                        }
                        .buttonStyle(.plain)
                        .help(loc("Mark as read", "Marcar como leído"))
                    }
                }
            }
            if !hidden {
                Text(item.subject)
                    .font(Fonts.text(rowSize * 0.86, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.leading, narrow ? rowSize * 0.35 : rowSize * 0.85)
        .padding(.trailing, 3)
        .frame(height: unit * (hidden ? 1 : 1.75))
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
        .liquidGlassHover(cornerRadius: 7)
        .onHover { hovering = $0 }
        .onTapGesture {
            store.openInBrowser(item)
        }
        .help(loc("Click to open in browser · Right-click to flag or see options", "Clic para abrir en el navegador · Clic derecho para marcar o ver opciones"))
        .contextMenu {
            Button(loc("Open email in browser", "Abrir correo en el navegador")) {
                store.openInBrowser(item)
            }
            Button(starred ? loc("Remove flag", "Quitar marca") : loc("Flag / Star", "Marcar / Destacar")) {
                store.toggleStar(item)
            }
            Button(loc("Mark as read", "Marcar como leído")) {
                store.markAsRead(item)
            }
            Divider()
            Button(loc("Mark account as read", "Marcar cuenta como leída")) {
                store.markAccountAsRead(item.account)
            }
            Button(loc("Mark all mail as read", "Marcar todos los correos como leídos")) {
                store.markAllAsRead()
            }
            Button(loc("Expand inbox…", "Ampliar bandeja de correos…")) {
                DetailOverlayStore.shared.open(.mail(selectedID: item.id))
            }
        }
    }
}
