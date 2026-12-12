import AppKit
import SwiftUI
import Combine

/// Borderless-looking native NSPanel that supports full 8-edge/corner mouse resizing, dragging, and Esc dismissal.
private final class ResizableTelemetryPanel: NSPanel {
    var onClosePanel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        onClosePanel?()
    }
}

/// Ultra-compact native macOS Menu Bar controller showing narrow CPU & GPU bars only,
/// backed by a freely resizable & movable telemetry panel.
final class MenuBarController: NSObject, NSWindowDelegate {
    private let telemetry: TelemetryManager
    private let settings = PulseSettings.shared
    private let panel: ResizableTelemetryPanel
    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()
    private var globalClickMonitor: Any?
    private var hasPositionedOnce = false
    private var lastRenderedKey: String = ""

    private let defaultWidth: CGFloat = 780
    private let defaultHeight: CGFloat = 550

    init(telemetry: TelemetryManager, rootPopoverView: AnyView) {
        self.telemetry = telemetry

        let savedW = CGFloat(UserDefaults.standard.double(forKey: "v2_panelWidth"))
        let savedH = CGFloat(UserDefaults.standard.double(forKey: "v2_panelHeight"))
        let initW = savedW >= 660 ? savedW : 780
        let initH = savedH >= 480 ? savedH : 550

        let p = ResizableTelemetryPanel(
            contentRect: NSRect(x: 0, y: 0, width: initW, height: initH),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.appearance = NSAppearance(named: .aqua)
        p.backgroundColor = NSColor(calibratedRed: 0.953, green: 0.957, blue: 0.965, alpha: 1.0)
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.minSize = NSSize(width: 660, height: 480)
        p.maxSize = NSSize(width: 1920, height: 1400)

        let hosting = NSHostingController(rootView: rootPopoverView)
        hosting.sizingOptions = []
        p.contentViewController = hosting
        p.setContentSize(NSSize(width: initW, height: initH))

        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true

        self.panel = p
        super.init()
        self.panel.delegate = self
        self.panel.onClosePanel = { [weak self] in
            self?.telemetry.setPanelVisible(false)
        }
        updateUIScale(for: NSSize(width: initW, height: initH))

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.target = self
            btn.action = #selector(handleStatusBarClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.imagePosition = .imageOnly
        }
        self.statusItem = item

        telemetry.onUpdate = { [weak self] snap in
            self?.renderBarValues(cpuPct: snap.cpuTotalUsage, gpuPct: snap.gpu.deviceUtilization, coreUsages: snap.cores.map(\.totalUsage))
        }

        telemetry.onLightMenuBarUpdate = { [weak self] cpuPct, gpuPct, coreUsages in
            self?.renderBarValues(cpuPct: cpuPct, gpuPct: gpuPct, coreUsages: coreUsages)
        }

        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.lastRenderedKey = ""
                    let s = self.telemetry.snapshot
                    self.renderBarValues(cpuPct: s.cpuTotalUsage, gpuPct: s.gpu.deviceUtilization, coreUsages: s.cores.map(\.totalUsage))
                }
            }
            .store(in: &cancellables)

        renderBarValues(cpuPct: 0, gpuPct: 0, coreUsages: [])

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, !self.settings.isWindowPinned else { return }
            let mouseLoc = NSEvent.mouseLocation
            if let btn = self.statusItem.button, let btnWin = btn.window {
                let btnRect = btnWin.convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -6, dy: -6)
                if btnRect.contains(mouseLoc) { return }
            }
            if !self.panel.frame.contains(mouseLoc) {
                self.panel.orderOut(nil)
            }
        }
    }

    deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
    }

    private func updateUIScale(for size: NSSize) {
        let wScale = size.width / 760.0
        let hScale = size.height / 540.0
        let computed = min(1.85, max(0.90, min(wScale, hScale * 1.06)))
        if abs(settings.uiScale - computed) > 0.01 {
            settings.uiScale = computed
        }
    }

    func windowDidResize(_ notification: Notification) {
        let sz = panel.frame.size
        UserDefaults.standard.set(Double(sz.width), forKey: "v2_panelWidth")
        UserDefaults.standard.set(Double(sz.height), forKey: "v2_panelHeight")
        updateUIScale(for: sz)
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePanel(anchor: sender)
            return
        }
        let isRightClick = (event.type == .rightMouseUp)
            || (event.type == .rightMouseDown)
            || event.modifierFlags.contains(.control)

        if isRightClick {
            if panel.isVisible && !settings.isWindowPinned {
                panel.orderOut(nil)
            }
            let menu = NSMenu()
            let openDashItem = NSMenuItem(title: "打开性能监控面板", action: #selector(openFromMenu), keyEquivalent: "")
            openDashItem.target = self
            menu.addItem(openDashItem)

            let openProcItem = NSMenuItem(title: "打开「应用与进程」列表...", action: #selector(openProcessesTab), keyEquivalent: "")
            openProcItem.target = self
            menu.addItem(openProcItem)

            // Live Top 5 Resource-Consuming Apps/Processes right in the menu
            let topProcs = telemetry.quickTopProcessesForMenu(limit: 5)
            if !topProcs.isEmpty {
                menu.addItem(.separator())
                let headerItem = NSMenuItem(title: "当前高占用应用 / 进程 Top 5：", action: nil, keyEquivalent: "")
                headerItem.isEnabled = false
                menu.addItem(headerItem)

                for proc in topProcs {
                    let memMB = Double(proc.memoryBytes) / (1024.0 * 1024.0)
                    let memText = memMB >= 1024 ? String(format: "%.1f GB", memMB / 1024.0) : String(format: "%.0f MB", memMB)
                    let title = String(format: "%@  —  CPU %.1f%% · 内存 %@", proc.name, proc.cpuPercent, memText)
                    let pItem = NSMenuItem(title: title, action: #selector(openProcessesTab), keyEquivalent: "")
                    pItem.target = self
                    if let icon = proc.icon?.copy() as? NSImage {
                        icon.size = NSSize(width: 16, height: 16)
                        pItem.image = icon
                    }
                    menu.addItem(pItem)
                }
            }

            menu.addItem(.separator())
            let resetItem = NSMenuItem(title: "重置默认窗口大小", action: #selector(resetWindowSize), keyEquivalent: "")
            resetItem.target = self
            menu.addItem(resetItem)
            menu.addItem(.separator())
            for mode in MenuBarMode.allCases {
                let item = NSMenuItem(title: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = mode.rawValue
                item.state = (settings.menuBarMode == mode) ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let quitItem = NSMenuItem(title: "退出", action: #selector(quitApp), keyEquivalent: "q")
            quitItem.target = self
            menu.addItem(quitItem)

            // Use native NSStatusItem menu popup so it anchors cleanly under the status bar icon on any display
            statusItem.menu = menu
            sender.performClick(nil)
            DispatchQueue.main.async { [weak self] in
                self?.statusItem.menu = nil
            }
        } else {
            togglePanel(anchor: sender)
        }
    }

    @objc private func openFromMenu() {
        if let btn = statusItem.button {
            togglePanel(anchor: btn)
        }
    }

    @objc private func openProcessesTab() {
        telemetry.requestedNavigationSection = "processes"
        if !panel.isVisible, let btn = statusItem.button {
            togglePanel(anchor: btn)
        } else {
            telemetry.setPanelVisible(true)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
        }
    }

    @objc private func resetWindowSize() {
        var f = panel.frame
        let topY = f.maxY
        f.size = NSSize(width: defaultWidth, height: defaultHeight)
        f.origin.y = topY - defaultHeight
        panel.setFrame(f, display: true, animate: true)
        UserDefaults.standard.set(Double(defaultWidth), forKey: "v2_panelWidth")
        UserDefaults.standard.set(Double(defaultHeight), forKey: "v2_panelHeight")
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let mode = MenuBarMode(rawValue: raw) {
            settings.menuBarMode = mode
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    func showPanelFromReopen() {
        if let btn = statusItem.button {
            if !panel.isVisible {
                togglePanel(anchor: btn)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func togglePanel(anchor: NSStatusBarButton) {
        if panel.isVisible {
            panel.orderOut(nil)
            return
        }

        // Position neatly beneath the clicked status bar button (unless pinned and already placed by user)
        if !settings.isWindowPinned || !hasPositionedOnce {
            if let btnWin = anchor.window {
                let btnFrameInScreen = btnWin.convertToScreen(anchor.convert(anchor.bounds, to: nil))
                let screenFrame = (btnWin.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let w = panel.frame.width
                let h = panel.frame.height

                var x = round(btnFrameInScreen.midX - w * 0.5)
                x = max(screenFrame.minX + 8, min(x, screenFrame.maxX - w - 8))
                var y = round(btnFrameInScreen.minY - h - 6)
                y = max(screenFrame.minY + 8, y)

                panel.setFrameOrigin(NSPoint(x: x, y: y))
            } else if let screenFrame = NSScreen.main?.visibleFrame {
                let x = round(screenFrame.midX - panel.frame.width * 0.5)
                let y = round(screenFrame.maxY - panel.frame.height - 12)
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            }
            hasPositionedOnce = true
        }

        telemetry.setPanelVisible(true)
        panel.orderFrontRegardless()
    }

    // MARK: - Native Monochrome Retina Bar Renderers

    private func renderBarValues(cpuPct: Double, gpuPct: Double, coreUsages: [Double]) {
        guard let btn = statusItem.button else { return }
        let cClamped = min(100, max(0, cpuPct))
        let gClamped = min(100, max(0, gpuPct))
        let h = btn.bounds.height >= 22 ? min(25, btn.bounds.height) : 23

        // Quantize to 1% so identical idle frames skip bitmap allocation completely
        let mode = settings.menuBarMode
        let cacheKey: String
        if mode == .miniCoreStrip {
            let cs = coreUsages.map { String(Int(($0 / 4.0).rounded())) }.joined(separator: ",")
            cacheKey = "\(mode.rawValue)|\(Int(h))|\(Int(gClamped.rounded()))|\(cs)"
        } else {
            cacheKey = "\(mode.rawValue)|\(Int(h))|\(Int(cClamped.rounded()))|\(Int(gClamped.rounded()))"
        }
        if cacheKey == lastRenderedKey && btn.image != nil {
            return
        }
        lastRenderedKey = cacheKey

        switch mode {
        case .slimBars:
            btn.image = drawSlimDualBarsWithBottomCG(cpuPct: cClamped, gpuPct: gClamped, height: h)
        case .slimBarsNoText:
            btn.image = drawSlimDualBarsPlain(cpuPct: cClamped, gpuPct: gClamped, height: h)
        case .slimBarsPercent:
            btn.image = drawSlimBarsWithPercent(cpuPct: cClamped, gpuPct: gClamped, height: h)
        case .miniCoreStrip:
            btn.image = drawMiniCoreAndGPUBars(coreUsages: coreUsages, gpuPct: gClamped, height: h)
        }
    }

    /// Solid-track borderless vertical bars (screenshot style) with crisp C and G centered underneath.
    private func drawSlimDualBarsWithBottomCG(cpuPct: Double, gpuPct: Double, height: CGFloat) -> NSImage {
        let barW: CGFloat = 5.8
        let gap: CGFloat = 3.4
        let padX: CGFloat = 2.5
        let totalW = ceil(padX * 2 + barW * 2 + gap) // ~20pt
        let size = NSSize(width: totalW, height: height)

        let img = NSImage(size: size, flipped: false) { _ in
            let labelFont = NSFont.systemFont(ofSize: 6.6, weight: .bold)
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: labelFont,
                .foregroundColor: NSColor.black.withAlphaComponent(0.90)
            ]

            let barY: CGFloat = 6.8
            let barH: CGFloat = max(14.5, height - barY - 1.0)
            let radius: CGFloat = 1.5

            func drawColumn(x: CGFloat, pct: Double, tag: String) {
                let r = NSRect(x: x, y: barY, width: barW, height: barH)
                NSColor.black.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()

                let h = max(2.2, r.height * CGFloat(min(1.0, max(0, pct / 100.0))))
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: barY, width: barW, height: h), xRadius: radius, yRadius: radius).fill()

                let tSize = (tag as NSString).size(withAttributes: labelAttrs)
                let tx = x + (barW - tSize.width) * 0.5
                (tag as NSString).draw(at: NSPoint(x: tx, y: -0.6), withAttributes: labelAttrs)
            }

            drawColumn(x: padX, pct: cpuPct, tag: "C")
            drawColumn(x: padX + barW + gap, pct: gpuPct, tag: "G")
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Solid-track borderless bars without any letters.
    private func drawSlimDualBarsPlain(cpuPct: Double, gpuPct: Double, height: CGFloat) -> NSImage {
        let barW: CGFloat = 5.2
        let gap: CGFloat = 2.6
        let padX: CGFloat = 2.5
        let totalW = ceil(padX * 2 + barW * 2 + gap)
        let size = NSSize(width: totalW, height: height)

        let img = NSImage(size: size, flipped: false) { _ in
            let barY: CGFloat = 2.8
            let barH: CGFloat = height - 5.6
            let radius: CGFloat = 1.5

            func drawSolidTrackBar(x: CGFloat, pct: Double) {
                let r = NSRect(x: x, y: barY, width: barW, height: barH)
                NSColor.black.withAlphaComponent(0.25).setFill()
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()

                let h = max(2.2, r.height * CGFloat(min(1.0, max(0, pct / 100.0))))
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: barY, width: barW, height: h), xRadius: radius, yRadius: radius).fill()
            }

            drawSolidTrackBar(x: padX, pct: cpuPct)
            drawSolidTrackBar(x: padX + barW + gap, pct: gpuPct)
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Narrow dual bars + compact stacked percentages with locked fixed width & right-aligned tabular digits.
    private func drawSlimBarsWithPercent(cpuPct: Double, gpuPct: Double, height: CGFloat) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let cpuVal = "\(Int(cpuPct.rounded()))%"
        let gpuVal = "\(Int(gpuPct.rounded()))%"

        // Fixed canvas width accommodating up to "100%" so 1-digit / 2-digit / 3-digit transitions never shift
        let labelX: CGFloat = 15.0
        let maxLabelW = ("G" as NSString).size(withAttributes: attrs).width
        let maxValueW = ("100%" as NSString).size(withAttributes: attrs).width
        let rightEdgeX = ceil(labelX + maxLabelW + 1.8 + maxValueW)
        let totalW = rightEdgeX + 2.0
        let size = NSSize(width: totalW, height: height)

        let img = NSImage(size: size, flipped: false) { _ in
            let barH = height - 6.0
            func drawSlim(x: CGFloat, pct: Double) {
                let r = NSRect(x: x, y: 3.0, width: 4.5, height: barH)
                NSColor.black.withAlphaComponent(0.24).setFill()
                NSBezierPath(roundedRect: r, xRadius: 1.2, yRadius: 1.2).fill()

                let h = max(1.8, r.height * CGFloat(min(1.0, max(0, pct / 100.0))))
                NSColor.black.setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 3.0, width: 4.5, height: h), xRadius: 1.2, yRadius: 1.2).fill()
            }

            drawSlim(x: 2.2, pct: cpuPct)
            drawSlim(x: 8.4, pct: gpuPct)

            let topY = height * 0.48
            let botY: CGFloat = 1.0
            ("C" as NSString).draw(at: NSPoint(x: labelX, y: topY), withAttributes: attrs)
            ("G" as NSString).draw(at: NSPoint(x: labelX, y: botY), withAttributes: attrs)

            let cpuW = (cpuVal as NSString).size(withAttributes: attrs).width
            let gpuW = (gpuVal as NSString).size(withAttributes: attrs).width
            (cpuVal as NSString).draw(at: NSPoint(x: rightEdgeX - cpuW, y: topY), withAttributes: attrs)
            (gpuVal as NSString).draw(at: NSPoint(x: rightEdgeX - gpuW, y: botY), withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Slim per-core vertical equalizer + GPU vertical bar.
    private func drawMiniCoreAndGPUBars(coreUsages: [Double], gpuPct: Double, height: CGFloat) -> NSImage {
        let hwCores = telemetry.snapshot.totalCores > 0 ? telemetry.snapshot.totalCores : ProcessInfo.processInfo.activeProcessorCount
        let count = max(4, coreUsages.isEmpty ? hwCores : coreUsages.count)
        let step: CGFloat = 2.4
        let cpuWidth = CGFloat(count) * step
        let totalW = cpuWidth + 13.0
        let size = NSSize(width: totalW, height: height)

        let img = NSImage(size: size, flipped: false) { _ in
            let baseY: CGFloat = 3.5
            let maxH: CGFloat = height - 7.0

            for i in 0..<count {
                let x = 2.0 + CGFloat(i) * step
                NSColor.black.withAlphaComponent(0.20).setFill()
                NSRect(x: x, y: baseY, width: 1.5, height: maxH).fill()

                let pct = i < coreUsages.count ? coreUsages[i] : 0
                let h = max(1.5, maxH * CGFloat(min(1.0, max(0, pct / 100.0))))
                NSColor.black.setFill()
                NSRect(x: x, y: baseY, width: 1.5, height: h).fill()
            }

            let divX = 2.0 + cpuWidth + 2.0
            NSColor.black.withAlphaComponent(0.32).setFill()
            NSRect(x: divX, y: baseY, width: 1.0, height: maxH).fill()

            let gx = divX + 3.0
            NSColor.black.withAlphaComponent(0.24).setFill()
            NSBezierPath(roundedRect: NSRect(x: gx, y: baseY, width: 5.0, height: maxH), xRadius: 1.2, yRadius: 1.2).fill()
            let gh = max(1.6, maxH * CGFloat(min(1.0, max(0, gpuPct / 100.0))))
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: gx, y: baseY, width: 5.0, height: gh), xRadius: 1.2, yRadius: 1.2).fill()
            return true
        }
        img.isTemplate = true
        return img
    }
}
