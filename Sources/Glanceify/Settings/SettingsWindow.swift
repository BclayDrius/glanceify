import AppKit
import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// The Settings window. Every control writes straight to config.json through `ConfigStore`,
/// so the dashboard itself is the live preview.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    /// Where a widget currently sits, as fractions of the screen (set by the controller).
    var widgetRect: ((WidgetKind) -> [Double]?)?

    func show(configStore: ConfigStore, templateStore: TemplateStore) {
        if window == nil {
            let view = SettingsView(model: SettingsModel(store: configStore, templates: templateStore))
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            created.contentView = NSHostingView(rootView: view)
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            window = created
        }
        window?.title = loc("Glanceify Settings", "Ajustes de Glanceify")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// Diagnostics: draws the Settings window into a PNG (see `DashboardController.writeSnapshot`).
    func writeSnapshot(to url: URL) {
        guard let view = window?.contentView, window?.isVisible == true,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url, options: .atomic)
    }

    func windowWillClose(_ notification: Notification) {
        // Back to a menu-bar-only app.
        NSApp.setActivationPolicy(.accessory)
    }
}

@Observable
final class SettingsModel {
    let store: ConfigStore
    let templates: TemplateStore
    var loginStatus = SMAppService.mainApp.status
    var loginError: String?
    var transferMessage: String?

    init(store: ConfigStore, templates: TemplateStore) {
        self.store = store
        self.templates = templates
    }

    func bind<Value>(_ keyPath: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(
            get: { AppState.shared.config[keyPath: keyPath] },
            set: { value in self.store.update { $0[keyPath: keyPath] = value } }
        )
    }

    /// Membership of `value` in a string list setting, as a toggle.
    func member(_ keyPath: WritableKeyPath<AppConfig, [String]>, _ value: String, inverted: Bool = false) -> Binding<Bool> {
        Binding(
            get: { AppState.shared.config[keyPath: keyPath].contains(value) != inverted },
            set: { on in
                self.store.update { config in
                    var list = config[keyPath: keyPath].filter { $0 != value }
                    if on != inverted { list.append(value) }
                    config[keyPath: keyPath] = list
                }
            }
        )
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
            store.update { $0.general.launchAtLogin = enabled }
        } catch {
            loginError = loc("macOS rejected the change (\((error as NSError).code)).", "macOS no aceptó el cambio (\((error as NSError).code)).")
        }
        loginStatus = SMAppService.mainApp.status
    }

    func exportConfig() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Glanceify-config.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ConfigCodec.encode(store.config).write(to: url, options: .atomic)
            transferMessage = loc("Settings exported.", "Configuración exportada.")
        } catch {
            transferMessage = loc("Couldn't write the file.", "No se pudo escribir el archivo.")
        }
    }

    func importConfig() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let imported = try ConfigCodec.decode(Data(contentsOf: url))
            store.update { $0 = imported }
            transferMessage = loc("Settings imported.", "Configuración importada.")
        } catch {
            transferMessage = loc("That file isn't a valid configuration.", "Ese archivo no es una configuración válida.")
        }
    }
}

struct SettingsView: View {
    let model: SettingsModel
    @State private var geminiKeyInput = ""
    @State private var hasSavedGeminiKey = AIAgentStore.hasGeminiAPIKey()
    private var config: AppConfig { AppState.shared.config }

    var body: some View {
        TabView {
            Form { general }.formStyle(.grouped).tabItem { Label("General", systemImage: "gearshape") }
            Form { widgets }.formStyle(.grouped).tabItem { Label("Widgets", systemImage: "square.grid.2x2") }
            Form { layouts }.formStyle(.grouped).tabItem { Label(loc("Templates", "Plantillas"), systemImage: "rectangle.3.group") }
            Form { appearance }.formStyle(.grouped).tabItem { Label(loc("Appearance", "Aspecto"), systemImage: "paintpalette") }
            Form { motionAndPrivacy }.formStyle(.grouped).tabItem { Label(loc("Motion & Privacy", "Movimiento y privacidad"), systemImage: "hand.raised") }
        }
        .padding(12)
        .frame(minWidth: 600, minHeight: 560)
    }

    // MARK: General

    @ViewBuilder private var general: some View {
        Section(loc("Display", "Pantalla")) {
            Picker(loc("Target display", "Pantalla destino"), selection: model.bind(\.display.target)) {
                Text(loc("MacBook built-in", "Integrada del MacBook")).tag("builtin")
                ForEach(ScreenResolver.allScreens().filter { !$0.info.isBuiltin }, id: \.info.uuid) { entry in
                    Text(entry.info.name).tag(entry.info.uuid)
                }
            }
            Toggle(loc("Show even when it's the only display", "Mostrar también cuando sea la única pantalla"), isOn: model.bind(\.display.showWhenOnlyDisplay))
        }
        Section("Language / Idioma") {
            Picker("Language / Idioma", selection: model.bind(\.general.language)) {
                Text("English").tag("en")
                Text("Español").tag("es")
            }
        }
        Section(loc("Startup & Time", "Arranque y hora")) {
            Toggle(loc("Open at login", "Abrir al iniciar sesión"), isOn: Binding(
                get: { model.loginStatus == .enabled },
                set: { model.setLaunchAtLogin($0) }
            ))
            if model.loginStatus == .requiresApproval {
                Text(loc("Needs approval in System Settings › General › Login Items.", "Falta aprobarlo en Ajustes del Sistema › General › Ítems de inicio.")).foregroundStyle(.secondary)
            }
            if let error = model.loginError { Text(error).foregroundStyle(.red) }
            TextField(loc("IANA time zone (empty = system)", "Zona horaria IANA (vacío = sistema)"), text: model.bind(\.general.timeZone))
            Text(loc("Active zone: \(ClockModel.timeZone.identifier). Example: America/Lima or Europe/Madrid.", "Zona activa: \(ClockModel.timeZone.identifier). Ejemplo: America/Lima o Europe/Madrid."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        Section("Jarvis") {
            Toggle(loc("Listen while speaking", "Escuchar mientras habla"), isOn: model.bind(\.general.jarvisListens))
            HStack {
                Text(loc("Microphone & speech recognition", "Micrófono y reconocimiento de voz"))
                Spacer()
                if JarvisPermissions.granted {
                    Text(loc("Granted", "Concedido")).foregroundStyle(.secondary)
                } else if JarvisPermissions.denied {
                    Button(loc("Open System Settings", "Abrir Ajustes del Sistema")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                } else {
                    Button(loc("Allow", "Permitir")) { JarvisPermissions.requestIfNeeded() }
                }
            }
            Text(loc("As soon as you speak, Jarvis goes quiet. «Thank you» or «gracias»: he replies and ends. «Shut up», «stop», «cállate»: back to the clock. His own voice is removed by system echo cancellation; the mic only opens while he speaks and recognition runs locally, on this Mac.", "En cuanto le hablas, Jarvis se calla. «Thank you» o «gracias»: responde y termina. «Shut up», «stop», «cállate»: vuelve al reloj. Su propia voz se cancela con el eco del sistema; el micrófono solo se abre mientras habla y el reconocimiento es local, en esta Mac."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        Section(loc("Keyboard Shortcuts", "Atajos de teclado")) {
            TextField(loc("Add to-do", "Añadir pendiente"), text: model.bind(\.hotkeys.addTodo))
            TextField(loc("Hide content", "Ocultar contenido"), text: model.bind(\.hotkeys.togglePrivacy))
            Text(loc("Type modifiers and a key, e.g. ctrl+alt+space. Must include ctrl or cmd.", "Escribe modificadores y una tecla, por ejemplo ctrl+alt+space. Debe llevar ctrl o cmd."))
                .font(.footnote).foregroundStyle(.secondary)
            if !HotKeyCenter.shared.failures.isEmpty {
                Text(loc("Couldn't register: \(HotKeyCenter.shared.failures.joined(separator: ", ")). Another app may be using it.", "No se pudo registrar: \(HotKeyCenter.shared.failures.joined(separator: ", ")). Puede que otra app lo use."))
                    .font(.footnote).foregroundStyle(.red)
            }
        }
        Section(loc("Permissions", "Permisos")) {
            permissionRow(loc("Calendar", "Calendario"), PlannerStore.shared.eventAccess) { PlannerStore.shared.requestAccess(for: .event) }
            permissionRow(loc("Reminders", "Recordatorios"), PlannerStore.shared.reminderAccess) { PlannerStore.shared.requestAccess(for: .reminder) }
            permissionRow(loc("Contacts (iMessage names, optional)", "Contactos (nombres en iMessage, opcional)"), MessagesStore.shared.contactsAccess) { MessagesStore.shared.requestContacts() }
            HStack {
                Text(loc("Full Disk Access (iMessage and WhatsApp)", "Acceso total al disco (iMessage y WhatsApp)"))
                Spacer()
                Button(loc("Open System Settings", "Abrir Ajustes del Sistema")) { AppRelauncher.openFullDiskAccessSettings() }
                Button(loc("Relaunch app", "Reabrir la app")) { AppRelauncher.relaunch() }
            }
        }
        Section(loc("Full Configuration", "Configuración completa")) {
            HStack {
                Button(loc("Export…", "Exportar…")) { model.exportConfig() }
                Button(loc("Import…", "Importar…")) { model.importConfig() }
                Button(loc("Show config.json", "Mostrar config.json")) { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.configFile]) }
                if let message = model.transferMessage { Text(message).foregroundStyle(.secondary) }
            }
        }
    }

    private func permissionRow(_ title: String, _ state: AccessState, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            switch state {
            case .granted: Text(loc("Granted", "Concedido")).foregroundStyle(.secondary)
            case .notDetermined: Button(loc("Allow", "Permitir"), action: action)
            default: Button(loc("Open System Settings", "Abrir Ajustes del Sistema"), action: action)
            }
        }
    }

    // MARK: Widgets

    @ViewBuilder private var widgets: some View {
        Section(loc("Visible widgets", "Widgets visibles")) {
            ForEach(WidgetKind.allCases.filter { $0 != .clock }, id: \.self) { kind in
                Toggle(kind.title, isOn: model.member(\.widgets.enabled, kind.rawValue))
            }
        }
        Section(loc("Clock", "Reloj")) {
            Picker(loc("Fixed design", "Diseño fijo"), selection: model.bind(\.widgets.clock.face)) {
                ForEach(ClockFaceID.allCases, id: \.self) { Text($0.title(spanish: ClockModel.isSpanish)).tag($0.rawValue) }
            }
            .disabled(config.widgets.clock.rotate)
            Toggle(loc("Rotate designs", "Rotar diseños"), isOn: model.bind(\.widgets.clock.rotate))
            slider(loc("Every", "Cada"), model.bind(\.widgets.clock.rotateMinutes), 1...60, step: 1) { "\(Int($0)) min" }
                .disabled(!config.widgets.clock.rotate)
            ForEach(ClockFaceID.allCases, id: \.self) { face in
                Toggle(loc("In rotation: ", "En la rotación: ") + face.title(spanish: ClockModel.isSpanish), isOn: model.member(\.widgets.clock.rotation, face.rawValue))
                    .disabled(!config.widgets.clock.rotate)
            }
        }
        Section(loc("Resources & Temperatures", "Recursos y temperaturas")) {
            slider(loc("Sampling", "Muestreo"), model.bind(\.widgets.metrics.sampleSeconds), 0.5...5, step: 0.5) { "\(Fmt.decimal($0, digits: 1)) s" }
            slider(loc("Warm from", "Templado desde"), model.bind(\.widgets.temps.warmC), 50...100, step: 1) { Fmt.degrees($0) }
            slider(loc("Hot from", "Caliente desde"), model.bind(\.widgets.temps.hotC), 60...110, step: 1) { Fmt.degrees($0) }
        }
        Section(loc("AI Agents", "Agentes de IA")) {
            Toggle(loc("Show last action (Claude Code hooks)", "Mostrar la última acción (hooks de Claude Code)"), isOn: Binding(
                get: { AgentsStore.shared.hooksInstalled },
                set: { model.transferMessage = AgentsStore.shared.setHooksInstalled($0) }
            ))
            Text(loc("Adds a hook to ~/.claude/settings.json, with a backup, leaving the others alone. Only the tool name and a short detail (file or command) are forwarded; never your messages or the replies.", "Añade un hook a ~/.claude/settings.json, con copia de seguridad, sin tocar los demás. Solo se reenvían el nombre de la herramienta y un dato corto (archivo o comando); nunca tus mensajes ni las respuestas."))
                .font(.footnote).foregroundStyle(.secondary)
        }
        Section(loc("Calendar", "Calendario")) {
            let names = PlannerStore.shared.calendarNames
            if names.isEmpty {
                Text(loc("Grant calendar access to choose calendars.", "Concede acceso al calendario para elegir calendarios.")).foregroundStyle(.secondary)
            } else {
                Text(loc("With none checked, all are shown.", "Sin ninguno marcado se muestran todos.")).font(.footnote).foregroundStyle(.secondary)
                ForEach(names, id: \.self) { name in
                    Toggle(name, isOn: model.member(\.widgets.calendar.calendars, name))
                }
            }
            Stepper(loc("Max events: \(config.widgets.calendar.maxItems)", "Eventos como máximo: \(config.widgets.calendar.maxItems)"), value: model.bind(\.widgets.calendar.maxItems), in: 1...30)
        }
        Section(loc("To-dos", "Pendientes")) {
            Picker(loc("Reminders list", "Lista de Recordatorios"), selection: model.bind(\.widgets.todos.list)) {
                Text(loc("Default", "La predeterminada")).tag("")
                ForEach(PlannerStore.shared.reminderListNames, id: \.self) { Text($0).tag($0) }
            }
            Stepper(loc("Max to-dos: \(config.widgets.todos.maxItems)", "Pendientes como máximo: \(config.widgets.todos.maxItems)"), value: model.bind(\.widgets.todos.maxItems), in: 1...30)
        }
        Section(loc("Messages", "Mensajes")) {
            Toggle("iMessage", isOn: model.bind(\.widgets.messages.imessage))
            Toggle("WhatsApp", isOn: model.bind(\.widgets.messages.whatsapp))
            Toggle(loc("Include muted WhatsApp chats", "Incluir chats silenciados de WhatsApp"), isOn: model.bind(\.widgets.messages.includeMuted))
            Stepper(loc("Max messages: \(config.widgets.messages.maxItems)", "Mensajes como máximo: \(config.widgets.messages.maxItems)"), value: model.bind(\.widgets.messages.maxItems), in: 1...30)
        }
        Section(loc("Mail (Gmail)", "Correos (Gmail)")) {
            Picker(loc("Source", "Origen"), selection: model.bind(\.widgets.mail.source)) {
                Text("Checker Plus for Gmail (Firefox)").tag("checkerplus")
                Text(loc("Google directly (OAuth)", "Google directamente (OAuth)")).tag("gmail")
            }
            Text(loc("With Checker Plus, accounts and unread mail are read from what the extension already stores on this Mac; nothing else is needed. The fields below only apply to direct Google access.", "Con Checker Plus se leen las cuentas y los correos sin leer que la extensión ya guarda en esta Mac; no hace falta nada más. Lo de abajo solo aplica al acceso directo a Google."))
                .font(.footnote).foregroundStyle(.secondary)
            TextField(loc("OAuth client ID", "ID de cliente OAuth"), text: model.bind(\.widgets.mail.clientID))
            TextField(loc("Client secret (if your client has one)", "Secreto de cliente (si tu cliente lo tiene)"), text: model.bind(\.widgets.mail.clientSecret))
            Text(loc("In Google Cloud: create a project, enable the Gmail API, set up the consent screen (publish it «in production» so the session doesn't expire after 7 days) and create an OAuth client of type «Desktop app». Only header reading is requested (gmail.metadata).", "En Google Cloud: crea un proyecto, activa la API de Gmail, configura la pantalla de consentimiento (publícala «en producción» para que la sesión no caduque a los 7 días) y crea un cliente OAuth de tipo «App de escritorio». Solo se pide lectura de cabeceras (gmail.metadata)."))
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(config.widgets.mail.accounts, id: \.self) { account in
                HStack {
                    Text(account)
                    Spacer()
                    Button(loc("Remove", "Quitar")) { MailStore.shared.disconnect(account) }
                }
            }
            HStack {
                Button(MailStore.shared.connecting ? loc("Waiting for browser…", "Esperando al navegador…") : loc("Connect Gmail account", "Conectar cuenta de Gmail")) { MailStore.shared.connect() }
                    .disabled(!MailStore.shared.isConfigured || MailStore.shared.connecting)
                if let error = MailStore.shared.connectError { Text(error).foregroundStyle(.red) }
            }
            Stepper(loc("Max emails: \(config.widgets.mail.maxItems)", "Correos como máximo: \(config.widgets.mail.maxItems)"), value: model.bind(\.widgets.mail.maxItems), in: 1...30)
            slider(loc("Check every", "Consultar cada"), model.bind(\.widgets.mail.pollSeconds), 30...600, step: 30) { "\(Int($0)) s" }
        }
    }

    // MARK: Layouts

    @ViewBuilder private var layouts: some View {
        Section(loc("Rotation", "Rotación")) {
            Toggle(loc("Rotate templates", "Rotar entre plantillas"), isOn: model.bind(\.layout.rotate))
            slider(loc("Every", "Cada"), model.bind(\.layout.intervalSeconds), 30...1800, step: 30) { seconds in
                seconds < 60 ? "\(Int(seconds)) s" : "\(Fmt.decimal(seconds / 60, digits: seconds.truncatingRemainder(dividingBy: 60) == 0 ? 0 : 1)) min"
            }
            Picker(loc("Pinned template", "Plantilla fija"), selection: Binding(
                get: { config.layout.pinnedTemplate ?? "" },
                set: { value in model.store.update { $0.layout.pinnedTemplate = value.isEmpty ? nil : value } }
            )) {
                Text(loc("None (rotate)", "Ninguna (rota)")).tag("")
                ForEach(model.templates.templates) { Text($0.name).tag($0.id) }
            }
        }
        Section(loc("In rotation", "En la rotación")) {
            ForEach(model.templates.templates) { template in
                Toggle(template.name, isOn: model.member(\.layout.excludedTemplates, template.id, inverted: true))
            }
        }
        Section(loc("Pinned widgets", "Widgets fijos")) {
            Text(loc("A pinned widget stays where it is now while the rest rotate.", "Un widget fijo se queda donde está ahora aunque el resto rote.")).font(.footnote).foregroundStyle(.secondary)
            ForEach(WidgetKind.allCases, id: \.self) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { config.layout.pinnedWidgets[kind.rawValue] != nil },
                    set: { on in
                        let rect = on ? SettingsWindowController.shared.widgetRect?(kind) : nil
                        model.store.update { $0.layout.pinnedWidgets[kind.rawValue] = rect }
                    }
                ))
            }
        }
        Section(loc("Files", "Archivos")) {
            Button(loc("Open templates folder", "Abrir carpeta de plantillas")) { NSWorkspace.shared.open(AppPaths.layoutsDir) }
            ForEach(model.templates.problems.sorted(by: { $0.key < $1.key }), id: \.key) { file, issues in
                Text("\(file): \(issues.joined(separator: " "))").font(.footnote).foregroundStyle(.red)
            }
        }
    }

    // MARK: Appearance

    @ViewBuilder private var appearance: some View {
        Section("Color") {
            Picker(loc("Palette", "Paleta"), selection: model.bind(\.appearance.colorMode)) {
                Text(loc("From wallpaper", "Del fondo de pantalla")).tag("auto")
                Text("Manual").tag("manual")
            }
            ColorPicker(loc("Manual color (and fallback)", "Color manual (y de reserva)"), selection: Binding(
                get: { (ColorMath.parseHex(config.appearance.manualColor) ?? RGBA(hex: 0xA196F5)).color },
                set: { color in
                    guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                    let rgba = RGBA(r: Double(srgb.redComponent), g: Double(srgb.greenComponent), b: Double(srgb.blueComponent))
                    model.store.update { $0.appearance.manualColor = ColorMath.hexString(rgba) }
                }
            ), supportsOpacity: false)
        }
        Section("Liquid Glass") {
            Picker("Material", selection: model.bind(\.appearance.glass.material)) {
                ForEach(AppConfig.Appearance.Glass.materials, id: \.id) { Text(materialTitle($0.id, $0.title)).tag($0.id) }
            }
            Text(loc("This is macOS's native glass, the same filter the WindowServer draws the Dock and menus with. Each setting is written to that filter once: no custom shaders or per-frame work, and with the dashboard idle it costs nothing.", "Es el vidrio nativo de macOS, el mismo filtro que dibuja el Dock y los menús en el WindowServer. Cada ajuste se escribe una sola vez en ese filtro: no hay shaders propios ni trabajo por cuadro, y con el dashboard quieto el consumo es cero."))
                .font(.footnote).foregroundStyle(.secondary)
            slider(loc("Refraction", "Refracción"), model.bind(\.appearance.glass.refraction), 0...3, step: 0.05) { multiplier($0) }
            slider(loc("Refractive edge", "Borde refractivo"), model.bind(\.appearance.glass.refractionDepth), 0.2...3, step: 0.05) { multiplier($0) }
            slider(loc("Blur", "Desenfoque"), model.bind(\.appearance.glass.blur), 0...4, step: 0.05) { multiplier($0) }
            slider(loc("Saturation", "Saturación"), model.bind(\.appearance.glass.saturation), 0...2.5, step: 0.05) { multiplier($0) }
            slider(loc("Brightness", "Luminosidad"), model.bind(\.appearance.glass.brightness), 0.4...1.6, step: 0.02) { multiplier($0) }
            slider(loc("Chromatic dispersion", "Dispersión cromática"), model.bind(\.appearance.glass.dispersion), 0...1, step: 0.02) { Fmt.percent($0 * 100) }
        }
        Section(loc("Reflection", "Reflejo")) {
            slider(loc("Intensity", "Intensidad"), model.bind(\.appearance.glass.reflection), 0...4, step: 0.05) { multiplier($0) }
            slider(loc("Thickness", "Grosor"), model.bind(\.appearance.glass.reflectionWidth), 0.2...4, step: 0.05) { multiplier($0) }
            slider(loc("Light angle", "Ángulo de la luz"), model.bind(\.appearance.glass.lightAngle), 0...360, step: 5) { "\(Int($0))°" }
        }
        Section(loc("Transparency & Shape", "Transparencia y forma")) {
            slider(loc("Card opacity", "Opacidad de las tarjetas"), model.bind(\.appearance.cardOpacity), 0...0.9, step: 0.02) { Fmt.percent($0 * 100) }
            Text(loc("Rises on its own over very light wallpaper, so text always stays readable.", "Sube sola donde el fondo es muy claro, para que el texto siempre se lea."))
                .font(.footnote).foregroundStyle(.secondary)
            slider(loc("Wallpaper tint", "Tinte sobre el fondo"), model.bind(\.appearance.tintIntensity), 0...0.8, step: 0.02) { Fmt.percent($0 * 100) }
            slider(loc("Corner radius", "Radio de las esquinas"), model.bind(\.appearance.cornerRadius), 0...48, step: 1) { "\(Int($0)) pt" }
            slider(loc("Text size", "Tamaño del texto"), model.bind(\.appearance.textScale), 0.7...1.6, step: 0.05) { Fmt.percent($0 * 100) }
        }
        Section(loc("Controls Inside Cards", "Controles dentro de las tarjetas")) {
            Toggle(loc("Glass on buttons and bars", "Vidrio en botones y barras"), isOn: model.bind(\.appearance.glass.controlGlass))
            slider(loc("Accent tint", "Tinte de acento"), model.bind(\.appearance.glass.controlTint), 0...1, step: 0.05) { Fmt.percent($0 * 100) }
                .disabled(!config.appearance.glass.controlGlass)
            Toggle(loc("React to pointer", "Reaccionar al puntero"), isOn: model.bind(\.appearance.glass.interactive))
                .disabled(!config.appearance.glass.controlGlass)
            HStack {
                Spacer()
                Button(loc("Reset glass", "Restablecer vidrio")) {
                    model.store.update { $0.appearance.glass = AppConfig.Appearance.Glass() }
                }
            }
        }
        Section(loc("Animated Background", "Fondo animado")) {
            Picker(loc("Style", "Estilo"), selection: model.bind(\.appearance.background.style)) {
                Text(loc("Lines and dots", "Líneas y puntos")).tag("both")
                Text(loc("Lines only", "Solo líneas")).tag("lines")
                Text(loc("Dots only", "Solo puntos")).tag("dots")
                Text(loc("Off", "Apagado")).tag("off")
            }
            slider(loc("Speed", "Velocidad"), model.bind(\.appearance.background.speed), 0.2...3, step: 0.1) { "\(Fmt.decimal($0, digits: 1))×" }
            slider(loc("Frames per second", "Cuadros por segundo"), model.bind(\.appearance.background.fps), 10...120, step: 5) { "\(Int($0)) fps" }
        }
    }

    // MARK: Motion and privacy

    @ViewBuilder private var motionAndPrivacy: some View {
        Section(loc("Motion", "Movimiento")) {
            Toggle(loc("Animations", "Animaciones"), isOn: model.bind(\.motion.enabled))
            slider(loc("Intensity", "Intensidad"), model.bind(\.motion.intensity), 0...1.5, step: 0.05) { Fmt.percent($0 * 100) }
            if AppState.shared.systemReduceMotion {
                Text(loc("«Reduce motion» is on in macOS: only fades are used.", "«Reducir movimiento» está activo en macOS: solo se usan fundidos.")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section(loc("Privacy", "Privacidad")) {
            Toggle(loc("Hide message and email content", "Ocultar el contenido de mensajes y correos"), isOn: model.bind(\.privacy.hideContent))
            Text(loc("Shows only sender and count, and blocks AI from reading emails and chats. Shortcut: \(HotKeyCenter.describe(config.hotkeys.togglePrivacy)).", "Deja solo remitente y contador y bloquea la lectura de correos y chats para IA. Atajo: \(HotKeyCenter.describe(config.hotkeys.togglePrivacy))."))
                .font(.footnote).foregroundStyle(.secondary)
            Toggle(loc("Allow cloud fallback (Gemini API) for the AI copilot", "Permitir respaldo en la nube (Gemini API) para el copiloto IA"), isOn: model.bind(\.privacy.allowCloudFallback))
            Text(loc("When off, or while privacy mode is on, private emails and messages never leave this Mac.", "Si está desactivado o el modo privacidad está activo, los correos y mensajes privados nunca salen de esta Mac."))
                .font(.footnote).foregroundStyle(.secondary)
            if config.privacy.allowCloudFallback {
                HStack(spacing: 8) {
                    SecureField(
                        hasSavedGeminiKey ? loc("Gemini API key saved in Keychain (paste another to update)", "Clave API de Gemini guardada en Keychain (pega otra para actualizar)") : loc("Gemini API key (Keychain)", "Clave API de Gemini (Keychain)"),
                        text: $geminiKeyInput
                    )
                    Button(loc("Save", "Guardar")) {
                        let trimmed = geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        AIAgentStore.setGeminiAPIKey(trimmed.isEmpty ? nil : trimmed)
                        hasSavedGeminiKey = AIAgentStore.hasGeminiAPIKey()
                        geminiKeyInput = ""
                    }
                    .disabled(geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if hasSavedGeminiKey {
                        Button(loc("Delete", "Borrar"), role: .destructive) {
                            AIAgentStore.setGeminiAPIKey(nil)
                            hasSavedGeminiKey = AIAgentStore.hasGeminiAPIKey()
                            geminiKeyInput = ""
                        }
                    }
                }
            }
        }
    }

    /// Material names live in Config (Spanish); the English ones are added here.
    private func materialTitle(_ id: String, _ spanish: String) -> String {
        let english: [String: String] = [
            "clear": "Clear", "controlCenter": "Control Center",
            "notifications": "Notifications", "sidebar": "Sidebar",
        ]
        return loc(english[id] ?? spanish, spanish)
    }

    private func multiplier(_ value: Double) -> String {
        "\(Fmt.decimal(value, digits: 2))×"
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, label: @escaping (Double) -> String) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: range, step: step)
            Text(label(value.wrappedValue)).monospacedDigit().frame(width: 76, alignment: .trailing)
        }
    }
}
