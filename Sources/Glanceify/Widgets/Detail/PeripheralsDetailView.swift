import SwiftUI

// MARK: - 8. Periféricos USB

/// Everything hanging from the dock: cut, pause or replug each port, night mode, lighting of
/// the RGB keyboard and the Razer device, and audio (output, mic, format) of USB headsets.
struct PeripheralsDetailView: View {
    @State private var selectedID: String?
    @State private var renaming = false
    @State private var draftName = ""
    private var store: PeripheralsStore { PeripheralsStore.shared }
    private var controls: SystemControlsStore { SystemControlsStore.shared }
    private var state: AppState { AppState.shared }

    private var selected: PeripheralsStore.USBDevice? {
        store.devices.first { $0.id == selectedID } ?? store.devices.first
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                nightCard
                bluetoothCard
                ForEach(store.loads) { load in loadCard(load) }
                WidgetLabel(text: loc("Devices", "Dispositivos"), size: 11)
                ScrollView {
                    VStack(spacing: 6) {
                        if store.devices.isEmpty {
                            Text(loc("No USB devices connected", "No hay dispositivos USB conectados"))
                                .font(Fonts.text(12.5, weight: 500))
                                .foregroundStyle(state.palette.muted.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(store.devices) { device in deviceRow(device) }
                    }
                }
                if let message = store.statusMessage {
                    Text(message)
                        .font(Fonts.text(11.5, weight: 500))
                        .foregroundStyle(state.palette.warning.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            .frame(width: 340)

            Rectangle().fill(state.palette.line.color).frame(width: 1)

            ScrollView {
                if let device = selected {
                    detail(for: device)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                } else {
                    Text(loc("Plug something into the dock to control it from here.", "Conecta algo al dock para controlarlo desde aquí."))
                        .font(Fonts.text(13, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear {
            store.refresh()
            if selectedID == nil { selectedID = store.devices.first { $0.kind == .keyboard }?.id }
        }
    }

    // MARK: Left column

    private var bluetoothCard: some View {
        let on = store.bluetoothHighQuality
        return Button {
            store.setBluetoothHighQuality(!on)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "headphones")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(on ? state.palette.background.color : state.palette.accent.color)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(on ? loc("Bluetooth high quality on", "Bluetooth en alta calidad: activado") : loc("Bluetooth high quality off", "Bluetooth en alta calidad: apagado"))
                        .font(Fonts.text(13.5, weight: 650))
                        .foregroundStyle(on ? state.palette.background.color : state.palette.foreground.color)
                    Text(loc("Keeps the mic off Bluetooth headphones so they never drop to call quality",
                             "El micrófono no se queda en los audífonos Bluetooth, así no bajan a calidad de llamada"))
                        .font(Fonts.text(11, weight: 500))
                        .foregroundStyle(on ? state.palette.background.color.opacity(0.85) : state.palette.muted.color)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(on ? state.palette.accent.color : state.palette.foreground.color.opacity(0.06)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    private var nightCard: some View {
        let on = store.nightMode
        let kept = store.controllableDevices.filter { store.nightKeep.contains($0.modelKey) }.count
        return Button {
            store.setNightMode(!on)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: on ? "moon.zzz.fill" : "moon.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(on ? state.palette.background.color : state.palette.accent.color)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(on ? loc("Night mode on", "Modo noche activado") : loc("Night mode", "Modo noche"))
                        .font(Fonts.text(13.5, weight: 650))
                        .foregroundStyle(on ? state.palette.background.color : state.palette.foreground.color)
                    Text(on
                         ? loc("Click to turn everything back on", "Clic para volver a encender todo")
                         : kept == 0
                            ? loc("Lights out and every dock port cut, in one click", "Apaga luces y corta todos los puertos del dock de un clic")
                            : loc("Lights out and every dock port cut except \(kept) kept on", "Apaga luces y corta todo el dock menos \(kept) que mantienes"))
                        .font(Fonts.text(11, weight: 500))
                        .foregroundStyle(on ? state.palette.background.color.opacity(0.85) : state.palette.muted.color)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(on ? state.palette.accent.color : state.palette.foreground.color.opacity(0.06)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    private func loadCard(_ load: PeripheralsStore.BusLoad) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(load.title)
                    .font(Fonts.text(12.5, weight: 650))
                    .foregroundStyle(state.palette.foreground.color)
                Spacer()
                Text(loc("\(load.deviceCount) active", "\(load.deviceCount) activos"))
                    .font(Fonts.mono(10.5, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }
            gauge(loc("Keyboard, mouse and audio lane", "Carril de teclado, mouse y audio"), ratio: load.fullSpeedRatio)
            gauge(loc("High-speed lane (camera)", "Carril de alta velocidad (cámara)"), ratio: load.highSpeedRatio)
            Text(load.selfPowered
                 ? loc("\(load.powerMA) mA requested · dock has its own power", "\(load.powerMA) mA pedidos · el dock tiene alimentación propia")
                 : loc("\(load.powerMA) mA requested from the Mac port", "\(load.powerMA) mA pedidos al puerto del Mac"))
                .font(Fonts.mono(10.5, weight: 500))
                .foregroundStyle(state.palette.muted.color)
            if let advice = advice(for: load) {
                Text(advice)
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(state.palette.warning.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
        .help(loc("Worst-case estimate from each device's USB descriptors", "Estimación del peor caso según los descriptores USB de cada dispositivo"))
    }

    private func advice(for load: PeripheralsStore.BusLoad) -> String? {
        if load.fullSpeedRatio > 0.8 {
            return loc("This lane is nearly full: lower the headset format or move it to a Mac port.",
                       "Este carril está casi lleno: baja el formato de los audífonos o pásalos a un puerto del Mac.")
        }
        if load.highSpeedRatio > 0.8 {
            return loc("The camera can take almost the whole lane: pause it when you are not using it.",
                       "La cámara puede ocupar casi todo el carril: páusala cuando no la uses.")
        }
        if !load.selfPowered && load.powerMA > 1400 {
            return loc("Close to what one Mac port supplies (about 1500 mA).", "Cerca de lo que entrega un puerto del Mac (unos 1500 mA).")
        }
        return nil
    }

    private func gauge(_ title: String, ratio: Double) -> some View {
        let clamped = min(max(ratio, 0), 1)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                Spacer()
                Text("\(Int((ratio * 100).rounded())) %")
                    .font(Fonts.mono(10.5, weight: 600))
                    .foregroundStyle(ratio > 0.8 ? state.palette.warning.color : state.palette.foreground.color)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(state.palette.foreground.color.opacity(0.12))
                    Capsule().fill(ratio > 0.8 ? state.palette.warning.color : state.palette.accentFill.color)
                        .frame(width: max(4, proxy.size.width * CGFloat(clamped)))
                }
            }
            .frame(height: 5)
        }
    }

    private func stateText(_ device: PeripheralsStore.USBDevice) -> String {
        switch device.state {
        case .active: return loc("Active", "Activo")
        case .suspended: return loc("Paused", "Pausado")
        case .off: return loc("Off", "Apagado")
        case .direct: return loc("Mac port", "Puerto del Mac")
        }
    }

    private func stateColor(_ device: PeripheralsStore.USBDevice) -> Color {
        switch device.state {
        case .active, .direct: return state.palette.accent.color
        case .suspended: return state.palette.warning.color
        case .off: return state.palette.muted.color
        }
    }

    private func deviceRow(_ device: PeripheralsStore.USBDevice) -> some View {
        let isSelected = selected?.id == device.id
        return HStack(spacing: 10) {
            Image(systemName: device.kind.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(stateColor(device))
                .frame(width: 28, height: 28)
                .background(Circle().fill(stateColor(device).opacity(0.16)))
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(Fonts.text(13, weight: 600))
                    .foregroundStyle(device.state == .off ? state.palette.muted.color : state.palette.foreground.color)
                    .lineLimit(1)
                Text(stateText(device) + (device.controllable ? loc(" · port \(device.port)", " · puerto \(device.port)") : ""))
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if device.controllable {
                Button {
                    store.setPower(device, on: device.state == .off)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(device.state == .off ? state.palette.muted.color : state.palette.background.color)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(device.state == .off ? state.palette.foreground.color.opacity(0.10) : state.palette.accent.color))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                .help(device.state == .off
                      ? loc("Turn \(device.name) back on", "Volver a encender \(device.name)")
                      : loc("Cut the connection of \(device.name)", "Cortar la conexión de \(device.name)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(state.palette.foreground.color.opacity(isSelected ? 0.11 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(isSelected ? state.palette.accent.color.opacity(0.55) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture {
            selectedID = device.id
            renaming = false
        }
    }

    // MARK: Right pane

    @ViewBuilder
    private func detail(for device: PeripheralsStore.USBDevice) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            header(device)
            connectionSection(device)
            if device.kind == .keyboard, device.vendorID != 0x1532, store.keyboard != nil {
                keyboardLightSection
            }
            if device.vendorID == 0x1532, let razer = controls.razerDevice {
                razerSection(razer)
            }
            ForEach(store.endpoints(for: device)) { endpoint in
                audioSection(endpoint, device: device)
            }
            if device.kind == .headset {
                watchdogSection(device)
            }
            infoSection(device)
        }
    }

    private func header(_ device: PeripheralsStore.USBDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.kind.icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(stateColor(device))
                .frame(width: 44, height: 44)
                .background(Circle().fill(stateColor(device).opacity(0.16)))
            VStack(alignment: .leading, spacing: 2) {
                if renaming {
                    TextField(device.productName, text: $draftName)
                        .textFieldStyle(.plain)
                        .font(Fonts.text(17, weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                        .onSubmit {
                            store.rename(device, to: draftName)
                            renaming = false
                        }
                } else {
                    Text(device.name)
                        .font(Fonts.text(17, weight: 650))
                        .foregroundStyle(state.palette.foreground.color)
                }
                Text([device.vendor, device.productName != device.name ? device.productName : "", stateText(device)]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(Fonts.text(12, weight: 500))
                    .foregroundStyle(state.palette.muted.color)
            }
            Spacer()
            pill(renaming ? loc("Save", "Guardar") : loc("Rename", "Renombrar"), icon: "pencil") {
                if renaming {
                    store.rename(device, to: draftName)
                    renaming = false
                } else {
                    draftName = device.name
                    renaming = true
                }
            }
        }
    }

    private func connectionSection(_ device: PeripheralsStore.USBDevice) -> some View {
        section(loc("Connection", "Conexión")) {
            if device.controllable {
                HStack(spacing: 10) {
                    choice(loc("Active", "Activo"), subtitle: loc("Working normally", "Funcionando normal"), active: device.state == .active) {
                        if device.state == .off { store.setPower(device, on: true) } else { store.setSuspended(device, false) }
                    }
                    choice(loc("Paused", "Pausado"), subtitle: loc("Powered but silent", "Con energía, en silencio"), active: device.state == .suspended) {
                        if device.state == .off { store.setPower(device, on: true) } else { store.setSuspended(device, true) }
                    }
                    choice(loc("Off", "Apagado"), subtitle: loc("Stays cut until you turn it on", "Cortado hasta que lo enciendas"), active: device.state == .off) {
                        store.setPower(device, on: false)
                    }
                }
                HStack(spacing: 8) {
                    pill(loc("Reconnect", "Reconectar"), icon: "arrow.triangle.2.circlepath") { store.reconnect(device) }
                        .help(loc("Same as unplugging and plugging the cable back", "Equivale a desenchufar y volver a enchufar el cable"))
                    let keep = store.nightKeep.contains(device.modelKey)
                    pill(keep ? loc("Stays on in night mode ✓", "Sigue encendido en modo noche ✓") : loc("Keep on in night mode", "Mantener en modo noche"),
                         icon: "moon") { store.toggleNightKeep(device) }
                }
                if device.state == .off, store.sharesPower(device) {
                    note(loc("Off: the Mac no longer sees it (no video, no microphone, no data) and the sound left it. This dock keeps the 5 V on its ports even when every one is off, so a LED wired to the power, like this webcam's, stays lit and a headset keeps charging. Only unplugging it, or a hub with real per-port power switching, puts that light out.",
                             "Apagado: el Mac ya no lo ve (sin video, sin micrófono, sin datos) y el sonido salió de él. Este dock mantiene los 5 V en sus puertos aunque estén todos apagados, así que un LED conectado a la energía, como el de esta webcam, sigue prendido y unos audífonos siguen cargando. Solo desenchufarlo, o un hub con corte de energía real por puerto, apaga esa luz."))
                }
            } else {
                note(loc("Plugged straight into the Mac: macOS gives no switch for that port. Move it to the dock to cut, pause or reconnect it from here.",
                         "Está conectado directo al Mac: macOS no da interruptor para ese puerto. Pásalo al dock para cortarlo, pausarlo o reconectarlo desde aquí."))
            }
        }
    }

    // MARK: Lighting

    private var keyboardLightSection: some View {
        let light = store.keyboardLight
        let fine = store.keyboardHasFineBrightness
        return section(loc("Lighting", "Luces")) {
            Group {
                HStack(spacing: 8) {
                    pill(light.isOn ? loc("Lights on", "Luces encendidas") : loc("Lights off", "Luces apagadas"),
                         icon: light.isOn ? "lightbulb.fill" : "lightbulb.slash", active: light.isOn) {
                        store.toggleKeyboardLight()
                    }
                    Spacer(minLength: 0)
                }
                if fine {
                    ScrollableControlBar(
                        icon: "sun.max.fill", label: loc("Intensity", "Intensidad"), value: store.keyboardBrightnessRatio,
                        height: 20, fontSize: 13, muted: !light.isOn,
                        onIconClick: { store.toggleKeyboardLight() },
                        onScrollDelta: { store.adjustKeyboardBrightness(by: $0) },
                        onSet: { store.setKeyboardBrightness(ratio: $0) }
                    )
                } else {
                    steps(loc("Intensity", "Intensidad"), icon: "sun.max.fill", range: 1...5,
                          value: light.isOn ? light.brightness : 0) { level in
                        store.setKeyboardBrightness(ratio: Double(level) / 5)
                    }
                    steps(loc("Speed", "Velocidad"), icon: "speedometer", range: 0...5, value: light.speed) { store.setKeyboardSpeed($0) }
                    WidgetLabel(text: loc("Mode", "Modo"), size: 10.5)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
                    ForEach(fine ? [] : PeripheralsStore.lightModes) { mode in
                        let active = light.mode == mode.id
                        Button {
                            store.setKeyboardMode(mode.id)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 15)
                                Text(mode.name)
                                    .font(Fonts.text(11.5, weight: 600))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.07)))
                        }
                        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                    }
                }

                WidgetLabel(text: loc("Color", "Color"), size: 10.5)
                HStack(spacing: 8) {
                    ForEach(SystemControlsStore.razerPresets) { preset in
                        swatch(AnyShapeStyle(preset.color.color), name: preset.name,
                               active: !light.rainbow && SystemControlsStore.matchingPreset(for: light.color)?.id == preset.id) {
                            store.setKeyboardColor(preset.color)
                        }
                    }
                    if !fine {
                        swatch(AnyShapeStyle(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)),
                               name: loc("Rainbow", "Arcoíris"), active: light.rainbow) {
                            store.setKeyboardRainbow(true)
                        }
                    }
                    pill(loc("Custom…", "Personalizado…"), icon: "paintpalette.fill") { store.openKeyboardColorPanel() }
                    if !fine {
                        pill(light.reversed ? loc("Reversed ✓", "Invertido ✓") : loc("Reverse", "Invertir"), icon: "arrow.left.arrow.right") {
                            store.setKeyboardReversed(!light.reversed)
                        }
                    }
                }
                note(loc("The keyboard saves each change in its own memory and cannot be read back, so this shows what the dashboard last sent.",
                         "El teclado guarda cada cambio en su propia memoria y no se puede leer, así que aquí ves lo último que envió el dashboard."))
            }
        }
    }

    private func razerSection(_ razer: SystemControlsStore.RazerDevice) -> some View {
        section(loc("Lighting", "Luces")) {
            ScrollableControlBar(
                icon: "sun.max.fill", label: loc("Intensity", "Intensidad"), value: razer.brightness,
                height: 20, fontSize: 13, muted: razer.brightness <= 0.005 || razer.mode == .off,
                onIconClick: { controls.toggleRazerPower() },
                onScrollDelta: { controls.adjustRazerBrightness(by: $0) },
                onSet: { controls.setRazerBrightness($0) }
            )
            HStack(spacing: 8) {
                ForEach(SystemControlsStore.razerPresets) { preset in
                    swatch(AnyShapeStyle(preset.color.color), name: preset.name,
                           active: razer.mode == .staticColor && SystemControlsStore.matchingPreset(for: razer.staticColor)?.id == preset.id) {
                        controls.setRazerStaticColor(preset.color)
                    }
                }
                pill(loc("Custom…", "Personalizado…"), icon: "paintpalette.fill") { controls.openRazerColorPanel() }
            }
            HStack(spacing: 8) {
                pill(loc("Match dashboard", "Igualar al dashboard"), icon: "circle.lefthalf.filled", active: razer.mode == .dashboardSync) { controls.setRazerMode(.dashboardSync) }
                pill(loc("Spectrum", "Espectro"), icon: "rainbow", active: razer.mode == .spectrum) { controls.setRazerMode(.spectrum) }
                pill(loc("Wave ↑", "Ola ↑"), icon: "water.waves", active: razer.mode == .waveUp) { controls.setRazerMode(.waveUp) }
                pill(loc("Wave ↓", "Ola ↓"), icon: "water.waves", active: razer.mode == .waveDown) { controls.setRazerMode(.waveDown) }
                pill(loc("Off", "Apagar"), icon: "lightbulb.slash", active: razer.mode == .off) { controls.setRazerMode(.off) }
            }
        }
    }

    // MARK: Audio

    private func formatLabel(_ format: PeripheralsStore.AudioFormat) -> String {
        let khz = format.rate.truncatingRemainder(dividingBy: 1000) == 0
            ? String(Int(format.rate / 1000)) : String(format: "%.1f", format.rate / 1000)
        return "\(khz) kHz · \(format.bits) bit · \(format.channels) ch"
    }

    private func audioSection(_ endpoint: PeripheralsStore.AudioEndpoint, device: PeripheralsStore.USBDevice) -> some View {
        section(loc("Audio · \(endpoint.name)", "Audio · \(endpoint.name)")) {
            if endpoint.hasOutput {
                HStack(spacing: 8) {
                    pill(endpoint.isDefaultOutput ? loc("Mac output ✓", "Salida del Mac ✓") : loc("Use as output", "Usar como salida"),
                         icon: "speaker.wave.2.fill", active: endpoint.isDefaultOutput) { store.useAsOutput(endpoint) }
                    Spacer(minLength: 0)
                }
                if let volume = endpoint.outputVolume {
                    ScrollableControlBar(
                        icon: endpoint.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        label: loc("Volume", "Volumen"), value: volume, height: 20, fontSize: 13, muted: endpoint.outputMuted,
                        onIconClick: { store.setOutputMuted(endpoint, !endpoint.outputMuted) },
                        onScrollDelta: { store.setOutputVolume(endpoint, volume + $0) },
                        onSet: { store.setOutputVolume(endpoint, $0) }
                    )
                }
            }
            if endpoint.hasInput {
                HStack(spacing: 8) {
                    pill(endpoint.isDefaultInput ? loc("Mac microphone ✓", "Micrófono del Mac ✓") : loc("Use as microphone", "Usar como micrófono"),
                         icon: "mic.fill", active: endpoint.isDefaultInput) { store.useAsInput(endpoint) }
                    if endpoint.canMuteInput {
                        pill(endpoint.inputMuted ? loc("Mic off", "Micrófono apagado") : loc("Mic on", "Micrófono encendido"),
                             icon: endpoint.inputMuted ? "mic.slash.fill" : "mic.fill", active: !endpoint.inputMuted) {
                            store.setInputMuted(endpoint, !endpoint.inputMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if let gain = endpoint.inputVolume {
                    ScrollableControlBar(
                        icon: endpoint.inputMuted ? "mic.slash.fill" : "mic.fill",
                        label: loc("Mic level", "Nivel del micrófono"), value: gain, height: 20, fontSize: 13, muted: endpoint.inputMuted,
                        onIconClick: endpoint.canMuteInput ? { store.setInputMuted(endpoint, !endpoint.inputMuted) } : nil,
                        onScrollDelta: { store.setInputVolume(endpoint, gain + $0) },
                        onSet: { store.setInputVolume(endpoint, $0) }
                    )
                }
            }
            if endpoint.hasOutput, !endpoint.formats.isEmpty {
                WidgetLabel(text: loc("Sound quality", "Calidad de sonido"), size: 10.5)
                let best = PeripheralsStore.bestFormat(endpoint.formats)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 7, alignment: .leading)], alignment: .leading, spacing: 7) {
                    ForEach(endpoint.formats, id: \.self) { format in
                        let active = abs(format.rate - endpoint.sampleRate) < 0.5 && format.bits == endpoint.outputBits
                            && format.channels == endpoint.outputChannels
                        pill(formatLabel(format) + (format == best ? " ★" : ""), icon: nil, active: active) {
                            store.setFormat(endpoint, format)
                        }
                    }
                }
            } else if endpoint.sampleRates.count > 1 {
                WidgetLabel(text: loc("Sample rate", "Frecuencia de muestreo"), size: 10.5)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 7, alignment: .leading)], alignment: .leading, spacing: 7) {
                    ForEach(endpoint.sampleRates, id: \.self) { rate in
                        pill("\(Int(rate / 1000)) kHz", icon: nil, active: abs(rate - endpoint.sampleRate) < 0.5) {
                            store.setSampleRate(endpoint, rate)
                        }
                    }
                }
            }
        }
    }

    private func watchdogSection(_ device: PeripheralsStore.USBDevice) -> some View {
        let enabled = !store.guardDisabled.contains(device.modelKey)
        return section(loc("Stay connected", "Mantener conectado")) {
            HStack(spacing: 8) {
                pill(enabled ? loc("Protection on", "Protección activada") : loc("Protection off", "Protección apagada"),
                     icon: "bolt.horizontal.circle.fill", active: enabled) {
                    store.setGuardEnabled(device, !enabled)
                }
                if device.controllable {
                    pill(store.dockResetEscalation ? loc("Restart the dock as a last resort ✓", "Reiniciar el dock como último recurso ✓")
                                                     : loc("Restart the dock as a last resort", "Reiniciar el dock como último recurso"),
                         icon: "exclamationmark.arrow.circlepath", active: store.dockResetEscalation) {
                        store.setDockResetEscalation(!store.dockResetEscalation)
                    }
                }
            }
            if store.pinnedOutputUID != nil || store.pinnedInputUID != nil, enabled {
                note(loc("Sound and microphone are held on this headset.", "El sonido y el micrófono se mantienen en estos audífonos."))
            }
            if let drops = store.recentDrops[device.modelKey], drops > 0 {
                Text(loc("Dropped \(drops) time\(drops == 1 ? "" : "s") in the last 10 minutes; the sound was kept on it.",
                         "Se cayó \(drops) \(drops == 1 ? "vez" : "veces") en los últimos 10 minutos; el sonido se mantuvo en ellos."))
                    .font(Fonts.text(12, weight: 600))
                    .foregroundStyle(drops >= 3 ? state.palette.warning.color : state.palette.foreground.color)
                if drops >= 3 {
                    note(loc("Many drops in a row usually mean the battery is full and the headset resets on every charge top-up. Letting it run down a little, or powering the dock from its own charger, stops it.",
                             "Muchas caídas seguidas suelen ser la batería llena: los audífonos se reinician en cada recarga. Dejar que baje un poco, o darle al dock su propio cargador, lo corta."))
                }
            }
            if let twin = store.bluetoothTwin(of: device) {
                note(loc("\(twin.name) is also paired over Bluetooth. If it switches between cable and radio, unpair it on the Mac or turn its Bluetooth off.",
                         "\(twin.name) también está emparejado por Bluetooth. Si salta entre cable y radio, olvídalo en el Mac o apágale el Bluetooth."))
            }
            if let status = store.recoveryStatus[device.modelKey] {
                Text(status)
                    .font(Fonts.text(12, weight: 600))
                    .foregroundStyle(state.palette.warning.color)
            }
            note(loc("When the headset resets for a moment (it happens when the battery fills up while it plays), macOS sends the sound to the Mac. The dashboard holds the speakers muted for that moment and puts the sound and the microphone back on the headset as soon as it returns. If it does not return, it replugs its port by itself; the last resort restarts the whole dock and cuts keyboard and mouse for about two seconds. Charging cannot be switched off from the Mac: the cable carries power whenever it carries sound.",
                     "Cuando los audífonos se reinician un instante (pasa al llenarse la batería mientras suenan), macOS manda el sonido a la Mac. El dashboard mantiene los parlantes en silencio ese instante y devuelve el sonido y el micrófono a los audífonos en cuanto vuelven. Si no vuelven, reconecta su puerto solo; el último recurso reinicia todo el dock y corta teclado y mouse unos dos segundos. La carga no se puede apagar desde el Mac: el cable lleva energía siempre que lleva sonido."))
        }
    }

    private func infoSection(_ device: PeripheralsStore.USBDevice) -> some View {
        let lane = device.linkBps < 480_000_000 ? PeripheralsStore.fullSpeedBudgetPerMs : PeripheralsStore.highSpeedBudgetPerMs
        let share = device.periodicBytesPerMs / lane
        var parts = [
            String(format: "USB %04x:%04x", device.vendorID, device.productID),
            PeripheralsStore.speedLabel(device.linkBps),
            loc("\(device.maxPowerMA) mA requested", "\(device.maxPowerMA) mA pedidos"),
        ]
        if device.present, device.linkBps < 5_000_000_000 {
            parts.append(loc("up to \(Int((share * 100).rounded())) % of its lane", "hasta \(Int((share * 100).rounded())) % de su carril"))
        }
        return Text(parts.joined(separator: " · "))
            .font(Fonts.mono(11, weight: 500))
            .foregroundStyle(state.palette.muted.color)
    }

    // MARK: Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetLabel(text: title, size: 11)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Fonts.text(11.5, weight: 450))
            .foregroundStyle(state.palette.muted.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ title: String, subtitle: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Fonts.text(13, weight: 650))
                    .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                Text(subtitle)
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(active ? state.palette.background.color.opacity(0.85) : state.palette.muted.color)
                    .lineLimit(2)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.06)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    private func swatch(_ fill: AnyShapeStyle, name: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(active ? Color.white : Color.white.opacity(0.28), lineWidth: active ? 2 : 0.75))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        .help(name)
    }

    private func pill(_ title: String, icon: String?, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
                    .font(Fonts.text(11.5, weight: 600))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    /// A row of numbered steps for the keyboard's 0…5 hardware levels.
    private func steps(_ title: String, icon: String, range: ClosedRange<Int>, value: Int, onSet: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(state.palette.accent.color)
                .frame(width: 16)
            Text(title)
                .font(Fonts.text(12.5, weight: 500))
                .foregroundStyle(state.palette.foreground.color)
                .frame(width: 78, alignment: .leading)
            ForEach(Array(range), id: \.self) { level in
                let filled = level <= value
                Button {
                    onSet(level)
                } label: {
                    Text("\(level)")
                        .font(Fonts.mono(11.5, weight: 600))
                        .foregroundStyle(filled ? state.palette.background.color : state.palette.foreground.color)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(filled ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            }
        }
    }
}
