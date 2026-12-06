import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var telemetry: TelemetryManager!
    private var menuBarController: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu bar agent app (no Dock clutter)
        NSApp.setActivationPolicy(.accessory)

        let manager = TelemetryManager()
        self.telemetry = manager
        let rootView = AnyView(DashboardView(telemetry: manager))
        self.menuBarController = MenuBarController(telemetry: manager, rootPopoverView: rootView)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menuBarController?.showPanelFromReopen()
        return true
    }
}

@main
struct SiliconPulseMain {
    static func main() {
        if CommandLine.arguments.contains("--dump-once") {
            let manager = TelemetryManager()
            manager.setPanelVisible(true)
            RunLoop.main.run(until: Date().addingTimeInterval(1.3))
            let s = manager.snapshot
            print("=== SILICONPULSE LIVE VERIFICATION ===")
            print("Chip: \(s.chipName) | Cores: \(s.totalCores) | GPU Cores: \(s.gpu.coreCount)")
            print(String(format: "CPU Total: %.1f%% | Peak: %.0f MHz | CPU Power: %.2fW | CPU Peak Temp: %.1f°C", s.cpuTotalUsage, s.cpuPeakFreqMHz, s.power.cpuTotalWatts, s.thermal.cpuPeakC))
            for cl in s.clusters {
                print(String(format: "  Cluster [%@] %@: %.1f%% | %.0f/%.0f MHz | %.0f mV | Core %.2fW + SRAM %.2fW | BW %.2f GB/s | Temp %.1f°C",
                             cl.id, cl.displayName, cl.usagePercent, cl.frequencyMHz, cl.maxFrequencyMHz, cl.voltageMV, cl.corePowerWatts, cl.sramPowerWatts, cl.dramBandwidthGBs, cl.avgTempC))
            }
            print("  Sample Cores: " + s.cores.prefix(8).map {
                String(format: "%@(%.0f%% %.2fG %.2fW %.0f°)", $0.label, $0.totalUsage, $0.frequencyMHz / 1000.0, $0.powerWatts, $0.temperatureC)
            }.joined(separator: ", "))
            print(String(format: "GPU: Dev %.1f%% (Res %.1f%%) | %@ %.0f MHz | %.2fW | %.1f°C",
                         s.gpu.deviceUtilization, s.gpu.activeResidency, s.gpu.activePState, s.gpu.frequencyMHz, s.power.gpuTotalWatts, s.gpu.maxTempC))
            print(String(format: "Power Flow: TotalSupply=%.2fW (Adapter %dW %.1fV/%.2fA) -> SystemCore=%.2fW + Screen=%.2fW + USBPorts=%.2fW (%d ports)",
                         s.power.systemTotalWatts, s.power.adapterRatedWatts, s.power.inputVoltageV, s.power.inputCurrentA,
                         s.power.systemCoreWatts, s.power.displayPowerWatts, s.power.usbPortsWatts, s.power.usbPorts.count))
            print("Fans: " + s.fans.map { String(format: "%@=%.0fRPM(target %.0f, duty %.1f%%)", $0.name, $0.actualRPM, $0.targetRPM, $0.dutyCyclePercent) }.joined(separator: ", "))
            print(String(format: "Memory: %.1f%% (%@ / %@) | DRAM BW: %.2f GB/s (R %.2f / W %.2f)",
                         s.memory.usagePercent, TelemetryFormat.bytes(s.memory.usedBytes), TelemetryFormat.bytes(s.memory.totalBytes),
                         s.memory.dramTotalGBs, s.memory.dramReadGBs, s.memory.dramWriteGBs))
            print("Disk R/W: \(TelemetryFormat.rate(s.disk.readBytesPerSec)) / \(TelemetryFormat.rate(s.disk.writeBytesPerSec)) | Net (\(s.network.primaryInterface)) DL/UL: \(TelemetryFormat.rate(s.network.downloadBytesPerSec)) / \(TelemetryFormat.rate(s.network.uploadBytesPerSec))")
            let top5 = manager.quickTopProcessesForMenu(limit: 5)
            print("Top 5 Apps/Processes: " + top5.map {
                String(format: "%@(%.1f%%, %@)", $0.name, $0.cpuPercent, TelemetryFormat.bytes($0.memoryBytes))
            }.joined(separator: " | "))
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
