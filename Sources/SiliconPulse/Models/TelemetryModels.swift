import Foundation

// MARK: - Core & Cluster Types

enum CPUCoreTier: String, Codable, CaseIterable, Sendable {
    case superCore = "Super"          // M5 Pro perflevel0 (PCPU0..5)
    case performance = "Performance"  // M5 Pro perflevel1 (MCPU00..05, MCPU10..15) or M1-M4 P-core
    case efficiency = "Efficiency"    // M1-M4 E-core

    var shortBadge: String {
        switch self {
        case .superCore: return "S"
        case .performance: return "P"
        case .efficiency: return "E"
        }
    }

    var chineseName: String {
        switch self {
        case .superCore: return "超级核 Super"
        case .performance: return "性能核 Perf"
        case .efficiency: return "能效核 Eff"
        }
    }
}

struct CoreMetrics: Identifiable, Sendable {
    let id: Int                  // Logical core index 0..<N
    let label: String            // e.g. "S0", "P0", "P6"
    let hwChannelName: String    // e.g. "PCPU0", "MCPU00", "MCPU10"
    let clusterName: String      // e.g. "S-Cluster", "P-Cluster 0", "P-Cluster 1"
    let tier: CPUCoreTier
    let totalUsage: Double       // 0...100 %
    let userUsage: Double        // 0...100 %
    let systemUsage: Double      // 0...100 %
    let activeResidency: Double  // 0...100 % from IOReport DVFS
    let frequencyMHz: Double     // Real-time weighted MHz
    let maxFrequencyMHz: Double  // Max DVFS MHz for this core
    let voltageMV: Double        // Real-time weighted mV
    let powerWatts: Double       // Apportioned real-time Watts
    let temperatureC: Double     // Mapped die sensor °C
}

struct CPUClusterMetrics: Identifiable, Sendable {
    let id: String               // "PCPU", "MCPU0", "MCPU1", "ECPU"
    let displayName: String      // "Super Cluster (6C)", "Perf Cluster 0 (6C)"
    let tier: CPUCoreTier
    let coreCount: Int
    let usagePercent: Double
    let frequencyMHz: Double
    let maxFrequencyMHz: Double
    let voltageMV: Double
    let corePowerWatts: Double
    let sramPowerWatts: Double
    var totalPowerWatts: Double { corePowerWatts + sramPowerWatts }
    let dramBandwidthGBs: Double
    let l2StallPercent: Double
    let dramStallPercent: Double
    let avgTempC: Double
    let maxTempC: Double
}

struct GPUMetrics: Sendable {
    var modelName: String = "Apple GPU"
    var coreCount: Int = 0
    var deviceUtilization: Double = 0      // % (IOAccelerator)
    var rendererUtilization: Double = 0    // %
    var tilerUtilization: Double = 0       // %
    var activeResidency: Double = 0        // % (IOReport GPUPH)
    var activePState: String = "OFF"
    var frequencyMHz: Double = 0
    var maxFrequencyMHz: Double = 1620
    var voltageMV: Double = 0
    var powerWatts: Double = 0
    var afrPowerWatts: Double = 0
    var dramBandwidthGBs: Double = 0
    var inUseMemoryBytes: UInt64 = 0
    var allocatedMemoryBytes: UInt64 = 0
    var avgTempC: Double = 0
    var maxTempC: Double = 0
    var throttleActive: Bool = false
}

struct DisplayMetrics: Sendable {
    var powerWatts: Double = 0             // SMC PDBR (Display Backlight/Panel Rail)
    var brightnessPercent: Double = 0      // DisplayServices 0...100%
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var pointWidth: Int = 0
    var pointHeight: Int = 0
    var refreshRateHz: Double = 0
    var externalDisplayCount: Int = 0
    var dcpBandwidthGBs: Double = 0        // Display controller RT memory BW
}

struct USBPortPowerItem: Identifiable, Sendable {
    var id: Int { portIndex }
    let portIndex: Int
    let watts: Double
    let voltageV: Double
    let currentMA: Double
}

struct PowerRailMetrics: Sendable {
    var dcInWatts: Double = 0              // Wall/Adapter input W (SystemPowerIn or SMC PDTR)
    var systemTotalWatts: Double = 0       // Total Mac power load W (SystemLoad or SMC PSTR)
    var systemCoreWatts: Double = 0        // System & Chip W (deducting screen & external ports)
    var socPackageWatts: Double = 0        // SMC PHPC (Host SoC total)
    var cpuTotalWatts: Double = 0          // Sum of CPU clusters
    var gpuTotalWatts: Double = 0          // GPU + AFR
    var anePowerWatts: Double = 0          // ANE
    var dramRailWatts: Double = 0          // SMC PHPM / PP4b
    var ssdPowerWatts: Double = 0          // SMC PN00
    var displayPowerWatts: Double = 0      // SMC PDBR (Built-in screen backlight/panel)
    var usbPortsWatts: Double = 0          // External USB-C / TB ports output W
    var usbPorts: [USBPortPowerItem] = []  // Per-port details
    var batteryRailWatts: Double = 0       // Battery charge (+) or discharge (-) magnitude W
    var batterySignedWatts: Double = 0     // + charging, - discharging
    var batteryVoltageV: Double = 0
    var inputVoltageV: Double = 0
    var inputCurrentA: Double = 0
    var adapterName: String = "USB-C 电源适配器"
    var adapterRatedWatts: Int = 0
    var otherSystemWatts: Double = 0       // Residual board/peripherals
    var isPluggedIn: Bool = true
    var isCharging: Bool = false
    var batteryPercent: Int = 100
    var timeRemainingMinutes: Int? = nil
}

struct FanMetrics: Identifiable, Sendable {
    let id: Int
    let name: String
    let actualRPM: Double
    let targetRPM: Double
    let minRPM: Double
    let maxRPM: Double
    let dutyCyclePercent: Double

    var speedPercent: Double {
        guard maxRPM > minRPM else { return actualRPM > 0 ? 50 : 0 }
        return min(100, max(0, ((actualRPM - minRPM) / (maxRPM - minRPM)) * 100.0))
    }
}

struct SensorReading: Identifiable, Sendable {
    var id: String { key }
    let key: String
    let label: String
    let group: String
    let valueC: Double
}

struct ThermalMetrics: Sendable {
    var cpuPeakC: Double = 0
    var cpuAvgC: Double = 0
    var superAvgC: Double = 0
    var perfAvgC: Double = 0
    var gpuPeakC: Double = 0
    var gpuAvgC: Double = 0
    var aneAvgC: Double = 0
    var ssdAvgC: Double = 0
    var vrmPeakC: Double = 0
    var batteryAvgC: Double = 0
    var palmRestC: Double = 0
    var airflowLeftC: Double = 0
    var airflowRightC: Double = 0
    var wifiC: Double = 0
    var stressZone: String = "GREEN"       // PMP0 PWRS GREEN / ORANGE / RED
    var rawSensors: [SensorReading] = []
}

struct MemoryMetrics: Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var cachedBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var usagePercent: Double = 0

    // Real-time Memory Controller Bandwidth (GB/s)
    var dramReadGBs: Double = 0
    var dramWriteGBs: Double = 0
    var dramTotalGBs: Double = 0
    var maxTheoreticalGBs: Double = 307.0  // M5 Pro LPDDR5X peak class
}

struct DiskIOMetrics: Sendable {
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0
    var readIOPS: Double = 0
    var writeIOPS: Double = 0
    var totalDiskBytes: UInt64 = 0
    var freeDiskBytes: UInt64 = 0
}

struct NetworkIOMetrics: Sendable {
    var primaryInterface: String = "en0"
    var downloadBytesPerSec: Double = 0
    var uploadBytesPerSec: Double = 0
    var totalDownloadedBytes: UInt64 = 0
    var totalUploadedBytes: UInt64 = 0
}

struct TelemetrySnapshot: Sendable {
    var timestamp: Date = Date()
    var chipName: String = "Apple Silicon"
    var totalCores: Int = 0
    var uptimeSeconds: TimeInterval = 0

    var cpuTotalUsage: Double = 0
    var cpuUserUsage: Double = 0
    var cpuSysUsage: Double = 0
    var cpuPeakFreqMHz: Double = 0
    var cpuAvgFreqMHz: Double = 0

    var clusters: [CPUClusterMetrics] = []
    var cores: [CoreMetrics] = []
    var gpu = GPUMetrics()
    var display = DisplayMetrics()
    var power = PowerRailMetrics()
    var fans: [FanMetrics] = []
    var thermal = ThermalMetrics()
    var memory = MemoryMetrics()
    var disk = DiskIOMetrics()
    var network = NetworkIOMetrics()
}

// MARK: - Formatting Utilities

enum TelemetryFormat {
    static func ghz(_ mhz: Double) -> String {
        if mhz <= 1 { return "IDLE" }
        if mhz >= 1000 {
            return String(format: "%.2fG", mhz / 1000.0)
        }
        return String(format: "%.0fM", mhz)
    }

    static func ghzFull(_ mhz: Double) -> String {
        if mhz <= 1 { return "0 MHz" }
        if mhz >= 1000 {
            return String(format: "%.2f GHz", mhz / 1000.0)
        }
        return String(format: "%.0f MHz", mhz)
    }

    static func watts(_ w: Double) -> String {
        if w < 10 {
            return String(format: "%.2fW", max(0, w))
        }
        return String(format: "%.1fW", max(0, w))
    }

    static func rate(_ bytesPerSec: Double) -> String {
        let b = max(0, bytesPerSec)
        if b < 1024 {
            return String(format: "%.0fB/s", b)
        } else if b < 1024 * 1024 {
            let kb = b / 1024.0
            return kb >= 100 ? String(format: "%.0fK/s", kb) : String(format: "%.1fK/s", kb)
        } else if b < 1024 * 1024 * 1024 {
            let mb = b / (1024.0 * 1024.0)
            return mb >= 100 ? String(format: "%.0fM/s", mb) : String(format: "%.1fM/s", mb)
        } else {
            return String(format: "%.2fG/s", b / (1024.0 * 1024.0 * 1024.0))
        }
    }

    static func compactRate(_ bytesPerSec: Double) -> String {
        let b = max(0, bytesPerSec)
        if b < 1024 {
            return "0K"
        } else if b < 1024 * 1024 {
            return String(format: "%.0fK", b / 1024.0)
        } else if b < 1024 * 1024 * 1024 {
            let mb = b / (1024.0 * 1024.0)
            return mb >= 10 ? String(format: "%.0fM", mb) : String(format: "%.1fM", mb)
        } else {
            return String(format: "%.1fG", b / (1024.0 * 1024.0 * 1024.0))
        }
    }

    static func bytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / (1024.0 * 1024.0 * 1024.0)
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        return String(format: "%.0f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return String(format: "%d:%02d:%02d:%02d", d, h, m, sec)
    }
}

// MARK: - Menu Bar Display Settings

enum MenuBarMode: String, CaseIterable, Identifiable {
    case slimBars = "slim_bars"                // Default: solid-track CPU + GPU bars with C / G underneath
    case slimBarsNoText = "slim_bars_plain"    // Solid-track CPU + GPU bars only (no letters)
    case slimBarsPercent = "slim_bars_pct"     // Solid-track CPU + GPU bars + C 24% / G 24%
    case miniCoreStrip = "mini_core_strip"     // Slim per-core micro bars + GPU bar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slimBars: return "实心双竖条 + 底部 C/G（默认）"
        case .slimBarsNoText: return "纯实心双竖条（无字母数字）"
        case .slimBarsPercent: return "双竖条 + 百分比数字"
        case .miniCoreStrip: return "微缩 18 核柱条 + GPU 竖条"
        }
    }
}
