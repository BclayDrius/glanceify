import Foundation
import Observation

/// History and current value of one resource.
///
/// Charts subscribe directly and redraw on every sample; SwiftUI only observes `current` and
/// `top`, which change every couple of seconds. Keeping the per-second path out of SwiftUI is
/// what keeps the dashboard's own CPU use low.
@Observable
final class MetricSeries {
    static let capacity = 61

    @ObservationIgnored private(set) var values: [Double] = []
    @ObservationIgnored private var charts = NSHashTable<SparklineView>.weakObjects()
    @ObservationIgnored private var pushes = 0
    private(set) var current: Double?
    private(set) var top: TopApp?
    /// false once the source has reported that it cannot be read on this Mac.
    private(set) var available = true

    /// `figureEvery`: the displayed figure follows every n-th sample.
    func push(_ value: Double?, hasSampled: Bool, figureEvery: Int) {
        if let value {
            values.append(value)
            if values.count > Self.capacity { values.removeFirst(values.count - Self.capacity) }
            if (pushes % max(1, figureEvery) == 0 || current == nil), current != value { current = value }
            pushes &+= 1
            if !available { available = true }
            for chart in charts.allObjects { chart.seriesDidChange(values) }
        } else if hasSampled {
            if current != nil { current = nil }
            if available { available = false }
        }
    }

    func attach(_ chart: SparklineView) {
        charts.add(chart)
        chart.seriesDidChange(values)
    }

    func setTop(_ app: TopApp?) {
        // Round before comparing so the label only changes when what is shown changes.
        let rounded = app.map { TopApp(key: $0.key, name: $0.name, value: ($0.value * 10).rounded() / 10) }
        if top != rounded { top = rounded }
    }
}

/// Main-thread home of the live metrics. Owns the sampler; runs only while the dashboard shows.
@Observable
final class MetricsStore {
    static let shared = MetricsStore()

    let cpu = MetricSeries()
    let gpu = MetricSeries()
    let memory = MetricSeries()
    let disk = MetricSeries()
    let network = MetricSeries()

    private(set) var memoryTotal: UInt64 = 0
    private(set) var diskFree: Int64?
    private(set) var temps: TempReadings?
    private(set) var trend: ThermalTrend = .stable
    private(set) var interval = 1.0
    /// True after the first per-app and sensor pass.
    private(set) var hasDetail = false
    private(set) var attributionAvailable = false
    private(set) var networkAttributionAvailable = false
    private(set) var topCPUList: [TopApp] = []
    private(set) var topGPUList: [TopApp] = []
    private(set) var topMemoryList: [TopApp] = []
    private(set) var topDiskList: [TopApp] = []
    private(set) var topNetworkList: [TopApp] = []
    private(set) var topEnergyList: [TopApp] = []

    @ObservationIgnored private var sampler: MetricsSampler?
    @ObservationIgnored private var samples = 0
    @ObservationIgnored private var running = false

    private init() {}

    func start(interval: Double) {
        if running && interval == self.interval { return }
        running = true
        self.interval = interval
        samples = 0
        let sampler = self.sampler ?? MetricsSampler { snapshot in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { MetricsStore.shared.apply(snapshot) }
            }
        }
        self.sampler = sampler
        sampler.start(interval: interval)
    }

    func stop() {
        guard running else { return }
        running = false
        sampler?.stop()
    }

    private func apply(_ real: MetricsSnapshot) {
        guard running else { return }
        var snapshot = real
        if Demo.isOn { DemoData.anonymize(&snapshot) }
        samples += 1
        // The first sample has no previous counters to diff against.
        let hasSampled = samples > 2
        // Figures refresh every ~2 s; the charts carry the per-second movement.
        let figureEvery = max(1, Int((2.0 / interval).rounded()))
        cpu.push(snapshot.cpuPercent, hasSampled: hasSampled, figureEvery: figureEvery)
        gpu.push(snapshot.gpuPercent, hasSampled: hasSampled, figureEvery: figureEvery)
        memory.push(snapshot.memoryUsed.map { Double($0) }, hasSampled: hasSampled, figureEvery: figureEvery)
        disk.push(snapshot.diskBytesPerSecond, hasSampled: hasSampled, figureEvery: figureEvery)
        network.push(snapshot.networkBytesPerSecond, hasSampled: hasSampled, figureEvery: figureEvery)
        if memoryTotal != snapshot.memoryTotal { memoryTotal = snapshot.memoryTotal }
        if diskFree != snapshot.diskFree { diskFree = snapshot.diskFree }

        guard snapshot.attributionAvailable else { return }
        cpu.setTop(snapshot.topCPU)
        gpu.setTop(snapshot.topGPU)
        memory.setTop(snapshot.topMemory)
        disk.setTop(snapshot.topDisk)
        network.setTop(snapshot.topNetwork)
        if topCPUList != snapshot.topCPUList { topCPUList = snapshot.topCPUList }
        if topGPUList != snapshot.topGPUList { topGPUList = snapshot.topGPUList }
        if topMemoryList != snapshot.topMemoryList { topMemoryList = snapshot.topMemoryList }
        if topDiskList != snapshot.topDiskList { topDiskList = snapshot.topDiskList }
        if topNetworkList != snapshot.topNetworkList { topNetworkList = snapshot.topNetworkList }
        if topEnergyList != snapshot.topEnergyList { topEnergyList = snapshot.topEnergyList }
        if !attributionAvailable { attributionAvailable = true }
        if networkAttributionAvailable != snapshot.networkAttributionAvailable {
            networkAttributionAvailable = snapshot.networkAttributionAvailable
        }
        let rounded = snapshot.temps.map { readings -> TempReadings in
            var copy = readings
            copy.cpu = readings.cpu?.rounded()
            copy.gpu = readings.gpu?.rounded()
            copy.battery = readings.battery?.rounded()
            copy.ssd = readings.ssd?.rounded()
            copy.fans = readings.fans.map {
                FanReading(
                    rpm: ($0.rpm / 10).rounded() * 10,
                    minimum: $0.minimum,
                    maximum: $0.maximum,
                    target: $0.target,
                    mode: $0.mode
                )
            }
            return copy
        }
        if temps != rounded { temps = rounded }
        var nextTrend = snapshot.trend
        if case .rising(var culprit) = nextTrend {
            culprit.highUsageSeconds = (culprit.highUsageSeconds / 60).rounded(.down) * 60
            culprit.share = 0
            culprit.app.value = 0
            nextTrend = .rising(culprit)
        }
        if trend != nextTrend { trend = nextTrend }
        if !hasDetail { hasDetail = true }
    }
}
