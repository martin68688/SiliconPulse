import Foundation
import Combine
import ServiceManagement

/// User-configurable preferences for both Menu Bar styles and refresh rate.
final class PulseSettings: ObservableObject {
    static let shared = PulseSettings()

    @Published var menuBarMode: MenuBarMode {
        didSet { UserDefaults.standard.set(menuBarMode.rawValue, forKey: "v4_menuBarMode") }
    }
    @Published var refreshInterval: Double {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "v2_refreshInterval")
            onRefreshIntervalChanged?(refreshInterval)
        }
    }
    @Published var isWindowPinned: Bool {
        didSet { UserDefaults.standard.set(isWindowPinned, forKey: "v2_isWindowPinned") }
    }
    @Published var uiScale: CGFloat = 1.0

    var onRefreshIntervalChanged: ((Double) -> Void)?

    private init() {
        let ud = UserDefaults.standard
        let modeRaw = ud.string(forKey: "v4_menuBarMode") ?? MenuBarMode.slimBars.rawValue
        self.menuBarMode = MenuBarMode(rawValue: modeRaw) ?? .slimBars
        let savedInterval = ud.double(forKey: "v2_refreshInterval")
        self.refreshInterval = savedInterval >= 0.5 ? savedInterval : 1.0
        self.isWindowPinned = ud.bool(forKey: "v2_isWindowPinned")
    }
}

/// Central background hardware telemetry coordinator.
final class TelemetryManager: ObservableObject {
    private(set) var snapshot = TelemetrySnapshot()

    // 60-sample waveform histories (batched under a single objectWillChange.send() per tick)
    private(set) var cpuHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var coreHistories: [Int: [Double]] = [:]
    private(set) var gpuHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var gpuRendererHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var gpuTilerHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var gpuResidencyHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var powerHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var screenPowerHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var memUsageHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var dramBWHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var tempHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var netDownHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var netUpHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var diskReadHistory: [Double] = Array(repeating: 0, count: 60)
    private(set) var diskWriteHistory: [Double] = Array(repeating: 0, count: 60)

    // On-demand Process Monitor state (zero polling when closed or on other tabs)
    private(set) var groupedProcesses: [ProcessEntry] = []
    private(set) var flatProcesses: [ProcessEntry] = []
    private(set) var totalProcessCount: Int = 0
    @Published var requestedNavigationSection: String? = nil

    var onUpdate: ((TelemetrySnapshot) -> Void)?
    var onLightMenuBarUpdate: ((Double, Double, [Double]) -> Void)?

    private let smc = SMCReader()
    private let ioReport = IOReportReader()
    private let sysIO = SystemIOReader()
    private let processMonitor = ProcessMonitor()
    private let queue = DispatchQueue(label: "com.haoming.siliconpulse.telemetry", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let maxHistory = 60
    private var isPanelOpen: Bool = false
    private var isProcessViewActive: Bool = false
    private var processTickDivider: Int = 0
    private var slowSensorTickDivider: Int = 0

    // Cached slow-changing hardware reads (refreshed every 3s while open instead of every 1s)
    private var cachedSMCSnap = SMCReader.SMCSnapshot()
    private var cachedDisp = DisplayMetrics()
    private var cachedBatt = SystemIOReader.SmartPowerTelemetry()
    private var hasCachedSlowSensors = false

    // Background rolling buffers updated silently when panel is closed (zero SwiftUI diffing)
    private var bgCPUHistory: [Double] = Array(repeating: 0, count: 60)
    private var bgCoreHistories: [Int: [Double]] = [:]
    private var bgGPUHistory: [Double] = Array(repeating: 0, count: 60)
    private var bgGPURendererHistory: [Double] = Array(repeating: 0, count: 60)
    private var bgGPUTilerHistory: [Double] = Array(repeating: 0, count: 60)

    init() {
        PulseSettings.shared.onRefreshIntervalChanged = { [weak self] interval in
            self?.restartTimer(interval: interval)
        }
        start()
    }

    func setPanelVisible(_ visible: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let wasOpen = self.isPanelOpen
            self.isPanelOpen = visible
            if visible && !wasOpen {
                // Reset delta baselines cleanly so the next scheduled 1.0s tick measures a full undisturbed interval
                self.ioReport.resetBaseline()
                _ = self.sysIO.sampleDiskIO()
                _ = self.sysIO.sampleNetworkIO()
                self.slowSensorTickDivider = 0

                let latestCPU = self.bgCPUHistory.last ?? self.snapshot.cpuTotalUsage
                let latestGPU = self.bgGPUHistory.last ?? self.snapshot.gpu.deviceUtilization
                let cpuHistCopy = self.bgCPUHistory
                let coreHistCopy = self.bgCoreHistories
                let gpuHistCopy = self.bgGPUHistory
                let rendHistCopy = self.bgGPURendererHistory
                let tilerHistCopy = self.bgGPUTilerHistory

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.objectWillChange.send()
                    self.cpuHistory = cpuHistCopy
                    self.coreHistories = coreHistCopy
                    self.gpuHistory = gpuHistCopy
                    self.gpuRendererHistory = rendHistCopy
                    self.gpuTilerHistory = tilerHistCopy
                    self.snapshot.cpuTotalUsage = latestCPU
                    self.snapshot.gpu.deviceUtilization = latestGPU
                }

                if self.isProcessViewActive {
                    self.refreshProcessesAsync()
                }
            }
        }
    }

    func setProcessTabActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let becameActive = active && !self.isProcessViewActive
            self.isProcessViewActive = active
            if becameActive {
                self.processTickDivider = 0
                self.refreshProcessesAsync()
            }
        }
    }

    func forceRefreshProcesses() {
        queue.async { [weak self] in
            self?.refreshProcessesAsync()
        }
    }

    /// Quick synchronous snapshot used only when user right-clicks the status bar menu.
    func quickTopProcessesForMenu(limit: Int = 5) -> [ProcessEntry] {
        let res = processMonitor.sampleProcesses()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            self.groupedProcesses = res.grouped
            self.flatProcesses = res.flat
            self.totalProcessCount = res.totalCount
        }
        return Array(
            res.grouped
                .sorted { $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.memoryBytes > $1.memoryBytes }
                .prefix(limit)
        )
    }

    private func refreshProcessesAsync() {
        let res = processMonitor.sampleProcesses()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            self.groupedProcesses = res.grouped
            self.flatProcesses = res.flat
            self.totalProcessCount = res.totalCount
        }
    }

    func start() {
        // Seed one initial baseline snapshot once at launch so structure/labels are ready before first open
        queue.async { [weak self] in
            self?.collectFullOnce()
        }
        restartTimer(interval: PulseSettings.shared.refreshInterval)
    }

    private func restartTimer(interval: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(80))
            t.setEventHandler { [weak self] in
                self?.collectTick()
            }
            t.resume()
            self.timer = t
        }
    }

    private func collectTick() {
        if isPanelOpen {
            collectFullOnce()
            if isProcessViewActive {
                processTickDivider += 1
                if processTickDivider >= 2 {
                    processTickDivider = 0
                    refreshProcessesAsync()
                }
            }
        } else {
            collectLightOnce()
        }
    }

    /// Ultra-lightweight poll when panel is closed: 1 Mach CPU call + 1 cached GPU property read, zero SMC/IOReport/SwiftUI overhead.
    private func collectLightOnce() {
        let coreTicks = sysIO.sampleCPUTicks()
        let gpuAcc = sysIO.sampleGPUAccelerator()

        let n = Double(max(1, coreTicks.count))
        let cpuPct = coreTicks.map(\.totalPct).reduce(0, +) / n
        let coreUsages = coreTicks.map(\.totalPct)
        let gpuPct = gpuAcc.devPct

        append(&bgCPUHistory, cpuPct)
        for (idx, u) in coreUsages.enumerated() {
            var arr = bgCoreHistories[idx] ?? Array(repeating: 0, count: maxHistory)
            append(&arr, u)
            bgCoreHistories[idx] = arr
        }
        append(&bgGPUHistory, gpuPct)
        append(&bgGPURendererHistory, gpuAcc.rendPct)
        append(&bgGPUTilerHistory, gpuAcc.tilerPct)

        DispatchQueue.main.async { [weak self] in
            self?.onLightMenuBarUpdate?(cpuPct, gpuPct, coreUsages)
        }
    }

    private func collectFullOnce() {
        let ioSnap = ioReport.sample()
        let coreTicks = sysIO.sampleCPUTicks()
        let gpuAcc = sysIO.sampleGPUAccelerator()
        var mem = sysIO.sampleMemory()
        let disk = sysIO.sampleDiskIO()
        let net = sysIO.sampleNetworkIO()

        // Decimate slow IOKit/SMC thermal/battery/display reads to every 3rd tick
        if !hasCachedSlowSensors || slowSensorTickDivider <= 0 {
            cachedSMCSnap = smc.sample()
            cachedDisp = sysIO.sampleDisplay(smcDisplayWatts: cachedSMCSnap.displayWatts, dcpBandwidthGBs: ioSnap.dcpDramGBs)
            cachedBatt = sysIO.sampleBatteryInfo()
            hasCachedSlowSensors = true
            slowSensorTickDivider = 3
        } else {
            slowSensorTickDivider -= 1
            cachedDisp.dcpBandwidthGBs = ioSnap.dcpDramGBs
        }

        let smcSnap = cachedSMCSnap
        let disp = cachedDisp
        let batt = cachedBatt

        var snap = TelemetrySnapshot()
        snap.timestamp = Date()
        snap.chipName = sysIO.chipBrand
        snap.totalCores = sysIO.totalCores
        snap.uptimeSeconds = sysIO.sampleUptime()

        // Build core topology map across perfLevels
        struct PlannedCore {
            let index: Int
            let label: String
            let hwChannel: String
            let clusterID: String
            let clusterDisplay: String
            let tier: CPUCoreTier
            let tierLocalIndex: Int
        }

        var plannedCores: [PlannedCore] = []
        var cursor = 0
        var sCounter = 0
        var pCounter = 0
        var eCounter = 0

        let hasMCPU = ioSnap.coreSamples.keys.contains { $0.hasPrefix("MCPU") }

        for level in sysIO.perfLevels {
            let subClusters = max(1, level.coreCount / max(1, level.cpusPerL2))
            let perCluster = max(1, level.cpusPerL2)

            for localIdx in 0..<level.coreCount {
                let globalIdx = cursor + localIdx
                let subClusterIdx = min(subClusters - 1, localIdx / perCluster)
                let idxInCluster = localIdx % perCluster

                let label: String
                let hwName: String
                let clusterID: String
                let clusterDisplay: String
                let tierIdx: Int

                switch level.tier {
                case .superCore:
                    label = "S\(sCounter)"
                    tierIdx = sCounter
                    sCounter += 1
                    hwName = subClusters > 1 ? "PCPU\(subClusterIdx)\(idxInCluster)" : "PCPU\(idxInCluster)"
                    clusterID = "PCPU"
                    clusterDisplay = "Super 超级核簇 (\(level.coreCount)C)"
                case .performance:
                    label = "P\(pCounter)"
                    tierIdx = pCounter
                    pCounter += 1
                    if hasMCPU {
                        hwName = "MCPU\(subClusterIdx)\(idxInCluster)"
                        clusterID = "MCPU\(subClusterIdx)"
                        clusterDisplay = subClusters > 1 ? "Perf 性能核簇 \(subClusterIdx) (\(perCluster)C)" : "Perf 性能核簇 (\(level.coreCount)C)"
                    } else {
                        hwName = subClusters > 1 ? "PCPU\(subClusterIdx)\(idxInCluster)" : "PCPU\(localIdx)"
                        clusterID = "PCPU"
                        clusterDisplay = "Perf 性能核簇 (\(level.coreCount)C)"
                    }
                case .efficiency:
                    label = "E\(eCounter)"
                    tierIdx = eCounter
                    eCounter += 1
                    hwName = "ECPU\(localIdx)"
                    clusterID = "ECPU"
                    clusterDisplay = "Eff 能效核簇 (\(level.coreCount)C)"
                }

                plannedCores.append(PlannedCore(
                    index: globalIdx,
                    label: label,
                    hwChannel: hwName,
                    clusterID: clusterID,
                    clusterDisplay: clusterDisplay,
                    tier: level.tier,
                    tierLocalIndex: tierIdx
                ))
            }
            cursor += level.coreCount
        }

        // Sum dynamic weights per cluster for physically accurate per-core power apportionment
        var clusterDynSum: [String: Double] = [:]
        var clusterCoreCounts: [String: Int] = [:]
        var clusterOrder: [String] = []
        var clusterTitles: [String: (title: String, tier: CPUCoreTier)] = [:]

        for pc in plannedCores {
            clusterCoreCounts[pc.clusterID, default: 0] += 1
            if !clusterOrder.contains(pc.clusterID) {
                clusterOrder.append(pc.clusterID)
                clusterTitles[pc.clusterID] = (pc.clusterDisplay, pc.tier)
            }
            let w = ioSnap.coreSamples[pc.hwChannel]?.dynamicWeight ?? 0
            clusterDynSum[pc.clusterID, default: 0] += w
        }

        // Build CoreMetrics list
        var coreMetricsList: [CoreMetrics] = []
        var totalUsageAcc = 0.0
        var userUsageAcc = 0.0
        var sysUsageAcc = 0.0
        var activeFreqs: [Double] = []

        for pc in plannedCores {
            let tick = pc.index < coreTicks.count
                ? coreTicks[pc.index]
                : SystemIOReader.CoreTickDelta(totalPct: 0, userPct: 0, sysPct: 0)
            let dvfs = ioSnap.coreSamples[pc.hwChannel]
            let residency = dvfs?.activeResidency ?? tick.totalPct
            // Use consistent Mach OS CPU utilization (identical to closed mode & Activity Monitor)
            let usage = tick.totalPct
            let freq = (usage > 0.4 || residency > 2.0) ? (dvfs?.activeFreqMHz ?? 0) : 0
            let maxFreq = dvfs?.maxFreqMHz ?? (pc.tier == .superCore ? 4608 : 4380)
            let volt = dvfs?.voltageMV ?? 0

            if freq > 0 { activeFreqs.append(freq) }
            totalUsageAcc += usage
            userUsageAcc += tick.userPct
            sysUsageAcc += tick.sysPct

            // Apportion cluster core + SRAM power across cores
            let cSample = ioSnap.clusters[pc.clusterID] ?? IOReportReader.ClusterSample()
            let cCount = Double(max(1, clusterCoreCounts[pc.clusterID] ?? 1))
            let dynSum = clusterDynSum[pc.clusterID] ?? 0
            let myDyn = dvfs?.dynamicWeight ?? 0
            let dynShare: Double
            if dynSum > 0.0001 {
                dynShare = cSample.corePowerWatts * (myDyn / dynSum)
            } else {
                dynShare = cSample.corePowerWatts / cCount
            }
            let sramShare = cSample.sramPowerWatts / cCount
            let coreWatts = max(0, dynShare + sramShare)

            // Map die temperature sensor to core
            let coreTemp: Double
            switch pc.tier {
            case .superCore:
                if !smcSnap.superTemps.isEmpty {
                    let idx = (pc.tierLocalIndex * smcSnap.superTemps.count) / max(1, sCounter)
                    coreTemp = smcSnap.superTemps[min(idx, smcSnap.superTemps.count - 1)]
                } else {
                    coreTemp = smcSnap.thermal.cpuAvgC
                }
            case .performance:
                if !smcSnap.perfTemps.isEmpty {
                    let idx = (pc.tierLocalIndex * smcSnap.perfTemps.count) / max(1, pCounter)
                    coreTemp = smcSnap.perfTemps[min(idx, smcSnap.perfTemps.count - 1)]
                } else {
                    coreTemp = smcSnap.thermal.cpuAvgC
                }
            case .efficiency:
                if !smcSnap.effTemps.isEmpty {
                    let idx = (pc.tierLocalIndex * smcSnap.effTemps.count) / max(1, eCounter)
                    coreTemp = smcSnap.effTemps[min(idx, smcSnap.effTemps.count - 1)]
                } else {
                    coreTemp = smcSnap.thermal.cpuAvgC
                }
            }

            coreMetricsList.append(CoreMetrics(
                id: pc.index,
                label: pc.label,
                hwChannelName: pc.hwChannel,
                clusterName: pc.clusterDisplay,
                tier: pc.tier,
                totalUsage: min(100, usage),
                userUsage: tick.userPct,
                systemUsage: tick.sysPct,
                activeResidency: residency,
                frequencyMHz: freq,
                maxFrequencyMHz: maxFreq,
                voltageMV: volt,
                powerWatts: coreWatts,
                temperatureC: coreTemp
            ))
        }

        snap.cores = coreMetricsList
        let nCores = Double(max(1, coreMetricsList.count))
        snap.cpuTotalUsage = totalUsageAcc / nCores
        snap.cpuUserUsage = userUsageAcc / nCores
        snap.cpuSysUsage = sysUsageAcc / nCores
        snap.cpuPeakFreqMHz = activeFreqs.max() ?? 0
        snap.cpuAvgFreqMHz = activeFreqs.isEmpty ? 0 : activeFreqs.reduce(0, +) / Double(activeFreqs.count)

        // Build CPUClusterMetrics list
        var clusterList: [CPUClusterMetrics] = []
        for cid in clusterOrder {
            let memberCores = coreMetricsList.filter { pc in
                plannedCores.first(where: { $0.index == pc.id })?.clusterID == cid
            }
            guard !memberCores.isEmpty else { continue }
            let meta = clusterTitles[cid] ?? (cid, .performance)
            let cSample = ioSnap.clusters[cid] ?? IOReportReader.ClusterSample()
            let avgUsage = memberCores.map(\.totalUsage).reduce(0, +) / Double(memberCores.count)
            let activeMemberFreqs = memberCores.map(\.frequencyMHz).filter { $0 > 0 }
            let clusterFreq = !activeMemberFreqs.isEmpty
                ? activeMemberFreqs.max()!
                : cSample.complexFreqMHz
            let maxFreq = memberCores.map(\.maxFrequencyMHz).max() ?? 4380
            let activeVolts = memberCores.map(\.voltageMV).filter { $0 > 0 }
            let avgVolt = activeVolts.isEmpty ? 0 : activeVolts.reduce(0, +) / Double(activeVolts.count)
            let avgT = memberCores.map(\.temperatureC).reduce(0, +) / Double(memberCores.count)
            let maxT = memberCores.map(\.temperatureC).max() ?? 0

            clusterList.append(CPUClusterMetrics(
                id: cid,
                displayName: meta.title,
                tier: meta.tier,
                coreCount: memberCores.count,
                usagePercent: avgUsage,
                frequencyMHz: clusterFreq,
                maxFrequencyMHz: maxFreq,
                voltageMV: avgVolt,
                corePowerWatts: cSample.corePowerWatts,
                sramPowerWatts: cSample.sramPowerWatts,
                dramBandwidthGBs: cSample.dramReadGBs + cSample.dramWriteGBs,
                l2StallPercent: cSample.l2StallPct,
                dramStallPercent: cSample.dramStallPct,
                avgTempC: avgT,
                maxTempC: maxT
            ))
        }
        snap.clusters = clusterList

        // GPU (consistent IOAccelerator Device Utilization % across closed & open modes)
        var gpu = GPUMetrics()
        gpu.modelName = gpuAcc.model
        gpu.coreCount = gpuAcc.cores
        gpu.deviceUtilization = gpuAcc.devPct
        gpu.rendererUtilization = gpuAcc.rendPct
        gpu.tilerUtilization = gpuAcc.tilerPct
        gpu.activeResidency = ioSnap.gpuActiveResidency
        gpu.activePState = ioSnap.gpuActivePState
        gpu.frequencyMHz = ioSnap.gpuFreqMHz
        gpu.maxFrequencyMHz = ioSnap.gpuMaxFreqMHz
        gpu.voltageMV = ioSnap.gpuVoltageMV
        gpu.powerWatts = ioSnap.gpuPowerWatts
        gpu.afrPowerWatts = ioSnap.gpuAFRPowerWatts
        gpu.dramBandwidthGBs = ioSnap.gpuDramGBs
        gpu.inUseMemoryBytes = gpuAcc.inUseBytes
        gpu.allocatedMemoryBytes = gpuAcc.allocBytes
        gpu.avgTempC = smcSnap.thermal.gpuAvgC
        gpu.maxTempC = smcSnap.thermal.gpuPeakC
        gpu.throttleActive = ioSnap.gpuCLTMThrottle
        snap.gpu = gpu

        // Display
        snap.display = disp

        // Memory + DRAM Controller BW
        mem.dramReadGBs = ioSnap.dramReadGBs
        mem.dramWriteGBs = ioSnap.dramWriteGBs
        mem.dramTotalGBs = ioSnap.dramReadGBs + ioSnap.dramWriteGBs
        snap.memory = mem

        // Disk & Network
        snap.disk = disk
        snap.network = net

        // Fans & Thermal
        snap.fans = smcSnap.fans
        var thermal = smcSnap.thermal
        thermal.stressZone = ioSnap.stressZone
        snap.thermal = thermal

        // Power Rails (SMC + AppleSmartBattery + PMP0)
        let cpuSumWatts = clusterList.map(\.totalPowerWatts).reduce(0, +)
        let gpuSumWatts = gpu.powerWatts + gpu.afrPowerWatts
        var pwr = PowerRailMetrics()
        pwr.isPluggedIn = batt.isPlugged
        pwr.isCharging = batt.isCharging
        pwr.batteryPercent = batt.percent
        pwr.timeRemainingMinutes = batt.remainingMin
        pwr.adapterName = batt.adapterName
        pwr.adapterRatedWatts = batt.adapterRatedWatts
        pwr.inputVoltageV = batt.inputVoltageV
        pwr.inputCurrentA = batt.inputCurrentA
        pwr.batteryVoltageV = batt.batteryVoltageV
        pwr.usbPorts = batt.usbPorts
        pwr.usbPortsWatts = batt.usbTotalWatts

        pwr.socPackageWatts = max(smcSnap.socHostWatts, cpuSumWatts + gpuSumWatts)
        pwr.cpuTotalWatts = cpuSumWatts > 0.05 ? cpuSumWatts : max(0, smcSnap.socHostWatts - gpuSumWatts - smcSnap.dramRailWatts)
        pwr.gpuTotalWatts = gpuSumWatts
        pwr.anePowerWatts = ioSnap.anePowerWatts
        pwr.dramRailWatts = smcSnap.dramRailWatts
        pwr.ssdPowerWatts = smcSnap.ssdWatts
        pwr.displayPowerWatts = smcSnap.displayWatts

        // Prefer calibrated SystemLoad / SystemPowerIn when available, fallback to SMC PSTR / PDTR
        let rawSysLoad = batt.systemLoadWatts > 0.5 ? batt.systemLoadWatts : smcSnap.systemWatts
        let rawWallIn = batt.systemPowerInWatts > 0.5 ? batt.systemPowerInWatts : smcSnap.dcInWatts
        pwr.dcInWatts = batt.isPlugged ? max(rawWallIn, rawSysLoad) : 0

        if abs(batt.batterySignedWatts) > 0.05 {
            pwr.batterySignedWatts = batt.batterySignedWatts
            pwr.batteryRailWatts = abs(batt.batterySignedWatts)
        } else if !batt.isPlugged {
            pwr.batterySignedWatts = -rawSysLoad
            pwr.batteryRailWatts = rawSysLoad
        } else {
            pwr.batterySignedWatts = batt.isCharging ? smcSnap.batteryRailWatts : 0
            pwr.batteryRailWatts = batt.isCharging ? smcSnap.batteryRailWatts : 0
        }

        pwr.systemTotalWatts = max(rawSysLoad, pwr.displayPowerWatts + pwr.usbPortsWatts + pwr.cpuTotalWatts + pwr.gpuTotalWatts)
        pwr.systemCoreWatts = max(0, pwr.systemTotalWatts - pwr.displayPowerWatts - pwr.usbPortsWatts)
        let chipSub = pwr.cpuTotalWatts + pwr.gpuTotalWatts + pwr.dramRailWatts + pwr.ssdPowerWatts
        pwr.otherSystemWatts = max(0, pwr.systemCoreWatts - chipSub)
        snap.power = pwr

        // Keep background buffers in sync so closing & reopening never loses continuity
        append(&bgCPUHistory, snap.cpuTotalUsage)
        for core in snap.cores {
            var arr = bgCoreHistories[core.id] ?? Array(repeating: 0, count: maxHistory)
            append(&arr, core.totalUsage)
            bgCoreHistories[core.id] = arr
        }
        let gMain = gpu.deviceUtilization
        append(&bgGPUHistory, gMain)
        append(&bgGPURendererHistory, snap.gpu.rendererUtilization)
        append(&bgGPUTilerHistory, snap.gpu.tilerUtilization)

        // Publish on Main Thread (single atomic objectWillChange notification instead of 31 separate @Published firings)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.objectWillChange.send()
            self.snapshot = snap
            self.append(&self.cpuHistory, snap.cpuTotalUsage)
            for core in snap.cores {
                var arr = self.coreHistories[core.id] ?? Array(repeating: 0, count: self.maxHistory)
                self.append(&arr, core.totalUsage)
                self.coreHistories[core.id] = arr
            }
            self.append(&self.gpuHistory, gMain)
            self.append(&self.gpuRendererHistory, snap.gpu.rendererUtilization)
            self.append(&self.gpuTilerHistory, snap.gpu.tilerUtilization)
            self.append(&self.gpuResidencyHistory, snap.gpu.activeResidency)
            self.append(&self.powerHistory, snap.power.systemTotalWatts)
            self.append(&self.screenPowerHistory, snap.display.powerWatts)
            self.append(&self.memUsageHistory, snap.memory.usagePercent)
            self.append(&self.dramBWHistory, snap.memory.dramTotalGBs)
            self.append(&self.tempHistory, max(snap.thermal.cpuPeakC, snap.thermal.gpuPeakC))
            self.append(&self.netDownHistory, snap.network.downloadBytesPerSec)
            self.append(&self.netUpHistory, snap.network.uploadBytesPerSec)
            self.append(&self.diskReadHistory, snap.disk.readBytesPerSec)
            self.append(&self.diskWriteHistory, snap.disk.writeBytesPerSec)
            self.onUpdate?(snap)
        }
    }

    private func append(_ buffer: inout [Double], _ value: Double) {
        buffer.append(value.isFinite ? value : 0)
        if buffer.count > maxHistory {
            buffer.removeFirst(buffer.count - maxHistory)
        }
    }
}
