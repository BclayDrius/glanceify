import SwiftUI

// MARK: - 7. Menú Detallado de Ventiladores

struct FanControlDetailView: View {
    private var controls: SystemControlsStore { SystemControlsStore.shared }
    private var metrics: MetricsStore { MetricsStore.shared }
    private var state: AppState { AppState.shared }

    var body: some View {
        let fans = controls.fanReadings.isEmpty ? (metrics.temps?.fans ?? []) : controls.fanReadings
        VStack(alignment: .leading, spacing: 18) {
            // Mode selection
            VStack(alignment: .leading, spacing: 8) {
                WidgetLabel(text: loc("Operating mode", "Modo de operación"), size: 11)
                HStack(spacing: 10) {
                    modeButton(loc("Automatic (SMC)", "Automático (SMC)"), subtitle: loc("Apple manages the curves", "Apple gestiona las curvas"), active: controls.fanMode == .automatic) {
                        controls.setFanMode(.automatic)
                    }
                    modeButton(loc("Smart Curve", "Curva Inteligente"), subtitle: loc("Scales with CPU/GPU °C", "Escala según CPU/GPU °C"), active: controls.fanMode == .smartCurve) {
                        controls.setFanMode(.smartCurve)
                    }
                    modeButton("Manual", subtitle: loc("Fixed, controlled speed", "Velocidad fija controlada"), active: controls.fanMode == .manual) {
                        controls.setFanMode(.manual)
                    }
                }
            }

            // Live Fan cards
            VStack(alignment: .leading, spacing: 8) {
                WidgetLabel(text: loc("Live hardware readings", "Lectura de hardware en vivo"), size: 11)
                HStack(spacing: 12) {
                    if fans.isEmpty {
                        Text(loc("Reading SMC fan sensors…", "Leyendo sensores SMC de ventiladores…"))
                            .font(Fonts.text(13, weight: 500))
                            .foregroundStyle(state.palette.muted.color)
                    } else {
                        ForEach(Array(fans.enumerated()), id: \.offset) { idx, fan in
                            let label = idx == 0 ? loc("Left Fan", "Ventilador Izquierdo") : (idx == 1 ? loc("Right Fan", "Ventilador Derecho") : loc("Fan \(idx + 1)", "Ventilador \(idx + 1)"))
                            let target = idx < controls.fanTargetRPMs.count ? controls.fanTargetRPMs[idx] : nil
                            let span = max(fan.maximum - fan.minimum, 1)
                            let ratio = min(max((fan.rpm - fan.minimum) / span, 0), 1)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(label)
                                        .font(Fonts.text(13, weight: 600))
                                        .foregroundStyle(state.palette.foreground.color)
                                    Spacer()
                                    if let target, controls.fanMode != .automatic {
                                        Text(loc("Target \(Int(target.rounded()))", "Obj \(Int(target.rounded()))"))
                                            .font(Fonts.mono(10.5, weight: 500))
                                            .foregroundStyle(state.palette.accent.color)
                                    }
                                }
                                Text("\(Int(fan.rpm.rounded())) RPM")
                                    .font(Fonts.mono(24, weight: 600))
                                    .foregroundStyle(state.palette.foreground.color)
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(state.palette.foreground.color.opacity(0.12))
                                        Capsule().fill(state.palette.accentFill.color)
                                            .frame(width: max(8, proxy.size.width * CGFloat(ratio)))
                                    }
                                }
                                .frame(height: 6)
                                Text(loc("Hardware range: \(Int(fan.minimum.rounded())) – \(Int(fan.maximum.rounded())) RPM", "Rango hardware: \(Int(fan.minimum.rounded())) – \(Int(fan.maximum.rounded())) RPM"))
                                    .font(Fonts.mono(10.5, weight: 500))
                                    .foregroundStyle(state.palette.muted.color)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
                        }
                    }
                }
            }

            // Big Scrollable Intensity Slider
            VStack(alignment: .leading, spacing: 10) {
                WidgetLabel(text: loc("Manual intensity (click-drag or scroll)", "Intensidad Manual (Desliza con clic o scroll del mouse)"), size: 11)
                ScrollableControlBar(
                    icon: "wind",
                    label: loc("Intensity", "Intensidad"),
                    value: controls.fanIntensity,
                    height: 20,
                    fontSize: 13.5,
                    onIconClick: {
                        controls.setFanMode(controls.fanMode == .automatic ? .manual : .automatic)
                    },
                    onScrollDelta: { controls.adjustFanIntensity(by: $0) },
                    onSet: { controls.setFanIntensity($0) }
                )
                HStack(spacing: 8) {
                    stepPill(loc("Min (0%)", "Mínimo (0 %)")) { controls.setFanIntensity(0) }
                    stepPill("-10 %") { controls.adjustFanIntensity(by: -0.10) }
                    stepPill("50 %") { controls.setFanIntensity(0.50) }
                    stepPill("+10 %") { controls.adjustFanIntensity(by: 0.10) }
                    stepPill(loc("Max (100%)", "Máximo (100 %)")) { controls.setFanIntensity(1.0) }
                }
                Text(loc("Note: Manual mode and Smart Curve need you to authorize the local glanceify-smc helper (root/setuid) once to write RPM to the SMC.", "Nota: el modo Manual y la Curva Inteligente requieren autorizar el helper local glanceify-smc (root/setuid) una única vez para escribir RPM en el SMC."))
                    .font(Fonts.text(11, weight: 450))
                    .foregroundStyle(state.palette.muted.color)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))

            if let msg = controls.fanStatusMessage {
                Text(msg)
                    .font(Fonts.text(12.5, weight: 500))
                    .foregroundStyle(state.palette.warning.color)
            }

            Spacer()

            HStack {
                if let cpu = metrics.temps?.cpu, let gpu = metrics.temps?.gpu {
                    Text(loc("Current sensors · CPU \(Fmt.degrees(cpu)) · GPU \(Fmt.degrees(gpu))", "Sensores actuales · CPU \(Fmt.degrees(cpu)) · GPU \(Fmt.degrees(gpu))"))
                        .font(Fonts.mono(11.5, weight: 500))
                        .foregroundStyle(state.palette.muted.color)
                }
                Spacer()
                Button {
                    DetailOverlayStore.shared.open(.activityMonitor(tab: .thermal))
                } label: {
                    Label(loc("Show Activity Monitor", "Ver Monitor de Actividades"), systemImage: "waveform.path.ecg")
                        .font(Fonts.text(12, weight: 600))
                        .foregroundStyle(state.palette.foreground.color)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            }
        }
        .padding(22)
    }

    private func modeButton(_ title: String, subtitle: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Fonts.text(13, weight: 650))
                    .foregroundStyle(active ? state.palette.background.color : state.palette.foreground.color)
                Text(subtitle)
                    .font(Fonts.text(11, weight: 500))
                    .foregroundStyle(active ? state.palette.background.color.opacity(0.85) : state.palette.muted.color)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(active ? state.palette.accent.color : state.palette.foreground.color.opacity(0.06)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }

    private func stepPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.mono(11, weight: 600))
                .foregroundStyle(state.palette.foreground.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(state.palette.foreground.color.opacity(0.08)))
        }
        .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
    }
}
