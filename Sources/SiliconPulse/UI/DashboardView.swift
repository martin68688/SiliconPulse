import SwiftUI
import ServiceManagement

struct DashboardView: View {
    enum Section: String, CaseIterable, Identifiable {
        case cpu
        case gpu
        case memory
        case power
        case thermal
        case disk
        case network
        case processes
        case settings

        var id: String { rawValue }
    }

    enum CPUGraphMode: String, CaseIterable, Identifiable {
        case logicalCores = "逻辑处理器"
        case overall = "总体利用率"
        case clusters = "核心簇明细"

        var id: String { rawValue }
    }

    enum PowerViewMode: String, CaseIterable, Identifiable {
        case flow = "能量流向"
        case chart = "历史曲线"

        var id: String { rawValue }
    }

    @ObservedObject var telemetry: TelemetryManager
    @ObservedObject var settings = PulseSettings.shared
    @State private var selectedSection: Section = .cpu
    @State private var cpuGraphMode: CPUGraphMode = .logicalCores
    @State private var powerViewMode: PowerViewMode = .flow
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)

    private var snap: TelemetrySnapshot { telemetry.snapshot }

    var body: some View {
        let scale = settings.uiScale
        let sidebarW = round(198.0 * scale)

        HStack(spacing: 0) {
            sidebar(scale: scale)
                .frame(width: sidebarW)
                .background(WinPerfPalette.sidebarBg)

            Rectangle()
                .fill(WinPerfPalette.divider)
                .frame(width: 1)

            mainPane(scale: scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(WinPerfPalette.paneBg)
        }
        .environment(\.uiScale, scale)
        .ignoresSafeArea()
        .overlay(alignment: .bottomTrailing) {
            WindowResizeGrip()
                .padding(3)
        }
        .onChange(of: telemetry.requestedNavigationSection) { _, newVal in
            if let secName = newVal, let target = Section(rawValue: secName) {
                selectedSection = target
                telemetry.requestedNavigationSection = nil
            }
        }
        .environment(\.colorScheme, .light)
    }

    // MARK: - Left Sidebar (Windows Task Manager Performance Navigation)

    private func sidebar(scale: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 2 * scale) {
                    SidebarPerfRow(
                        title: "CPU",
                        line1: String(format: "%.0f%%  %.2f GHz", snap.cpuTotalUsage, snap.cpuPeakFreqMHz / 1000.0),
                        line2: String(format: "%.2f W · %.0f°C", snap.power.cpuTotalWatts, snap.thermal.cpuPeakC),
                        history: telemetry.cpuHistory,
                        fixedMax: 100,
                        color: WinPerfPalette.cpuPerf,
                        isSelected: selectedSection == .cpu
                    ) { selectedSection = .cpu }

                    let gpuUse = snap.gpu.deviceUtilization
                    SidebarPerfRow(
                        title: "GPU (\(snap.gpu.coreCount)核)",
                        line1: String(format: "%.0f%%  %@", gpuUse, snap.gpu.frequencyMHz > 1 ? String(format: "%.0f MHz", snap.gpu.frequencyMHz) : "空闲"),
                        line2: String(format: "%.2f W · %.0f°C", snap.power.gpuTotalWatts, snap.gpu.maxTempC),
                        history: telemetry.gpuHistory,
                        fixedMax: 100,
                        color: WinPerfPalette.gpu,
                        isSelected: selectedSection == .gpu
                    ) { selectedSection = .gpu }

                    SidebarPerfRow(
                        title: "内存与带宽",
                        line1: String(format: "%.1f/%.0f GB (%.0f%%)", Double(snap.memory.usedBytes) / 1073741824.0, Double(snap.memory.totalBytes) / 1073741824.0, snap.memory.usagePercent),
                        line2: String(format: "带宽 %.1f GB/s", snap.memory.dramTotalGBs),
                        history: telemetry.memUsageHistory,
                        fixedMax: 100,
                        color: WinPerfPalette.memory,
                        isSelected: selectedSection == .memory
                    ) { selectedSection = .memory }

                    SidebarPerfRow(
                        title: "电源与屏幕",
                        line1: String(format: "整机 %.1f W", snap.power.systemTotalWatts),
                        line2: String(format: "屏幕 %.2f W (%.0f%%)", snap.display.powerWatts, snap.display.brightnessPercent),
                        history: telemetry.powerHistory,
                        fixedMax: nil,
                        color: WinPerfPalette.power,
                        isSelected: selectedSection == .power
                    ) { selectedSection = .power }

                    let maxRPM = snap.fans.map(\.actualRPM).max() ?? 0
                    SidebarPerfRow(
                        title: "温度与风扇",
                        line1: String(format: "核心峰值 %.1f °C", max(snap.thermal.cpuPeakC, snap.thermal.gpuPeakC)),
                        line2: maxRPM > 10 ? String(format: "风扇 %.0f RPM", maxRPM) : "风扇 0 RPM (静音)",
                        history: telemetry.tempHistory,
                        fixedMax: 105,
                        color: WinPerfPalette.thermal,
                        isSelected: selectedSection == .thermal
                    ) { selectedSection = .thermal }

                    SidebarPerfRow(
                        title: "磁盘 (SSD)",
                        line1: "读 \(TelemetryFormat.compactRate(snap.disk.readBytesPerSec)) · 写 \(TelemetryFormat.compactRate(snap.disk.writeBytesPerSec))",
                        line2: String(format: "供电 %.2f W · %.0f°C", snap.power.ssdPowerWatts, snap.thermal.ssdAvgC),
                        history: telemetry.diskWriteHistory,
                        fixedMax: nil,
                        color: WinPerfPalette.disk,
                        isSelected: selectedSection == .disk
                    ) { selectedSection = .disk }

                    SidebarPerfRow(
                        title: "网络 (\(snap.network.primaryInterface))",
                        line1: "↓ \(TelemetryFormat.rate(snap.network.downloadBytesPerSec))",
                        line2: "↑ \(TelemetryFormat.rate(snap.network.uploadBytesPerSec))",
                        history: telemetry.netDownHistory,
                        fixedMax: nil,
                        color: WinPerfPalette.network,
                        isSelected: selectedSection == .network
                    ) { selectedSection = .network }

                    let topProc = telemetry.groupedProcesses.max(by: { $0.cpuPercent < $1.cpuPercent })
                    let procLine1 = topProc != nil
                        ? String(format: "%@ · %.0f%%", topProc!.name, topProc!.cpuPercent)
                        : "按 CPU / 内存排序"
                    let procLine2 = telemetry.totalProcessCount > 0
                        ? "共 \(telemetry.totalProcessCount) 个活动进程"
                        : "点击查看资源排行"
                    SidebarIconRow(
                        title: "应用与进程",
                        line1: procLine1,
                        line2: procLine2,
                        systemIcon: "square.stack.3d.up",
                        color: Color(red: 0.22, green: 0.36, blue: 0.58),
                        isSelected: selectedSection == .processes
                    ) { selectedSection = .processes }
                }
                .padding(6 * scale)
            }

            Rectangle()
                .fill(WinPerfPalette.divider)
                .frame(height: 1)

            HStack(spacing: 4 * scale) {
                Button {
                    selectedSection = .settings
                } label: {
                    HStack(spacing: 4 * scale) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11 * scale))
                        Text("设置")
                            .font(.system(size: 11.5 * scale, weight: selectedSection == .settings ? .semibold : .regular))
                    }
                    .foregroundStyle(selectedSection == .settings ? WinPerfPalette.cpuSuper : WinPerfPalette.textSecondary)
                    .padding(.horizontal, 7 * scale)
                    .padding(.vertical, 4 * scale)
                    .background(
                        RoundedRectangle(cornerRadius: 4 * scale)
                            .fill(selectedSection == .settings ? WinPerfPalette.sidebarSelected : Color.clear)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    settings.isWindowPinned.toggle()
                } label: {
                    HStack(spacing: 3 * scale) {
                        Image(systemName: settings.isWindowPinned ? "pin.fill" : "pin")
                            .font(.system(size: 10.5 * scale))
                        Text(settings.isWindowPinned ? "已钉住" : "钉住")
                            .font(.system(size: 11.5 * scale, weight: settings.isWindowPinned ? .semibold : .regular))
                    }
                    .foregroundStyle(settings.isWindowPinned ? WinPerfPalette.cpuSuper : WinPerfPalette.textSecondary)
                    .padding(.horizontal, 6 * scale)
                    .padding(.vertical, 4 * scale)
                    .background(
                        RoundedRectangle(cornerRadius: 4 * scale)
                            .fill(settings.isWindowPinned ? WinPerfPalette.sidebarSelected : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .help("开启后点击窗口外部不会自动收起，可拖到任意位置常驻")

                Spacer()

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("退出")
                        .font(.system(size: 11.5 * scale))
                        .foregroundStyle(WinPerfPalette.textSecondary)
                        .padding(.horizontal, 6 * scale)
                        .padding(.vertical, 4 * scale)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8 * scale)
            .padding(.vertical, 6 * scale)
        }
    }

    // MARK: - Right Content Pane

    @ViewBuilder
    private func mainPane(scale: CGFloat) -> some View {
        let content = Group {
            switch selectedSection {
            case .cpu:
                cpuDetailPane(scale: scale)
            case .gpu:
                gpuDetailPane(scale: scale)
            case .memory:
                memoryDetailPane(scale: scale)
            case .power:
                powerAndDisplayPane(scale: scale)
            case .thermal:
                thermalAndFanPane(scale: scale)
            case .disk:
                diskDetailPane(scale: scale)
            case .network:
                networkDetailPane(scale: scale)
            case .processes:
                ProcessListView(telemetry: telemetry)
            case .settings:
                settingsPane(scale: scale)
            }
        }
        content
    }

    private func paneHeader(title: String, hardwareName: String, scale: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 20 * scale, weight: .semibold))
                .foregroundStyle(WinPerfPalette.textPrimary)
            Spacer()
            Text(hardwareName)
                .font(.system(size: 13 * scale, weight: .regular))
                .foregroundStyle(WinPerfPalette.textSecondary)
        }
    }

    // MARK: - 1. CPU Page (Logical Processor Grid like Windows Task Manager)

    private func cpuDetailPane(scale: CGFloat) -> some View {
        let sCores = snap.cores.filter { $0.tier == .superCore }
        let pCores = snap.cores.filter { $0.tier == .performance }
        let sWatts = snap.clusters.filter { $0.tier == .superCore }.map(\.totalPowerWatts).reduce(0, +)
        let pWatts = snap.clusters.filter { $0.tier != .superCore }.map(\.totalPowerWatts).reduce(0, +)

        return VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "CPU", hardwareName: snap.chipName, scale: scale)

            HStack(alignment: .center) {
                Text("% 利用率  (S0–S\(max(0, sCores.count - 1)) 超级核 · P0–P\(max(0, pCores.count - 1)) 性能核)")
                    .font(.system(size: 11 * scale))
                    .foregroundStyle(WinPerfPalette.textSecondary)
                Spacer()
                Picker("", selection: $cpuGraphMode) {
                    ForEach(CPUGraphMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 220)
            }

            // Elastic Graph area (grows/shrinks smoothly with window height)
            GeometryReader { geo in
                let cols = 6
                let rows = max(1, Int(ceil(Double(max(1, snap.cores.count)) / Double(cols))))
                let spacing: CGFloat = 5
                let dynamicCellH = max(56, (geo.size.height - CGFloat(rows - 1) * spacing) / CGFloat(rows))

                switch cpuGraphMode {
                case .logicalCores:
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: cols), spacing: spacing) {
                        ForEach(snap.cores) { core in
                            LogicalCoreGraphCell(
                                core: core,
                                history: telemetry.coreHistories[core.id] ?? Array(repeating: 0, count: 60),
                                cellHeight: dynamicCellH
                            )
                        }
                    }
                case .overall:
                    VStack(spacing: 3) {
                        OscilloscopeChart(
                            data: telemetry.cpuHistory,
                            color: WinPerfPalette.cpuPerf,
                            fixedMax: 100,
                            horizontalDivisions: 5,
                            verticalDivisions: 10,
                            showGrid: true,
                            lineWidth: 1.5
                        )
                        .frame(maxHeight: .infinity)
                        HStack {
                            Text("60 秒")
                            Spacer()
                            Text("0")
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(WinPerfPalette.textMuted)
                    }
                case .clusters:
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(snap.clusters) { cl in
                                let col = cl.tier == .superCore ? WinPerfPalette.cpuSuper : WinPerfPalette.cpuPerf
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cl.displayName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(col)
                                        Text(String(format: "频率 %.2f / %.2f GHz · %.0f mV", cl.frequencyMHz / 1000.0, cl.maxFrequencyMHz / 1000.0, cl.voltageMV))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(WinPerfPalette.textSecondary)
                                        Text(String(format: "核心 %.2fW + SRAM %.2fW · 访存 %.2f GB/s · L2停顿 %.1f%% / DRAM停顿 %.1f%%",
                                                    cl.corePowerWatts, cl.sramPowerWatts, cl.dramBandwidthGBs, cl.l2StallPercent, cl.dramStallPercent))
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(WinPerfPalette.textMuted)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(String(format: "%.1f%%", cl.usagePercent))
                                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                                        Text(String(format: "%.1f °C", cl.avgTempC))
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(WinPerfPalette.textSecondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color(white: 0.985))
                                .overlay(Rectangle().strokeBorder(WinPerfPalette.divider, lineWidth: 1))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            // Bottom Windows Task Manager style big metrics + hardware specs
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 24) {
                        BigStatItem(
                            label: "利用率",
                            value: String(format: "%.0f%%", snap.cpuTotalUsage),
                            subValue: String(format: "用户 %.0f%% · 内核 %.0f%%", snap.cpuUserUsage, snap.cpuSysUsage),
                            accentBarColor: WinPerfPalette.cpuPerf
                        )
                        BigStatItem(
                            label: "实时速度 (最高簇)",
                            value: TelemetryFormat.ghzFull(snap.cpuPeakFreqMHz),
                            subValue: String(format: "活跃核均值 %.2f GHz", snap.cpuAvgFreqMHz / 1000.0)
                        )
                    }
                    HStack(alignment: .top, spacing: 24) {
                        BigStatItem(
                            label: "CPU 实时功耗",
                            value: TelemetryFormat.watts(snap.power.cpuTotalWatts),
                            subValue: String(format: "S簇 %.2fW · P簇 %.2fW", sWatts, pWatts),
                            accentBarColor: WinPerfPalette.cpuSuper
                        )
                        BigStatItem(
                            label: "CPU 温度",
                            value: String(format: "%.1f °C", snap.thermal.cpuAvgC),
                            subValue: String(format: "核心热点 %.1f °C", snap.thermal.cpuPeakC)
                        )
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .leading, spacing: 5) {
                    SpecKVRow(key: "核心架构:", value: "\(sCores.count) Super + \(pCores.count) Performance")
                    SpecKVRow(key: "逻辑处理器:", value: "\(snap.totalCores) 核")
                    SpecKVRow(key: "最高频率:", value: "S核 4.61 GHz / P核 4.38 GHz")
                    SpecKVRow(key: "CPU 访存速率:", value: String(format: "%.2f GB/s", snap.clusters.map(\.dramBandwidthGBs).reduce(0, +)))
                    SpecKVRow(key: "正常运行时间:", value: TelemetryFormat.uptime(snap.uptimeSeconds))
                }
                .frame(width: 235 * scale)
            }

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 2. GPU Page (Windows Task Manager 2x2 Multi-Engine Layout)

    private func gpuDetailPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "GPU", hardwareName: "\(snap.gpu.modelName) (\(snap.gpu.coreCount) 核)", scale: scale)

            GeometryReader { geo in
                let boxH = max(72, (geo.size.height - 26) * 0.5)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                    engineGraphBox(title: "Device 核心总占用", pct: snap.gpu.deviceUtilization, data: telemetry.gpuHistory, height: boxH)
                    engineGraphBox(title: "Renderer 渲染器", pct: snap.gpu.rendererUtilization, data: telemetry.gpuRendererHistory, height: boxH)
                    engineGraphBox(title: "Tiler 几何分块器", pct: snap.gpu.tilerUtilization, data: telemetry.gpuTilerHistory, height: boxH)
                    engineGraphBox(title: "DVFS 硬件驻留 (\(snap.gpu.activePState))", pct: snap.gpu.activeResidency, data: telemetry.gpuResidencyHistory, height: boxH)
                }
            }
            .frame(maxHeight: .infinity)

            // Shared Unified GPU Memory Bar
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("统一显存占用")
                        .font(.system(size: 11))
                        .foregroundStyle(WinPerfPalette.textSecondary)
                    Spacer()
                    Text("使用中 \(TelemetryFormat.bytes(snap.gpu.inUseMemoryBytes)) / 已分配 \(TelemetryFormat.bytes(snap.gpu.allocatedMemoryBytes))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textSecondary)
                }
                GeometryReader { geo in
                    let frac = min(1.0, Double(snap.gpu.inUseMemoryBytes) / Double(max(1, snap.memory.totalBytes)))
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white)
                        Rectangle()
                            .fill(WinPerfPalette.gpu.opacity(0.25))
                            .frame(width: geo.size.width * frac)
                        Rectangle().strokeBorder(WinPerfPalette.gpu.opacity(0.55), lineWidth: 1)
                    }
                }
                .frame(height: 12)
            }

            Divider()

            HStack(alignment: .top, spacing: 26) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 26) {
                        BigStatItem(
                            label: "GPU 功耗",
                            value: TelemetryFormat.watts(snap.power.gpuTotalWatts),
                            subValue: String(format: "核心 %.2fW · AFR %.2fW", snap.gpu.powerWatts, snap.gpu.afrPowerWatts),
                            accentBarColor: WinPerfPalette.gpu
                        )
                        BigStatItem(
                            label: "GPU 实时频率",
                            value: snap.gpu.frequencyMHz > 1 ? String(format: "%.0f MHz", snap.gpu.frequencyMHz) : "空闲 (0 MHz)",
                            subValue: String(format: "上限 %.0f MHz · 档位 %@", snap.gpu.maxFrequencyMHz, snap.gpu.activePState)
                        )
                    }
                    HStack(spacing: 26) {
                        BigStatItem(
                            label: "GPU 温度",
                            value: String(format: "%.1f °C", snap.gpu.avgTempC),
                            subValue: String(format: "热点峰值 %.1f °C", snap.gpu.maxTempC)
                        )
                        BigStatItem(
                            label: "GPU 访存带宽",
                            value: String(format: "%.2f GB/s", snap.gpu.dramBandwidthGBs),
                            subValue: snap.gpu.voltageMV > 0 ? String(format: "电压 %.0f mV", snap.gpu.voltageMV) : "电源门控关闭"
                        )
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 5) {
                    SpecKVRow(key: "GPU 核心数:", value: "\(snap.gpu.coreCount) 核")
                    SpecKVRow(key: "最高频率:", value: String(format: "%.0f MHz", snap.gpu.maxFrequencyMHz))
                    SpecKVRow(key: "使用中显存:", value: TelemetryFormat.bytes(snap.gpu.inUseMemoryBytes))
                    SpecKVRow(key: "驱动已分配:", value: TelemetryFormat.bytes(snap.gpu.allocatedMemoryBytes))
                    SpecKVRow(key: "过热降频:", value: snap.gpu.throttleActive ? "是" : "无")
                }
                .frame(width: 210 * scale)
            }

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    private func engineGraphBox(title: String, pct: Double, data: [Double], height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(WinPerfPalette.textSecondary)
                Spacer()
                Text(String(format: "%.1f%%", pct))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(WinPerfPalette.textPrimary)
            }
            OscilloscopeChart(
                data: data,
                color: WinPerfPalette.gpu,
                fixedMax: 100,
                horizontalDivisions: 3,
                verticalDivisions: 6,
                showGrid: true
            )
            .frame(height: height)
        }
    }

    // MARK: - 3. Memory & Controller Bandwidth Page

    private func memoryDetailPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "内存与带宽", hardwareName: "\(TelemetryFormat.bytes(snap.memory.totalBytes)) LPDDR5X 统一内存", scale: scale)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("内存使用量")
                        Spacer()
                        Text(TelemetryFormat.bytes(snap.memory.totalBytes))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(WinPerfPalette.textSecondary)

                    OscilloscopeChart(
                        data: telemetry.memUsageHistory,
                        color: WinPerfPalette.memory,
                        fixedMax: 100,
                        horizontalDivisions: 4,
                        verticalDivisions: 6
                    )
                    .frame(maxHeight: .infinity)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("内存控制器实时速率 (DRAM GB/s)")
                        Spacer()
                        Text(String(format: "%.2f GB/s", snap.memory.dramTotalGBs))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(WinPerfPalette.textSecondary)

                    OscilloscopeChart(
                        data: telemetry.dramBWHistory,
                        color: WinPerfPalette.memory,
                        fixedMax: nil,
                        horizontalDivisions: 4,
                        verticalDivisions: 6
                    )
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)

            // Memory composition bar
            VStack(alignment: .leading, spacing: 3) {
                Text("内存组合")
                    .font(.system(size: 11))
                    .foregroundStyle(WinPerfPalette.textSecondary)
                GeometryReader { geo in
                    let total = Double(max(1, snap.memory.totalBytes))
                    let wApp = geo.size.width * (Double(snap.memory.appBytes) / total)
                    let wWired = geo.size.width * (Double(snap.memory.wiredBytes) / total)
                    let wComp = geo.size.width * (Double(snap.memory.compressedBytes) / total)
                    ZStack(alignment: .leading) {
                        Rectangle().fill(Color.white)
                        HStack(spacing: 0) {
                            Rectangle().fill(WinPerfPalette.memory.opacity(0.38)).frame(width: wApp)
                            Rectangle().fill(WinPerfPalette.memory.opacity(0.24)).frame(width: wWired)
                            Rectangle().fill(WinPerfPalette.memory.opacity(0.14)).frame(width: wComp)
                        }
                        Rectangle().strokeBorder(WinPerfPalette.memory.opacity(0.55), lineWidth: 1)
                    }
                }
                .frame(height: 16)
            }

            Divider()

            HStack(alignment: .top, spacing: 26) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 26) {
                        BigStatItem(
                            label: "使用中",
                            value: TelemetryFormat.bytes(snap.memory.usedBytes),
                            subValue: String(format: "占用 %.1f%%", snap.memory.usagePercent),
                            accentBarColor: WinPerfPalette.memory
                        )
                        BigStatItem(
                            label: "可用 / 缓存",
                            value: TelemetryFormat.bytes(snap.memory.totalBytes > snap.memory.usedBytes ? snap.memory.totalBytes - snap.memory.usedBytes : 0),
                            subValue: "文件缓存 \(TelemetryFormat.bytes(snap.memory.cachedBytes))"
                        )
                    }
                    HStack(spacing: 26) {
                        BigStatItem(
                            label: "DRAM 总带宽",
                            value: String(format: "%.2f GB/s", snap.memory.dramTotalGBs),
                            subValue: String(format: "读 %.2f · 写 %.2f GB/s", snap.memory.dramReadGBs, snap.memory.dramWriteGBs),
                            accentBarColor: WinPerfPalette.memory.opacity(0.6)
                        )
                        BigStatItem(
                            label: "内存供电轨",
                            value: TelemetryFormat.watts(snap.power.dramRailWatts),
                            subValue: "交换区 \(TelemetryFormat.bytes(snap.memory.swapUsedBytes))"
                        )
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 5) {
                    SpecKVRow(key: "App 内存:", value: TelemetryFormat.bytes(snap.memory.appBytes))
                    SpecKVRow(key: "联动内存:", value: TelemetryFormat.bytes(snap.memory.wiredBytes))
                    SpecKVRow(key: "已压缩:", value: TelemetryFormat.bytes(snap.memory.compressedBytes))
                    SpecKVRow(key: "文件缓存:", value: TelemetryFormat.bytes(snap.memory.cachedBytes))
                    SpecKVRow(key: "交换已用:", value: TelemetryFormat.bytes(snap.memory.swapUsedBytes))
                }
                .frame(width: 215 * scale)
            }

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 4. Power Rails & Display Power Page (PowerLens-Style Sankey + Breakdown)

    private func powerAndDisplayPane(scale: CGFloat) -> some View {
        let p = snap.power
        let chargingW = (p.isPluggedIn && p.isCharging && p.batterySignedWatts > 0.25) ? p.batterySignedWatts : 0.0
        let totalSupplyW = p.isPluggedIn ? max(p.systemTotalWatts + chargingW, p.dcInWatts) : p.systemTotalWatts
        let systemCoreW = max(0, totalSupplyW - p.displayPowerWatts - p.usbPortsWatts - chargingW)

        let sysColor = Color(red: 0.70, green: 0.43, blue: 0.09)
        let scrColor = Color(red: 0.06, green: 0.46, blue: 0.72)
        let portColor = Color(red: 0.44, green: 0.29, blue: 0.88)
        let battColor = Color(red: 0.06, green: 0.56, blue: 0.44)

        var branches: [PowerSankeyBranch] = [
            PowerSankeyBranch(id: "sys", label: "系统与芯片", watts: systemCoreW, iconName: "cpu", color: sysColor),
            PowerSankeyBranch(id: "scr", label: "屏幕", watts: p.displayPowerWatts, iconName: "display", color: scrColor),
            PowerSankeyBranch(id: "usb", label: "接口", watts: p.usbPortsWatts, iconName: "usbc.plug", color: portColor)
        ]
        if chargingW > 0.25 {
            branches.append(PowerSankeyBranch(id: "chg", label: "充电", watts: chargingW, iconName: "bolt.batteryblock", color: battColor))
        }

        let statusText: String = {
            if p.isPluggedIn {
                let rated = p.adapterRatedWatts > 0 ? "\(p.adapterRatedWatts)W 适配器" : p.adapterName
                let vi = p.inputVoltageV > 1 ? String(format: " (%.1fV · %.2fA)", p.inputVoltageV, p.inputCurrentA) : ""
                return p.isCharging ? "\(rated)供电 · 电池充电中\(vi)" : "\(rated)旁路直供中\(vi)"
            } else {
                let bv = p.batteryVoltageV > 1 ? String(format: " · %.2fV", p.batteryVoltageV) : ""
                return "内置电池放电中\(bv)"
            }
        }()

        let portsSubtitle: String = {
            if p.usbPorts.isEmpty {
                return "低于 0.05 W 显示门槛 · 当前无外设取电"
            }
            return p.usbPorts.map {
                String(format: "USB-C 端口 #%d: %.2fW (%.1fV · %.0fmA)", $0.portIndex, $0.watts, $0.voltageV, $0.currentMA)
            }.joined(separator: "  |  ")
        }()

        let uncoreBoardW = max(0, systemCoreW - p.cpuTotalWatts - p.gpuTotalWatts - p.dramRailWatts - p.ssdPowerWatts)

        return VStack(alignment: .leading, spacing: 9 * scale) {
            // Top PowerLens-style Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4 * scale) {
                    HStack(spacing: 10 * scale) {
                        Text("总供电")
                            .font(.system(size: 19 * scale, weight: .semibold))
                            .foregroundStyle(WinPerfPalette.textPrimary)

                        Picker("", selection: $powerViewMode) {
                            ForEach(PowerViewMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .frame(width: 136)
                    }

                    HStack(spacing: 6 * scale) {
                        Circle()
                            .fill(battColor)
                            .frame(width: 6.5 * scale, height: 6.5 * scale)
                        Text(statusText)
                            .font(.system(size: 11.5 * scale).monospacedDigit())
                            .foregroundStyle(WinPerfPalette.textSecondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3 * scale) {
                    HStack(alignment: .firstTextBaseline, spacing: 3 * scale) {
                        Text(String(format: "%.1f", totalSupplyW))
                            .font(.system(size: 27 * scale, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WinPerfPalette.textPrimary)
                        Text("W")
                            .font(.system(size: 13 * scale, weight: .semibold))
                            .foregroundStyle(battColor)
                    }
                    HStack(spacing: 4 * scale) {
                        Image(systemName: p.isCharging ? "battery.100percent.bolt" : "battery.75percent")
                            .font(.system(size: 11.5 * scale))
                            .foregroundStyle(battColor)
                        Text("\(p.batteryPercent)%")
                            .font(.system(size: 11.5 * scale, weight: .semibold).monospacedDigit())
                            .foregroundStyle(WinPerfPalette.textPrimary)
                    }
                }
            }

            // Middle: Sankey Flow Diagram OR Dual Historical Curves (expands smoothly on resize)
            if powerViewMode == .flow {
                PowerFlowSankeyView(
                    totalSupplyWatts: totalSupplyW,
                    isPluggedIn: p.isPluggedIn,
                    sourceLabel: p.isPluggedIn ? "电源供电" : "电池供电",
                    branches: branches
                )
                .frame(minHeight: 165, maxHeight: .infinity)
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("整机总供电曲线 (W)")
                            Spacer()
                            Text(TelemetryFormat.watts(totalSupplyW))
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(WinPerfPalette.textSecondary)

                        OscilloscopeChart(
                            data: telemetry.powerHistory,
                            color: WinPerfPalette.power,
                            fixedMax: nil,
                            horizontalDivisions: 4,
                            verticalDivisions: 6
                        )
                        .frame(maxHeight: .infinity)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("屏幕背光功耗曲线 (SMC PDBR)")
                            Spacer()
                            Text(TelemetryFormat.watts(p.displayPowerWatts))
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(WinPerfPalette.textSecondary)

                        OscilloscopeChart(
                            data: telemetry.screenPowerHistory,
                            color: scrColor,
                            fixedMax: 16,
                            horizontalDivisions: 4,
                            verticalDivisions: 6
                        )
                        .frame(maxHeight: .infinity)
                    }
                }
                .frame(minHeight: 165, maxHeight: .infinity)
            }

            // Bottom: Structured 4-Row Breakdown Card (PowerLens Layout + Sub-Rail Detail)
            VStack(spacing: 0) {
                PowerBreakdownListRow(
                    iconName: "cpu",
                    color: sysColor,
                    title: "系统与芯片功率",
                    subtitle: String(
                        format: "CPU %.1fW · GPU %.1fW · 内存 %.1fW · SSD %.1fW · 主板%@ %.1fW",
                        p.cpuTotalWatts, p.gpuTotalWatts, p.dramRailWatts, p.ssdPowerWatts,
                        snap.display.externalDisplayCount > 0 ? "/外接屏" : "/总线",
                        uncoreBoardW
                    ),
                    watts: systemCoreW
                )
                Divider().padding(.leading, 54)

                PowerBreakdownListRow(
                    iconName: "display",
                    color: scrColor,
                    title: "屏幕显示功率",
                    subtitle: String(
                        format: "内置屏幕背光 (SMC PDBR) · 亮度 %.0f%% · %d×%d @ %.0fHz",
                        snap.display.brightnessPercent, snap.display.pixelWidth, snap.display.pixelHeight, snap.display.refreshRateHz
                    ),
                    watts: p.displayPowerWatts
                )
                Divider().padding(.leading, 54)

                PowerBreakdownListRow(
                    iconName: "usbc.plug",
                    color: portColor,
                    title: "接口供电",
                    subtitle: portsSubtitle,
                    watts: p.usbPortsWatts
                )
                Divider().padding(.leading, 54)

                PowerBreakdownListRow(
                    iconName: p.isPluggedIn ? "powerplug.fill" : "battery.75percent",
                    color: battColor,
                    title: p.isPluggedIn ? (p.isCharging ? "电池充电功率" : "电池即时功率") : "电池放电功率",
                    subtitle: p.isPluggedIn
                        ? (p.isCharging
                            ? String(format: "正在充电 · 电池电压 %.2fV · 电量 %d%%", p.batteryVoltageV, p.batteryPercent)
                            : String(format: "已由外接电源旁路直供 · 电池电压 %.2fV · 电量 %d%%", p.batteryVoltageV, p.batteryPercent))
                        : String(format: "即时放电功率 · 电池电压 %.2fV · 电量 %d%%", p.batteryVoltageV, p.batteryPercent),
                    watts: p.isPluggedIn ? p.batteryRailWatts : totalSupplyW
                )
            }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(WinPerfPalette.divider, lineWidth: 1)
            )

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 5. Thermal & Fan Page

    private func thermalAndFanPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "温度与风扇", hardwareName: snap.fans.isEmpty ? "被动散热" : "双风扇散热系统 (\(snap.fans.count) Fans)", scale: scale)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("芯片峰值温度 (°C)")
                    Spacer()
                    Text("105 °C")
                }
                .font(.system(size: 11))
                .foregroundStyle(WinPerfPalette.textSecondary)

                OscilloscopeChart(
                    data: telemetry.tempHistory,
                    color: WinPerfPalette.thermal,
                    fixedMax: 105,
                    horizontalDivisions: 4,
                    verticalDivisions: 10
                )
                .frame(minHeight: 115, maxHeight: .infinity)
            }

            // Fans row
            if !snap.fans.isEmpty {
                HStack(spacing: 24) {
                    ForEach(snap.fans) { fan in
                        BigStatItem(
                            label: fan.name,
                            value: String(format: "%.0f RPM", fan.actualRPM),
                            subValue: String(format: "目标 %.0f · 区间 %.0f–%.0f · 占空比 %.0f%%", fan.targetRPM, fan.minRPM, fan.maxRPM, fan.dutyCyclePercent),
                            accentBarColor: WinPerfPalette.thermal
                        )
                    }
                }
            }

            Divider()

            // Clean SMC Sensor Grid
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 22 * scale), GridItem(.flexible(), spacing: 22 * scale)], spacing: 5 * scale) {
                    ForEach(snap.thermal.rawSensors) { sensor in
                        HStack {
                            Text(sensor.label)
                                .font(.system(size: 11.5 * scale))
                                .foregroundStyle(WinPerfPalette.textSecondary)
                            Text("(\(sensor.key))")
                                .font(.system(size: 10.5 * scale).monospacedDigit())
                                .foregroundStyle(WinPerfPalette.textMuted)
                            Spacer()
                            Text(String(format: "%.1f °C", sensor.valueC))
                                .font(.system(size: 11.5 * scale, weight: .semibold).monospacedDigit())
                                .foregroundStyle(sensor.valueC >= 85 ? Color.red : WinPerfPalette.textPrimary)
                        }
                        .padding(.vertical, 2 * scale)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(Color.black.opacity(0.05)).frame(height: 1)
                        }
                    }
                }
            }
            .frame(minHeight: 140 * scale, maxHeight: 240 * scale)

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 6. Disk Page

    private func diskDetailPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "磁盘 (NVMe SSD)", hardwareName: "总容量 \(TelemetryFormat.bytes(snap.disk.totalDiskBytes))", scale: scale)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("传输速率 (实线=读取 · 虚线=写入)")
                    Spacer()
                    Text(TelemetryFormat.rate(max(snap.disk.readBytesPerSec, snap.disk.writeBytesPerSec)))
                }
                .font(.system(size: 11))
                .foregroundStyle(WinPerfPalette.textSecondary)

                OscilloscopeChart(
                    data: telemetry.diskReadHistory,
                    secondaryData: telemetry.diskWriteHistory,
                    color: WinPerfPalette.disk,
                    fixedMax: nil,
                    horizontalDivisions: 4,
                    verticalDivisions: 10
                )
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack(alignment: .top, spacing: 28) {
                BigStatItem(
                    label: "读取速度",
                    value: TelemetryFormat.rate(snap.disk.readBytesPerSec),
                    subValue: String(format: "%.0f IOPS", snap.disk.readIOPS),
                    accentBarColor: WinPerfPalette.disk
                )
                BigStatItem(
                    label: "写入速度",
                    value: TelemetryFormat.rate(snap.disk.writeBytesPerSec),
                    subValue: String(format: "%.0f IOPS", snap.disk.writeIOPS),
                    accentBarColor: WinPerfPalette.disk.opacity(0.55)
                )
                Spacer()
                VStack(alignment: .leading, spacing: 5) {
                    SpecKVRow(key: "总容量:", value: TelemetryFormat.bytes(snap.disk.totalDiskBytes))
                    SpecKVRow(key: "可用空间:", value: TelemetryFormat.bytes(snap.disk.freeDiskBytes))
                    SpecKVRow(key: "闪存功耗:", value: TelemetryFormat.watts(snap.power.ssdPowerWatts))
                    SpecKVRow(key: "闪存温度:", value: String(format: "%.1f °C", snap.thermal.ssdAvgC))
                }
                .frame(width: 215 * scale)
            }

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 7. Network Page

    private func networkDetailPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            paneHeader(title: "网络 (\(snap.network.primaryInterface))", hardwareName: "活动网络接口吞吐量", scale: scale)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("吞吐速率 (实线=接收 ↓ · 虚线=发送 ↑)")
                    Spacer()
                    Text(TelemetryFormat.rate(max(snap.network.downloadBytesPerSec, snap.network.uploadBytesPerSec)))
                }
                .font(.system(size: 11))
                .foregroundStyle(WinPerfPalette.textSecondary)

                OscilloscopeChart(
                    data: telemetry.netDownHistory,
                    secondaryData: telemetry.netUpHistory,
                    color: WinPerfPalette.network,
                    fixedMax: nil,
                    horizontalDivisions: 4,
                    verticalDivisions: 10
                )
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack(alignment: .top, spacing: 28) {
                BigStatItem(
                    label: "接收 (下行)",
                    value: TelemetryFormat.rate(snap.network.downloadBytesPerSec),
                    subValue: "累计 \(TelemetryFormat.bytes(snap.network.totalDownloadedBytes))",
                    accentBarColor: WinPerfPalette.network
                )
                BigStatItem(
                    label: "发送 (上行)",
                    value: TelemetryFormat.rate(snap.network.uploadBytesPerSec),
                    subValue: "累计 \(TelemetryFormat.bytes(snap.network.totalUploadedBytes))",
                    accentBarColor: WinPerfPalette.network.opacity(0.55)
                )
                Spacer()
                VStack(alignment: .leading, spacing: 5) {
                    SpecKVRow(key: "主接口:", value: snap.network.primaryInterface)
                    SpecKVRow(key: "射频温度:", value: snap.thermal.wifiC > 0 ? String(format: "%.1f °C", snap.thermal.wifiC) : "--")
                }
                .frame(width: 195 * scale)
            }

            Spacer(minLength: 0)
        }
        .padding(16 * scale)
    }

    // MARK: - 8. Clean Settings Page

    private func settingsPane(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 16 * scale) {
            paneHeader(title: "状态栏与采样设置", hardwareName: "仅保留窄 CPU / GPU 状态条", scale: scale)

            VStack(alignment: .leading, spacing: 8 * scale) {
                Text("菜单栏显示样式")
                    .font(.system(size: 12.5 * scale, weight: .semibold))
                    .foregroundStyle(WinPerfPalette.textPrimary)

                ForEach(MenuBarMode.allCases) { mode in
                    Button {
                        settings.menuBarMode = mode
                    } label: {
                        HStack(spacing: 8 * scale) {
                            Image(systemName: settings.menuBarMode == mode ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 12 * scale))
                                .foregroundStyle(settings.menuBarMode == mode ? WinPerfPalette.cpuSuper : WinPerfPalette.textMuted)
                            Text(mode.title)
                                .font(.system(size: 12 * scale))
                                .foregroundStyle(WinPerfPalette.textPrimary)
                            Spacer()
                        }
                        .padding(.vertical, 4 * scale)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8 * scale) {
                Text("采样刷新频率")
                    .font(.system(size: 12.5 * scale, weight: .semibold))
                    .foregroundStyle(WinPerfPalette.textPrimary)

                Picker("", selection: $settings.refreshInterval) {
                    Text("0.5 秒").tag(0.5)
                    Text("1.0 秒 (默认)").tag(1.0)
                    Text("2.0 秒").tag(2.0)
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }

            Divider()

            Toggle("登录系统时自动启动", isOn: Binding(
                get: { launchAtLogin },
                set: { newVal in
                    do {
                        if newVal {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                        launchAtLogin = (SMAppService.mainApp.status == .enabled)
                    } catch {
                        launchAtLogin = false
                    }
                }
            ))
            .font(.system(size: 12 * scale))

            Spacer()
        }
        .padding(16 * scale)
    }
}
