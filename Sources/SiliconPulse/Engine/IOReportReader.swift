import Foundation
import IOKit

/// Zero-privilege libIOReport + pmgr DVFS + PMP0 hardware counter engine calibrated for Apple M5 Pro & Apple Silicon.
final class IOReportReader {
    struct DVFSPoint {
        let frequencyMHz: Double
        let voltageMV: Double
    }

    struct CoreDVFSSample {
        let hwName: String
        let activeResidency: Double // 0...100
        let activeFreqMHz: Double
        let maxFreqMHz: Double
        let voltageMV: Double
        let dynamicWeight: Double   // proportional to residency_fraction * V^2 * f
    }

    struct ClusterSample {
        var corePowerWatts: Double = 0
        var sramPowerWatts: Double = 0
        var dramReadGBs: Double = 0
        var dramWriteGBs: Double = 0
        var l2StallPct: Double = 0
        var dramStallPct: Double = 0
        var complexFreqMHz: Double = 0
    }

    struct IOReportSnapshot {
        var dtSeconds: Double = 1.0
        var coreSamples: [String: CoreDVFSSample] = [:]
        var clusters: [String: ClusterSample] = [:] // keyed by "PCPU", "MCPU0", "MCPU1", "ECPU"
        var gpuActiveResidency: Double = 0
        var gpuActivePState: String = "OFF"
        var gpuFreqMHz: Double = 0
        var gpuMaxFreqMHz: Double = 1620
        var gpuVoltageMV: Double = 0
        var gpuPowerWatts: Double = 0
        var gpuAFRPowerWatts: Double = 0
        var gpuDramGBs: Double = 0
        var gpuCLTMThrottle: Bool = false
        var anePowerWatts: Double = 0
        var dcpDramGBs: Double = 0
        var dramReadGBs: Double = 0
        var dramWriteGBs: Double = 0
        var stressZone: String = "GREEN"
    }

    // Dynamic function pointers from libIOReport.dylib
    private typealias CopyChannelsInGroupFn = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias MergeChannelsFn = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Void
    private typealias CreateSubscriptionFn = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> UnsafeRawPointer?
    private typealias CreateSamplesFn = @convention(c) (UnsafeRawPointer?, CFMutableDictionary?, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDeltaFn = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias GetStringFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias GetSimpleIntFn = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias GetStateCountFn = @convention(c) (CFDictionary) -> Int32
    private typealias GetStateNameFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias GetStateResidencyFn = @convention(c) (CFDictionary, Int32) -> Int64

    private var handle: UnsafeMutableRawPointer?
    private var copyGroup: CopyChannelsInGroupFn?
    private var mergeChannels: MergeChannelsFn?
    private var createSub: CreateSubscriptionFn?
    private var createSamples: CreateSamplesFn?
    private var createDelta: CreateSamplesDeltaFn?
    private var getGroup: GetStringFn?
    private var getSubGroup: GetStringFn?
    private var getName: GetStringFn?
    private var getUnit: GetStringFn?
    private var getInt: GetSimpleIntFn?
    private var getStateCount: GetStateCountFn?
    private var getStateName: GetStateNameFn?
    private var getStateRes: GetStateResidencyFn?

    private var subscription: UnsafeRawPointer?
    private var subscribedChannels: CFMutableDictionary?
    private var prevSample: CFDictionary?
    private var prevSampleTime: Date?

    // Decoded DVFS tables
    private var superDVFS: [DVFSPoint] = []
    private var perf0DVFS: [DVFSPoint] = []
    private var perf1DVFS: [DVFSPoint] = []
    private var effDVFS: [DVFSPoint] = []
    private var gpuDVFS: [DVFSPoint] = []

    init() {
        loadPMGRTables()
        setupIOReport()
    }

    private func loadPMGRTables() {
        let match = IOServiceNameMatching("pmgr")
        let pmgr = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard pmgr != 0 else { return }
        defer { IOObjectRelease(pmgr) }

        var propsUnmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(pmgr, &propsUnmanaged, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let props = propsUnmanaged?.takeRetainedValue() as? [String: Any] else {
            return
        }

        func decodePairs(_ key: String) -> [(Double, Double)] {
            guard let data = props[key] as? Data, data.count >= 8, data.count % 8 == 0 else { return [] }
            let n = data.count / 8
            return (0..<n).map { i in
                let rawF = data.withUnsafeBytes { $0.load(fromByteOffset: i * 8, as: UInt32.self) }
                let rawV = data.withUnsafeBytes { $0.load(fromByteOffset: i * 8 + 4, as: UInt32.self) }
                let mhz = rawF > 10_000_000 ? Double(rawF) / 1_000_000.0 : Double(rawF) / 1_000.0
                return (mhz, Double(rawV))
            }
        }

        func mergeTable(freqKey: String, voltKey: String) -> [DVFSPoint] {
            let fPairs = decodePairs(freqKey)
            let vPairs = decodePairs(voltKey)
            guard !fPairs.isEmpty else { return [] }
            return fPairs.enumerated().map { idx, fp in
                let v = idx < vPairs.count && vPairs[idx].1 > 300 && vPairs[idx].1 < 1500 ? vPairs[idx].1 : fp.1
                return DVFSPoint(frequencyMHz: fp.0, voltageMV: v)
            }
        }

        // M5 Pro (T6050):
        //   voltage-states5-sram + voltage-states5 -> 20-state Super cluster (1308..4608 MHz)
        //   voltage-states22-sram + voltage-states22 -> 15-state MCPU0 cluster (1344..4380 MHz)
        //   voltage-states23-sram + voltage-states23 -> 15-state MCPU1 cluster (1344..4380 MHz)
        //   voltage-states9 -> 14-state GPU (0, 338..1620 MHz)
        let vs5 = mergeTable(freqKey: "voltage-states5-sram", voltKey: "voltage-states5")
        let vs5Direct = decodePairs("voltage-states5").map { DVFSPoint(frequencyMHz: $0.0, voltageMV: $0.1) }
        superDVFS = (vs5.last?.frequencyMHz ?? 0) > 1000 ? vs5 : vs5Direct

        let vs22 = mergeTable(freqKey: "voltage-states22-sram", voltKey: "voltage-states22")
        perf0DVFS = (vs22.last?.frequencyMHz ?? 0) > 1000 ? vs22 : superDVFS

        let vs23 = mergeTable(freqKey: "voltage-states23-sram", voltKey: "voltage-states23")
        perf1DVFS = (vs23.last?.frequencyMHz ?? 0) > 1000 ? vs23 : perf0DVFS

        // M1-M4 fallback E-cluster (voltage-states1)
        let vs1 = mergeTable(freqKey: "voltage-states1-sram", voltKey: "voltage-states1")
        let vs1Direct = decodePairs("voltage-states1").map { DVFSPoint(frequencyMHz: $0.0, voltageMV: $0.1) }
        effDVFS = (vs1.last?.frequencyMHz ?? 0) > 500 ? vs1 : ((vs1Direct.last?.frequencyMHz ?? 0) > 500 ? vs1Direct : perf0DVFS)

        // GPU table (voltage-states9 or voltage-states14)
        let vs9 = decodePairs("voltage-states9").map { DVFSPoint(frequencyMHz: $0.0, voltageMV: $0.1) }
        if (vs9.last?.frequencyMHz ?? 0) > 300 {
            // Drop leading 0MHz entry so index 0 aligns with P1
            gpuDVFS = vs9.filter { $0.frequencyMHz > 50 }
        }
    }

    private func setupIOReport() {
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return }
        handle = h

        func load<T>(_ symName: String, _ type: T.Type) -> T? {
            guard let ptr = dlsym(h, symName) else { return nil }
            return unsafeBitCast(ptr, to: type)
        }

        copyGroup = load("IOReportCopyChannelsInGroup", CopyChannelsInGroupFn.self)
        mergeChannels = load("IOReportMergeChannels", MergeChannelsFn.self)
        createSub = load("IOReportCreateSubscription", CreateSubscriptionFn.self)
        createSamples = load("IOReportCreateSamples", CreateSamplesFn.self)
        createDelta = load("IOReportCreateSamplesDelta", CreateSamplesDeltaFn.self)
        getGroup = load("IOReportChannelGetGroup", GetStringFn.self)
        getSubGroup = load("IOReportChannelGetSubGroup", GetStringFn.self)
        getName = load("IOReportChannelGetChannelName", GetStringFn.self)
        getUnit = load("IOReportChannelGetUnitLabel", GetStringFn.self)
        getInt = load("IOReportSimpleGetIntegerValue", GetSimpleIntFn.self)
        getStateCount = load("IOReportStateGetCount", GetStateCountFn.self)
        getStateName = load("IOReportStateGetNameForIndex", GetStateNameFn.self)
        getStateRes = load("IOReportStateGetResidency", GetStateResidencyFn.self)

        guard let copyGroup, let mergeChannels, let createSub, let createSamples, let getGroup, let getSubGroup, let getName else { return }

        // Subscribe ONLY to the exact (group, subgroup) pairs used by SiliconPulse (eliminates ~890 unused DTL/SRAM/stack channels)
        let targetSubgroups: [(String, String?)] = [
            ("CPU Stats", "CPU Core Performance States"),
            ("CPU Stats", "CPU Complex Performance States"),
            ("GPU Stats", "GPU Performance States"),
            ("GPU Stats", "CLTM-induced GPU Performance States"),
            ("Energy Model", nil),
            ("PMP0", "Energy"),
            ("PMP0", "DCS BW"),
            ("PMP0", "MACC0"),
            ("PMP0", "MACC1"),
            ("PMP0", "PACC"),
            ("PMP0", "PWRS0")
        ]

        var merged: CFMutableDictionary?
        for (grp, subGrp) in targetSubgroups {
            if let dict = copyGroup(grp as CFString, subGrp as CFString?, 0, 0, 0)?.takeRetainedValue() {
                if let m = merged {
                    mergeChannels(m, dict, nil)
                } else {
                    merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, dict)
                }
            }
        }

        guard let merged else { return }

        // Further prune individual channels inside Energy Model, DCS BW, and PWRS0 before creating kernel subscription
        let allowedEnergyNames: Set<String> = ["GPU Energy", "GPU0", "PCPU", "MCPU0", "MCPU1", "ECPU", "CPU Energy", "ANE0"]
        let allowedBWNames: Set<String> = [
            "AMCC RD", "AMCC WR",
            "PACC RD", "PACC WR",
            "MACC0 RD", "MACC0 WR",
            "MACC1 RD", "MACC1 WR",
            "AGX RD", "AGX WR",
            "DISPINT RD", "DISPINT RT RD", "DISPEXT0 RT RD",
            "ANE L0 RD", "ANE L1 RD", "ISP RD",
            "ANE L0 WR", "ANE L1 WR", "ISP WR"
        ]

        let nsDict = merged as NSMutableDictionary
        if let rawArr = nsDict["IOReportChannels"] as? [CFDictionary] {
            let pruned = rawArr.filter { ch in
                let g = getGroup(ch)?.takeUnretainedValue() as String? ?? ""
                let sg = getSubGroup(ch)?.takeUnretainedValue() as String? ?? ""
                let n = getName(ch)?.takeUnretainedValue() as String? ?? ""
                if g == "Energy Model" {
                    return allowedEnergyNames.contains(n)
                }
                if g == "PMP0" && sg == "DCS BW" {
                    return allowedBWNames.contains(n)
                }
                if g == "PMP0" && sg == "PWRS0" {
                    return n == "STRESS_LIM0"
                }
                return true
            }
            nsDict["IOReportChannels"] = pruned as CFArray
        }

        var subbed: Unmanaged<CFMutableDictionary>?
        if let sub = createSub(nil, merged, &subbed, 0, nil),
           let subDict = subbed?.takeRetainedValue() {
            subscription = sub
            subscribedChannels = subDict
            prevSample = createSamples(sub, subDict, nil)?.takeRetainedValue()
            prevSampleTime = Date()
        }
    }

    /// Refreshes the delta baseline after waking from lightweight background mode.
    func resetBaseline() {
        guard let subscription, let subscribedChannels, let createSamples else { return }
        prevSample = createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue()
        prevSampleTime = Date()
    }

    private func dvfsTable(forCoreChannel name: String, activeStateCount: Int) -> [DVFSPoint] {
        if name.hasPrefix("PCPU") {
            return superDVFS
        } else if name.hasPrefix("MCPU0") || name == "MCPM0" {
            return perf0DVFS
        } else if name.hasPrefix("MCPU1") || name == "MCPM1" {
            return perf1DVFS
        } else if name.hasPrefix("ECPU") {
            return effDVFS
        }
        return activeStateCount >= 18 ? superDVFS : perf0DVFS
    }

    /// Computes weighted histogram value where bin labels represent upper bounds like "2W", "4W", "0.250W", "16GB/s", "1GB/s", "4%".
    private func parseHistogram(
        channel: CFDictionary,
        stateCount: Int,
        stepOverride: Double? = nil
    ) -> (weightedSum: Double, totalEvents: Int64, step: Double) {
        guard let getStateName, let getStateRes, stateCount > 0 else { return (0, 0, 1) }
        var totalEvents: Int64 = 0
        var sum = 0.0
        var detectedStep: Double? = stepOverride
        var prevUpper = 0.0

        for i in 0..<stateCount {
            let idx32 = Int32(i)
            let rawLabel = (getStateName(channel, idx32)?.takeUnretainedValue() as String? ?? "")
                .trimmingCharacters(in: .whitespaces)
            let numericPrefix = rawLabel.prefix { $0.isNumber || $0 == "." }
            let upper = Double(numericPrefix) ?? (prevUpper + (detectedStep ?? 1.0))
            if detectedStep == nil && i == 0 && upper > 0 {
                detectedStep = upper
            }
            let step = detectedStep ?? max(0.001, upper - prevUpper)
            let midpoint = max(0, upper - step * 0.5)
            prevUpper = upper

            let res = getStateRes(channel, idx32)
            if res > 0 {
                totalEvents += res
                sum += Double(res) * midpoint
            }
        }
        return (sum, totalEvents, detectedStep ?? 1.0)
    }

    func sample() -> IOReportSnapshot {
        var out = IOReportSnapshot()
        guard let subscription,
              let subscribedChannels,
              let createSamples,
              let createDelta,
              let getGroup,
              let getSubGroup,
              let getName,
              let getUnit,
              let getInt,
              let getStateCount,
              let getStateName,
              let getStateRes else {
            return out
        }

        let now = Date()
        guard let curSample = createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue() else {
            return out
        }
        guard let prev = prevSample, let prevTime = prevSampleTime else {
            prevSample = curSample
            prevSampleTime = now
            return out
        }

        let dt = max(0.05, now.timeIntervalSince(prevTime))
        out.dtSeconds = dt
        prevSample = curSample
        prevSampleTime = now

        guard let deltaDict = createDelta(prev, curSample, nil)?.takeRetainedValue() as? [String: Any],
              let channels = deltaDict["IOReportChannels"] as? [CFDictionary] else {
            return out
        }

        // Expected PMP0 sample rate on M5 Pro is ~4388 Hz (~228us per tick)
        var maxPMPSamples: Int64 = Int64(dt * 4388.0)
        var rawPMPPowerSums: [String: (sum: Double, count: Int64)] = [:]
        var rawClientReadBW: Double = 0
        var rawClientWriteBW: Double = 0
        var amccReadAboveBase: Double = 0
        var amccWriteAboveBase: Double = 0
        var energyModelCPUPower: [String: Double] = [:]
        var energyModelGPUPower: Double = 0

        for ch in channels {
            let group = getGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let subGroup = getSubGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let name = getName(ch)?.takeUnretainedValue() as String? ?? ""
            let unit = (getUnit(ch)?.takeUnretainedValue() as String? ?? "").trimmingCharacters(in: .whitespaces)
            let sc = getStateCount(ch)

            if group == "CPU Stats" {
                if subGroup == "CPU Core Performance States" && sc > 2 {
                    var idleTicks: Int64 = 0
                    var activeTicks: Int64 = 0
                    var freqWeighted = 0.0
                    var voltWeighted = 0.0
                    var dynEnergyWeighted = 0.0

                    let activeStateCount = Int(sc) - 2
                    let table = dvfsTable(forCoreChannel: name, activeStateCount: activeStateCount)
                    let maxMHz = table.last?.frequencyMHz ?? 4000

                    for i in 0..<sc {
                        let sName = getStateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                        let res = max(0, getStateRes(ch, i))
                        if res == 0 { continue }

                        if sName == "IDLE" || sName == "DOWN" || sName == "OFF" {
                            idleTicks += res
                        } else {
                            activeTicks += res
                            let tableIdx = max(0, Int(i) - 2)
                            let pt: DVFSPoint
                            if !table.isEmpty {
                                pt = table[min(tableIdx, table.count - 1)]
                            } else {
                                pt = DVFSPoint(frequencyMHz: 2500, voltageMV: 850)
                            }
                            freqWeighted += Double(res) * pt.frequencyMHz
                            voltWeighted += Double(res) * pt.voltageMV
                            let vNorm = pt.voltageMV / 1000.0
                            let fNorm = pt.frequencyMHz / 1000.0
                            dynEnergyWeighted += Double(res) * vNorm * vNorm * fNorm
                        }
                    }

                    let totalTicks = idleTicks + activeTicks
                    let activePct = totalTicks > 0 ? (Double(activeTicks) / Double(totalTicks)) * 100.0 : 0
                    let avgFreq = activeTicks > 0 ? freqWeighted / Double(activeTicks) : 0
                    let avgVolt = activeTicks > 0 ? voltWeighted / Double(activeTicks) : 0
                    let normDyn = totalTicks > 0 ? dynEnergyWeighted / Double(totalTicks) : 0

                    out.coreSamples[name] = CoreDVFSSample(
                        hwName: name,
                        activeResidency: activePct,
                        activeFreqMHz: activePct > 0.15 ? avgFreq : 0,
                        maxFreqMHz: maxMHz,
                        voltageMV: activePct > 0.15 ? avgVolt : 0,
                        dynamicWeight: normDyn
                    )
                } else if subGroup == "CPU Complex Performance States" && ["PCPU", "MCPU0", "MCPU1", "ECPU"].contains(name) && sc > 2 {
                    let table = dvfsTable(forCoreChannel: name, activeStateCount: Int(sc) - 2)
                    var activeTicks: Int64 = 0
                    var freqWeighted = 0.0
                    for i in 0..<sc {
                        let sName = getStateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                        let res = max(0, getStateRes(ch, i))
                        if res == 0 || sName == "IDLE" || sName == "DOWN" { continue }
                        activeTicks += res
                        let idx = max(0, Int(i) - 2)
                        if !table.isEmpty {
                            freqWeighted += Double(res) * table[min(idx, table.count - 1)].frequencyMHz
                        }
                    }
                    if activeTicks > 0 {
                        out.clusters[name, default: ClusterSample()].complexFreqMHz = freqWeighted / Double(activeTicks)
                    }
                }
            } else if group == "GPU Stats" {
                if subGroup == "GPU Performance States" && name == "GPUPH" && sc > 1 {
                    var offTicks: Int64 = 0
                    var activeTicks: Int64 = 0
                    var freqWeighted = 0.0
                    var voltWeighted = 0.0
                    var dominantPState = "OFF"
                    var dominantRes: Int64 = 0

                    for i in 0..<sc {
                        let sName = getStateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                        let res = max(0, getStateRes(ch, i))
                        if res == 0 { continue }
                        if sName == "OFF" || sName == "IDLE" || sName == "DOWN" {
                            offTicks += res
                        } else {
                            activeTicks += res
                            if res > dominantRes {
                                dominantRes = res
                                dominantPState = sName
                            }
                            let pIdx = max(0, Int(i) - 1)
                            let pt = !gpuDVFS.isEmpty
                                ? gpuDVFS[min(pIdx, gpuDVFS.count - 1)]
                                : DVFSPoint(frequencyMHz: 338.0 + Double(pIdx) * 100.0, voltageMV: 700)
                            freqWeighted += Double(res) * pt.frequencyMHz
                            voltWeighted += Double(res) * pt.voltageMV
                        }
                    }
                    let total = offTicks + activeTicks
                    out.gpuActiveResidency = total > 0 ? (Double(activeTicks) / Double(total)) * 100.0 : 0
                    out.gpuMaxFreqMHz = gpuDVFS.last?.frequencyMHz ?? 1620
                    if activeTicks > 0 && out.gpuActiveResidency > 0.1 {
                        out.gpuFreqMHz = freqWeighted / Double(activeTicks)
                        out.gpuVoltageMV = voltWeighted / Double(activeTicks)
                        out.gpuActivePState = dominantPState
                    } else {
                        out.gpuFreqMHz = 0
                        out.gpuVoltageMV = 0
                        out.gpuActivePState = "OFF"
                    }
                } else if subGroup == "CLTM-induced GPU Performance States" && sc > 1 {
                    var throttled: Int64 = 0
                    for i in 0..<sc {
                        let sName = getStateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                        if sName != "NO_CLTM" && sName != "OFF" {
                            throttled += max(0, getStateRes(ch, i))
                        }
                    }
                    out.gpuCLTMThrottle = throttled > 0
                }
            } else if group == "Energy Model" && sc <= 0 {
                let raw = getInt(ch, 0)
                if raw > 0 {
                    let scale: Double
                    switch unit {
                    case "nJ": scale = 1e-9
                    case "uJ": scale = 1e-6
                    case "mJ": scale = 1e-3
                    default: scale = 1e-3
                    }
                    let watts = (Double(raw) * scale) / dt
                    if name == "GPU Energy" || name == "GPU0" {
                        energyModelGPUPower = max(energyModelGPUPower, watts)
                    } else if ["PCPU", "MCPU0", "MCPU1", "ECPU", "CPU Energy"].contains(name) {
                        energyModelCPUPower[name] = watts
                    } else if name.hasPrefix("ANE") {
                        out.anePowerWatts = max(out.anePowerWatts, watts)
                    }
                }
            } else if group == "PMP0" {
                if subGroup == "Energy" && sc > 0 {
                    let hist = parseHistogram(channel: ch, stateCount: Int(sc))
                    if hist.totalEvents > maxPMPSamples {
                        maxPMPSamples = hist.totalEvents
                    }
                    rawPMPPowerSums[name] = (hist.weightedSum, hist.totalEvents)
                } else if ["MACC0", "MACC1", "PACC"].contains(subGroup) && sc > 0 {
                    let clusterKey = subGroup == "PACC" ? "PCPU" : (subGroup == "MACC0" ? "MCPU0" : "MCPU1")
                    let hist = parseHistogram(channel: ch, stateCount: Int(sc))
                    if hist.totalEvents > 0 {
                        let avgPct = hist.weightedSum / Double(hist.totalEvents)
                        if name == "M$ Stall" {
                            out.clusters[clusterKey, default: ClusterSample()].l2StallPct = avgPct
                        } else if name == "DRAM Stall" {
                            out.clusters[clusterKey, default: ClusterSample()].dramStallPct = avgPct
                        }
                    }
                } else if subGroup == "DCS BW" && sc > 0 {
                    let hist = parseHistogram(channel: ch, stateCount: Int(sc))
                    if hist.totalEvents > maxPMPSamples && !name.hasPrefix("AMCC") {
                        maxPMPSamples = hist.totalEvents
                    }
                    let denom = Double(max(maxPMPSamples, hist.totalEvents, 1))
                    if name == "AMCC RD" || name == "AMCC WR" {
                        // Bin 0 ("16GB/s") includes baseline idle residency; compute excess above bin 0
                        var aboveZeroSum = 0.0
                        for i in 1..<sc {
                            let res = getStateRes(ch, i)
                            if res > 0 {
                                let mid = Double(i) * 16.0 + 8.0
                                aboveZeroSum += Double(res) * mid
                            }
                        }
                        if name == "AMCC RD" {
                            amccReadAboveBase = aboveZeroSum / denom
                        } else {
                            amccWriteAboveBase = aboveZeroSum / denom
                        }
                    } else {
                        let gbs = hist.weightedSum / denom
                        switch name {
                        case "PACC RD":
                            out.clusters["PCPU", default: ClusterSample()].dramReadGBs = gbs
                            rawClientReadBW += gbs
                        case "PACC WR":
                            out.clusters["PCPU", default: ClusterSample()].dramWriteGBs = gbs
                            rawClientWriteBW += gbs
                        case "MACC0 RD":
                            out.clusters["MCPU0", default: ClusterSample()].dramReadGBs = gbs
                            rawClientReadBW += gbs
                        case "MACC0 WR":
                            out.clusters["MCPU0", default: ClusterSample()].dramWriteGBs = gbs
                            rawClientWriteBW += gbs
                        case "MACC1 RD":
                            out.clusters["MCPU1", default: ClusterSample()].dramReadGBs = gbs
                            rawClientReadBW += gbs
                        case "MACC1 WR":
                            out.clusters["MCPU1", default: ClusterSample()].dramWriteGBs = gbs
                            rawClientWriteBW += gbs
                        case "AGX RD":
                            out.gpuDramGBs += gbs
                            rawClientReadBW += gbs
                        case "AGX WR":
                            out.gpuDramGBs += gbs
                            rawClientWriteBW += gbs
                        case "DISPINT RD", "DISPINT RT RD", "DISPEXT0 RT RD":
                            out.dcpDramGBs += gbs
                            rawClientReadBW += gbs
                        case "ANE L0 RD", "ANE L1 RD", "ISP RD":
                            rawClientReadBW += gbs
                        case "ANE L0 WR", "ANE L1 WR", "ISP WR":
                            rawClientWriteBW += gbs
                        default:
                            break
                        }
                    }
                } else if subGroup == "PWRS0" && name == "STRESS_LIM0" && sc > 0 {
                    for i in 0..<sc {
                        let sn = getStateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                        let r = getStateRes(ch, i)
                        if r > 0 {
                            if sn.hasPrefix("RED") { out.stressZone = "RED" }
                            else if sn.hasPrefix("ORANGE") && out.stressZone != "RED" { out.stressZone = "ORANGE" }
                        }
                    }
                }
            }
        }

        // Finalize cluster power (prefer Energy Model if non-zero, otherwise PMP0 hardware power histogram)
        let denom = Double(max(maxPMPSamples, 1))
        func pmpWatts(_ key: String) -> Double {
            guard let item = rawPMPPowerSums[key] else { return 0 }
            return item.sum / denom
        }

        out.clusters["PCPU", default: ClusterSample()].corePowerWatts = energyModelCPUPower["PCPU"] ?? pmpWatts("PACC")
        out.clusters["PCPU", default: ClusterSample()].sramPowerWatts = pmpWatts("PACC SRAM")

        out.clusters["MCPU0", default: ClusterSample()].corePowerWatts = energyModelCPUPower["MCPU0"] ?? pmpWatts("MACC0")
        out.clusters["MCPU0", default: ClusterSample()].sramPowerWatts = pmpWatts("MACC0 SRAM")

        out.clusters["MCPU1", default: ClusterSample()].corePowerWatts = energyModelCPUPower["MCPU1"] ?? pmpWatts("MACC1")
        out.clusters["MCPU1", default: ClusterSample()].sramPowerWatts = pmpWatts("MACC1 SRAM")

        if let ePower = energyModelCPUPower["ECPU"] {
            out.clusters["ECPU", default: ClusterSample()].corePowerWatts = ePower
        }

        // GPU Power: Energy Model nJ is exact down to milliwatts; blend/max with PMP0 AGX under heavy load
        let pmpAGX = pmpWatts("AGX")
        let pmpAFR = pmpWatts("AGX AFR")
        out.gpuAFRPowerWatts = pmpAFR
        if energyModelGPUPower > 0.001 {
            out.gpuPowerWatts = energyModelGPUPower
        } else {
            out.gpuPowerWatts = pmpAGX
        }

        // DRAM Read/Write GB/s: combine fine-grained client channels with high-bandwidth AMCC bins
        out.dramReadGBs = max(rawClientReadBW, amccReadAboveBase)
        out.dramWriteGBs = max(rawClientWriteBW, amccWriteAboveBase)

        return out
    }
}
