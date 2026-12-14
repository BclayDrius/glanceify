import Foundation

/// Samples every metric on one background queue and delivers immutable snapshots.
/// System totals run every tick; the per-app pass and the sensors every ~3 s; free disk
/// space every 30 s. Nothing here touches the main thread.
nonisolated final class MetricsSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.glanceify.Glanceify.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var interval = 1.0
    private var tick = 0
    private var lastTime: UInt64 = 0
    private var lastProcessTime: UInt64 = 0
    private var lastDisk: (read: UInt64, written: UInt64)?
    private var lastNetwork: (received: UInt64, sent: UInt64)?
    private var snapshot = MetricsSnapshot()
    private var names: [String: String] = [:]
    private var recentGPU: [Double] = []

    private let counters = SystemCounters()
    // Created on the sampler queue at the first pass (they open kernel connections).
    private var processes: ProcessAccounting?
    private var sensors: ThermalSensors?
    private var sourcesOpened = false
    private let culprit = CulpritTracker()
    private let deliver: @Sendable (MetricsSnapshot) -> Void

    init(deliver: @escaping @Sendable (MetricsSnapshot) -> Void) {
        self.deliver = deliver
    }

    func start(interval: Double) {
        queue.async { [self] in
            self.interval = min(max(interval, 0.5), 10)
            timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: self.interval, leeway: .milliseconds(Int(self.interval * 100)))
            timer.setEventHandler { [weak self] in self?.sample() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            lastTime = 0
            lastProcessTime = 0
            lastDisk = nil
            lastNetwork = nil
        }
    }

    private func sample() {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = lastTime == 0 ? 0 : Double(now - lastTime) / 1e9
        lastTime = now
        snapshot.interval = interval

        snapshot.cpuPercent = counters.cpu()
        if let gpu = counters.gpu() {
            // The driver reports isolated zeros between real readings; a median of three drops them.
            recentGPU.append(gpu)
            if recentGPU.count > 3 { recentGPU.removeFirst() }
            snapshot.gpuPercent = recentGPU.sorted()[recentGPU.count / 2]
        } else {
            snapshot.gpuPercent = nil
        }
        if let memory = counters.memory() {
            snapshot.memoryUsed = memory.used
            snapshot.memoryTotal = memory.total
            snapshot.memoryPressure = memory.pressure
        } else {
            snapshot.memoryUsed = nil
        }
        if let disk = counters.disk() {
            if let previous = lastDisk, elapsed > 0, disk.read >= previous.read, disk.written >= previous.written {
                snapshot.diskBytesPerSecond = Double((disk.read - previous.read) + (disk.written - previous.written)) / elapsed
            }
            lastDisk = disk
        } else {
            snapshot.diskBytesPerSecond = nil
        }
        if let network = counters.network() {
            if let previous = lastNetwork, elapsed > 0, network.received >= previous.received, network.sent >= previous.sent {
                snapshot.networkDownPerSecond = Double(network.received - previous.received) / elapsed
                snapshot.networkUpPerSecond = Double(network.sent - previous.sent) / elapsed
                snapshot.networkBytesPerSecond = snapshot.networkDownPerSecond + snapshot.networkUpPerSecond
            }
            lastNetwork = network
        } else {
            snapshot.networkBytesPerSecond = nil
        }

        let processEvery = max(3, Int((6.0 / interval).rounded()))
        if tick % processEvery == 0 { processPass(now: now) }
        let spaceEvery = max(1, Int((30.0 / interval).rounded()))
        if tick % spaceEvery == 0, let space = counters.diskSpace() {
            snapshot.diskFree = space.free
            snapshot.diskTotal = space.total
        }
        tick &+= 1
        deliver(snapshot)
    }

    private func displayName(for key: String) -> String {
        // Not cached: it follows the language setting.
        if key == "proc:transient" { return locOffMain("Short-lived processes", "Procesos efímeros") }
        if let cached = names[key] { return cached }
        var name: String
        if key.hasPrefix("proc:") {
            name = String(key.dropFirst(5))
        } else {
            name = FileManager.default.displayName(atPath: key)
            if name.hasSuffix(".app") { name.removeLast(4) }
            // Short, glanceable names: "Google Chrome" reads as "Chrome".
            for vendor in ["Google ", "Microsoft ", "Adobe "] where name.hasPrefix(vendor) && name.count > vendor.count + 2 {
                name.removeFirst(vendor.count)
            }
        }
        if names.count > 2000 { names.removeAll(keepingCapacity: true) }
        names[key] = name
        return name
    }

    private func processPass(now: UInt64) {
        if !sourcesOpened {
            sourcesOpened = true
            processes = ProcessAccounting(counters: counters)
            sensors = ThermalSensors()
        }
        guard let processes else { return }
        let elapsed = lastProcessTime == 0 ? 0 : Double(now - lastProcessTime) / 1e9
        lastProcessTime = now
        let usage = processes.sample()
        snapshot.attributionAvailable = true
        snapshot.networkAttributionAvailable = processes.networkAvailable

        func top(_ value: (AppUsage) -> Double, scale: Double, minimum: Double) -> TopApp? {
            guard let best = usage.max(by: { value($0) < value($1) }), value(best) * scale >= minimum else { return nil }
            let key = processes.keys[best.group]
            return TopApp(key: key, name: displayName(for: key), value: value(best) * scale)
        }
        func topList(_ value: (AppUsage) -> Double, scale: Double, minimum: Double, limit: Int = 10) -> [TopApp] {
            usage.compactMap { entry -> TopApp? in
                let scaled = value(entry) * scale
                guard scaled >= minimum else { return nil }
                let key = processes.keys[entry.group]
                return TopApp(key: key, name: displayName(for: key), value: scaled)
            }
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { $0 }
        }
        if elapsed > 0 {
            snapshot.topCPU = top({ $0.cpuNs }, scale: 100 / (elapsed * 1e9), minimum: 0.5)
            snapshot.topGPU = top({ $0.gpuNs }, scale: 100 / (elapsed * 1e9), minimum: 0.5)
            snapshot.topDisk = top({ $0.diskBytes }, scale: 1 / elapsed, minimum: 4096)
            snapshot.topNetwork = top({ $0.networkBytes }, scale: 1 / elapsed, minimum: 1024)
            snapshot.topCPUList = topList({ $0.cpuNs }, scale: 100 / (elapsed * 1e9), minimum: 0.2)
            snapshot.topGPUList = topList({ $0.gpuNs }, scale: 100 / (elapsed * 1e9), minimum: 0.2)
            snapshot.topDiskList = topList({ $0.diskBytes }, scale: 1 / elapsed, minimum: 1024)
            snapshot.topNetworkList = topList({ $0.networkBytes }, scale: 1 / elapsed, minimum: 256)
            snapshot.topEnergyList = topList({ $0.joules }, scale: 1 / elapsed, minimum: 0.05)
        }
        snapshot.topMemory = top({ Double($0.memoryBytes) }, scale: 1, minimum: 1)
        snapshot.topMemoryList = topList({ Double($0.memoryBytes) }, scale: 1, minimum: 1024 * 1024)

        if let sensors, sensors.hasCPUSensors {
            let readings = sensors.read()
            snapshot.temps = readings
            if elapsed > 0 {
                snapshot.trend = culprit.record(
                    time: Double(now) / 1e9, duration: elapsed, cpuTemperature: readings.cpu,
                    apps: usage.filter { $0.joules > 0.01 }.map { (processes.keys[$0.group], $0.joules) },
                    name: displayName(for:)
                )
            }
        } else {
            snapshot.temps = nil
        }
    }

    /// Prints live readings for a few seconds. Used to check the numbers against Activity
    /// Monitor, `top` and friends: `Glanceify --metrics-selftest`.
    static func runSelfTest(seconds: Int) {
        let sampler = MetricsSampler { snapshot in
            func app(_ label: String, _ app: TopApp?, _ unit: String, _ scale: Double = 1) -> String {
                guard let app else { return "\(label)=-" }
                return "\(label)=\(app.name) \(String(format: "%.1f", app.value * scale))\(unit)"
            }
            let temps = snapshot.temps
            var line = String(
                format: "cpu=%.1f%% gpu=%.0f%% mem=%.2fGB/%.0fGB pressure=%d disk=%.0fkB/s net=%.0fkB/s free=%.0fGB",
                snapshot.cpuPercent ?? -1, snapshot.gpuPercent ?? -1,
                Double(snapshot.memoryUsed ?? 0) / 1_073_741_824, Double(snapshot.memoryTotal) / 1_073_741_824,
                snapshot.memoryPressure, (snapshot.diskBytesPerSecond ?? -1) / 1000,
                (snapshot.networkBytesPerSecond ?? -1) / 1000, Double(snapshot.diskFree ?? 0) / 1e9
            )
            line += " | " + [
                app("topCPU", snapshot.topCPU, "%"), app("topGPU", snapshot.topGPU, "%"),
                app("topMem", snapshot.topMemory, "GB", 1 / 1_073_741_824),
                app("topDisk", snapshot.topDisk, "kB/s", 0.001), app("topNet", snapshot.topNetwork, "kB/s", 0.001),
            ].joined(separator: " ")
            if let temps {
                let fans = temps.fans.map { String(format: "%.0f", $0.rpm) }.joined(separator: "/")
                line += String(format: " | T cpu=%.1f gpu=%@ bat=%.1f ssd=%.1f fans=%@rpm",
                               temps.cpu ?? -1, temps.gpu.map { String(format: "%.1f", $0) } ?? "off",
                               temps.battery ?? -1, temps.ssd ?? -1, fans)
            } else {
                line += " | T unavailable"
            }
            line += " | trend=\(snapshot.trend)"
            print(line)
            fflush(stdout)
        }
        sampler.start(interval: 1)
        Thread.sleep(forTimeInterval: Double(seconds))
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpuSeconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        print(String(format: "selftest: %.3f s CPU in %d s => %.2f%% of one core, maxrss %.1f MB",
                     cpuSeconds, seconds, cpuSeconds / Double(seconds) * 100, Double(usage.ru_maxrss) / 1_048_576))
    }
}
