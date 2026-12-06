import AppKit
import Darwin
import Foundation

struct ProcessEntry: Identifiable {
    let id: String               // "app:<bundlePath>" when grouped, or "pid:<pid>"
    let pid: Int32               // Representative / main PID
    let ppid: Int32
    let name: String
    let subtitle: String?        // e.g. "6 个进程" or bundle identifier / PID
    let icon: NSImage?
    var cpuPercent: Double       // Summed across group if grouped
    var memoryBytes: UInt64      // Exact phys_footprint (or RSS fallback for root daemons)
    var diskBytesPerSec: Double  // Live R+W bytes/sec
    var energyScore: Double      // Activity Monitor style CPU + wakeups impact
    let isUserOwned: Bool
    var children: [ProcessEntry] = []
}

enum ProcessSortField: String, CaseIterable, Identifiable {
    case cpu = "CPU"
    case memory = "内存"
    case disk = "磁盘"
    case energy = "能耗"
    case name = "名称"

    var id: String { rawValue }
}

/// On-demand process resource collector combining `/bin/ps` (for all system/root daemons like WindowServer)
/// with native `proc_pid_rusage(RUSAGE_INFO_V4)` (for exact macOS Activity Monitor phys_footprint, disk IO, and wakeups)
/// and `NSWorkspace` / `.app` bundle resolution for clean app grouping & icons.
final class ProcessMonitor {
    private struct PrevProcIO {
        let diskBytes: UInt64
        let wakeups: UInt64
        let timestamp: Date
    }

    private var prevIO: [Int32: PrevProcIO] = [:]
    private var iconCache: [String: NSImage] = [:]
    private var appBundleTitleCache: [String: String] = [:]
    private let currentUID = getuid()

    private lazy var genericExecIcon: NSImage = {
        NSWorkspace.shared.icon(forFile: "/bin/ls")
    }()

    /// Collects and returns both flat process list and app-grouped process list.
    func sampleProcesses() -> (grouped: [ProcessEntry], flat: [ProcessEntry], totalCount: Int) {
        let now = Date()

        // Map running GUI/background NSRunningApplications by PID for instant icons & localized names
        var runningAppsByPID: [Int32: NSRunningApplication] = [:]
        if Thread.isMainThread {
            for app in NSWorkspace.shared.runningApplications {
                runningAppsByPID[app.processIdentifier] = app
            }
        } else {
            DispatchQueue.main.sync {
                for app in NSWorkspace.shared.runningApplications {
                    runningAppsByPID[app.processIdentifier] = app
                }
            }
        }

        // Run /bin/ps to see ALL processes (including _windowserver, _coreaudiod, root)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-Ao", "pid=,ppid=,uid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return ([], [], 0)
        }
        let rawData = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard let text = String(data: rawData, encoding: .utf8) else {
            return ([], [], 0)
        }

        var nextIO: [Int32: PrevProcIO] = [:]
        var rawItems: [(entry: ProcessEntry, rootAppBundlePath: String?)] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        rawItems.reserveCapacity(lines.count)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            // Parse 5 numeric columns + remaining command path
            var idx = trimmed.startIndex
            func nextToken() -> Substring? {
                while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                    idx = trimmed.index(after: idx)
                }
                guard idx < trimmed.endIndex else { return nil }
                let start = idx
                while idx < trimmed.endIndex && !trimmed[idx].isWhitespace {
                    idx = trimmed.index(after: idx)
                }
                return trimmed[start..<idx]
            }

            guard let pidTok = nextToken(), let pid = Int32(pidTok), pid > 0,
                  let ppidTok = nextToken(), let ppid = Int32(ppidTok),
                  let uidTok = nextToken(), let uid = UInt32(uidTok),
                  let cpuTok = nextToken(),
                  let rssTok = nextToken(), let rssKB = UInt64(rssTok) else {
                continue
            }

            while idx < trimmed.endIndex && trimmed[idx].isWhitespace {
                idx = trimmed.index(after: idx)
            }
            let commPath = String(trimmed[idx...])
            if commPath.isEmpty { continue }

            let cpuVal = Double(cpuTok.replacingOccurrences(of: ",", with: ".")) ?? 0
            var memBytes = rssKB * 1024
            var diskRate = 0.0
            var wakeupRate = 0.0

            // Enrich accessible processes with exact rusage_info_v4 (phys_footprint + disk R/W + wakeups)
            var ri = rusage_info_v4()
            let rusageRC = withUnsafeMutablePointer(to: &ri) { ptr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutablePointer<rusage_info_t?>(OpaquePointer(ptr)))
            }
            if rusageRC == 0 {
                if ri.ri_phys_footprint > 0 {
                    memBytes = ri.ri_phys_footprint
                }
                let totalDisk = ri.ri_diskio_bytesread &+ ri.ri_diskio_byteswritten
                let totalWake = ri.ri_pkg_idle_wkups &+ ri.ri_interrupt_wkups
                if let prev = prevIO[pid] {
                    let dt = max(0.1, now.timeIntervalSince(prev.timestamp))
                    if totalDisk >= prev.diskBytes {
                        diskRate = Double(totalDisk - prev.diskBytes) / dt
                    }
                    if totalWake >= prev.wakeups {
                        wakeupRate = Double(totalWake - prev.wakeups) / dt
                    }
                }
                nextIO[pid] = PrevProcIO(diskBytes: totalDisk, wakeups: totalWake, timestamp: now)
            }

            // Detect outermost `.app` bundle path if commPath is inside an application bundle
            // e.g. /Applications/WeChat.app/Contents/Frameworks/.../WeChat Helper.app/... -> /Applications/WeChat.app
            let rootAppBundle: String? = {
                if let range = commPath.range(of: ".app/") {
                    return String(commPath[..<range.upperBound].dropLast())
                } else if commPath.hasSuffix(".app") {
                    return commPath
                }
                return nil
            }()

            let runApp = runningAppsByPID[pid]
            let baseExecName = (commPath as NSString).lastPathComponent
            let displayName: String = {
                if let loc = runApp?.localizedName, !loc.isEmpty {
                    return loc
                }
                return baseExecName
            }()

            let icon = resolveIcon(forPID: pid, runApp: runApp, rootAppBundle: rootAppBundle, commPath: commPath)
            let energy = cpuVal + min(25.0, wakeupRate * 0.04) + min(15.0, diskRate / (1024 * 1024) * 0.5)

            let entry = ProcessEntry(
                id: "pid:\(pid)",
                pid: pid,
                ppid: ppid,
                name: displayName,
                subtitle: "PID \(pid)",
                icon: icon,
                cpuPercent: cpuVal,
                memoryBytes: memBytes,
                diskBytesPerSec: diskRate,
                energyScore: energy,
                isUserOwned: uid == currentUID
            )
            rawItems.append((entry, rootAppBundle))
        }

        prevIO = nextIO
        let flatList = rawItems.map(\.entry)

        // Build App-Grouped list (collapsing Helper/Renderer child processes into their root .app bundle)
        var bundleBuckets: [String: [ProcessEntry]] = [:]
        var standaloneEntries: [ProcessEntry] = []

        for (entry, rootBundle) in rawItems {
            if let bundle = rootBundle {
                bundleBuckets[bundle, default: []].append(entry)
            } else {
                standaloneEntries.append(entry)
            }
        }

        var groupedList: [ProcessEntry] = standaloneEntries
        for (bundlePath, members) in bundleBuckets {
            if members.count == 1 {
                let single = members[0]
                let title = resolveBundleTitle(bundlePath: bundlePath) ?? single.name
                groupedList.append(ProcessEntry(
                    id: "app:\(bundlePath)",
                    pid: single.pid,
                    ppid: single.ppid,
                    name: title,
                    subtitle: "PID \(single.pid)",
                    icon: resolveBundleIcon(bundlePath: bundlePath) ?? single.icon,
                    cpuPercent: single.cpuPercent,
                    memoryBytes: single.memoryBytes,
                    diskBytesPerSec: single.diskBytesPerSec,
                    energyScore: single.energyScore,
                    isUserOwned: single.isUserOwned,
                    children: []
                ))
            } else {
                let sortedMembers = members.sorted { $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.memoryBytes > $1.memoryBytes }
                // Pick the root/main app PID (usually lowest PID or non-Helper name)
                let mainMember = members.min(by: { a, b in
                    let aHelper = a.name.contains("Helper") || a.name.contains("Renderer")
                    let bHelper = b.name.contains("Helper") || b.name.contains("Renderer")
                    if aHelper != bHelper { return !aHelper }
                    return a.pid < b.pid
                }) ?? sortedMembers[0]

                let title = resolveBundleTitle(bundlePath: bundlePath) ?? mainMember.name
                let totalCPU = members.map(\.cpuPercent).reduce(0, +)
                let totalMem = members.map(\.memoryBytes).reduce(0, +)
                let totalDisk = members.map(\.diskBytesPerSec).reduce(0, +)
                let totalEnergy = members.map(\.energyScore).reduce(0, +)

                groupedList.append(ProcessEntry(
                    id: "app:\(bundlePath)",
                    pid: mainMember.pid,
                    ppid: mainMember.ppid,
                    name: title,
                    subtitle: "\(members.count) 个关联进程 · 主 PID \(mainMember.pid)",
                    icon: resolveBundleIcon(bundlePath: bundlePath) ?? mainMember.icon,
                    cpuPercent: totalCPU,
                    memoryBytes: totalMem,
                    diskBytesPerSec: totalDisk,
                    energyScore: totalEnergy,
                    isUserOwned: mainMember.isUserOwned,
                    children: sortedMembers
                ))
            }
        }

        return (groupedList, flatList, flatList.count)
    }

    private func resolveBundleTitle(bundlePath: String) -> String? {
        if let cached = appBundleTitleCache[bundlePath] { return cached }
        let fallback = ((bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
        if let bundle = Bundle(path: bundlePath) {
            let name = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle.infoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle.localizedInfoDictionary?["CFBundleName"] as? String)
                ?? (bundle.infoDictionary?["CFBundleName"] as? String)
                ?? fallback
            appBundleTitleCache[bundlePath] = name
            return name
        }
        appBundleTitleCache[bundlePath] = fallback
        return fallback
    }

    private func resolveBundleIcon(bundlePath: String) -> NSImage? {
        if let cached = iconCache[bundlePath] { return cached }
        guard FileManager.default.fileExists(atPath: bundlePath) else { return nil }
        let img: NSImage
        if Thread.isMainThread {
            img = NSWorkspace.shared.icon(forFile: bundlePath)
        } else {
            img = DispatchQueue.main.sync { NSWorkspace.shared.icon(forFile: bundlePath) }
        }
        img.size = NSSize(width: 18, height: 18)
        iconCache[bundlePath] = img
        return img
    }

    private func resolveIcon(forPID pid: Int32, runApp: NSRunningApplication?, rootAppBundle: String?, commPath: String) -> NSImage? {
        if let appIcon = runApp?.icon {
            return appIcon
        }
        if let rootAppBundle, let bIcon = resolveBundleIcon(bundlePath: rootAppBundle) {
            return bIcon
        }
        if let cached = iconCache[commPath] {
            return cached
        }
        if commPath.hasPrefix("/") && FileManager.default.fileExists(atPath: commPath) {
            let img: NSImage
            if Thread.isMainThread {
                img = NSWorkspace.shared.icon(forFile: commPath)
            } else {
                img = DispatchQueue.main.sync { NSWorkspace.shared.icon(forFile: commPath) }
            }
            img.size = NSSize(width: 18, height: 18)
            iconCache[commPath] = img
            return img
        }
        return genericExecIcon
    }

    /// Terminates a user-owned process cleanly (SIGTERM) or forcefully (SIGKILL).
    @discardableResult
    static func terminateProcess(pid: Int32, force: Bool) -> Bool {
        guard pid > 1 else { return false }
        if !force, let app = NSRunningApplication(processIdentifier: pid) {
            if app.terminate() { return true }
        }
        return kill(pid, force ? SIGKILL : SIGTERM) == 0
    }
}
