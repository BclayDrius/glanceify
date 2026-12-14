import Foundation
import IOKit
import CBridge

/// System-wide counters: CPU, memory, disk, network and GPU. All public or long-stable
/// interfaces, read without privileges.
nonisolated final class SystemCounters {
    private var previousTicks: [UInt32] = []
    private var interfaceIndexes: [Int32] = []
    private var interfaceRefresh = 0

    /// Average CPU use across all cores since the previous call, 0...100.
    func cpu() -> Double? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let totalSlots = Int(cpuCount) * 4
        var ticks: [UInt32] = []
        ticks.reserveCapacity(totalSlots)
        for slot in 0..<totalSlots {
            ticks.append(UInt32(bitPattern: info[slot]))
        }
        defer { previousTicks = ticks }
        guard previousTicks.count == totalSlots else { return nil }
        var busy = 0.0, total = 0.0
        for core in 0..<Int(cpuCount) {
            let base = core * 4
            let user = Double(ticks[base] &- previousTicks[base])
            let sys = Double(ticks[base + 1] &- previousTicks[base + 1])
            let idle = Double(ticks[base + 2] &- previousTicks[base + 2])
            let nice = Double(ticks[base + 3] &- previousTicks[base + 3])
            // user + system + nice are busy; index 2 is idle.
            busy += user + sys + nice
            total += user + sys + idle + nice
        }
        return total > 0 ? busy / total * 100 : 0
    }

    /// Memory in use the way Activity Monitor counts it: app + wired + compressed.
    func memory() -> (used: UInt64, total: UInt64, pressure: Int)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        let used = (app &+ UInt64(stats.wire_count) &+ UInt64(stats.compressor_page_count)) &* page
        var pressure: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0)
        return (used, ProcessInfo.processInfo.physicalMemory, Int(pressure))
    }

    /// Cumulative bytes read and written across all block devices.
    func disk() -> (read: UInt64, written: UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0, found = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                read &+= (stats["Bytes (Read)"] as? UInt64) ?? 0
                written &+= (stats["Bytes (Write)"] as? UInt64) ?? 0
                found = true
            }
            IOObjectRelease(service)
        }
        return found ? (read, written) : nil
    }

    func diskSpace() -> (free: Int64, total: Int64)? {
        var url = URL(fileURLWithPath: "/System/Volumes/Data")
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity
        else { return nil }
        return (free, Int64(total))
    }

    /// Cumulative bytes over the physical interfaces (Wi-Fi, Ethernet, tethering), from the
    /// 64-bit interface MIB. The route-socket counters are 32-bit and rounded on this OS.
    func network() -> (received: UInt64, sent: UInt64)? {
        if interfaceRefresh <= 0 {
            interfaceIndexes = []
            if let list = if_nameindex() {
                var cursor = list
                while cursor.pointee.if_index != 0, let rawName = cursor.pointee.if_name {
                    let name = String(cString: rawName)
                    if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                        interfaceIndexes.append(Int32(cursor.pointee.if_index))
                    }
                    cursor = cursor.advanced(by: 1)
                }
                if_freenameindex(list)
            }
            interfaceRefresh = 30
        }
        interfaceRefresh -= 1
        guard !interfaceIndexes.isEmpty else { return nil }
        var received: UInt64 = 0, sent: UInt64 = 0
        for index in interfaceIndexes {
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, index, IFDATA_GENERAL]
            var data = ifmibdata()
            var length = MemoryLayout<ifmibdata>.size
            if sysctl(&mib, 6, &data, &length, nil, 0) == 0 {
                received &+= data.ifmd_data.ifi_ibytes
                sent &+= data.ifmd_data.ifi_obytes
            }
        }
        return (received, sent)
    }

    /// GPU busy share, 0...100, as reported by the accelerator driver.
    func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var value: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let utilization = stats["Device Utilization %"] as? Int {
                value = max(value ?? 0, Double(utilization))
            }
            IOObjectRelease(service)
        }
        return value
    }

    /// Cumulative GPU time per process (ns), from the accelerator's user clients.
    func gpuTimeByProcess() -> [pid_t: UInt64] {
        var result: [pid_t: UInt64] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return result }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS {
                while case let child = IOIteratorNext(children), child != 0 {
                    if let creator = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                       let usage = IORegistryEntryCreateCFProperty(child, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]],
                       creator.hasPrefix("pid "),
                       let pid = pid_t(creator.dropFirst(4).prefix { $0.isNumber }) {
                        result[pid, default: 0] &+= usage.reduce(0) { $0 &+ (($1["accumulatedGPUTime"] as? UInt64) ?? 0) }
                    }
                    IOObjectRelease(child)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(service)
        }
        return result
    }
}
