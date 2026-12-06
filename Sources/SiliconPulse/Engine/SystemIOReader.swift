import Foundation
import Darwin
import IOKit
import IOKit.ps
import CoreGraphics

/// Collects per-core Mach CPU ticks, IOAccelerator GPU stats, Unified Memory VM counters,
/// NVMe IOBlockStorageDriver rates, BSD network interface rates, Battery IOPS, and Display properties.
final class SystemIOReader {
    struct PerfLevelSpec {
        let index: Int
        let name: String
        let coreCount: Int
        let cpusPerL2: Int
        let tier: CPUCoreTier
    }

    struct CoreTickDelta {
        let totalPct: Double
        let userPct: Double
        let sysPct: Double
    }

    // Discovered static hardware specs
    let chipBrand: String
    let totalCores: Int
    let totalMemoryBytes: UInt64
    let perfLevels: [PerfLevelSpec]

    // Delta tracking
    private var prevCoreTicks: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
    private var prevDiskReadBytes: UInt64 = 0
    private var prevDiskWriteBytes: UInt64 = 0
    private var prevDiskReadOps: UInt64 = 0
    private var prevDiskWriteOps: UInt64 = 0
    private var prevDiskTime: Date?
    private var cachedTotalDiskBytes: UInt64 = 0
    private var cachedFreeDiskBytes: UInt64 = 0
    private var lastDiskSpaceCheck: Date = .distantPast

    private var prevNetInBytes: UInt64 = 0
    private var prevNetOutBytes: UInt64 = 0
    private var prevNetTime: Date?

    // Cached IOAccelerator entry for 1-syscall GPU PerformanceStatistics lookup
    private var cachedGPUEntry: io_registry_entry_t = 0
    private var cachedGPUModel: String = "Apple GPU"
    private var cachedGPUCores: Int = 0

    // DisplayServices private brightness loader
    private typealias GetBrightnessFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private var getBrightness: GetBrightnessFn?

    init() {
        chipBrand = Self.sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        totalCores = Self.sysctlInt("hw.ncpu") ?? ProcessInfo.processInfo.processorCount
        totalMemoryBytes = UInt64(Self.sysctlInt64("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory))

        var levels: [PerfLevelSpec] = []
        for idx in 0..<4 {
            guard let count = Self.sysctlInt("hw.perflevel\(idx).physicalcpu"), count > 0 else { break }
            let rawName = Self.sysctlString("hw.perflevel\(idx).name") ?? (idx == 0 ? "Performance" : "Efficiency")
            let perL2 = Self.sysctlInt("hw.perflevel\(idx).cpusperl2") ?? count
            let lower = rawName.lowercased()
            let tier: CPUCoreTier
            if lower.contains("super") {
                tier = .superCore
            } else if lower.contains("eff") {
                tier = .efficiency
            } else {
                tier = .performance
            }
            levels.append(PerfLevelSpec(index: idx, name: rawName, coreCount: count, cpusPerL2: perL2, tier: tier))
        }
        perfLevels = levels

        if let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
           let sym = dlsym(ds, "DisplayServicesGetBrightness") {
            getBrightness = unsafeBitCast(sym, to: GetBrightnessFn.self)
        }

        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == kIOReturnSuccess {
            var entry = IOIteratorNext(iter)
            while entry != 0 {
                var propsUnmanaged: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(entry, &propsUnmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                   let dict = propsUnmanaged?.takeRetainedValue() as? [String: Any] {
                    if let m = dict["model"] as? String { cachedGPUModel = m }
                    if let c = dict["gpu-core-count"] as? Int { cachedGPUCores = c }
                    if dict["PerformanceStatistics"] != nil && cachedGPUEntry == 0 {
                        cachedGPUEntry = entry
                        entry = IOIteratorNext(iter)
                        continue
                    }
                }
                IOObjectRelease(entry)
                entry = IOIteratorNext(iter)
            }
            IOObjectRelease(iter)
        }

        // Prime delta counters
        _ = sampleCPUTicks()
        _ = sampleDiskIO()
        _ = sampleNetworkIO()
    }

    deinit {
        if cachedGPUEntry != 0 {
            IOObjectRelease(cachedGPUEntry)
        }
    }

    static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    static func sysctlInt(_ name: String) -> Int? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname(name, &val, &size, nil, 0) == 0 {
            return Int(val)
        }
        return nil
    }

    static func sysctlInt64(_ name: String) -> Int64? {
        var val: Int64 = 0
        var size = MemoryLayout<Int64>.size
        if sysctlbyname(name, &val, &size, nil, 0) == 0 {
            return val
        }
        return nil
    }

    func sampleUptime() -> TimeInterval {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        if sysctl(&mib, 2, &boottime, &size, nil, 0) == 0 {
            let boot = TimeInterval(boottime.tv_sec) + TimeInterval(boottime.tv_usec) / 1_000_000.0
            return max(0, Date().timeIntervalSince1970 - boot)
        }
        return ProcessInfo.processInfo.systemUptime
    }

    // MARK: - Per-Core Mach CPU Load

    func sampleCPUTicks() -> [CoreTickDelta] {
        var numCPU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPU, &cpuInfo, &numInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return [] }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(Int(numInfo) * MemoryLayout<integer_t>.stride)
            )
        }

        let count = Int(numCPU)
        var current: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
        current.reserveCapacity(count)

        for i in 0..<count {
            let base = i * Int(CPU_STATE_MAX)
            let u = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let s = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let idl = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            let n = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            current.append((u, s, idl, n))
        }

        guard prevCoreTicks.count == count else {
            prevCoreTicks = current
            return Array(repeating: CoreTickDelta(totalPct: 0, userPct: 0, sysPct: 0), count: count)
        }

        var deltas: [CoreTickDelta] = []
        deltas.reserveCapacity(count)
        for i in 0..<count {
            let du = current[i].user &- prevCoreTicks[i].user
            let ds = current[i].sys &- prevCoreTicks[i].sys
            let di = current[i].idle &- prevCoreTicks[i].idle
            let dn = current[i].nice &- prevCoreTicks[i].nice
            let tot = Double(max(1, du + ds + di + dn))
            let uPct = Double(du + dn) / tot * 100.0
            let sPct = Double(ds) / tot * 100.0
            deltas.append(CoreTickDelta(
                totalPct: min(100, uPct + sPct),
                userPct: min(100, uPct),
                sysPct: min(100, sPct)
            ))
        }
        prevCoreTicks = current
        return deltas
    }

    // MARK: - IOAccelerator GPU Utilization & Memory

    func sampleGPUAccelerator() -> (model: String, cores: Int, devPct: Double, rendPct: Double, tilerPct: Double, inUseBytes: UInt64, allocBytes: UInt64) {
        guard cachedGPUEntry != 0 else {
            return (cachedGPUModel, cachedGPUCores, 0, 0, 0, 0, 0)
        }
        var devPct = 0.0
        var rendPct = 0.0
        var tilerPct = 0.0
        var inUse: UInt64 = 0
        var alloc: UInt64 = 0

        if let cfProp = IORegistryEntryCreateCFProperty(cachedGPUEntry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
            if let d = cfProp["Device Utilization %"] as? NSNumber { devPct = d.doubleValue }
            if let r = cfProp["Renderer Utilization %"] as? NSNumber { rendPct = r.doubleValue }
            if let t = cfProp["Tiler Utilization %"] as? NSNumber { tilerPct = t.doubleValue }
            if let u = cfProp["In use system memory"] as? NSNumber { inUse = u.uint64Value }
            if let a = cfProp["Alloc system memory"] as? NSNumber { alloc = a.uint64Value }
        }
        return (cachedGPUModel, cachedGPUCores, devPct, rendPct, tilerPct, inUse, alloc)
    }

    // MARK: - Unified Memory & Swap

    func sampleMemory() -> MemoryMetrics {
        var mem = MemoryMetrics()
        mem.totalBytes = totalMemoryBytes

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }

        var pageSize: vm_size_t = 16384
        host_page_size(mach_host_self(), &pageSize)
        let pg = UInt64(pageSize)

        if kr == KERN_SUCCESS {
            let appPages = UInt64(stats.internal_page_count) > UInt64(stats.purgeable_count)
                ? UInt64(stats.internal_page_count - stats.purgeable_count)
                : UInt64(stats.active_count)
            let wired = UInt64(stats.wire_count) * pg
            let compressed = UInt64(stats.compressor_page_count) * pg
            let app = appPages * pg
            let cached = UInt64(stats.external_page_count + stats.purgeable_count) * pg
            let used = min(totalMemoryBytes, app + wired + compressed)

            mem.appBytes = app
            mem.wiredBytes = wired
            mem.compressedBytes = compressed
            mem.cachedBytes = cached
            mem.usedBytes = used
            mem.usagePercent = totalMemoryBytes > 0 ? (Double(used) / Double(totalMemoryBytes)) * 100.0 : 0
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            mem.swapUsedBytes = swap.xsu_used
        }
        return mem
    }

    // MARK: - NVMe Disk Throughput & Space

    func sampleDiskIO() -> DiskIOMetrics {
        var out = DiskIOMetrics()
        let now = Date()

        var iter: io_iterator_t = 0
        var readBytes: UInt64 = 0
        var writeBytes: UInt64 = 0
        var readOps: UInt64 = 0
        var writeOps: UInt64 = 0

        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == kIOReturnSuccess {
            var entry = IOIteratorNext(iter)
            while entry != 0 {
                var propsUnmanaged: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(entry, &propsUnmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                   let dict = propsUnmanaged?.takeRetainedValue() as? [String: Any],
                   let stats = dict["Statistics"] as? [String: Any] {
                    if let rb = stats["Bytes (Read)"] as? NSNumber { readBytes &+= rb.uint64Value }
                    if let wb = stats["Bytes (Write)"] as? NSNumber { writeBytes &+= wb.uint64Value }
                    if let ro = stats["Operations (Read)"] as? NSNumber { readOps &+= ro.uint64Value }
                    if let wo = stats["Operations (Write)"] as? NSNumber { writeOps &+= wo.uint64Value }
                }
                IOObjectRelease(entry)
                entry = IOIteratorNext(iter)
            }
            IOObjectRelease(iter)
        }

        if let prevT = prevDiskTime {
            let dt = max(0.05, now.timeIntervalSince(prevT))
            if readBytes >= prevDiskReadBytes {
                out.readBytesPerSec = Double(readBytes - prevDiskReadBytes) / dt
            }
            if writeBytes >= prevDiskWriteBytes {
                out.writeBytesPerSec = Double(writeBytes - prevDiskWriteBytes) / dt
            }
            if readOps >= prevDiskReadOps {
                out.readIOPS = Double(readOps - prevDiskReadOps) / dt
            }
            if writeOps >= prevDiskWriteOps {
                out.writeIOPS = Double(writeOps - prevDiskWriteOps) / dt
            }
        }

        prevDiskReadBytes = readBytes
        prevDiskWriteBytes = writeBytes
        prevDiskReadOps = readOps
        prevDiskWriteOps = writeOps
        prevDiskTime = now

        if now.timeIntervalSince(lastDiskSpaceCheck) > 30.0 {
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/") {
                cachedTotalDiskBytes = (attrs[.systemSize] as? NSNumber)?.uint64Value ?? 0
                cachedFreeDiskBytes = (attrs[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
                lastDiskSpaceCheck = now
            }
        }
        out.totalDiskBytes = cachedTotalDiskBytes
        out.freeDiskBytes = cachedFreeDiskBytes
        return out
    }

    // MARK: - Network Interface Throughput

    func sampleNetworkIO() -> NetworkIOMetrics {
        var out = NetworkIOMetrics()
        let now = Date()

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var bestInterface = "en0"
        var bestTraffic: UInt64 = 0

        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let ifa = cursor {
                let flags = Int32(ifa.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                if isUp && !isLoopback,
                   let addr = ifa.pointee.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_LINK),
                   let dataPtr = ifa.pointee.ifa_data {
                    let name = String(cString: ifa.pointee.ifa_name)
                    // Count physical/tunnel user interfaces (en*, bridge*, pdp_ip*, utun*)
                    if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                        let netData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                        let ib = UInt64(netData.ifi_ibytes)
                        let ob = UInt64(netData.ifi_obytes)
                        totalIn &+= ib
                        totalOut &+= ob
                        if ib + ob > bestTraffic {
                            bestTraffic = ib + ob
                            bestInterface = name
                        }
                    }
                }
                cursor = ifa.pointee.ifa_next
            }
            freeifaddrs(first)
        }

        out.primaryInterface = bestInterface
        out.totalDownloadedBytes = totalIn
        out.totalUploadedBytes = totalOut

        if let prevT = prevNetTime {
            let dt = max(0.05, now.timeIntervalSince(prevT))
            if totalIn >= prevNetInBytes {
                out.downloadBytesPerSec = Double(totalIn - prevNetInBytes) / dt
            }
            if totalOut >= prevNetOutBytes {
                out.uploadBytesPerSec = Double(totalOut - prevNetOutBytes) / dt
            }
        }

        prevNetInBytes = totalIn
        prevNetOutBytes = totalOut
        prevNetTime = now
        return out
    }

    // MARK: - Display Brightness & Refresh Rate

    func sampleDisplay(smcDisplayWatts: Double, dcpBandwidthGBs: Double) -> DisplayMetrics {
        var disp = DisplayMetrics()
        disp.powerWatts = smcDisplayWatts
        disp.dcpBandwidthGBs = dcpBandwidthGBs

        let mainID = CGMainDisplayID()
        if let mode = CGDisplayCopyDisplayMode(mainID) {
            disp.pixelWidth = mode.pixelWidth
            disp.pixelHeight = mode.pixelHeight
            disp.pointWidth = mode.width
            disp.pointHeight = mode.height
            disp.refreshRateHz = mode.refreshRate > 0 ? mode.refreshRate : 60.0
        }

        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 8)
        var dispCount: UInt32 = 0
        if CGGetActiveDisplayList(8, &activeDisplays, &dispCount) == .success {
            let ext = activeDisplays.prefix(Int(dispCount)).filter { CGDisplayIsBuiltin($0) == 0 }.count
            disp.externalDisplayCount = ext
        }

        if let getBrightness {
            var b: Float = 0
            if getBrightness(mainID, &b) == 0, b >= 0 {
                disp.brightnessPercent = Double(min(1.0, max(0.0, b))) * 100.0
            }
        }
        return disp
    }

    // MARK: - Battery, Adapter & USB-C Port Power (AppleSmartBattery + IOPS)

    struct SmartPowerTelemetry {
        var isPlugged: Bool = true
        var isCharging: Bool = false
        var percent: Int = 100
        var remainingMin: Int? = nil
        var adapterName: String = "电源适配器"
        var adapterRatedWatts: Int = 0
        var systemPowerInWatts: Double = 0
        var systemLoadWatts: Double = 0
        var batterySignedWatts: Double = 0 // >0 charging, <0 discharging
        var batteryVoltageV: Double = 0
        var inputVoltageV: Double = 0
        var inputCurrentA: Double = 0
        var usbPorts: [USBPortPowerItem] = []
        var usbTotalWatts: Double = 0
    }

    private static func signedInt64(_ any: Any?) -> Int64? {
        guard let num = any as? NSNumber else { return nil }
        return Int64(bitPattern: num.uint64Value)
    }

    func sampleBatteryInfo() -> SmartPowerTelemetry {
        var out = SmartPowerTelemetry()

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
           let first = list.first,
           let desc = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any] {
            let state = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
            out.isPlugged = state == (kIOPSACPowerValue as String)
            out.isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) ?? false
            let curCap = (desc[kIOPSCurrentCapacityKey as String] as? Int) ?? 100
            let maxCap = max(1, (desc[kIOPSMaxCapacityKey as String] as? Int) ?? 100)
            out.percent = min(100, max(0, Int((Double(curCap) / Double(maxCap)) * 100.0)))
            let tte = desc[kIOPSTimeToEmptyKey as String] as? Int
            let ttf = desc[kIOPSTimeToFullChargeKey as String] as? Int
            let rem = out.isPlugged ? (out.isCharging ? ttf : nil) : tte
            out.remainingMin = (rem != nil && rem! > 0 && rem! < 6000) ? rem : nil
        }

        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            var propsUnmanaged: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &propsUnmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
               let dict = propsUnmanaged?.takeRetainedValue() as? [String: Any] {

                if let vMV = Self.signedInt64(dict["Voltage"]), vMV > 0 {
                    out.batteryVoltageV = Double(vMV) / 1000.0
                }
                if let ampMA = Self.signedInt64(dict["InstantAmperage"] ?? dict["Amperage"]), out.batteryVoltageV > 1 {
                    out.batterySignedWatts = (Double(ampMA) * out.batteryVoltageV) / 1000.0
                }

                if let adapter = dict["AdapterDetails"] as? [String: Any] {
                    if let name = adapter["Name"] as? String, !name.isEmpty {
                        out.adapterName = name
                    }
                    if let w = adapter["Watts"] as? Int, w > 0 {
                        out.adapterRatedWatts = w
                    }
                }

                if let ptd = dict["PowerTelemetryData"] as? [String: Any] {
                    if let pinMW = Self.signedInt64(ptd["SystemPowerIn"]), pinMW >= 0, pinMW < 500_000 {
                        out.systemPowerInWatts = Double(pinMW) / 1000.0
                    }
                    if let loadMW = Self.signedInt64(ptd["SystemLoad"]), loadMW >= 0, loadMW < 500_000 {
                        out.systemLoadWatts = Double(loadMW) / 1000.0
                    }
                    if let vinMV = Self.signedInt64(ptd["SystemVoltageIn"]), vinMV > 0, vinMV < 60_000 {
                        out.inputVoltageV = Double(vinMV) / 1000.0
                    }
                    if let iinMA = Self.signedInt64(ptd["SystemCurrentIn"]), iinMA >= 0, iinMA < 20_000 {
                        out.inputCurrentA = Double(iinMA) / 1000.0
                    }
                    if let bpMW = Self.signedInt64(ptd["BatteryPower"]), abs(bpMW) < 300_000, bpMW != 0 {
                        out.batterySignedWatts = Double(bpMW) / 1000.0
                    }
                }

                if let ports = dict["PowerOutDetails"] as? [[String: Any]] {
                    var portItems: [USBPortPowerItem] = []
                    for (idx, p) in ports.enumerated() {
                        let pIdx = (p["PortIndex"] as? Int) ?? idx
                        // FilteredPower and Watts in PowerOutDetails are reported in mW
                        let mw = Self.signedInt64(p["FilteredPower"] ?? p["Watts"]) ?? 0
                        let vconnMW = Self.signedInt64(p["VConnPower"]) ?? 0
                        let vMV = Self.signedInt64(p["AdapterVoltage"] ?? p["ConfiguredVoltage"]) ?? 0
                        let cMA = Self.signedInt64(p["Current"]) ?? 0
                        let totalPortW = max(0, Double(mw + vconnMW) / 1000.0)
                        if totalPortW >= 0.05 {
                            portItems.append(USBPortPowerItem(
                                portIndex: pIdx + 1,
                                watts: totalPortW,
                                voltageV: max(0, Double(vMV) / 1000.0),
                                currentMA: max(0, Double(cMA))
                            ))
                        }
                    }
                    out.usbPorts = portItems.sorted(by: { $0.portIndex < $1.portIndex })
                    out.usbTotalWatts = portItems.map(\.watts).reduce(0, +)
                }
            }
        }
        return out
    }
}
