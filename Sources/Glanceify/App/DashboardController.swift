import AppKit
import ServiceManagement

/// Actions widgets can trigger without knowing the controller.
enum AppActions {
    static var openSettings: (() -> Void)?
    static var addTodo: (() -> Void)?
}

/// Owns the window, the active template and rotation, and the menu-bar item.
final class DashboardController: NSObject, NSMenuDelegate {
    private let configStore = ConfigStore()
    private let templateStore = TemplateStore()
    private let theme = ThemeController()
    private let dashboardView = DashboardView(frame: .zero)
    private var window: DashboardWindow?
    private var statusItem: NSStatusItem?
    private var rotationTimer: Timer?
    private var currentTemplateID: String?
    private var userPaused = false
    private var observers: [NSObjectProtocol] = []

    func start() {
        configStore.onChange = { [weak self] config in self?.configChanged(config) }
        configStore.start()
        ensureLaunchAtLogin()
        AppState.shared.config = configStore.config
        ClockModel.shared.updateTimeZone(configStore.config.general.timeZone)
        ClockModel.shared.updateLanguage(configStore.config.general.language)
        templateStore.onChange = { [weak self] in self?.templatesChanged() }
        templateStore.start()

        theme.onChange = { [weak self] in
            self?.dashboardView.applyStyle()
            SystemControlsStore.shared.syncRazerWithDashboardIfNeeded(AppState.shared.palette)
        }
        theme.start()
        ActivityGate.shared.onChange = { [weak self] in self?.applyActivity() }
        ActivityGate.shared.start()
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyActivity() }
        })
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, DetailOverlayStore.didChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.engagementChanged() }
            })
        }
        dashboardView.onPointerChange = { [weak self] in self?.engagementChanged() }
        AppActions.openSettings = { [weak self] in self?.openSettings() }
        AppActions.addTodo = { [weak self] in self?.showQuickEntry() }
        PlannerStore.shared.start()
        AgentsStore.shared.start()
        AIActivityStore.shared.start()
        AIAgentStore.shared.start()
        MessagesStore.shared.start()
        SystemControlsStore.shared.start()
        AppMixer.shared.start()
        PeripheralsStore.shared.start()
        MediaStore.shared.onMusicActivityChange = { [weak self] in
            self?.updateMusicBackground()
        }
        MediaStore.shared.start()
        MailStore.shared.saveAccounts = { [weak self] accounts in self?.configStore.update { $0.widgets.mail.accounts = accounts } }
        registerHotKeys()
        setUpStatusItem()
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileWindow() }
        })
        reconcileWindow()
        installSnapshotSignal()
        if !Demo.isOn { JarvisPermissions.requestIfNeeded() }
        if CommandLine.arguments.contains("--settings") { openSettings() }
    }

    // MARK: Shortcuts

    private lazy var quickEntry = QuickEntryPanel()

    private func registerHotKeys() {
        guard !Demo.isOn else { return }
        let hotkeys = configStore.config.hotkeys
        HotKeyCenter.shared.register([
            (hotkeys.addTodo, { [weak self] in self?.showQuickEntry() }),
            (hotkeys.togglePrivacy, { [weak self] in self?.configStore.update { $0.privacy.hideContent.toggle() } }),
        ])
    }

    private func showQuickEntry() {
        let planner = PlannerStore.shared
        guard planner.reminderAccess == .granted else {
            planner.requestAccess(for: .reminder)
            return
        }
        if quickEntry.isVisible {
            quickEntry.orderOut(nil)
            return
        }
        let list = planner.todoListName.isEmpty ? loc("Reminders", "Recordatorios") : planner.todoListName
        quickEntry.present(hint: loc("Enter to save to «\(list)» · Esc to cancel", "Enter para guardar en «\(list)» · Esc para cancelar")) { text in
            PlannerStore.shared.addTodo(text)
        }
    }

    func flushConfig() { configStore.flush() }

    // MARK: Diagnostics

    private var snapshotSignal: DispatchSourceSignal?
    private var speechTestSignal: DispatchSourceSignal?

    /// `kill -USR1 <pid>` logs the app's state and, when the Settings window is open, draws it
    /// into `snapshot-settings.png` in Application Support. (The dashboard itself is not drawn
    /// here: rendering its layer tree in software stalls the main thread. Use a screenshot.)
    private func installSnapshotSignal() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.writeDiagnostics() }
        }
        source.resume()
        snapshotSignal = source

        // `kill -USR2 <pid>`: Jarvis reads a long test line, to try talking over it.
        signal(SIGUSR2, SIG_IGN)
        let speech = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        speech.setEventHandler {
            MainActor.assumeIsolated {
                Diagnostics.log("jarvis test: speaking (listen permission \(JarvisPermissions.granted))")
                AIAgentStore.shared.speakJarvisBriefing("This is a test of my listening, sir. I shall keep talking for a little while, so that you may interrupt me whenever you like. In the meantime, the systems remain nominal, the weather is mild, and your evening is entirely clear of commitments.")
            }
        }
        speech.resume()
        speechTestSignal = speech
    }

    private func writeDiagnostics() {
        SettingsWindowController.shared.writeSnapshot(to: AppPaths.supportDir.appendingPathComponent("snapshot-settings.png"))
        let visible = window?.occlusionState.contains(.visible) == true
        Diagnostics.log("state template=\(currentTemplateID ?? "none") visible=\(visible) active=\(isActive) eco=\(AppState.shared.ecoMode) \(PermissionProbe.summary())")
    }

    // MARK: Window

    /// Puts the window on the configured screen, or hides everything when that screen is absent.
    private func reconcileWindow() {
        guard !userPaused, let screen = ScreenResolver.target(for: configStore.config.display) else {
            window?.orderOut(nil)
            applyActivity()
            return
        }
        let window = self.window ?? {
            let created = DashboardWindow(screen: screen)
            created.contentView = dashboardView
            self.window = created
            return created
        }()
        let safeTop = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        dashboardView.safeTop = safeTop
        if screen.safeAreaInsets.top > 0 {
            let minX: CGFloat
            let maxX: CGFloat
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
                minX = left.maxX - screen.frame.minX
                maxX = right.minX - screen.frame.minX
            } else {
                minX = (screen.frame.width - 160) / 2
                maxX = minX + 160
            }
            dashboardView.notchRect = maxX > minX
                ? CGRect(x: minX, y: 0, width: maxX - minX, height: safeTop)
                : .zero
        } else {
            dashboardView.notchRect = .zero
        }
        theme.setScreen(screen)
        if window.frame != screen.frame {
            window.setFrame(screen.frame, display: true)
        }
        let wasVisible = window.isVisible
        window.orderFrontRegardless()
        showTemplate(resolveTemplate(), animated: !wasVisible || dashboardView.template == nil)
        applyActivity()
    }

    // MARK: Activity

    private var activityTimer: Timer?
    private var wasActive: Bool?
    private var wasAmbient: Bool?
    /// Someone is using the dashboard, not just leaving it on screen.
    private var focused = false
    private var focusHold: Timer?

    /// Frontmost, pointer over it, or a detail view open.
    private var isEngaged: Bool {
        NSApp.isActive || dashboardView.pointerInside || DetailOverlayStore.shared.isOpen
    }

    /// Goes live at once on engagement; drops to ambient 15 s after the last of it, so moving the
    /// pointer across the screen does not flip modes back and forth.
    private func engagementChanged() {
        if isEngaged {
            focusHold?.invalidate()
            focusHold = nil
            setFocused(true)
        } else if focused, focusHold == nil {
            let timer = Timer(timeInterval: 15, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.focusHold = nil
                    if !self.isEngaged { self.setFocused(false) }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            focusHold = timer
        }
    }

    private func setFocused(_ focused: Bool) {
        guard focused != self.focused else { return }
        self.focused = focused
        applyActivity()
    }

    /// True while someone can actually see the dashboard.
    private var isActive: Bool {
        guard let window, window.isVisible, !userPaused else { return false }
        return ActivityGate.shared.isAwake && window.occlusionState.contains(.visible)
    }

    /// Starts or pauses everything that costs CPU: sampling, background motion, rotation.
    /// Three levels: hidden (everything stopped), ambient (on screen, nobody using it: still
    /// frames and slow polling) and live.
    private func applyActivity() {
        let active = isActive
        let ambient = active && !focused
        let eco = ActivityGate.shared.ecoMode
        let ecoChanged = AppState.shared.ecoMode != eco
        if ecoChanged { AppState.shared.ecoMode = eco }
        let activeChanged = active != wasActive
        let ambientChanged = ambient != wasAmbient
        guard activeChanged || ambientChanged || ecoChanged else { return }
        wasActive = active
        wasAmbient = ambient
        AppState.shared.ambient = ambient
        dashboardView.background.setPaused(!active || ambient)
        MailStore.shared.setActive(active)
        MediaStore.shared.setActive(active)
        SystemControlsStore.shared.setActive(active)
        PeripheralsStore.shared.setActive(active)
        AgentsStore.shared.setActive(active)
        if activeChanged || ambientChanged { AIActivityStore.shared.setActive(active, ambient: ambient) }
        MessagesStore.shared.setActive(active)
        PlannerStore.shared.setActive(active)
        theme.setActive(active)
        AIAgentStore.shared.setPaused(userPaused)
        if active {
            let base = configStore.config.widgets.metrics.sampleSeconds * (eco ? 2 : 1)
            MetricsStore.shared.start(interval: ambient ? max(base * 5, 5) : base)
            if ecoChanged {
                dashboardView.applyStyle()
                SystemControlsStore.shared.refreshTimerForEco()
            }
            if ecoChanged || ambientChanged { MediaStore.shared.refreshTimerForEco() }
            if activeChanged {
                scheduleRotation()
                let timer = Timer(timeInterval: 12, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateBackgroundActivity() }
                }
                timer.tolerance = 3
                RunLoop.main.add(timer, forMode: .common)
                activityTimer?.invalidate()
                activityTimer = timer
            }
            updateBackgroundActivity()
        } else {
            MetricsStore.shared.stop()
            stopRotation()
            activityTimer?.invalidate()
            activityTimer = nil
        }
        Diagnostics.log("activity active=\(active) ambient=\(ambient) eco=\(eco)")
    }

    private func updateBackgroundActivity() {
        let load = (MetricsStore.shared.cpu.current ?? 0) / 100
        let base = configStore.config.appearance.background.speed * (AppState.shared.ecoMode ? 0.6 : 1)
        dashboardView.background.setActivity(load: load, base: base)
        updateMusicBackground()
    }

    private func updateMusicBackground() {
        guard isActive else { return }
        let media = MediaStore.shared
        let playing = media.items.contains(where: \.isPlaying)
        let intensity = media.musicIntensity * (AppState.shared.ecoMode ? 0.75 : 1.0)
        dashboardView.background.setMusicState(
            playing: playing,
            intensity: intensity,
            cadence: media.musicCadence,
            trackKey: media.primaryPlayingTrackKey
        )
    }

    // MARK: Templates

    private var rotationList: [LayoutTemplate] {
        let layout = configStore.config.layout
        if let pinned = templateStore.template(id: layout.pinnedTemplate) { return [pinned] }
        let allowed = templateStore.templates.filter { !layout.excludedTemplates.contains($0.id) }
        return allowed.isEmpty ? templateStore.templates : allowed
    }

    private func resolveTemplate() -> LayoutTemplate? {
        let list = rotationList
        return list.first { $0.id == currentTemplateID } ?? list.first
    }

    private func showTemplate(_ template: LayoutTemplate?, animated: Bool) {
        guard let template else {
            dashboardView.showNotice(loc("No valid templates. Check the templates folder from the menu.", "No hay plantillas válidas. Revisa la carpeta de plantillas desde el menú."))
            return
        }
        dashboardView.showNotice(nil)
        currentTemplateID = template.id
        dashboardView.show(template, animated: animated)
    }

    private func advance() {
        let list = rotationList
        guard list.count > 1 else { return }
        let index = list.firstIndex { $0.id == currentTemplateID } ?? -1
        showTemplate(list[(index + 1) % list.count], animated: true)
    }

    private func scheduleRotation() {
        stopRotation()
        let layout = configStore.config.layout
        guard layout.rotate, rotationList.count > 1, isActive else { return }
        let timer = Timer(timeInterval: layout.intervalSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        timer.tolerance = min(5, layout.intervalSeconds * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        rotationTimer = timer
    }

    private func stopRotation() {
        rotationTimer?.invalidate()
        rotationTimer = nil
    }

    private func configChanged(_ config: AppConfig) {
        let previous = AppState.shared.config
        AppState.shared.config = config
        if previous.hotkeys != config.hotkeys { registerHotKeys() }
        if previous.general.timeZone != config.general.timeZone { ClockModel.shared.updateTimeZone(config.general.timeZone) }
        if previous.general.language != config.general.language { ClockModel.shared.updateLanguage(config.general.language) }
        if previous.widgets.calendar != config.widgets.calendar || previous.widgets.todos != config.widgets.todos {
            PlannerStore.shared.refresh()
        }
        if previous.widgets.messages != config.widgets.messages { MessagesStore.shared.refresh() }
        if previous.widgets.mail != config.widgets.mail { MailStore.shared.settingsChanged() }
        // Only the colour source changes the palette; glass and layout settings must not make
        // the wallpaper be analysed again on every slider tick.
        theme.refresh(force: previous.appearance.colorMode != config.appearance.colorMode
            || previous.appearance.manualColor != config.appearance.manualColor)
        dashboardView.applyStyle()
        if let template = dashboardView.template, resolveTemplate()?.id == template.id {
            // Same template: re-resolve in case pinned widgets changed.
            dashboardView.show(template, animated: true)
        }
        wasActive = nil
        reconcileWindow()
    }

    private func templatesChanged() {
        guard window?.isVisible == true else { return }
        showTemplate(resolveTemplate(), animated: true)
        scheduleRotation()
    }

    // MARK: Menu bar

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Glanceify")
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let layout = configStore.config.layout

        let next = menu.addItem(withTitle: loc("Next template", "Plantilla siguiente"), action: #selector(nextTemplate), keyEquivalent: "")
        next.target = self
        next.isEnabled = rotationList.count > 1 && window?.isVisible == true
        menu.addItem(.separator())

        for template in templateStore.templates {
            let item = menu.addItem(withTitle: template.name, action: #selector(selectTemplate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = template.id
            item.state = template.id == currentTemplateID ? .on : .off
        }
        menu.addItem(.separator())

        let pin = menu.addItem(withTitle: loc("Pin current template", "Fijar la plantilla actual"), action: #selector(togglePin), keyEquivalent: "")
        pin.target = self
        pin.state = layout.pinnedTemplate != nil ? .on : .off
        let rotate = menu.addItem(withTitle: loc("Auto-rotate", "Rotación automática"), action: #selector(toggleRotation), keyEquivalent: "")
        rotate.target = self
        rotate.state = layout.rotate ? .on : .off
        let clockFaces = menu.addItem(withTitle: loc("Clock design", "Diseño del reloj"), action: nil, keyEquivalent: "")
        clockFaces.submenu = buildClockFaceSubmenu()
        menu.addItem(.separator())

        if let razer = SystemControlsStore.shared.razerDevice {
            let razerItem = menu.addItem(withTitle: "Razer Chroma · \(razer.shortName)", action: nil, keyEquivalent: "")
            razerItem.image = razer.mode == .spectrum || razer.mode == .waveUp || razer.mode == .waveDown
                ? RazerMenuSwatch.spectrum()
                : RazerMenuSwatch.dot(rgba: razer.staticColor)
            razerItem.submenu = buildRazerSubmenu(for: razer)
            menu.addItem(.separator())
        }

        let peripherals = PeripheralsStore.shared
        if !peripherals.controllableDevices.isEmpty {
            let off = peripherals.offCount
            let title = off > 0 ? loc("USB peripherals · \(off) off", "Periféricos USB · \(off) apagados") : loc("USB peripherals", "Periféricos USB")
            let usbItem = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            usbItem.image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: nil)
            usbItem.submenu = buildPeripheralsSubmenu()
            menu.addItem(.separator())
        }

        let settings = menu.addItem(withTitle: loc("Settings…", "Ajustes…"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        let privacy = menu.addItem(withTitle: loc("Hide message and email content", "Ocultar contenido de mensajes y correos"), action: #selector(togglePrivacy), keyEquivalent: "")
        privacy.target = self
        privacy.state = configStore.config.privacy.hideContent ? .on : .off
        let aiScan = menu.addItem(withTitle: loc("Scan with AI now", "Escanear con IA ahora"), action: #selector(scanWithAI), keyEquivalent: "")
        aiScan.target = self
        menu.addItem(NSMenuItem.separator())
        let pause = menu.addItem(withTitle: userPaused ? loc("Resume dashboard", "Reanudar panel") : loc("Pause dashboard", "Pausar panel"), action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        let config = menu.addItem(withTitle: loc("Open config.json", "Abrir config.json"), action: #selector(openConfig), keyEquivalent: "")
        config.target = self
        let folder = menu.addItem(withTitle: loc("Open templates folder", "Abrir carpeta de plantillas"), action: #selector(openLayouts), keyEquivalent: "")
        folder.target = self

        let notices = currentNotices()
        if !notices.isEmpty {
            menu.addItem(.separator())
            for notice in notices {
                let item = menu.addItem(withTitle: notice, action: nil, keyEquivalent: "")
                item.isEnabled = false
            }
        }
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: loc("Quit Glanceify", "Salir de Glanceify"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
    }

    private func currentNotices() -> [String] {
        var notices: [String] = []
        if let error = configStore.lastError { notices.append(error) }
        for (file, issues) in templateStore.problems.sorted(by: { $0.key < $1.key }) {
            for issue in issues { notices.append("\(file): \(issue)") }
        }
        if !userPaused, ScreenResolver.target(for: configStore.config.display) == nil {
            notices.append(loc("Target display unavailable; the dashboard is hidden.", "La pantalla destino no está disponible; el panel está oculto."))
        }
        return notices
    }

    @objc private func nextTemplate() { advance(); scheduleRotation() }

    @objc private func selectTemplate(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let template = templateStore.template(id: id) else { return }
        if configStore.config.layout.pinnedTemplate != nil {
            configStore.update { $0.layout.pinnedTemplate = id }
        }
        showTemplate(template, animated: true)
        scheduleRotation()
    }

    @objc private func togglePin() {
        let current = currentTemplateID
        configStore.update { config in
            config.layout.pinnedTemplate = config.layout.pinnedTemplate == nil ? current : nil
        }
    }

    @objc private func toggleRotation() {
        configStore.update { $0.layout.rotate.toggle() }
    }

    // MARK: Clock faces

    private func buildClockFaceSubmenu() -> NSMenu {
        let sub = NSMenu()
        let clock = configStore.config.widgets.clock
        for face in ClockFaceID.allCases {
            let item = sub.addItem(withTitle: face.title(spanish: ClockModel.isSpanish), action: #selector(selectClockFace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = face.rawValue
            item.state = !clock.rotate && clock.face == face.rawValue ? .on : .off
        }
        sub.addItem(.separator())
        let rotate = sub.addItem(withTitle: loc("Rotate designs every \(Int(clock.rotateMinutes)) min", "Rotar diseños cada \(Int(clock.rotateMinutes)) min"), action: #selector(toggleClockFaceRotation), keyEquivalent: "")
        rotate.target = self
        rotate.state = clock.rotate ? .on : .off
        return sub
    }

    /// Picking a face fixes it (stops the face rotation).
    @objc private func selectClockFace(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        configStore.update { config in
            config.widgets.clock.face = id
            config.widgets.clock.rotate = false
        }
    }

    @objc private func toggleClockFaceRotation() {
        configStore.update { $0.widgets.clock.rotate.toggle() }
    }

    @objc private func togglePause() {
        userPaused.toggle()
        AIAgentStore.shared.setPaused(userPaused)
        reconcileWindow()
    }

    @objc private func togglePrivacy() { configStore.update { $0.privacy.hideContent.toggle() } }

    @objc func openSettings() {
        SettingsWindowController.shared.widgetRect = { [weak self] kind in self?.dashboardView.unitRect(for: kind) }
        SettingsWindowController.shared.show(configStore: configStore, templateStore: templateStore)
    }

    @objc private func scanWithAI() { AIAgentStore.shared.scanNow(forceMorningBriefing: true, speakOnComplete: true) }
    @objc private func openConfig() { NSWorkspace.shared.open(AppPaths.configFile) }
    @objc private func openLayouts() { NSWorkspace.shared.open(AppPaths.layoutsDir) }
    @objc private func quit() { NSApp.terminate(nil) }

    /// Opening at login is on by default. It is switched on once for every install (also for
    /// configs written when the default was off), and kept registered while the setting is on,
    /// since replacing the app in /Applications can drop the registration.
    private func ensureLaunchAtLogin() {
        guard !Demo.isOn else { return }
        let defaults = UserDefaults.standard
        let migrationKey = "gfy.login.defaultOn"
        if !defaults.bool(forKey: migrationKey) {
            defaults.set(true, forKey: migrationKey)
            if !configStore.config.general.launchAtLogin {
                configStore.update { $0.general.launchAtLogin = true }
            }
        }
        guard configStore.config.general.launchAtLogin else { return }
        let service = SMAppService.mainApp
        guard service.status != .enabled else { return }
        do {
            try service.register()
            Diagnostics.log("login item: registered (\(service.status.rawValue))")
        } catch {
            Diagnostics.log("login item: register failed \((error as NSError).code) status \(service.status.rawValue)")
        }
    }

    // MARK: USB peripherals menu bar

    private func buildPeripheralsSubmenu() -> NSMenu {
        let store = PeripheralsStore.shared
        let sub = NSMenu()
        let night = sub.addItem(withTitle: loc("Night mode (lights out, cut every port)", "Modo noche (apaga luces y corta todos los puertos)"), action: #selector(toggleNightMode), keyEquivalent: "")
        night.target = self
        night.state = store.nightMode ? .on : .off
        night.image = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: nil)
        sub.addItem(.separator())
        for device in store.controllableDevices {
            let item = sub.addItem(withTitle: device.name, action: #selector(togglePeripheralPower(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.id
            item.state = device.state == .off ? .off : .on
            item.image = NSImage(systemSymbolName: device.kind.icon, accessibilityDescription: nil)
        }
        sub.addItem(.separator())
        let open = sub.addItem(withTitle: loc("Open peripherals panel…", "Abrir panel de periféricos…"), action: #selector(openPeripherals), keyEquivalent: "")
        open.target = self
        return sub
    }

    @objc private func toggleNightMode() {
        PeripheralsStore.shared.setNightMode(!PeripheralsStore.shared.nightMode)
    }

    @objc private func togglePeripheralPower(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let device = PeripheralsStore.shared.devices.first(where: { $0.id == id }) else { return }
        PeripheralsStore.shared.setPower(device, on: device.state == .off)
    }

    @objc private func openPeripherals() {
        DetailOverlayStore.shared.open(.peripherals)
    }

    // MARK: Razer Chroma menu bar

    private func buildRazerSubmenu(for device: SystemControlsStore.RazerDevice) -> NSMenu {
        let sub = NSMenu()
        let syncColor = SystemControlsStore.vividLEDColor(from: AppState.shared.palette.seed)
        let syncItem = sub.addItem(withTitle: loc("Match Dashboard", "Igualar al Dashboard"), action: #selector(selectRazerMode(_:)), keyEquivalent: "")
        syncItem.target = self
        syncItem.representedObject = SystemControlsStore.RazerLightingMode.dashboardSync.rawValue
        syncItem.image = RazerMenuSwatch.dot(rgba: syncColor)
        syncItem.state = device.mode == .dashboardSync ? .on : .off

        sub.addItem(.separator())

        for preset in SystemControlsStore.razerPresets {
            let item = sub.addItem(withTitle: preset.name, action: #selector(selectRazerPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            item.image = RazerMenuSwatch.dot(rgba: preset.color)
            let isSelected = device.mode == .staticColor
                && SystemControlsStore.matchingPreset(for: device.staticColor)?.id == preset.id
            item.state = isSelected ? .on : .off
        }

        let custom = sub.addItem(withTitle: loc("Custom color…", "Color personalizado…"), action: #selector(openRazerCustomColor), keyEquivalent: "")
        custom.target = self

        sub.addItem(.separator())

        let effects: [(String, SystemControlsStore.RazerLightingMode, Bool)] = [
            (loc("RGB spectrum", "Espectro RGB"), .spectrum, true),
            (loc("RGB wave ↑", "Ola RGB ↑"), .waveUp, true),
            (loc("RGB wave ↓", "Ola RGB ↓"), .waveDown, true),
            (loc("Lights off", "Apagar luces"), .off, false),
        ]
        for (title, mode, hasRainbow) in effects {
            let item = sub.addItem(withTitle: title, action: #selector(selectRazerMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            if hasRainbow { item.image = RazerMenuSwatch.spectrum() }
            item.state = device.mode == mode ? .on : .off
        }

        sub.addItem(.separator())

        let pct = Int((device.brightness * 100).rounded())
        let header = sub.addItem(withTitle: loc("Current brightness: \(pct)%", "Brillo actual: \(pct) %"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        for level in [100, 75, 50, 25, 0] {
            let title = level == 0 ? loc("Brightness 0% (Off)", "Brillo 0 % (Apagar)") : loc("Brightness \(level)%", "Brillo \(level) %")
            let item = sub.addItem(withTitle: title, action: #selector(selectRazerBrightness(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Double(level) / 100.0
            item.state = abs(pct - level) <= 3 ? .on : .off
        }
        return sub
    }

    @objc private func selectRazerPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let preset = SystemControlsStore.razerPresets.first(where: { $0.id == id }) else { return }
        SystemControlsStore.shared.setRazerStaticColor(preset.color)
    }

    @objc private func selectRazerMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = SystemControlsStore.RazerLightingMode(rawValue: raw) else { return }
        SystemControlsStore.shared.setRazerMode(mode)
    }

    @objc private func selectRazerBrightness(_ sender: NSMenuItem) {
        guard let val = sender.representedObject as? Double else { return }
        SystemControlsStore.shared.setRazerBrightness(val)
    }

    @objc private func openRazerCustomColor() {
        SystemControlsStore.shared.openRazerColorPanel()
    }
}
