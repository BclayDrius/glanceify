import SwiftUI

/// CPU, GPU, memory, disk and network, live, with sensor temperatures shown next to each
/// header figure. Under each chart: the app using the most of that resource right now.
struct ResourcesWidget: View {
    let slot: SlotContext
    private var store: MetricsStore { MetricsStore.shared }
    private var state: AppState { AppState.shared }

    private enum Resource: CaseIterable {
        case cpu, gpu, memory, disk, network
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pads = WidgetLayout.framePadding(for: size)
            let inner = CGSize(width: max(1, size.width - pads.horizontal * 2), height: max(1, size.height - pads.vertical * 2))
            let rows = arrangement(for: inner)
            let spacing = max(6, min(size.width, size.height) * 0.028)
            VStack(spacing: spacing) {
                ForEach(rows.indices, id: \.self) { rowIndex in
                    HStack(spacing: spacing) {
                        ForEach(rows[rowIndex], id: \.self) { resource in
                            cell(resource)
                        }
                    }
                }
            }
            .padding(.horizontal, pads.horizontal)
            .padding(.vertical, pads.vertical)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                DetailOverlayStore.shared.open(.activityMonitor(tab: .cpu))
            }
        }
    }

    /// One column in tall slots, one row in wide strips, otherwise 3 + 2.
    private func arrangement(for size: CGSize) -> [[Resource]] {
        let all = Resource.allCases
        let ratio = size.width / max(size.height, 1)
        if ratio < 0.85 || size.width < 330 { return all.map { [$0] } }
        if ratio > 2.6 || size.height < 210 { return [all] }
        return [Array(all.prefix(3)), Array(all.suffix(2))]
    }

    @ViewBuilder
    private func cell(_ resource: Resource) -> some View {
        switch resource {
        case .cpu:
            MetricCell(
                label: "CPU", series: store.cpu, interval: store.interval,
                value: { Fmt.percent($0) }, fixedMax: 100, floor: 1,
                appDetail: { "\(Fmt.percent($0)) CPU" }, appAvailable: store.attributionAvailable,
                temperature: store.temps?.cpu,
                onTap: { DetailOverlayStore.shared.open(.activityMonitor(tab: .cpu)) }
            )
        case .gpu:
            MetricCell(
                label: "GPU", series: store.gpu, interval: store.interval,
                value: { Fmt.percent($0) }, fixedMax: 100, floor: 1,
                appDetail: { "\(Fmt.percent($0)) GPU" }, appAvailable: store.attributionAvailable,
                temperature: store.temps?.gpu,
                onTap: { DetailOverlayStore.shared.open(.activityMonitor(tab: .gpu)) }
            )
        case .memory:
            MetricCell(
                label: "RAM", series: store.memory, interval: store.interval,
                value: { Fmt.memory($0) }, fixedMax: store.memoryTotal > 0 ? Double(store.memoryTotal) : nil, floor: 1,
                appDetail: { Fmt.memory($0) }, appAvailable: store.attributionAvailable,
                temperature: store.temps?.battery,
                temperaturePrefix: "Bat",
                onTap: { DetailOverlayStore.shared.open(.activityMonitor(tab: .memory)) }
            )
        case .disk:
            MetricCell(
                label: loc("Disk", "Disco"), series: store.disk, interval: store.interval,
                value: { Fmt.rate($0) }, fixedMax: nil, floor: 2_000_000,
                appDetail: { Fmt.rate($0) }, appAvailable: store.attributionAvailable,
                caption: store.diskFree.map { loc("\(Fmt.storage(Double($0))) free", "\(Fmt.storage(Double($0))) libres") },
                temperature: store.temps?.ssd,
                onTap: { DetailOverlayStore.shared.open(.activityMonitor(tab: .disk)) }
            )
        case .network:
            MetricCell(
                label: loc("Network", "Red"), series: store.network, interval: store.interval,
                value: { Fmt.rate($0) }, fixedMax: nil, floor: 500_000,
                appDetail: { Fmt.rate($0) }, appAvailable: store.attributionAvailable && store.networkAttributionAvailable,
                unavailableAppText: loc("No per-app breakdown", "Sin desglose por app"),
                onTap: { DetailOverlayStore.shared.open(.activityMonitor(tab: .network)) }
            )
        }
    }
}

private struct MetricCell: View {
    let label: String
    let series: MetricSeries
    let interval: Double
    let value: (Double) -> String
    let fixedMax: Double?
    let floor: Double
    let appDetail: (Double) -> String
    let appAvailable: Bool
    var unavailableAppText: String? = nil
    var caption: String? = nil
    var temperature: Double? = nil
    var temperaturePrefix: String? = nil
    var onTap: (() -> Void)? = nil
    private var state: AppState { AppState.shared }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let scale = state.textScale
            let stacked = size.width < 210 && size.height >= 105
            let widthLimit = stacked ? size.width / 5.2 : size.width / 8.8
            let figure = min(min(max(size.height * 0.22, 13), 36) * scale, widthLimit)
            let appSize = WidgetLayout.adaptiveRowFont(in: size, scale: scale, heightFactor: 0.11, widthFactor: 0.085, minSize: 9.5, maxSize: 15)
            let showTempPrefix = size.width >= 155
            let labelSize: CGFloat = size.width < 185 ? 9.5 : 11

            VStack(alignment: .leading, spacing: max(2, size.height * 0.03)) {
                if stacked {
                    WidgetLabel(text: label, size: labelSize)
                    headerTrailing(size: figure, showPrefix: showTempPrefix)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        WidgetLabel(text: label, size: labelSize)
                            .layoutPriority(1)
                        if let caption, size.width > 300 {
                            Text(caption)
                                .font(Fonts.text(12 * scale, weight: 500))
                                .foregroundStyle(state.palette.muted.color)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        Spacer(minLength: 4)
                        headerTrailing(size: figure, showPrefix: showTempPrefix)
                    }
                }
                if series.available {
                    Sparkline(
                        series: series, fixedMax: fixedMax, floor: floor, interval: interval,
                        color: state.palette.accentFill, animated: !state.reducedMotion && !state.ambient
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(minHeight: 12)
                    TopAppLine(
                        app: appAvailable ? series.top : nil,
                        detail: series.top.map { appDetail($0.value) } ?? "",
                        emptyText: appAvailable ? loc("No activity", "Sin actividad") : (unavailableAppText ?? loc("No per-app data", "Sin datos por app")),
                        size: appSize,
                        twoLines: size.width < 175 && size.height >= 120
                    )
                } else {
                    WidgetNotice(text: loc("Can’t read this on this Mac.", "No se puede leer en esta Mac."), size: max(10.5, appSize))
                    Spacer(minLength: 0)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .liquidGlassHover(cornerRadius: 10)
            .onTapGesture { onTap?() }
            .help(loc("Click for a detailed breakdown in Activity Monitor", "Clic para ver desglose detallado en Monitor de Actividades"))
        }
    }

    @ViewBuilder
    private func headerTrailing(size: CGFloat, showPrefix: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: max(4, size * 0.28)) {
            figureText(size: size)
            if let temperature {
                let text = (showPrefix ? temperaturePrefix.map { "\($0) \(Fmt.degrees(temperature))" } : nil) ?? Fmt.degrees(temperature)
                Text(text)
                    .font(Fonts.mono(max(10.5, size * 0.68), weight: 500))
                    .foregroundStyle(tempColor(for: temperature))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        }
    }

    private func tempColor(for celsius: Double) -> Color {
        let thresholds = state.config.widgets.temps
        if celsius >= thresholds.hotC { return state.palette.danger.color }
        if celsius >= thresholds.warmC { return state.palette.warning.color }
        return state.palette.muted.color
    }

    private func figureText(size: CGFloat) -> some View {
        Text(series.current.map(value) ?? "—")
            .font(Fonts.mono(size, weight: 500))
            .foregroundStyle((series.current == nil ? state.palette.muted : state.palette.foreground).color)
            .lineLimit(1)
            .minimumScaleFactor(0.65)
    }
}
