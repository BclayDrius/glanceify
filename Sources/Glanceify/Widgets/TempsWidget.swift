import SwiftUI

/// Fan speed & thermal trend status, plus live controls for audio output device, volume,
/// per-display brightness, and keyboard backlight. (Sensor temperatures now live alongside
/// each resource metric in `ResourcesWidget`.)
struct TempsWidget: View {
    let slot: SlotContext
    @State private var lastScrubSlot: Int?
    private var store: MetricsStore { MetricsStore.shared }
    private var controls: SystemControlsStore { SystemControlsStore.shared }
    private var peripherals: PeripheralsStore { PeripheralsStore.shared }
    private var state: AppState { AppState.shared }
    private var mixer: AppMixer { AppMixer.shared }

    private var fansText: String? {
        let fans = controls.fanReadings.isEmpty ? (store.temps?.fans ?? []) : controls.fanReadings
        guard !fans.isEmpty else { return nil }
        let suffix = controls.fanMode == .automatic ? "" : " · Manual"
        if fans.allSatisfy({ $0.rpm < 1 }) && controls.fanMode == .automatic { return loc("off", "apagados") }
        return fans.map { String(Int($0.rpm.rounded())) }.joined(separator: " · ") + "\u{00A0}rpm" + suffix
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pads = WidgetLayout.framePadding(for: size)
            let inner = CGSize(width: max(40, size.width - pads.horizontal * 2), height: max(40, size.height - pads.vertical * 2))
            content(in: inner)
                .frame(width: inner.width, height: inner.height, alignment: .topLeading)
                .clipped()
                .padding(.horizontal, pads.horizontal)
                .padding(.vertical, pads.vertical)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func content(in size: CGSize) -> some View {
        let wide = size.width >= 340 && size.width > size.height * 1.35
        let spacing = max(5, min(size.width, size.height) * 0.035)

        if wide {
            let leftWidth = min(max(size.width * 0.34, 110), 185)
            let rightWidth = max(110, size.width - leftWidth - spacing * 2 - 1)
            HStack(alignment: .top, spacing: spacing) {
                thermalStatus(in: CGSize(width: leftWidth, height: size.height), narrow: true)
                    .frame(width: leftWidth, height: size.height, alignment: .topLeading)
                    .clipped()
                Rectangle()
                    .fill(state.palette.line.color)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                controlsColumn(in: CGSize(width: rightWidth, height: size.height))
                    .frame(width: rightWidth, height: size.height, alignment: .topLeading)
                    .clipped()
            }
        } else {
            let footSize = WidgetLayout.adaptiveRowFont(in: size, scale: state.textScale, heightFactor: 0.055, widthFactor: 0.052, minSize: 9.5, maxSize: 13)
            VStack(alignment: .leading, spacing: spacing) {
                thermalStatusStrip(size: footSize)
                Rectangle()
                    .fill(state.palette.line.color)
                    .frame(height: 1)
                    .frame(maxWidth: .infinity)
                GeometryReader { ctrlProxy in
                    controlsColumn(in: ctrlProxy.size)
                        .frame(width: ctrlProxy.size.width, height: ctrlProxy.size.height, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func thermalStatusStrip(size: CGFloat) -> some View {
        if !store.hasDetail {
            Text(loc("Reading sensors…", "Leyendo sensores…"))
                .font(Fonts.text(size, weight: 500))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(1)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let fansText {
                    fansLine(fansText, size: size)
                }
                Button {
                    DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
                } label: {
                    trendView(size: size, lineLimit: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .liquidGlassHover(cornerRadius: 6)
                .help(loc("Open Activity Monitor and thermal breakdown", "Abrir Monitor de Actividades y desglose térmico"))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
            }
        }
    }

    @ViewBuilder
    private func thermalStatus(in size: CGSize, narrow: Bool) -> some View {
        let footSize = min(max(size.height * 0.09, 11), 13.5) * state.textScale
        if !store.hasDetail {
            WidgetNotice(text: loc("Reading sensors…", "Leyendo sensores…"))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
                } label: {
                    HStack(spacing: 4) {
                        WidgetLabel(text: loc("Thermal", "Térmica"), size: 10.5)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(state.palette.muted.color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(loc("Show Activity Monitor", "Ver Monitor de Actividades"))

                if let fansText {
                    fansLine(fansText, size: footSize, lineLimit: 2)
                }
                if let msg = controls.fanStatusMessage {
                    Text(msg)
                        .font(Fonts.text(footSize * 0.85, weight: 500))
                        .foregroundStyle(state.palette.warning.color)
                        .lineLimit(2)
                }
                Button {
                    DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
                } label: {
                    trendView(size: footSize, lineLimit: 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
            }
        }
    }

    /// One slider row of the controls column.
    private struct ControlRow: Identifiable {
        let id: String
        let icon: String
        let label: String
        let shortLabel: String
        let value: Double
        var muted = false
        var tint: Color? = nil
        var onIconClick: (() -> Void)? = nil
        let onScroll: (Double) -> Void
        let onSet: (Double) -> Void
        var menu: AnyView? = nil
        var image: NSImage? = nil
    }

    /// The volume row followed by one slider per app that makes sound.
    private var mixerRows: [ControlRow] {
        mixer.apps.map { app in
            ControlRow(
                id: "app.\(app.id)", icon: "app", label: app.name, shortLabel: String(app.name.prefix(7)),
                value: app.volume, muted: app.muted || app.volume <= 0.005,
                onIconClick: { mixer.toggleMute(app.id) },
                onScroll: { mixer.adjustVolume(app.id, by: $0) },
                onSet: { mixer.setVolume(app.id, $0) },
                image: app.icon
            )
        }
    }

    private var controlRows: [ControlRow] {
        var rows: [ControlRow] = [
            ControlRow(
                id: "volume", icon: volumeIcon, label: loc("Volume", "Volumen"), shortLabel: "Vol",
                value: controls.volume, muted: controls.isMuted,
                onIconClick: { controls.toggleMute() },
                onScroll: { controls.adjustVolume(by: $0) }, onSet: { controls.setVolume($0) }
            )
        ]
        if mixer.isOpen { return rows + mixerRows }
        for display in controls.displays {
            let builtin = display.name == "Integrada"
            rows.append(ControlRow(
                id: "display.\(display.id)", icon: builtin ? "laptopcomputer" : "display",
                label: builtin ? loc("Built-in", "Integrada") : display.name, shortLabel: builtin ? "Int." : String(display.name.prefix(5)),
                value: display.brightness,
                onScroll: { controls.adjustDisplayBrightness(display.id, by: $0) },
                onSet: { controls.setDisplayBrightness(display.id, $0) }
            ))
        }
        if let kbd = controls.keyboardBrightness {
            rows.append(ControlRow(
                id: "keyboard", icon: "light.max", label: loc("Keyboard", "Teclado"), shortLabel: loc("Kbd", "Tecl"),
                value: kbd,
                onScroll: { controls.adjustKeyboardBrightness(by: $0) },
                onSet: { controls.setKeyboardBrightness($0) }
            ))
        }
        if let razer = controls.razerDevice {
            rows.append(ControlRow(
                id: "razer", icon: razerIcon(for: razer), label: "Razer", shortLabel: "Rzr",
                value: razer.brightness, muted: razer.brightness <= 0.005 || razer.mode == .off,
                tint: razerSliderTint(for: razer),
                onIconClick: { controls.toggleRazerPower() },
                onScroll: { controls.adjustRazerBrightness(by: $0) },
                onSet: { controls.setRazerBrightness($0) },
                menu: AnyView(razerMenuItems(for: razer))
            ))
        }
        if let rgb = peripherals.keyboard {
            let light = peripherals.keyboardLight
            rows.append(ControlRow(
                id: "rgbKeyboard", icon: "keyboard.fill", label: rgb.name, shortLabel: "RGB",
                value: peripherals.keyboardBrightnessRatio, muted: !light.isOn,
                tint: light.rainbow ? nil : light.color.color,
                onIconClick: { peripherals.toggleKeyboardLight() },
                onScroll: { peripherals.adjustKeyboardBrightness(by: $0) },
                onSet: { peripherals.setKeyboardBrightness(ratio: $0) },
                menu: AnyView(keyboardMenuItems)
            ))
        }
        if !controls.fanReadings.isEmpty || !(store.temps?.fans.isEmpty ?? true) {
            rows.append(ControlRow(
                id: "fans", icon: "wind", label: loc("Fans", "Ventiladores"), shortLabel: loc("Fans", "Vent"),
                value: controls.fanIntensity,
                onIconClick: { DetailOverlayStore.shared.open(.fanControl) },
                onScroll: { controls.adjustFanIntensity(by: $0) },
                onSet: { controls.setFanIntensity($0) },
                menu: AnyView(fanContextMenu)
            ))
        }
        return rows
    }

    /// Every row gets exactly the same height, computed so the whole column fits. When even
    /// the smallest comfortable row would not fit, the sliders go two per line.
    private func controlsColumn(in size: CGSize) -> some View {
        let scale = state.textScale
        let rows = controlRows
        let razer = mixer.isOpen ? nil : controls.razerDevice
        let mixerNotice: String? = !mixer.isOpen ? nil
            : mixer.permissionDenied ? loc("Allow system audio recording…", "Permitir grabar el audio del sistema…")
            : mixer.apps.isEmpty ? loc("No app is playing sound", "Ninguna app está sonando")
            : nil
        // output picker, Razer colours, mixer notice
        let fixedRows = 1 + (razer != nil ? 1 : 0) + (mixerNotice != nil ? 1 : 0)
        let spacing = min(max(size.height * 0.022, 3), 7)
        func rowHeight(_ lines: Int) -> CGFloat {
            (size.height - spacing * CGFloat(max(lines - 1, 0))) / CGFloat(max(lines, 1))
        }
        let singleLines = fixedRows + rows.count
        let twoColumns = rowHeight(singleLines) < 17 && rows.count > 1 && size.width >= 260
        let lines = twoColumns ? fixedRows + (rows.count + 1) / 2 : singleLines
        let height = min(max(floor(rowHeight(lines)), 12), 26)
        let fontSize = min(min(max(height * 0.56, 9.5), 13) * scale, height * 0.72)
        let columnWidth = twoColumns ? (size.width - 8) / 2 : size.width
        let labelWidth = Fonts.measure(rows.map(\.label), size: fontSize, weight: 500) + 2
        // Short labels when the full ones would leave the bar too little room.
        let compact = labelWidth > columnWidth * 0.34 || columnWidth < 220
        let shownLabelWidth = compact
            ? Fonts.measure(rows.map(\.shortLabel), size: fontSize, weight: 500) + 2
            : labelWidth
        let pairs = stride(from: 0, to: rows.count, by: 2).map { Array(rows[$0..<min($0 + 2, rows.count)]) }

        return VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: 5) {
                audioDevicePicker(fontSize: fontSize, height: height)
                peripheralsButton(fontSize: fontSize, height: height)
            }
            .frame(height: height)
            if let razer {
                razerQuickColorRow(device: razer, fontSize: fontSize, height: height)
                    .frame(height: height)
            }
            if twoColumns {
                ForEach(pairs, id: \.first!.id) { pair in
                    HStack(spacing: 8) {
                        ForEach(pair) { row in
                            controlBar(row, height: height, fontSize: fontSize, compact: true, labelWidth: shownLabelWidth)
                        }
                        if pair.count == 1 { Spacer(minLength: 0).frame(maxWidth: .infinity) }
                    }
                    .frame(height: height)
                }
            } else {
                ForEach(rows) { row in
                    controlBar(row, height: height, fontSize: fontSize, compact: compact, labelWidth: shownLabelWidth)
                        .frame(height: height)
                }
            }
            if let mixerNotice {
                Button {
                    if mixer.permissionDenied { mixer.openPermissionSettings() }
                } label: {
                    Text(mixerNotice)
                        .font(Fonts.text(fontSize, weight: 500))
                        .foregroundStyle((mixer.permissionDenied ? state.palette.warning : state.palette.muted).color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(height: height)
            }
            Spacer(minLength: 0)
        }
    }

    private func mixerButton(fontSize: CGFloat, height: CGFloat) -> some View {
        Button {
            mixer.toggleOpen()
        } label: {
            Image(systemName: mixer.isOpen ? "chevron.up" : "slider.horizontal.3")
                .font(.system(size: max(9.5, fontSize * 0.9), weight: .semibold))
                .foregroundStyle((mixer.isOpen ? state.palette.accent : state.palette.foreground).color)
                .frame(width: max(20, height), height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(state.palette.foreground.color.opacity(0.08))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        .liquidGlassHover(cornerRadius: 6, alwaysGlass: true)
        .help(mixer.isOpen ? loc("Back to the controls", "Volver a los controles") : loc("Volume per app", "Volumen por aplicación"))
    }

    @ViewBuilder
    private func controlBar(_ row: ControlRow, height: CGFloat, fontSize: CGFloat, compact: Bool, labelWidth: CGFloat) -> some View {
        let bar = ScrollableControlBar(
            icon: row.icon,
            label: compact ? row.shortLabel : row.label,
            value: row.value,
            height: height,
            fontSize: fontSize,
            muted: row.muted,
            tint: row.tint,
            compact: compact,
            labelWidth: labelWidth,
            image: row.image,
            onIconClick: row.onIconClick,
            onScrollDelta: row.onScroll,
            onSet: row.onSet
        )
        if row.id == "volume" {
            HStack(spacing: 4) {
                bar
                mixerButton(fontSize: fontSize, height: height)
            }
        } else if let menu = row.menu {
            bar.contextMenu { menu }
        } else {
            bar
        }
    }

    private func razerIcon(for device: SystemControlsStore.RazerDevice) -> String {
        switch device.kind {
        case "keyboard": return "keyboard.fill"
        case "mat": return "rectangle.inset.filled"
        default: return "computermouse.fill"
        }
    }

    private func razerSliderTint(for device: SystemControlsStore.RazerDevice) -> Color {
        switch device.mode {
        case .staticColor, .dashboardSync:
            return device.staticColor.color
        default:
            return state.palette.accentFill.color
        }
    }

    private func razerQuickColorRow(
        device: SystemControlsStore.RazerDevice,
        fontSize: CGFloat,
        height: CGFloat
    ) -> some View {
        let presets = SystemControlsStore.razerPresets
        let activePresetID = device.mode == .staticColor
            ? SystemControlsStore.matchingPreset(for: device.staticColor)?.id
            : nil
        let slotCount = presets.count + 1
        let dotBase = max(8, min(13, height * 0.62))

        return HStack(spacing: 5) {
            GeometryReader { proxy in
                let slotWidth = max(1, proxy.size.width / CGFloat(slotCount))
                let dotSize = min(dotBase, max(7, slotWidth * 0.72))

                HStack(spacing: 0) {
                    ForEach(presets) { preset in
                        let isActive = activePresetID == preset.id
                        Circle()
                            .fill(preset.color.color)
                            .frame(width: dotSize, height: dotSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isActive ? Color.white : Color.white.opacity(0.28),
                                        lineWidth: isActive ? 1.6 : 0.6
                                    )
                            )
                            .scaleEffect(isActive ? 1.18 : 1.0)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    let isSpectrum = device.mode == .spectrum
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                center: .center
                            )
                        )
                        .frame(width: dotSize, height: dotSize)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isSpectrum ? Color.white : Color.white.opacity(0.28),
                                    lineWidth: isSpectrum ? 1.6 : 0.6
                                )
                        )
                        .scaleEffect(isSpectrum ? 1.18 : 1.0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(state.palette.foreground.color.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(state.palette.line.color, lineWidth: 0.75)
                )
                .liquidGlassHover(cornerRadius: 7, alwaysGlass: true)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(max(value.location.x / max(proxy.size.width, 1), 0), 0.999999)
                            let slot = min(max(Int(ratio * CGFloat(slotCount)), 0), slotCount - 1)
                            guard slot != lastScrubSlot else { return }
                            lastScrubSlot = slot
                            if slot < presets.count {
                                controls.setRazerStaticColor(presets[slot].color)
                            } else {
                                controls.setRazerMode(.spectrum)
                            }
                        }
                        .onEnded { _ in
                            lastScrubSlot = nil
                        }
                )
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .help(loc("Click or drag to change \(device.shortName) color instantly", "Clic o desliza para cambiar color de \(device.shortName) al instante"))

            Button {
                controls.openRazerColorPanel()
            } label: {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: max(9.5, fontSize * 0.92), weight: .medium))
                    .foregroundStyle(
                        device.mode == .staticColor && activePresetID == nil
                            ? device.staticColor.color
                            : state.palette.foreground.color
                    )
                    .frame(width: max(20, height), height: height)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(state.palette.foreground.color.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(state.palette.line.color, lineWidth: 0.75)
                    )
            }
            .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            .liquidGlassHover(cornerRadius: 6, alwaysGlass: true)
            .help(loc("Custom color for \(device.shortName)", "Color personalizado para \(device.shortName)"))

            Menu {
                razerMenuItems(for: device)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: max(9.5, fontSize * 0.9), weight: .semibold))
                    .foregroundStyle(state.palette.foreground.color)
                    .frame(width: max(22, height + 2), height: height)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(state.palette.foreground.color.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(state.palette.line.color, lineWidth: 0.75)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: max(22, height + 2), height: height)
            .liquidGlassHover(cornerRadius: 6, alwaysGlass: true)
            .help(loc("Effects and options for \(device.name)", "Efectos y opciones de \(device.name)"))
        }
    }

    @ViewBuilder
    private func razerMenuItems(for device: SystemControlsStore.RazerDevice) -> some View {
        let syncColor = SystemControlsStore.vividLEDColor(from: state.palette.seed)
        Button {
            controls.setRazerMode(.dashboardSync)
        } label: {
            Label {
                Text(device.mode == .dashboardSync ? loc("Match Dashboard ✓", "Igualar al Dashboard ✓") : loc("Match Dashboard", "Igualar al Dashboard"))
            } icon: {
                Image(nsImage: RazerMenuSwatch.dot(rgba: syncColor))
            }
        }

        Divider()

        ForEach(SystemControlsStore.razerPresets) { preset in
            let isSelected = device.mode == .staticColor
                && SystemControlsStore.matchingPreset(for: device.staticColor)?.id == preset.id
            Button {
                controls.setRazerStaticColor(preset.color)
            } label: {
                Label {
                    Text(isSelected ? "\(preset.name) ✓" : preset.name)
                } icon: {
                    Image(nsImage: RazerMenuSwatch.dot(rgba: preset.color))
                }
            }
        }

        Button {
            controls.openRazerColorPanel()
        } label: {
            Label(loc("Custom color…", "Color personalizado…"), systemImage: "paintpalette")
        }

        Divider()

        Button {
            controls.setRazerMode(.spectrum)
        } label: {
            Label {
                Text(device.mode == .spectrum ? loc("RGB Spectrum ✓", "Espectro RGB ✓") : loc("RGB Spectrum", "Espectro RGB"))
            } icon: {
                Image(nsImage: RazerMenuSwatch.spectrum())
            }
        }

        Button {
            controls.setRazerMode(.waveUp)
        } label: {
            Label {
                Text(device.mode == .waveUp ? loc("RGB Wave ↑ ✓", "Ola RGB ↑ ✓") : loc("RGB Wave ↑", "Ola RGB ↑"))
            } icon: {
                Image(nsImage: RazerMenuSwatch.spectrum())
            }
        }

        Button {
            controls.setRazerMode(.waveDown)
        } label: {
            Label {
                Text(device.mode == .waveDown ? loc("RGB Wave ↓ ✓", "Ola RGB ↓ ✓") : loc("RGB Wave ↓", "Ola RGB ↓"))
            } icon: {
                Image(nsImage: RazerMenuSwatch.spectrum())
            }
        }

        Button {
            controls.setRazerMode(.off)
        } label: {
            Label(device.mode == .off ? loc("Lights off ✓", "Apagar luces ✓") : loc("Lights off", "Apagar luces"), systemImage: "lightbulb.slash")
        }
    }

    /// Opens the peripherals panel; shows how many USB devices are on and warns when some are cut.
    private func peripheralsButton(fontSize: CGFloat, height: CGFloat) -> some View {
        let total = peripherals.devices.count
        let off = peripherals.offCount
        let tint = peripherals.nightMode || off > 0 ? state.palette.warning.color : state.palette.accent.color
        return Button {
            DetailOverlayStore.shared.open(.peripherals)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: peripherals.nightMode ? "moon.fill" : "cable.connector")
                    .font(.system(size: max(9.5, fontSize * 0.9), weight: .semibold))
                    .foregroundStyle(tint)
                if total > 0 {
                    Text(off > 0 ? "\(total - off)/\(total)" : "\(total)")
                        .font(Fonts.mono(max(9, fontSize * 0.82), weight: 600))
                        .foregroundStyle(state.palette.foreground.color)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(state.palette.foreground.color.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(state.palette.line.color, lineWidth: 0.75)
            )
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
        .liquidGlassHover(cornerRadius: 7, alwaysGlass: true)
        .contextMenu {
            Button(peripherals.nightMode ? loc("Leave night mode", "Salir del modo noche") : loc("Night mode: lights out and cut every port", "Modo noche: apagar luces y cortar todos los puertos")) {
                peripherals.setNightMode(!peripherals.nightMode)
            }
            Divider()
            ForEach(peripherals.controllableDevices) { device in
                Button(device.state == .off ? loc("Turn on \(device.name)", "Encender \(device.name)") : loc("Turn off \(device.name)", "Apagar \(device.name)")) {
                    peripherals.setPower(device, on: device.state == .off)
                }
            }
        }
        .help(loc("USB peripherals: ports, lights and audio", "Periféricos USB: puertos, luces y audio"))
    }

    @ViewBuilder
    private var keyboardMenuItems: some View {
        let light = peripherals.keyboardLight
        Button(loc("Open peripherals panel…", "Abrir panel de periféricos…")) {
            DetailOverlayStore.shared.open(.peripherals)
        }
        Divider()
        let fine = peripherals.keyboardHasFineBrightness
        ForEach(fine ? [] : PeripheralsStore.lightModes) { mode in
            Button {
                peripherals.setKeyboardMode(mode.id)
            } label: {
                Label(light.mode == mode.id && light.isOn ? "\(mode.name) ✓" : mode.name, systemImage: mode.icon)
            }
        }
        Divider()
        ForEach(SystemControlsStore.razerPresets) { preset in
            Button {
                peripherals.setKeyboardColor(preset.color)
            } label: {
                Label {
                    Text(preset.name)
                } icon: {
                    Image(nsImage: RazerMenuSwatch.dot(rgba: preset.color))
                }
            }
        }
        if !fine {
            Button {
                peripherals.setKeyboardRainbow(true)
            } label: {
                Label {
                    Text(light.rainbow ? loc("Rainbow ✓", "Arcoíris ✓") : loc("Rainbow", "Arcoíris"))
                } icon: {
                    Image(nsImage: RazerMenuSwatch.spectrum())
                }
            }
        }
        Button {
            peripherals.openKeyboardColorPanel()
        } label: {
            Label(loc("Custom color…", "Color personalizado…"), systemImage: "paintpalette")
        }
        Divider()
        Button {
            peripherals.toggleKeyboardLight()
        } label: {
            Label(light.isOn ? loc("Lights off", "Apagar luces") : loc("Lights on", "Encender luces"), systemImage: light.isOn ? "lightbulb.slash" : "lightbulb")
        }
    }

    private var volumeIcon: String {
        if controls.isMuted || controls.volume <= 0.005 { return "speaker.slash.fill" }
        if controls.volume < 0.35 { return "speaker.wave.1.fill" }
        if controls.volume < 0.7 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func audioDevicePicker(fontSize: CGFloat, height: CGFloat) -> some View {
        Menu {
            ForEach(controls.audioDevices) { device in
                Button {
                    controls.selectAudioDevice(device.id)
                } label: {
                    if device.isDefault {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "hifispeaker.fill")
                    .font(.system(size: max(10, fontSize * 0.92), weight: .medium))
                    .foregroundStyle(state.palette.accent.color)
                Text(controls.currentAudioDevice?.name ?? loc("Audio output", "Salida de audio"))
                    .font(Fonts.text(fontSize, weight: 500))
                    .foregroundStyle(state.palette.foreground.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: max(8, fontSize * 0.75), weight: .semibold))
                    .foregroundStyle(state.palette.muted.color)
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(state.palette.foreground.color.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(state.palette.line.color, lineWidth: 0.75)
            )
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlassHover(cornerRadius: 7, alwaysGlass: true)
    }

    private func fansLine(_ text: String, size: CGFloat, lineLimit: Int = 1) -> some View {
        let muted = state.palette.muted.color
        let lead = Text(loc("Fans ", "Ventiladores ")).foregroundStyle(muted)
        let rpm = Text(text).foregroundStyle(state.palette.foreground.color)
        return Button {
            DetailOverlayStore.shared.open(.fanControl)
        } label: {
            HStack(spacing: 4) {
                Text("\(lead)\(rpm)")
                    .font(Fonts.text(size, weight: 500))
                    .lineLimit(lineLimit)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: lineLimit > 1)
                Image(systemName: "chevron.right")
                    .font(.system(size: max(8, size * 0.65), weight: .semibold))
                    .foregroundStyle(muted)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .liquidGlassHover(cornerRadius: 6)
        .contextMenu { fanContextMenu }
        .help(loc("Click to open the detailed fan menu", "Haz clic para abrir el menú detallado de ventiladores"))
    }

    @ViewBuilder
    private var fanContextMenu: some View {
        Button(loc("Open detailed fan menu…", "Abrir menú detallado de ventiladores…")) {
            DetailOverlayStore.shared.open(.fanControl)
        }
        Divider()
        Button(loc("Automatic (SMC)", "Automático (SMC)")) { controls.setFanMode(.automatic) }
        Button(loc("Smart Curve", "Curva Inteligente")) { controls.setFanMode(.smartCurve) }
        Button(loc("Manual 50%", "Manual 50 %")) { controls.setFanPreset(intensity: 0.5) }
        Button(loc("Max 100%", "Máximo 100 %")) { controls.setFanPreset(intensity: 1.0) }
    }

    /// Always worded as an estimate: macOS does not attribute temperature to apps.
    @ViewBuilder
    private func trendView(size: CGFloat, lineLimit: Int) -> some View {
        switch store.trend {
        case .stable:
            Text(loc("Temperature stable", "Temperatura estable"))
                .font(Fonts.text(size, weight: 500))
                .foregroundStyle(state.palette.muted.color)
                .lineLimit(lineLimit)
        case .risingNoClearCause:
            Text(loc("Rising · no clear cause", "Subiendo · sin causante claro"))
                .font(Fonts.text(size, weight: 500))
                .foregroundStyle(state.palette.warning.color)
                .lineLimit(lineLimit)
        case .rising(let culprit):
            let muted = state.palette.muted.color
            let lead = Text(loc("Main cause: ", "Principal causante: ")).foregroundStyle(muted)
            let name = Text(culprit.app.name).foregroundStyle(state.palette.foreground.color)
            let detail = Text(" · \(Fmt.since(culprit.highUsageSeconds))").foregroundStyle(muted)
            Text("\(lead)\(name)\(detail)")
                .font(Fonts.text(size, weight: 500))
                .lineLimit(lineLimit)
                .minimumScaleFactor(0.8)
        }
    }
}

/// Non-template circular RGB swatches for SwiftUI `Menu` and AppKit `NSMenu`.
@MainActor
enum RazerMenuSwatch {
    private static var cache: [String: NSImage] = [:]

    static func dot(rgba: RGBA, size: CGFloat = 11) -> NSImage {
        let key = "\(ColorMath.hexString(rgba))-\(Int(size))"
        if let cached = cache[key] { return cached }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 0.75, dy: 0.75)
            NSColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: 1).setFill()
            NSBezierPath(ovalIn: inset).fill()
            NSColor.white.withAlphaComponent(0.32).setStroke()
            let stroke = NSBezierPath(ovalIn: inset)
            stroke.lineWidth = 0.75
            stroke.stroke()
            return true
        }
        img.isTemplate = false
        cache[key] = img
        return img
    }

    static func spectrum(size: CGFloat = 11) -> NSImage {
        let key = "spectrum-\(Int(size))"
        if let cached = cache[key] { return cached }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 0.75, dy: 0.75)
            let path = NSBezierPath(ovalIn: inset)
            path.addClip()
            let grad = NSGradient(colors: [.systemRed, .systemYellow, .systemGreen, .systemCyan, .systemBlue, .systemPurple])
            grad?.draw(in: inset, angle: 35)
            NSColor.white.withAlphaComponent(0.32).setStroke()
            path.lineWidth = 0.75
            path.stroke()
            return true
        }
        img.isTemplate = false
        cache[key] = img
        return img
    }
}
