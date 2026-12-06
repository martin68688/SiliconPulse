import Foundation
import IOKit

/// Zero-privilege AppleSMC hardware sensor reader with cached key metadata for sub-millisecond polling.
final class SMCReader {
    private struct SMCKeyData {
        struct Vers {
            var major: UInt8 = 0
            var minor: UInt8 = 0
            var build: UInt8 = 0
            var reserved: UInt8 = 0
            var release: UInt16 = 0
        }
        struct PLimitData {
            var version: UInt16 = 0
            var length: UInt16 = 0
            var cpuPLimit: UInt32 = 0
            var gpuPLimit: UInt32 = 0
            var memPLimit: UInt32 = 0
        }
        struct KeyInfo {
            var dataSize: UInt32 = 0
            var dataType: UInt32 = 0
            var dataAttributes: UInt8 = 0
        }
        var key: UInt32 = 0
        var vers = Vers()
        var pLimitData = PLimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct KeyDescriptor {
        let name: String
        let code: UInt32
        let dataSize: UInt32
        let dataType: String
    }

    private var conn: io_connect_t = 0
    private var descriptors: [String: KeyDescriptor] = [:]

    // Discovered dynamic sensor groups on this Mac
    private(set) var superTempKeys: [String] = []     // Tp*
    private(set) var perfTempKeys: [String] = []      // Tm* or Te*
    private(set) var effTempKeys: [String] = []       // Te*
    private(set) var gpuTempKeys: [String] = []       // Tg*
    private(set) var aneTempKeys: [String] = []       // Ta0*
    private(set) var ssdTempKeys: [String] = []       // TH* / TN*
    private(set) var vrmTempKeys: [String] = []       // TVD*
    private(set) var batteryTempKeys: [String] = []   // TB*
    private(set) var fanCount: Int = 0
    private var cachedFanBounds: [(min: Double, max: Double)] = []

    private static func strided(_ arr: [String], maxCount: Int) -> [String] {
        guard arr.count > maxCount, maxCount > 1 else { return arr }
        return (0..<maxCount).map { i in
            let idx = (i * (arr.count - 1)) / (maxCount - 1)
            return arr[idx]
        }
    }

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        if service != 0 {
            if IOServiceOpen(service, mach_task_self_, 0, &conn) == kIOReturnSuccess {
                discoverKeys()
            }
            IOObjectRelease(service)
        }
    }

    deinit {
        if conn != 0 {
            IOServiceClose(conn)
        }
    }

    var isAvailable: Bool { conn != 0 }

    private static func fourCC(_ val: UInt32) -> String {
        let scalars: [Character] = [
            Character(UnicodeScalar((val >> 24) & 0xff) ?? "?"),
            Character(UnicodeScalar((val >> 16) & 0xff) ?? "?"),
            Character(UnicodeScalar((val >> 8) & 0xff) ?? "?"),
            Character(UnicodeScalar(val & 0xff) ?? "?")
        ]
        return String(scalars)
    }

    private static func keyCode(_ str: String) -> UInt32 {
        str.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func callSMC(_ input: inout SMCKeyData, _ output: inout SMCKeyData) -> Bool {
        guard conn != 0 else { return false }
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            conn,
            2, // kSMCHandleYPCEvent
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outSize
        )
        return kr == kIOReturnSuccess && output.result == 0
    }

    private func discoverKeys() {
        // Read #KEY
        var inp = SMCKeyData()
        var out = SMCKeyData()
        inp.key = Self.keyCode("#KEY")
        inp.data8 = 9 // kSMCGetKeyInfo
        guard callSMC(&inp, &out) else { return }
        inp.keyInfo.dataSize = out.keyInfo.dataSize
        inp.data8 = 5 // kSMCReadKey
        guard callSMC(&inp, &out) else { return }
        let total = Int(
            (UInt32(out.bytes.0) << 24) |
            (UInt32(out.bytes.1) << 16) |
            (UInt32(out.bytes.2) << 8) |
            UInt32(out.bytes.3)
        )

        for idx in 0..<total {
            var idxIn = SMCKeyData()
            var idxOut = SMCKeyData()
            idxIn.data8 = 8 // kSMCGetKeyFromIndex
            idxIn.data32 = UInt32(idx)
            guard callSMC(&idxIn, &idxOut) else { continue }
            let code = idxOut.key
            let name = Self.fourCC(code)
            guard let first = name.first, ["T", "P", "F"].contains(first) else { continue }

            var infoIn = SMCKeyData()
            var infoOut = SMCKeyData()
            infoIn.key = code
            infoIn.data8 = 9
            guard callSMC(&infoIn, &infoOut) else { continue }
            let desc = KeyDescriptor(
                name: name,
                code: code,
                dataSize: infoOut.keyInfo.dataSize,
                dataType: Self.fourCC(infoOut.keyInfo.dataType)
            )
            descriptors[name] = desc

            if name.hasPrefix("Tp") {
                superTempKeys.append(name)
            } else if name.hasPrefix("Tm") {
                perfTempKeys.append(name)
            } else if name.hasPrefix("Te") {
                effTempKeys.append(name)
            } else if name.hasPrefix("Tg") {
                gpuTempKeys.append(name)
            } else if name.hasPrefix("Ta0") {
                aneTempKeys.append(name)
            } else if name.hasPrefix("TH0") || name.hasPrefix("TN0") {
                ssdTempKeys.append(name)
            } else if name.hasPrefix("TVD") {
                vrmTempKeys.append(name)
            } else if name.hasPrefix("TB") && name.hasSuffix("T") {
                batteryTempKeys.append(name)
            }
        }

        superTempKeys = Self.strided(superTempKeys.sorted(), maxCount: 6)
        perfTempKeys = Self.strided(perfTempKeys.sorted(), maxCount: 8)
        effTempKeys = Self.strided(effTempKeys.sorted(), maxCount: 4)
        gpuTempKeys = Self.strided(gpuTempKeys.sorted(), maxCount: 6)
        aneTempKeys = Self.strided(aneTempKeys.sorted(), maxCount: 2)
        ssdTempKeys = Self.strided(ssdTempKeys.sorted(), maxCount: 2)
        vrmTempKeys = Self.strided(vrmTempKeys.sorted(), maxCount: 2)
        batteryTempKeys = Self.strided(batteryTempKeys.sorted(), maxCount: 2)

        if let fans = readValue("FNum") {
            fanCount = max(0, min(4, Int(fans.rounded())))
            cachedFanBounds = (0..<fanCount).map { idx in
                let mn = max(0, readValue("F\(idx)Mn") ?? 1200)
                let mx = max(mn + 100, readValue("F\(idx)Mx") ?? 5500)
                return (mn, mx)
            }
        }
    }

    func readValue(_ key: String) -> Double? {
        let desc: KeyDescriptor
        if let cached = descriptors[key] {
            desc = cached
        } else {
            let code = Self.keyCode(key)
            var infoIn = SMCKeyData()
            var infoOut = SMCKeyData()
            infoIn.key = code
            infoIn.data8 = 9
            guard callSMC(&infoIn, &infoOut) else { return nil }
            desc = KeyDescriptor(
                name: key,
                code: code,
                dataSize: infoOut.keyInfo.dataSize,
                dataType: Self.fourCC(infoOut.keyInfo.dataType)
            )
            descriptors[key] = desc
        }

        var valIn = SMCKeyData()
        var valOut = SMCKeyData()
        valIn.key = desc.code
        valIn.keyInfo.dataSize = desc.dataSize
        valIn.data8 = 5
        guard callSMC(&valIn, &valOut) else { return nil }

        let raw = withUnsafeBytes(of: valOut.bytes) { Array($0.prefix(Int(desc.dataSize))) }
        switch desc.dataType {
        case "flt " where raw.count >= 4:
            let f = raw.withUnsafeBytes { $0.load(as: Float.self) }
            return f.isFinite ? Double(f) : nil
        case "sp78" where raw.count >= 2:
            let v = Int16(bitPattern: (UInt16(raw[0]) << 8) | UInt16(raw[1]))
            return Double(v) / 256.0
        case "fpe2" where raw.count >= 2:
            let v = (UInt16(raw[0]) << 8) | UInt16(raw[1])
            return Double(v) / 4.0
        case "ioft" where raw.count >= 8:
            let v = raw.withUnsafeBytes { $0.load(as: UInt64.self) }
            return Double(v) / 65536.0
        case "ui8 " where raw.count >= 1:
            return Double(raw[0])
        case "ui16" where raw.count >= 2:
            return Double((UInt16(raw[0]) << 8) | UInt16(raw[1]))
        case "ui32" where raw.count >= 4:
            let v = (UInt32(raw[0]) << 24) | (UInt32(raw[1]) << 16) | (UInt32(raw[2]) << 8) | UInt32(raw[3])
            return Double(v)
        default:
            return nil
        }
    }

    func readValidTemps(_ keys: [String]) -> [Double] {
        keys.compactMap { k in
            guard let v = readValue(k), v > 12.0, v < 128.0 else { return nil }
            return v
        }
    }

    // MARK: - Structured Reads

    struct SMCSnapshot {
        var dcInWatts: Double = 0
        var systemWatts: Double = 0
        var socHostWatts: Double = 0
        var displayWatts: Double = 0
        var dramRailWatts: Double = 0
        var ssdWatts: Double = 0
        var batteryRailWatts: Double = 0

        var fans: [FanMetrics] = []
        var thermal = ThermalMetrics()
        var superTemps: [Double] = []
        var perfTemps: [Double] = []
        var effTemps: [Double] = []
    }

    func sample() -> SMCSnapshot {
        var snap = SMCSnapshot()
        guard isAvailable else { return snap }

        // Power rails (verified on M5 Pro & Apple Silicon family)
        snap.dcInWatts = max(0, readValue("PDTR") ?? 0)
        snap.systemWatts = max(0, readValue("PSTR") ?? 0)
        snap.socHostWatts = max(0, readValue("PHPC") ?? readValue("PPMC") ?? 0)
        snap.displayWatts = max(0, readValue("PDBR") ?? readValue("PD5R") ?? 0)
        snap.dramRailWatts = max(0, readValue("PHPM") ?? 0, readValue("PP4b") ?? 0)
        snap.ssdWatts = max(0, readValue("PN00") ?? 0)
        snap.batteryRailWatts = max(0, readValue("PPBR") ?? 0)

        // Fans
        var fanList: [FanMetrics] = []
        for idx in 0..<fanCount {
            let actual = max(0, readValue("F\(idx)Ac") ?? 0)
            let target = max(0, readValue("F\(idx)Tg") ?? 0)
            let bounds = idx < cachedFanBounds.count ? cachedFanBounds[idx] : (min: 1200.0, max: 5500.0)
            let dutyRaw = max(0, readValue("F\(idx)Dc") ?? 0)
            let dutyPct = dutyRaw <= 1.0 ? dutyRaw * 100.0 : dutyRaw
            let name = fanCount == 2 ? (idx == 0 ? "左风扇 Fan 0" : "右风扇 Fan 1") : "风扇 Fan \(idx)"
            fanList.append(FanMetrics(
                id: idx,
                name: name,
                actualRPM: actual,
                targetRPM: target,
                minRPM: bounds.min,
                maxRPM: bounds.max,
                dutyCyclePercent: dutyPct
            ))
        }
        snap.fans = fanList

        // Temperatures
        let sTemps = readValidTemps(superTempKeys)
        let pTemps = readValidTemps(perfTempKeys)
        let eTemps = readValidTemps(effTempKeys)
        let gTemps = readValidTemps(gpuTempKeys)
        let aTemps = readValidTemps(aneTempKeys)
        let nTemps = readValidTemps(ssdTempKeys)
        let vTemps = readValidTemps(vrmTempKeys)
        let bTemps = readValidTemps(batteryTempKeys)

        snap.superTemps = sTemps
        snap.perfTemps = pTemps
        snap.effTemps = eTemps

        let allCpuTemps = sTemps + pTemps + eTemps
        var th = ThermalMetrics()
        th.superAvgC = sTemps.isEmpty ? 0 : sTemps.reduce(0, +) / Double(sTemps.count)
        th.perfAvgC = pTemps.isEmpty ? (eTemps.isEmpty ? 0 : eTemps.reduce(0, +) / Double(eTemps.count)) : pTemps.reduce(0, +) / Double(pTemps.count)
        th.cpuAvgC = allCpuTemps.isEmpty ? 0 : allCpuTemps.reduce(0, +) / Double(allCpuTemps.count)
        th.cpuPeakC = allCpuTemps.max() ?? 0
        th.gpuAvgC = gTemps.isEmpty ? 0 : gTemps.reduce(0, +) / Double(gTemps.count)
        th.gpuPeakC = gTemps.max() ?? 0
        th.aneAvgC = aTemps.isEmpty ? 0 : aTemps.reduce(0, +) / Double(aTemps.count)
        th.ssdAvgC = nTemps.isEmpty ? 0 : nTemps.reduce(0, +) / Double(nTemps.count)
        th.vrmPeakC = vTemps.max() ?? 0
        th.batteryAvgC = bTemps.isEmpty ? 0 : bTemps.reduce(0, +) / Double(bTemps.count)
        th.palmRestC = readValue("Ts0P") ?? readValue("Ts1P") ?? 0
        th.airflowLeftC = readValue("TaLP") ?? 0
        th.airflowRightC = readValue("TaRF") ?? 0
        th.wifiC = readValue("TW0P") ?? 0

        var curated: [SensorReading] = []
        if let maxS = sTemps.max() {
            curated.append(SensorReading(key: "Tp*Max", label: "CPU Super 核心热点", group: "CPU", valueC: maxS))
        }
        if th.superAvgC > 0 {
            curated.append(SensorReading(key: "Tp*Avg", label: "CPU Super 簇均值 (\(sTemps.count)点)", group: "CPU", valueC: th.superAvgC))
        }
        if let maxP = pTemps.max() {
            curated.append(SensorReading(key: "Tm*Max", label: "CPU Perf 核心热点", group: "CPU", valueC: maxP))
        }
        if th.perfAvgC > 0 {
            curated.append(SensorReading(key: "Tm*Avg", label: "CPU Perf 簇均值 (\(pTemps.count)点)", group: "CPU", valueC: th.perfAvgC))
        }
        if th.gpuPeakC > 0 {
            curated.append(SensorReading(key: "Tg*Max", label: "GPU 核心热点 (\(gTemps.count)点)", group: "GPU", valueC: th.gpuPeakC))
        }
        if th.aneAvgC > 0 {
            curated.append(SensorReading(key: "Ta0*", label: "ANE 神经网络引擎", group: "SoC", valueC: th.aneAvgC))
        }
        if th.vrmPeakC > 0 {
            curated.append(SensorReading(key: "TVD*", label: "主板供电 VRM 峰值", group: "Board", valueC: th.vrmPeakC))
        }
        if th.ssdAvgC > 0 {
            curated.append(SensorReading(key: "TH0/TN0", label: "NVMe NAND 闪存", group: "SSD", valueC: th.ssdAvgC))
        }
        if th.airflowLeftC > 0 {
            curated.append(SensorReading(key: "TaLP", label: "左侧风道温度", group: "Chassis", valueC: th.airflowLeftC))
        }
        if th.airflowRightC > 0 {
            curated.append(SensorReading(key: "TaRF", label: "右侧风道温度", group: "Chassis", valueC: th.airflowRightC))
        }
        if th.palmRestC > 0 {
            curated.append(SensorReading(key: "Ts0P", label: "掌托表面温度", group: "Chassis", valueC: th.palmRestC))
        }
        if th.wifiC > 0 {
            curated.append(SensorReading(key: "TW0P", label: "Wi-Fi 射频模块", group: "Board", valueC: th.wifiC))
        }
        if th.batteryAvgC > 0 {
            curated.append(SensorReading(key: "TB*T", label: "电池组温度", group: "Battery", valueC: th.batteryAvgC))
        }
        th.rawSensors = curated
        snap.thermal = th
        return snap
    }
}
