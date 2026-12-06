import SwiftUI
import AppKit

/// Windows 11 Task Manager + macOS Activity Monitor inspired Process Resource Table
/// featuring heat-map resource cells, .app bundle grouping with expandable child PIDs, search, and process termination.
struct ProcessListView: View {
    @Environment(\.uiScale) private var s
    @ObservedObject var telemetry: TelemetryManager

    @State private var groupByApp: Bool = true
    @State private var sortField: ProcessSortField = .cpu
    @State private var sortDescending: Bool = true
    @State private var searchText: String = ""
    @State private var selectedID: String? = nil
    @State private var expandedGroupIDs: Set<String> = []

    private var snap: TelemetrySnapshot { telemetry.snapshot }

    private var displayedEntries: [ProcessEntry] {
        let base = groupByApp ? telemetry.groupedProcesses : telemetry.flatProcesses
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered: [ProcessEntry]
        if query.isEmpty {
            filtered = base
        } else {
            filtered = base.filter { item in
                item.name.lowercased().contains(query)
                    || String(item.pid).contains(query)
                    || item.children.contains(where: { $0.name.lowercased().contains(query) || String($0.pid).contains(query) })
            }
        }

        return filtered.sorted { a, b in
            let cmp: Bool
            switch sortField {
            case .cpu:
                cmp = a.cpuPercent != b.cpuPercent ? a.cpuPercent > b.cpuPercent : a.memoryBytes > b.memoryBytes
            case .memory:
                cmp = a.memoryBytes != b.memoryBytes ? a.memoryBytes > b.memoryBytes : a.cpuPercent > b.cpuPercent
            case .disk:
                cmp = a.diskBytesPerSec != b.diskBytesPerSec ? a.diskBytesPerSec > b.diskBytesPerSec : a.cpuPercent > b.cpuPercent
            case .energy:
                cmp = a.energyScore != b.energyScore ? a.energyScore > b.energyScore : a.cpuPercent > b.cpuPercent
            case .name:
                cmp = a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            return sortDescending ? cmp : !cmp
        }
    }

    private var selectedEntry: ProcessEntry? {
        guard let selectedID else { return nil }
        for item in displayedEntries {
            if item.id == selectedID { return item }
            if let child = item.children.first(where: { $0.id == selectedID }) {
                return child
            }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * s) {
            // Top Toolbar
            HStack(spacing: 10 * s) {
                Text("应用与进程")
                    .font(.system(size: 20 * s, weight: .semibold))
                    .foregroundStyle(WinPerfPalette.textPrimary)

                Picker("", selection: $groupByApp) {
                    Text("合并应用组").tag(true)
                    Text("全部进程").tag(false)
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .frame(width: 152)

                Spacer()

                // Search input
                HStack(spacing: 4 * s) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11 * s))
                        .foregroundStyle(WinPerfPalette.textMuted)
                    TextField("搜索名称或 PID", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5 * s))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11 * s))
                                .foregroundStyle(WinPerfPalette.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 4 * s)
                .frame(width: 148 * s)
                .background(Color(red: 0.955, green: 0.960, blue: 0.970), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(WinPerfPalette.divider, lineWidth: 1))

                // Terminate Process Actions (like Task Manager / Activity Monitor)
                if let sel = selectedEntry {
                    Button {
                        if ProcessMonitor.terminateProcess(pid: sel.pid, force: false) {
                            selectedID = nil
                            telemetry.forceRefreshProcesses()
                        }
                    } label: {
                        Text("结束进程")
                            .font(.system(size: 11 * s, weight: .medium))
                            .foregroundStyle(sel.isUserOwned ? Color(red: 0.78, green: 0.16, blue: 0.16) : WinPerfPalette.textMuted)
                            .padding(.horizontal, 8 * s)
                            .padding(.vertical, 4 * s)
                            .background(Color(red: 0.99, green: 0.94, blue: 0.94), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(red: 0.90, green: 0.72, blue: 0.72), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!sel.isUserOwned)
                    .help(sel.isUserOwned ? "向 PID \(sel.pid) 发送正常退出信号" : "系统受保护进程无法在无管理员权限下结束")
                }
            }

            // Windows Task Manager Style Column Header Bar (with aggregate system totals)
            HStack(spacing: 0) {
                headerCell(
                    title: "名称",
                    summary: "共 \(telemetry.totalProcessCount) 项",
                    field: .name,
                    alignment: .leading,
                    width: nil
                )
                headerCell(
                    title: "CPU",
                    summary: String(format: "%.0f%%", snap.cpuTotalUsage),
                    field: .cpu,
                    alignment: .trailing,
                    width: 78 * s
                )
                headerCell(
                    title: "内存",
                    summary: String(format: "%.0f%%", snap.memory.usagePercent),
                    field: .memory,
                    alignment: .trailing,
                    width: 88 * s
                )
                headerCell(
                    title: "磁盘",
                    summary: TelemetryFormat.compactRate(snap.disk.readBytesPerSec + snap.disk.writeBytesPerSec) + "/s",
                    field: .disk,
                    alignment: .trailing,
                    width: 80 * s
                )
                headerCell(
                    title: "能耗",
                    summary: TelemetryFormat.watts(snap.power.cpuTotalWatts + snap.power.gpuTotalWatts),
                    field: .energy,
                    alignment: .trailing,
                    width: 66 * s
                )
            }
            .background(Color(red: 0.960, green: 0.966, blue: 0.975))
            .overlay(Rectangle().strokeBorder(WinPerfPalette.divider, lineWidth: 1))

            // Scrollable Heat-Map Process Table
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    ForEach(displayedEntries.prefix(160)) { item in
                        processRow(item: item, isChild: false)

                        if groupByApp && expandedGroupIDs.contains(item.id) {
                            ForEach(item.children) { child in
                                processRow(item: child, isChild: true)
                            }
                        }
                    }
                }
            }
            .background(Color.white)
            .overlay(Rectangle().strokeBorder(WinPerfPalette.divider, lineWidth: 1))
        }
        .padding(14 * s)
        .onAppear {
            telemetry.setProcessTabActive(true)
        }
        .onDisappear {
            telemetry.setProcessTabActive(false)
        }
    }

    // MARK: - Column Header Cell

    private func headerCell(
        title: String,
        summary: String,
        field: ProcessSortField,
        alignment: Alignment,
        width: CGFloat?
    ) -> some View {
        let isCurrent = (sortField == field)
        return Button {
            if sortField == field {
                sortDescending.toggle()
            } else {
                sortField = field
                sortDescending = (field != .name)
            }
        } label: {
            VStack(alignment: alignment == .leading ? .leading : .trailing, spacing: 1.5 * s) {
                Text(summary)
                    .font(.system(size: 12 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isCurrent ? WinPerfPalette.cpuSuper : WinPerfPalette.textPrimary)
                HStack(spacing: 3) {
                    Text(title)
                        .font(.system(size: 10.5 * s, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(WinPerfPalette.textSecondary)
                    if isCurrent {
                        Text(sortDescending ? "▾" : "▴")
                            .font(.system(size: 10 * s, weight: .bold))
                            .foregroundStyle(WinPerfPalette.cpuSuper)
                    }
                }
            }
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .frame(width: width, alignment: alignment)
            .padding(.horizontal, 8 * s)
            .padding(.vertical, 5.5 * s)
            .background(isCurrent ? Color(red: 0.91, green: 0.945, blue: 0.985) : Color.clear)
            .overlay(alignment: .leading) {
                if width != nil {
                    Rectangle().fill(WinPerfPalette.divider).frame(width: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Process Row (with Windows Task Manager Heat-Map Tints)

    private func processRow(item: ProcessEntry, isChild: Bool) -> some View {
        let isSelected = (selectedID == item.id)
        let hasChildren = groupByApp && !isChild && item.children.count > 1
        let isExpanded = expandedGroupIDs.contains(item.id)

        return HStack(spacing: 0) {
            // Name + Icon + Expand Chevron
            HStack(spacing: 6 * s) {
                if isChild {
                    Spacer().frame(width: 18 * s)
                } else if hasChildren {
                    Button {
                        if isExpanded {
                            expandedGroupIDs.remove(item.id)
                        } else {
                            expandedGroupIDs.insert(item.id)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5 * s, weight: .semibold))
                            .foregroundStyle(WinPerfPalette.textSecondary)
                            .frame(width: 14 * s, height: 18 * s)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14 * s)
                }

                if let nsImg = item.icon {
                    Image(nsImage: nsImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16 * s, height: 16 * s)
                } else {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 13 * s))
                        .foregroundStyle(WinPerfPalette.textMuted)
                        .frame(width: 16 * s, height: 16 * s)
                }

                Text(item.name)
                    .font(.system(size: (isChild ? 11.0 : 11.8) * s, weight: isChild ? .regular : .medium))
                    .foregroundStyle(isChild ? WinPerfPalette.textSecondary : WinPerfPalette.textPrimary)
                    .lineLimit(1)

                if hasChildren {
                    Text("(\(item.children.count))")
                        .font(.system(size: 10 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textMuted)
                } else if isChild {
                    Text("#\(item.pid)")
                        .font(.system(size: 9.5 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textMuted)
                }

                Spacer(minLength: 4)
            }
            .padding(.leading, 6 * s)
            .padding(.trailing, 6 * s)
            .frame(maxWidth: .infinity, alignment: .leading)

            // CPU % Cell (Heat-map tinted)
            Text(String(format: "%.1f%%", item.cpuPercent))
                .font(.system(size: 11.3 * s, weight: item.cpuPercent >= 20 ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(WinPerfPalette.textPrimary)
                .frame(width: 78 * s, alignment: .trailing)
                .padding(.horizontal, 8 * s)
                .frame(maxHeight: .infinity)
                .background(isSelected ? Color.clear : heatTint(intensity: item.cpuPercent / 80.0))

            // Memory Cell (Heat-map tinted)
            Text(formatProcMem(item.memoryBytes))
                .font(.system(size: 11.3 * s, weight: item.memoryBytes >= 1_073_741_824 ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(WinPerfPalette.textPrimary)
                .frame(width: 88 * s, alignment: .trailing)
                .padding(.horizontal, 8 * s)
                .frame(maxHeight: .infinity)
                .background(isSelected ? Color.clear : heatTint(intensity: Double(item.memoryBytes) / (4.0 * 1_073_741_824.0)))

            // Disk R/W Cell
            Text(item.diskBytesPerSec >= 512 ? TelemetryFormat.rate(item.diskBytesPerSec) : "0 B/s")
                .font(.system(size: 11.0 * s).monospacedDigit())
                .foregroundStyle(item.diskBytesPerSec >= 512 ? WinPerfPalette.textPrimary : WinPerfPalette.textMuted)
                .frame(width: 80 * s, alignment: .trailing)
                .padding(.horizontal, 8 * s)
                .frame(maxHeight: .infinity)
                .background(isSelected ? Color.clear : heatTint(intensity: item.diskBytesPerSec / (30.0 * 1024 * 1024)))

            // Energy Impact Cell
            Text(String(format: "%.1f", item.energyScore))
                .font(.system(size: 11.0 * s).monospacedDigit())
                .foregroundStyle(item.energyScore >= 15 ? WinPerfPalette.textPrimary : WinPerfPalette.textSecondary)
                .frame(width: 66 * s, alignment: .trailing)
                .padding(.horizontal, 8 * s)
                .frame(maxHeight: .infinity)
        }
        .frame(height: (isChild ? 24 : 27) * s)
        .background(isSelected ? WinPerfPalette.sidebarSelected : (isChild ? Color(white: 0.988) : Color.white))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.black.opacity(0.045)).frame(height: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            selectedID = (selectedID == item.id) ? nil : item.id
        }
    }

    /// Classic Windows Task Manager warm amber cell background heat tint.
    private func heatTint(intensity: Double) -> Color {
        let clamped = min(1.0, max(0, intensity))
        if clamped < 0.02 {
            return Color(red: 1.0, green: 0.985, blue: 0.93).opacity(0.45)
        }
        return Color(red: 0.99, green: 0.78 - clamped * 0.22, blue: 0.25).opacity(0.14 + clamped * 0.42)
    }

    private func formatProcMem(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        if mb >= 1024 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.1f MB", mb)
    }
}
