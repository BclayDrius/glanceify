import Foundation
import CBridge

/// Resource use of one app (helpers included) over the last sampling interval.
nonisolated struct AppUsage: Sendable {
    /// Index into `ProcessAccounting.keys`: bundle path ("/Applications/Google Chrome.app") or
    /// "proc:<name>" for processes without an app.
    var group: Int
    var cpuNs: Double = 0
    var gpuNs: Double = 0
    var memoryBytes: UInt64 = 0
    var diskBytes: Double = 0
    var networkBytes: Double = 0
    var joules: Double = 0
}

/// Attributes CPU, GPU, memory, disk, network and energy to apps.
///
/// Processes owned by the user are read one by one (`proc_pid_rusage`) and grouped under the app
/// responsible for them, so "Google Chrome Helper (Renderer)" counts as Chrome. Processes of
/// other users (WindowServer, kernel_task, daemons) cannot be read that way; their totals come
/// from the kernel's coalition accounting instead.
nonisolated final class ProcessAccounting {
    private struct ProcessState {
        var group: Int
        var coalition: UInt64
        var start: UInt64 = 0
        var cpuTicks: UInt64 = 0
        var energy: UInt64 = 0
        var disk: UInt64 = 0
        var hasBaseline = false
        /// Owned by another user: per-process accounting is denied, so it is not retried.
        var unreadable = false
        var generation: UInt64
    }

    private struct CoalitionCounters {
        var cpuTicks: UInt64
        var disk: UInt64
        var energy: UInt64
        var gpuEnergy: UInt64
    }

    private var states: [pid_t: ProcessState] = [:]
    /// Group names, interned so the per-process loop works with integers, not strings.
    private(set) var keys: [String] = []
    private var groupIndex: [String: Int] = [:]
    private var groups: [AppUsage] = []
    private var coalitions: [UInt64: CoalitionCounters] = [:]
    private var gpuPrevious: [pid_t: UInt64] = [:]
    private var networkPrevious: [pid_t: UInt64] = [:]
    private var pidBuffer = [pid_t](repeating: 0, count: 8192)
    private var pathBuffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    private var words = [UInt64](repeating: 0, count: Int(GFY_COALITION_WORDS))
    private var generation: UInt64 = 0
    private let ticksToNs: Double
    private let counters: SystemCounters
    let coalitionsAvailable = gfy_has_coalitions()
    let networkAvailable = gfy_net_start()

    init(counters: SystemCounters) {
        self.counters = counters
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        ticksToNs = timebase.denom > 0 ? Double(timebase.numer) / Double(timebase.denom) : 1
    }

    // MARK: Identity

    private func path(of pid: pid_t) -> String? {
        let length = Int(proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)))
        return length > 0 ? String(decoding: pathBuffer.prefix(length), as: UTF8.self) : nil
    }

    /// Outermost application bundle containing `path`.
    private func appBundle(in path: String?) -> String? {
        guard let path else { return nil }
        var result = ""
        for component in path.split(separator: "/") {
            result += "/" + component
            if component.hasSuffix(".app") { return result }
        }
        return nil
    }

    private func group(for pid: pid_t) -> Int {
        let key = identify(pid)
        if let index = groupIndex[key] { return index }
        keys.append(key)
        groups.append(AppUsage(group: keys.count - 1))
        groupIndex[key] = keys.count - 1
        return keys.count - 1
    }

    private func identify(_ pid: pid_t) -> String {
        if pid == 0 { return "proc:kernel_task" }
        let ownPath = path(of: pid)
        let responsible = gfy_responsible_pid(pid)
        let responsiblePath = responsible > 0 && responsible != pid ? path(of: responsible) : nil
        if let bundle = appBundle(in: responsiblePath) ?? appBundle(in: ownPath) { return bundle }
        if let name = (responsiblePath ?? ownPath).map({ ($0 as NSString).lastPathComponent }), !name.isEmpty {
            return "proc:" + name
        }
        var info = proc_bsdshortinfo()
        if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0 {
            let name = withUnsafeBytes(of: info.pbsi_comm) { raw in
                String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
            }
            if !name.isEmpty { return "proc:" + name }
        }
        return "proc:transient"
    }

    private func coalition(of pid: pid_t) -> UInt64 {
        var info = gfy_pidcoalitioninfo()
        let size = Int32(MemoryLayout<gfy_pidcoalitioninfo>.size)
        return proc_pidinfo(pid, GFY_PROC_PIDCOALITIONINFO, 0, &info, size) == size ? info.coalition_id.0 : 0
    }

    // MARK: Sampling

    /// Usage per app since the previous call. The first call only establishes baselines.
    func sample() -> [AppUsage] {
        generation &+= 1
        let count = Int(proc_listallpids(&pidBuffer, Int32(pidBuffer.count * MemoryLayout<pid_t>.stride)))
        for index in groups.indices { groups[index] = AppUsage(group: index) }
        var coalitionReadable: [UInt64: Bool] = [:]
        var coalitionLeader: [UInt64: pid_t] = [:]

        for index in 0..<max(0, min(count, pidBuffer.count)) {
            let pid = pidBuffer[index]
            var usage = rusage_info_v6()
            let readable = states[pid]?.unreadable != true && withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            } == 0
            var state: ProcessState
            if let known = states[pid], !(readable && known.start != 0 && known.start != usage.ri_proc_start_abstime) {
                state = known
            } else {
                state = ProcessState(group: group(for: pid), coalition: coalition(of: pid), generation: generation)
            }
            state.generation = generation
            if readable {
                let cpu = usage.ri_user_time &+ usage.ri_system_time
                let disk = usage.ri_diskio_bytesread &+ usage.ri_diskio_byteswritten
                if state.hasBaseline {
                    if cpu >= state.cpuTicks { groups[state.group].cpuNs += Double(cpu - state.cpuTicks) * ticksToNs }
                    if disk >= state.disk { groups[state.group].diskBytes += Double(disk - state.disk) }
                    if usage.ri_energy_nj >= state.energy { groups[state.group].joules += Double(usage.ri_energy_nj - state.energy) / 1e9 }
                }
                groups[state.group].memoryBytes &+= usage.ri_phys_footprint
                state.start = usage.ri_proc_start_abstime
                state.cpuTicks = cpu
                state.disk = disk
                state.energy = usage.ri_energy_nj
                state.hasBaseline = true
                coalitionReadable[state.coalition] = true
            } else {
                state.unreadable = true
                if coalitionReadable[state.coalition] == nil { coalitionReadable[state.coalition] = false }
                coalitionLeader[state.coalition] = min(coalitionLeader[state.coalition] ?? pid, pid)
            }
            states[pid] = state
        }
        if states.count > max(0, count) {
            let stale = states.compactMap { $0.value.generation != generation ? $0.key : nil }
            for pid in stale { states.removeValue(forKey: pid) }
        }

        // GPU time per process.
        let gpuNow = counters.gpuTimeByProcess()
        var gpuTotal = 0.0
        var gpuCoalitions = Set<UInt64>()
        for (pid, total) in gpuNow {
            guard let state = states[pid] else { continue }
            gpuCoalitions.insert(state.coalition)
            guard let previous = gpuPrevious[pid], total > previous else { continue }
            groups[state.group].gpuNs += Double(total - previous)
            gpuTotal += Double(total - previous)
        }
        gpuPrevious = gpuNow

        // Coalitions: totals for the processes we cannot read, and GPU energy for the ones that
        // use the GPU. Everything else is skipped (two thirds of the coalitions).
        var gpuJoules = 0.0
        if coalitionsAvailable {
            var seen: [UInt64: CoalitionCounters] = [:]
            seen.reserveCapacity(coalitionReadable.count)
            for (id, readable) in coalitionReadable where id != 0 && (!readable || gpuCoalitions.contains(id)) {
                guard gfy_coalition_usage(id, &words) == 0 else { continue }
                let current = CoalitionCounters(
                    cpuTicks: words[Int(GFY_CRU_CPU_TIME)],
                    disk: words[Int(GFY_CRU_BYTES_READ)] &+ words[Int(GFY_CRU_BYTES_WRITTEN)],
                    energy: words[Int(GFY_CRU_ENERGY)] &+ words[Int(GFY_CRU_ANE_ENERGY)],
                    gpuEnergy: words[Int(GFY_CRU_GPU_ENERGY)]
                )
                seen[id] = current
                let previous = coalitions[id]
                if let previous, current.gpuEnergy >= previous.gpuEnergy {
                    gpuJoules += Double(current.gpuEnergy - previous.gpuEnergy) / 1e9
                }
                guard !readable, let leader = coalitionLeader[id], let group = states[leader]?.group else { continue }
                groups[group].memoryBytes &+= words[Int(GFY_CRU_PHYS_FOOTPRINT)]
                if let previous {
                    if current.cpuTicks >= previous.cpuTicks { groups[group].cpuNs += Double(current.cpuTicks - previous.cpuTicks) * ticksToNs }
                    if current.disk >= previous.disk { groups[group].diskBytes += Double(current.disk - previous.disk) }
                    if current.energy >= previous.energy { groups[group].joules += Double(current.energy - previous.energy) / 1e9 }
                }
            }
            coalitions = seen
        }

        // GPU energy is accounted per coalition; share it out in proportion to GPU time.
        if gpuTotal > 0, gpuJoules > 0 {
            for index in groups.indices where groups[index].gpuNs > 0 {
                groups[index].joules += gpuJoules * groups[index].gpuNs / gpuTotal
            }
        }

        // Network bytes per process (own-user processes only).
        if networkAvailable {
            gfy_net_refresh()
            var current: [pid_t: UInt64] = [:]
            if let totals = gfy_net_totals() as? [NSNumber: [NSNumber]] {
                for (pidNumber, pair) in totals where pair.count == 2 {
                    let pid = pidNumber.int32Value
                    let bytes = pair[0].uint64Value &+ pair[1].uint64Value
                    current[pid] = bytes
                    guard let previous = networkPrevious[pid], bytes > previous, let group = states[pid]?.group else { continue }
                    groups[group].networkBytes += Double(bytes - previous)
                }
            }
            networkPrevious = current
        }
        return groups
    }
}
