import Foundation

/// Decides which app, if any, to name as the main cause of a temperature rise.
///
/// Rule: when the smoothed CPU temperature is at least `riseThreshold` above its lowest point of
/// the last ten minutes, look at the energy every app used since that low point. The top app is
/// named only if it took a clear share of that energy at a meaningful power; otherwise the rise
/// is reported without a cause (charging, ambient heat and display brightness also warm the Mac
/// and are not attributable to any app).
nonisolated final class CulpritTracker {
    private struct Entry {
        var time: Double
        var duration: Double
        var temperature: Double
        var total: Double
        var top: [(key: String, joules: Double)]
    }

    private var entries: [Entry] = []
    private var smoothed: Double?
    private let window = 600.0
    private let riseThreshold = 6.0
    private let minimumShare = 0.35
    private let minimumWatts = 1.5

    /// `name` resolves a display name; it is only called for the app that ends up being named.
    func record(time: Double, duration: Double, cpuTemperature: Double?, apps: [(key: String, joules: Double)], name: (String) -> String) -> ThermalTrend {
        guard let cpuTemperature, duration > 0 else { return .stable }
        let value = smoothed.map { $0 + 0.3 * (cpuTemperature - $0) } ?? cpuTemperature
        smoothed = value
        let sorted = apps.filter { $0.joules > 0 }.sorted { $0.joules > $1.joules }
        entries.append(Entry(
            time: time, duration: duration, temperature: value,
            total: sorted.reduce(0) { $0 + $1.joules }, top: Array(sorted.prefix(6))
        ))
        entries.removeAll { time - $0.time > window }

        guard let lowIndex = entries.indices.min(by: { entries[$0].temperature < entries[$1].temperature }),
              value - entries[lowIndex].temperature >= riseThreshold else { return .stable }
        let rise = entries[(lowIndex + 1)...]
        let seconds = rise.reduce(0) { $0 + $1.duration }
        let total = rise.reduce(0) { $0 + $1.total }
        guard seconds >= 20, total > 0 else { return .risingNoClearCause }

        var byApp: [String: Double] = [:]
        for entry in rise {
            for app in entry.top { byApp[app.key, default: 0] += app.joules }
        }
        guard let (key, joules) = byApp.max(by: { $0.value < $1.value }) else { return .risingNoClearCause }
        let share = joules / total
        let watts = joules / seconds
        guard share >= minimumShare, watts >= minimumWatts else { return .risingNoClearCause }

        // How long has it been drawing at least half of that average power, allowing short dips?
        var highSeconds = 0.0
        var gap = 0.0
        for entry in entries.reversed() {
            let joules = entry.top.first { $0.key == key }?.joules ?? 0
            if joules / entry.duration >= watts * 0.5 {
                highSeconds += entry.duration + gap
                gap = 0
            } else {
                gap += entry.duration
                if gap > 20 { break }
            }
        }
        return .rising(ThermalCulprit(
            app: TopApp(key: key, name: name(key), value: watts),
            highUsageSeconds: max(highSeconds, 0),
            share: share
        ))
    }
}
