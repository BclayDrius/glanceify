import SwiftUI

// MARK: - 6. Monitor de Actividades y Desglose Térmico

struct ActivityMonitorDetailView: View {
    let initialTab: ActivityTab
    private var store: MetricsStore { MetricsStore.shared }
    private var state: AppState { AppState.shared }

    @State private var tab: ActivityTab = .cpu

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(ActivityTab.allCases, id: \.self) { t in
                    Button {
                        tab = t
                    } label: {
                        Text(t.title)
                            .font(Fonts.mono(12, weight: 600))
                            .foregroundStyle(tab == t ? state.palette.background.color : state.palette.foreground.color)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(tab == t ? state.palette.accent.color : state.palette.foreground.color.opacity(0.08)))
                    }
                    .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
                }
                Spacer()
                Button {
                    DetailOverlayStore.shared.open(.fanControl)
                } label: {
                    Label(loc("Fan control", "Control de ventiladores"), systemImage: "wind")
                        .font(Fonts.text(12, weight: 600))
                        .foregroundStyle(state.palette.accent.color)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(state.palette.accent.color.opacity(0.15)))
                }
                .buttonStyle(PressableStyle(scale: Motion.pressScaleXS))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Rectangle().fill(state.palette.line.color).frame(height: 1)

            // Summary cards strip
            HStack(spacing: 10) {
                summaryChip(label: "CPU", value: store.cpu.current.map { Fmt.percent($0) } ?? "—", temp: store.temps?.cpu)
                summaryChip(label: "GPU", value: store.gpu.current.map { Fmt.percent($0) } ?? "—", temp: store.temps?.gpu)
                summaryChip(label: "RAM", value: store.memory.current.map { Fmt.memory($0) } ?? "—", temp: store.temps?.battery)
                summaryChip(label: loc("Disk", "Disco"), value: store.disk.current.map { Fmt.rate($0) } ?? "—", temp: store.temps?.ssd)
                summaryChip(label: loc("Network", "Red"), value: store.network.current.map { Fmt.rate($0) } ?? "—", temp: nil)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tab == .thermal {
                        thermalBreakdown
                    } else {
                        processBreakdown(for: tab)
                    }
                }
                .padding(18)
            }
        }
        .onAppear { tab = initialTab }
    }

    private func summaryChip(label: String, value: String, temp: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(Fonts.mono(10.5, weight: 600))
                    .foregroundStyle(state.palette.muted.color)
                Spacer()
                if let temp {
                    Text(Fmt.degrees(temp))
                        .font(Fonts.mono(10.5, weight: 600))
                        .foregroundStyle(temp >= state.config.widgets.temps.warmC ? state.palette.warning.color : state.palette.muted.color)
                }
            }
            Text(value)
                .font(Fonts.mono(18, weight: 600))
                .foregroundStyle(state.palette.foreground.color)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
    }

    @ViewBuilder
    private func processBreakdown(for tab: ActivityTab) -> some View {
        let rows: [TopApp] = {
            switch tab {
            case .cpu: return store.topCPUList
            case .gpu: return store.topGPUList
            case .memory: return store.topMemoryList
            case .disk: return store.topDiskList
            case .network: return store.topNetworkList
            case .thermal: return store.topEnergyList
            }
        }()
        let maxVal = max(rows.first?.value ?? 1, 0.001)

        WidgetLabel(text: loc("Top processes · \(tab.title)", "Procesos principales · \(tab.title)"), size: 11)
        if rows.isEmpty {
            Text(loc("No notable processes in this interval.", "Sin procesos destacados en este intervalo."))
                .font(Fonts.text(13, weight: 500))
                .foregroundStyle(state.palette.muted.color)
        } else {
            ForEach(rows, id: \.key) { app in
                processRow(app: app, maxVal: maxVal, formattedValue: formatValue(app.value, tab: tab))
            }
        }
    }

    @ViewBuilder
    private var thermalBreakdown: some View {
        if let temps = store.temps {
            HStack(spacing: 12) {
                sensorBox("CPU", temps.cpu)
                sensorBox("GPU", temps.gpu)
                sensorBox(loc("Battery", "Batería"), temps.battery)
                sensorBox("SSD", temps.ssd)
            }
        }

        if case .rising(let culprit) = store.trend {
            HStack(spacing: 10) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(state.palette.warning.color)
                Text(loc("Heating up · Likely main cause: \(culprit.app.name) (\(Fmt.since(culprit.highUsageSeconds)))", "Aumento térmico · Principal causante estimado: \(culprit.app.name) (\(Fmt.since(culprit.highUsageSeconds)))"))
                    .font(Fonts.text(13.5, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(state.palette.warning.color.opacity(0.14)))
        }

        WidgetLabel(text: loc("Estimated energy use per app (Watts)", "Consumo energético estimado por app (Watts)"), size: 11)
            .padding(.top, 6)
        let energy = store.topEnergyList
        let maxWatts = max(energy.first?.value ?? 1, 0.1)
        if energy.isEmpty {
            Text(loc("Sampling energy use…", "Tomando muestra energética…"))
                .font(Fonts.text(13, weight: 500))
                .foregroundStyle(state.palette.muted.color)
        } else {
            ForEach(energy, id: \.key) { app in
                processRow(app: app, maxVal: maxWatts, formattedValue: "\(Fmt.decimal(app.value, digits: 1)) W")
            }
        }
    }

    private func sensorBox(_ title: String, _ celsius: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(Fonts.mono(10.5, weight: 600))
                .foregroundStyle(state.palette.muted.color)
            Text(celsius.map { Fmt.degrees($0) } ?? "—")
                .font(Fonts.mono(24, weight: 600))
                .foregroundStyle(state.palette.foreground.color)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(state.palette.foreground.color.opacity(0.05)))
    }

    private func processRow(app: TopApp, maxVal: Double, formattedValue: String) -> some View {
        let ratio = min(max(app.value / maxVal, 0.02), 1.0)
        return VStack(spacing: 5) {
            HStack(spacing: 10) {
                if let path = app.bundlePath, let img = AppIconCache.shared.icon(forBundle: path) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: 22, height: 22)
                } else {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(state.palette.muted.color)
                        .frame(width: 22, height: 22)
                }
                Text(app.name)
                    .font(Fonts.text(13.5, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
                Spacer()
                Text(formattedValue)
                    .font(Fonts.mono(13, weight: 600))
                    .foregroundStyle(state.palette.foreground.color)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(state.palette.foreground.color.opacity(0.10))
                    Capsule().fill(state.palette.accentFill.color)
                        .frame(width: max(8, proxy.size.width * CGFloat(ratio)))
                }
            }
            .frame(height: 5)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(state.palette.foreground.color.opacity(0.04)))
    }

    private func formatValue(_ value: Double, tab: ActivityTab) -> String {
        switch tab {
        case .cpu, .gpu: return "\(Fmt.decimal(value, digits: 1)) %"
        case .memory: return Fmt.memory(value)
        case .disk, .network: return Fmt.rate(value)
        case .thermal: return "\(Fmt.decimal(value, digits: 1)) W"
        }
    }
}
