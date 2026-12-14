import AppKit

/// Demo mode: `GLANCEIFY_DEMO=1 Glanceify` or `Glanceify --demo`.
///
/// Every store swaps its real source (mail, messages, calendar, reminders, agent registry, media
/// players, USB, per-app volume) for the invented data below. Nothing is read from the Mac, nothing
/// goes to the network, and settings live in `Application Support/Glanceify-demo`, so it is safe for
/// screenshots, screen recordings and trying the dashboard without granting a single permission.
nonisolated enum Demo {
    static let isOn: Bool = {
        let env = ProcessInfo.processInfo.environment["GLANCEIFY_DEMO"]
        return CommandLine.arguments.contains("--demo") || (env != nil && env != "0" && env != "")
    }()
}

enum DemoData {
    private static func minutes(_ m: Double) -> Date { Date().addingTimeInterval(m * 60) }

    // MARK: Mail

    static var mailAccounts: [CheckerPlusAccount] {
        let work = "ana.rivera@example.com"
        let personal = "hello@example.org"
        let workItems = [
            MailItem(id: "\(work)|1", account: work, sender: "Marcos Vidal", subject: loc("Design review moved to 4 pm", "Revisión de diseño pasa a las 4 pm"), date: minutes(-6), snippet: loc("Heads up: the new mockups are ready.", "Aviso: los nuevos mockups ya están listos.")),
            MailItem(id: "\(work)|2", account: work, sender: "Orbit Billing", subject: loc("Your November invoice is ready", "Tu factura de noviembre está lista"), date: minutes(-48), snippet: ""),
            MailItem(id: "\(work)|3", account: work, sender: "Lucía Torres", subject: loc("Q1 roadmap: comments needed", "Roadmap Q1: faltan comentarios"), date: minutes(-130), snippet: ""),
        ]
        let personalItems = [
            MailItem(id: "\(personal)|1", account: personal, sender: "Northwind Travel", subject: loc("Your flight check-in opens tomorrow", "Tu check-in abre mañana"), date: minutes(-22), snippet: ""),
            MailItem(id: "\(personal)|2", account: personal, sender: "Café Lumen", subject: loc("Your order is on its way", "Tu pedido va en camino"), date: minutes(-95), snippet: ""),
        ]
        return [
            CheckerPlusAccount(email: work, unread: 3, items: workItems, updated: Date(), hasError: false),
            CheckerPlusAccount(email: personal, unread: 2, items: personalItems, updated: Date(), hasError: false),
        ]
    }

    // MARK: Messages

    static var messageResults: [SourceResult] {
        let imessage = [
            UnreadMessage(id: "demo-i1", service: .imessage, sender: "Ana", group: nil, text: loc("Are we still on for lunch?", "¿Seguimos para el almuerzo?"), fullText: "", handle: "ana@example.com", date: minutes(-4), unreadInChat: 2),
            UnreadMessage(id: "demo-i2", service: .imessage, sender: "Marcos", group: nil, text: loc("Sent you the build, check it out", "Te mandé el build, míralo"), fullText: "", handle: "marcos@example.com", date: minutes(-37), unreadInChat: 1),
        ]
        let whatsapp = [
            UnreadMessage(id: "demo-w1", service: .whatsapp, sender: "Lucía", group: "Design team", text: loc("Final assets are in the folder", "Los assets finales están en la carpeta"), fullText: "", handle: "design-team", date: minutes(-12), unreadInChat: 3),
            UnreadMessage(id: "demo-w2", service: .whatsapp, sender: "Diego", group: nil, text: loc("See you at 7!", "¡Nos vemos a las 7!"), fullText: "", handle: "diego", date: minutes(-70), unreadInChat: 1),
        ]
        return [
            SourceResult(service: .imessage, health: .ok, messages: imessage, mutedChats: 0),
            SourceResult(service: .whatsapp, health: .ok, messages: whatsapp, mutedChats: 0),
        ]
    }

    // MARK: Calendar and to-dos

    static var events: [AgendaEvent] {
        let cal = Calendar.current
        let now = Date()
        func at(_ hour: Int, _ minute: Int = 0, dayOffset: Int = 0) -> Date {
            let day = cal.date(byAdding: .day, value: dayOffset, to: now) ?? now
            return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? now
        }
        let blue = RGBA(r: 0.30, g: 0.55, b: 1.0)
        let violet = RGBA(r: 0.62, g: 0.45, b: 0.98)
        let green = RGBA(r: 0.30, g: 0.80, b: 0.55)
        // Today's events sit ahead of "now" so the widget always has something upcoming.
        let base = max(now.timeIntervalSince(cal.startOfDay(for: now)) / 3600, 0)
        let h = Int(base)
        func ahead(_ plus: Int, _ minute: Int = 0) -> Date { at(min(h + plus, 23), minute) }
        return [
            AgendaEvent(id: "demo-e1", title: loc("Design review", "Revisión de diseño"), start: ahead(1), end: ahead(2), isAllDay: false, calendarColor: blue, isToday: true, isTomorrow: false, calendarTitle: "Work"),
            AgendaEvent(id: "demo-e2", title: loc("Lunch with Ana", "Almuerzo con Ana"), start: ahead(2, 30), end: ahead(3, 30), isAllDay: false, calendarColor: green, isToday: true, isTomorrow: false, calendarTitle: "Personal"),
            AgendaEvent(id: "demo-e3", title: loc("Sprint planning", "Planificación del sprint"), start: at(10, dayOffset: 1), end: at(11, 30, dayOffset: 1), isAllDay: false, calendarColor: violet, isToday: false, isTomorrow: true, calendarTitle: "Work"),
            AgendaEvent(id: "demo-e4", title: loc("Demo day", "Demo day"), start: at(16, dayOffset: 1), end: at(17, dayOffset: 1), isAllDay: false, calendarColor: blue, isToday: false, isTomorrow: true, calendarTitle: "Work"),
        ]
    }

    static var todos: [TodoItem] {
        let soon = Date().addingTimeInterval(3 * 3600)
        return [
            TodoItem(id: "demo-t1", title: loc("Ship the landing page", "Publicar la landing page"), due: soon, isPriority: true, createdAt: minutes(-600), isReviewed: true),
            TodoItem(id: "demo-t2", title: loc("Reply to Marcos about the build", "Responder a Marcos sobre el build"), due: Date().addingTimeInterval(6 * 3600), createdAt: minutes(-300), isReviewed: true),
            TodoItem(id: "demo-t3", title: loc("Review pull request #42", "Revisar el pull request #42"), due: nil, createdAt: minutes(-200), isReviewed: true),
            TodoItem(id: "demo-t4", title: loc("Book flights for March", "Reservar vuelos de marzo"), due: Date().addingTimeInterval(30 * 3600), createdAt: minutes(-100), isReviewed: true),
        ]
    }

    static var completedTodos: [TodoItem] {
        [TodoItem(id: "demo-t0", title: loc("Update the changelog", "Actualizar el changelog"), isCompleted: true, completionDate: minutes(-90), isReviewed: true)]
    }

    // MARK: Agents

    static var agentSessions: [AgentSession] {
        [
            AgentSession(id: "demo-cc1", pid: 0, project: "orbit-api", name: "Add rate limiting", state: .working, waitingFor: nil, stateSince: minutes(-14), startedAt: minutes(-52), lastAction: "Editing middleware/limiter.ts"),
            AgentSession(id: "demo-cc2", pid: 0, project: "landing-redesign", name: "Hero section", state: .waiting, waitingFor: "permission prompt", stateSince: minutes(-3), startedAt: minutes(-95), lastAction: nil),
        ]
    }

    static var agentItems: [AIAgentItem] {
        [
            AIAgentItem(id: "demo-cc2", source: .claudeCode, origin: "Claude Code", title: loc("Redesign the hero section", "Rediseñar la sección hero"), context: "landing-redesign", activity: loc("Needs a decision", "Necesita una decisión"), tasks: ["✓ " + loc("Audit current layout", "Auditar el layout actual"), "▸ " + loc("Draft new hero", "Borrador del hero nuevo"), "○ " + loc("Mobile pass", "Pasada a móvil")], state: .waiting, waitingFor: loc("permission prompt", "permiso"), since: minutes(-3), startedAt: minutes(-95), pid: nil),
            AIAgentItem(id: "demo-cc1", source: .claudeCode, origin: "Claude Code", title: loc("Add rate limiting to the API", "Agregar rate limiting a la API"), context: "orbit-api", activity: loc("Editing middleware/limiter.ts", "Editando middleware/limiter.ts"), tasks: ["✓ " + loc("Read existing middleware", "Leer el middleware actual"), "▸ " + loc("Write limiter", "Escribir el limiter"), "○ " + loc("Add tests", "Agregar tests")], state: .working, waitingFor: nil, since: minutes(-14), startedAt: minutes(-52), pid: nil),
            AIAgentItem(id: "demo-ag1", source: .antigravity, origin: "Antigravity", title: loc("Generate onboarding illustrations", "Generar ilustraciones de onboarding"), context: "app-assets", activity: loc("Rendering image 3 of 8", "Renderizando imagen 3 de 8"), tasks: [], state: .working, waitingFor: nil, since: minutes(-6), startedAt: minutes(-20), pid: nil),
            AIAgentItem(id: "demo-cx1", source: .codex, origin: "Codex", title: loc("Migrate docs to the new theme", "Migrar la documentación al tema nuevo"), context: "docs-site", activity: loc("Done · 12 files", "Listo · 12 archivos"), tasks: [], state: .finished, waitingFor: nil, since: minutes(-25), startedAt: minutes(-70), pid: nil),
            AIAgentItem(id: "demo-gpt", source: .chatgpt, origin: "ChatGPT · Safari", title: loc("Trip ideas for March", "Ideas de viaje para marzo"), context: nil, activity: nil, tasks: [], state: .idle, waitingFor: nil, since: minutes(-180), startedAt: nil, pid: nil),
        ]
    }

    // MARK: Media

    static var mediaItem: MediaItem {
        MediaItem(id: "demo-media", title: "Midnight Drive", artist: "Neon Harbor", source: "Music", isPlaying: true, volume: 0.62, isMuted: false, canControlVolume: true, isVideo: false, artworkKey: "demo-art")
    }

    static var artwork: NSImage {
        let size = NSSize(width: 256, height: 256)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: [NSColor(red: 0.95, green: 0.35, blue: 0.65, alpha: 1), NSColor(red: 0.35, green: 0.30, blue: 0.95, alpha: 1), NSColor(red: 0.10, green: 0.75, blue: 0.90, alpha: 1)])?
            .draw(in: NSRect(origin: .zero, size: size), angle: 315)
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(ovalIn: NSRect(x: 70, y: 70, width: 116, height: 116)).fill()
        image.unlockFocus()
        return image
    }

    // MARK: Per-app volume

    static var mixerApps: [AppMixer.App] {
        func icon(_ path: String, _ symbol: String) -> NSImage {
            if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        }
        return [
            AppMixer.App(id: "demo.music", name: "Music", icon: icon("/System/Applications/Music.app", "music.note"), volume: 0.62, muted: false, playing: true),
            AppMixer.App(id: "demo.safari", name: "Safari", icon: icon("/Applications/Safari.app", "safari"), volume: 0.35, muted: false, playing: true),
            AppMixer.App(id: "demo.podcasts", name: "Podcasts", icon: icon("/System/Applications/Podcasts.app", "mic.fill"), volume: 1.0, muted: true, playing: false),
        ]
    }

    // MARK: USB

    static var usbDevices: [PeripheralsStore.USBDevice] {
        func device(_ id: String, _ name: String, _ kind: PeripheralsStore.DeviceKind, port: Int, audio: Bool = false) -> PeripheralsStore.USBDevice {
            PeripheralsStore.USBDevice(id: id, name: name, productName: name, vendor: "Generic", vendorID: 0x1234, productID: port,
                location: UInt32(port), hub: 0, port: port, kind: kind, linkBps: 480_000_000, maxPowerMA: 100,
                periodicBytesPerMs: 0, hasAudio: audio, state: .direct, present: true)
        }
        return [
            device("demo:1", "USB Keyboard", .keyboard, port: 1),
            device("demo:2", "USB Mouse", .mouse, port: 2),
            device("demo:3", "HD Webcam", .camera, port: 3, audio: true),
            device("demo:4", "Portable SSD", .storage, port: 4),
        ]
    }

    // MARK: Resource attribution (process names)

    /// The real top process names never reach the screen in demo mode.
    static func anonymize(_ snapshot: inout MetricsSnapshot) {
        func list(_ rows: [(String, Double)]) -> [TopApp] { rows.map { TopApp(key: "proc:\($0.0)", name: $0.0, value: $0.1) } }
        let cpu = list([("Xcode", 18), ("Safari", 9), ("Music", 3)])
        let gpu = list([("Safari", 22), ("Xcode", 11)])
        let mem = list([("Xcode", 6.4 * 1_073_741_824), ("Safari", 3.1 * 1_073_741_824), ("Music", 0.6 * 1_073_741_824)])
        let disk = list([("Xcode", 12_000_000), ("Safari", 3_000_000)])
        let net = list([("Safari", 80_000), ("Music", 24_000)])
        snapshot.topCPUList = cpu; snapshot.topCPU = cpu.first
        snapshot.topGPUList = gpu; snapshot.topGPU = gpu.first
        snapshot.topMemoryList = mem; snapshot.topMemory = mem.first
        snapshot.topDiskList = disk; snapshot.topDisk = disk.first
        snapshot.topNetworkList = net; snapshot.topNetwork = net.first
        snapshot.topEnergyList = cpu
        snapshot.attributionAvailable = true
    }
}
