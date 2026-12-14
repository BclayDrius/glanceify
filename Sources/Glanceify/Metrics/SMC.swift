import Foundation
import IOKit
import CBridge

/// Reads AppleSMC keys through the user client. No root, no entitlement.
nonisolated final class SMCReader {
    private var connection: io_connect_t = 0
    private var infoCache: [UInt32: SMCKeyInfo] = [:]
    private var missing: Set<UInt32> = []

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    static func code(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func call(_ input: inout SMCKeyData) -> SMCKeyData? {
        var output = SMCKeyData()
        var outputSize = MemoryLayout<SMCKeyData>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<SMCKeyData>.stride, &output, &outputSize)
        return result == KERN_SUCCESS && output.result == 0 ? output : nil
    }

    private func info(_ key: UInt32) -> SMCKeyInfo? {
        if let cached = infoCache[key] { return cached }
        if missing.contains(key) { return nil }
        var input = SMCKeyData()
        input.key = key
        input.data8 = 9
        guard let output = call(&input), output.keyInfo.dataSize > 0 else {
            missing.insert(key)
            return nil
        }
        infoCache[key] = output.keyInfo
        return output.keyInfo
    }

    func exists(_ key: String) -> Bool { info(Self.code(key)) != nil }

    /// Numeric value of a key, or nil when it is missing or of an unknown type.
    func value(_ key: String) -> Double? {
        let code = Self.code(key)
        guard let keyInfo = info(code) else { return nil }
        var input = SMCKeyData()
        input.key = code
        input.keyInfo.dataSize = keyInfo.dataSize
        input.data8 = 5
        guard let output = call(&input) else { return nil }
        let size = Int(min(keyInfo.dataSize, 32))
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(size)) }
        switch keyInfo.dataType {
        case Self.code("flt "):
            guard bytes.count == 4 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) })
        case Self.code("ioft"):
            guard bytes.count == 8 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }) / 65536
        case Self.code("sp78"):
            guard bytes.count == 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case Self.code("fpe2"):
            guard bytes.count == 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case Self.code("ui8 "):
            return bytes.first.map(Double.init)
        case Self.code("ui16"):
            guard bytes.count == 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return nil
        }
    }
}

nonisolated struct FanReading: Sendable, Equatable {
    var rpm: Double
    var minimum: Double
    var maximum: Double
    var target: Double = 0
    var mode: Int = 0
}

nonisolated struct TempReadings: Sendable, Equatable {
    /// Hottest CPU core, °C.
    var cpu: Double?
    /// nil while the GPU is power-gated (the sensor then reports junk).
    var gpu: Double?
    var battery: Double?
    var ssd: Double?
    var fans: [FanReading] = []
}

/// Temperature and fan sensors of Apple-silicon MacBook Pros (keys verified on the M1 Pro).
nonisolated final class ThermalSensors {
    private let smc: SMCReader
    private let cpuKeys: [String]
    private let gpuKeys: [String]
    private let batteryKeys: [String]
    private let ssdKeys: [String]
    private let fanCount: Int
    private static let plausible = 15.0...125.0

    init?() {
        guard let smc = SMCReader() else { return nil }
        self.smc = smc
        // One key per core (the middle sensor of each core's triplet).
        cpuKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b"].filter(smc.exists)
        gpuKeys = ["Tg05", "Tg0D"].filter(smc.exists)
        batteryKeys = ["TB1T", "TB0T", "TB2T"].filter(smc.exists)
        ssdKeys = ["TH0x", "TH0a", "TH0b"].filter(smc.exists)
        fanCount = Int(smc.value("FNum") ?? 0)
    }

    var hasCPUSensors: Bool { !cpuKeys.isEmpty }

    private func hottest(_ keys: [String]) -> Double? {
        keys.compactMap { smc.value($0) }.filter(Self.plausible.contains).max()
    }

    func read() -> TempReadings {
        var readings = TempReadings()
        readings.cpu = hottest(cpuKeys)
        readings.gpu = hottest(gpuKeys)
        readings.battery = batteryKeys.lazy.compactMap { self.smc.value($0) }.first(where: Self.plausible.contains)
        readings.ssd = hottest(ssdKeys)
        for index in 0..<fanCount {
            guard let rpm = smc.value("F\(index)Ac") else { continue }
            readings.fans.append(FanReading(
                rpm: max(0, rpm),
                minimum: smc.value("F\(index)Mn") ?? 0,
                maximum: smc.value("F\(index)Mx") ?? 0,
                target: smc.value("F\(index)Tg") ?? 0,
                mode: Int(smc.value("F\(index)Md") ?? 0)
            ))
        }
        return readings
    }
}
