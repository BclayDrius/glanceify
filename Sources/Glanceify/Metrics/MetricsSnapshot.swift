import Foundation

/// The app using the most of one resource right now.
nonisolated struct TopApp: Sendable, Equatable {
    /// Bundle path, or "proc:<name>" for a process without an app.
    var key: String
    var name: String
    var value: Double

    var bundlePath: String? { key.hasPrefix("proc:") ? nil : key }
}

/// Estimate of which app is behind a temperature rise. Never a direct measurement: macOS does
/// not attribute temperature to processes, so this is the biggest energy consumer over the
/// window in which the temperature went up.
nonisolated struct ThermalCulprit: Sendable, Equatable {
    var app: TopApp
    /// How long the app has been drawing high power, seconds.
    var highUsageSeconds: Double
    /// Share of all app energy in the window, 0...1.
    var share: Double
}

nonisolated enum ThermalTrend: Sendable, Equatable {
    case stable
    /// Temperature went up but no single app stands out.
    case risingNoClearCause
    case rising(ThermalCulprit)
}

nonisolated struct MetricsSnapshot: Sendable {
    var interval: Double = 1

    // System totals (every tick). nil = source unavailable.
    var cpuPercent: Double?
    var gpuPercent: Double?
    var memoryUsed: UInt64?
    var memoryTotal: UInt64 = 0
    var memoryPressure: Int = 0
    var diskBytesPerSecond: Double?
    var networkBytesPerSecond: Double?
    var networkDownPerSecond: Double = 0
    var networkUpPerSecond: Double = 0
    var diskFree: Int64?
    var diskTotal: Int64?

    // Per-app attribution (every process pass).
    var topCPU: TopApp?
    var topGPU: TopApp?
    var topMemory: TopApp?
    var topDisk: TopApp?
    var topNetwork: TopApp?
    var topCPUList: [TopApp] = []
    var topGPUList: [TopApp] = []
    var topMemoryList: [TopApp] = []
    var topDiskList: [TopApp] = []
    var topNetworkList: [TopApp] = []
    var topEnergyList: [TopApp] = []
    var attributionAvailable = false
    var networkAttributionAvailable = false

    // Sensors (every process pass).
    var temps: TempReadings?
    var trend: ThermalTrend = .stable
}
