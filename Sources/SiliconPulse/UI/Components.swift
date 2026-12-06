import SwiftUI

// MARK: - Dynamic Window UI Scale Environment

private struct UIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

// MARK: - Clean Windows Task Manager Performance Palette (Light Native)

enum WinPerfPalette {
    static let sidebarBg = Color(red: 0.953, green: 0.957, blue: 0.965)      // #F3F4F6
    static let sidebarHover = Color.black.opacity(0.045)
    static let sidebarSelected = Color(red: 0.898, green: 0.937, blue: 0.976) // Soft Windows selection tint
    static let paneBg = Color.white
    static let divider = Color(red: 0.86, green: 0.88, blue: 0.90)

    static let textPrimary = Color(red: 0.08, green: 0.10, blue: 0.13)
    static let textSecondary = Color(red: 0.40, green: 0.44, blue: 0.49)
    static let textMuted = Color(red: 0.55, green: 0.58, blue: 0.63)

    // Classic Task Manager domain colors (restrained, single-hue per subsystem)
    static let cpuSuper = Color(red: 0.00, green: 0.37, blue: 0.72)          // #005EB8 Deep Blue for Super cores
    static let cpuPerf = Color(red: 0.07, green: 0.49, blue: 0.73)           // #117DBB Classic CPU Cerulean
    static let gpu = Color(red: 0.16, green: 0.42, blue: 0.72)               // #296BB8 GPU Blue
    static let memory = Color(red: 0.54, green: 0.22, blue: 0.62)            // #8B389E Classic Memory Plum
    static let power = Color(red: 0.76, green: 0.41, blue: 0.04)             // #C2690A Amber-Ochre
    static let thermal = Color(red: 0.06, green: 0.47, blue: 0.44)           // #0F7870 Slate Teal
    static let disk = Color(red: 0.30, green: 0.63, blue: 0.06)              // #4DA10F Classic Disk Green
    static let network = Color(red: 0.65, green: 0.33, blue: 0.05)           // #A6540D Classic Network Brown-Orange
}

// MARK: - Windows Task Manager Style Oscilloscope Graph

private struct OscilloscopeGridShape: Shape {
    let hDiv: Int
    let vDiv: Int

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if hDiv > 1 {
            for r in 1..<hDiv {
                let y = rect.height * CGFloat(r) / CGFloat(hDiv)
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: rect.width, y: y))
            }
        }
        if vDiv > 1 {
            for c in 1..<vDiv {
                let x = rect.width * CGFloat(c) / CGFloat(vDiv)
                p.move(to: CGPoint(x: x, y: 0))
                p.addLine(to: CGPoint(x: x, y: rect.height))
            }
        }
        return p
    }
}

private struct OscilloscopeWaveShape: Shape {
    let values: [Double]
    let maxVal: Double
    let closedArea: Bool

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let count = values.count
        guard count > 1, rect.width > 1, rect.height > 1 else { return p }
        let denom = max(maxVal, 0.001)

        for i in 0..<count {
            let x = rect.width * CGFloat(i) / CGFloat(count - 1)
            let y = rect.height * (1.0 - CGFloat(min(1.0, max(0, values[i] / denom))))
            if i == 0 {
                if closedArea {
                    p.move(to: CGPoint(x: x, y: rect.height))
                    p.addLine(to: CGPoint(x: x, y: y))
                } else {
                    p.move(to: CGPoint(x: x, y: y))
                }
            } else {
                p.addLine(to: CGPoint(x: x, y: y))
            }
        }
        if closedArea {
            p.addLine(to: CGPoint(x: rect.width, y: rect.height))
            p.closeSubpath()
        }
        return p
    }
}

struct OscilloscopeChart: View {
    let data: [Double]
    var secondaryData: [Double]? = nil
    let color: Color
    var fixedMax: Double? = nil
    var horizontalDivisions: Int = 4
    var verticalDivisions: Int = 6
    var showGrid: Bool = true
    var lineWidth: CGFloat = 1.25

    var body: some View {
        let rawMax = max(data.max() ?? 0, secondaryData?.max() ?? 0)
        let maxVal = max(fixedMax ?? (rawMax > 0 ? rawMax * 1.15 : 1.0), 0.001)

        ZStack {
            Color.white

            if showGrid {
                OscilloscopeGridShape(hDiv: horizontalDivisions, vDiv: verticalDivisions)
                    .stroke(color.opacity(0.15), lineWidth: 0.7)
            }

            OscilloscopeWaveShape(values: data, maxVal: maxVal, closedArea: true)
                .fill(color.opacity(0.13))

            OscilloscopeWaveShape(values: data, maxVal: maxVal, closedArea: false)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))

            if let sec = secondaryData {
                OscilloscopeWaveShape(values: sec, maxVal: maxVal, closedArea: false)
                    .stroke(color.opacity(0.65), style: StrokeStyle(lineWidth: lineWidth, dash: [3, 2]))
            }
        }
        .border(color.opacity(0.58), width: 1.0)
    }
}

// MARK: - Logical Processor Cell (Windows Task Manager Per-Core Graph Box)

struct LogicalCoreGraphCell: View {
    @Environment(\.uiScale) private var s
    let core: CoreMetrics
    let history: [Double]
    var cellHeight: CGFloat = 68

    var body: some View {
        let color = core.tier == .superCore ? WinPerfPalette.cpuSuper : WinPerfPalette.cpuPerf
        ZStack {
            OscilloscopeChart(
                data: history,
                color: color,
                fixedMax: 100,
                horizontalDivisions: 3,
                verticalDivisions: 4,
                showGrid: true,
                lineWidth: 1.15 * min(1.4, s)
            )

            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    Text(core.label)
                        .font(.system(size: 9.5 * s, weight: .semibold))
                        .foregroundStyle(color)
                    Spacer(minLength: 2)
                    Text(String(format: "%.0f%%", core.totalUsage))
                        .font(.system(size: 9.5 * s, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textPrimary)
                }
                .padding(.horizontal, 4 * s)
                .padding(.top, 2.5 * s)

                Spacer()

                HStack(spacing: 2) {
                    Text(core.frequencyMHz > 1 ? String(format: "%.2fG", core.frequencyMHz / 1000.0) : "空闲")
                    Spacer(minLength: 1)
                    Text(String(format: "%.1fW", core.powerWatts))
                }
                .font(.system(size: 8.5 * s, weight: .regular).monospacedDigit())
                .foregroundStyle(WinPerfPalette.textSecondary)
                .padding(.horizontal, 4 * s)
                .padding(.bottom, 2.5 * s)
                .background(Color.white.opacity(0.72))
            }
        }
        .frame(height: max(54, cellHeight))
    }
}

// MARK: - Windows Task Manager Bottom Metric Block

struct BigStatItem: View {
    @Environment(\.uiScale) private var s
    let label: String
    let value: String
    var subValue: String? = nil
    var accentBarColor: Color? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 6 * s) {
            if let bar = accentBarColor {
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar)
                    .frame(width: max(2.5, 2.5 * s), height: 32 * s)
                    .padding(.top, 2 * s)
            }
            VStack(alignment: .leading, spacing: 1.5 * s) {
                Text(label)
                    .font(.system(size: 11 * s, weight: .regular))
                    .foregroundStyle(WinPerfPalette.textSecondary)
                Text(value)
                    .font(.system(size: 17 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WinPerfPalette.textPrimary)
                if let subValue {
                    Text(subValue)
                        .font(.system(size: 10.5 * s, weight: .regular).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textMuted)
                }
            }
        }
    }
}

struct SpecKVRow: View {
    @Environment(\.uiScale) private var s
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8 * s) {
            Text(key)
                .font(.system(size: 11.5 * s))
                .foregroundStyle(WinPerfPalette.textSecondary)
                .frame(width: 96 * s, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5 * s, weight: .medium).monospacedDigit())
                .foregroundStyle(WinPerfPalette.textPrimary)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Left Sidebar Thumbnail Item

struct SidebarPerfRow: View {
    @Environment(\.uiScale) private var s
    let title: String
    let line1: String
    let line2: String
    let history: [Double]
    var fixedMax: Double? = 100
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8 * s) {
                // Left selection indicator bar
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isSelected ? color : Color.clear)
                    .frame(width: max(3, 3 * s), height: 36 * s)

                // Mini live thumbnail graph (scales with window)
                OscilloscopeChart(
                    data: history,
                    color: color,
                    fixedMax: fixedMax,
                    horizontalDivisions: 2,
                    verticalDivisions: 3,
                    showGrid: false,
                    lineWidth: max(1.0, 1.0 * s)
                )
                .frame(width: 46 * s, height: 34 * s)

                VStack(alignment: .leading, spacing: 1.8 * s) {
                    Text(title)
                        .font(.system(size: 12.2 * s, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(WinPerfPalette.textPrimary)
                        .lineLimit(1)
                    Text(line1)
                        .font(.system(size: 10.6 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textSecondary)
                        .lineLimit(1)
                    Text(line2)
                        .font(.system(size: 10.0 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4.8 * s)
            .padding(.trailing, 8 * s)
            .padding(.leading, 4 * s)
            .background(
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(isSelected ? WinPerfPalette.sidebarSelected : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SidebarIconRow: View {
    @Environment(\.uiScale) private var s
    let title: String
    let line1: String
    let line2: String
    let systemIcon: String
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8 * s) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isSelected ? color : Color.clear)
                    .frame(width: max(3, 3 * s), height: 36 * s)

                ZStack {
                    Rectangle()
                        .fill(Color.white)
                    Rectangle()
                        .strokeBorder(color.opacity(0.55), lineWidth: 1.0)
                    Image(systemName: systemIcon)
                        .font(.system(size: 15 * s, weight: .medium))
                        .foregroundStyle(color)
                }
                .frame(width: 46 * s, height: 34 * s)

                VStack(alignment: .leading, spacing: 1.8 * s) {
                    Text(title)
                        .font(.system(size: 12.2 * s, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(WinPerfPalette.textPrimary)
                        .lineLimit(1)
                    Text(line1)
                        .font(.system(size: 10.6 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textSecondary)
                        .lineLimit(1)
                    Text(line2)
                        .font(.system(size: 10.0 * s).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4.8 * s)
            .padding(.trailing, 8 * s)
            .padding(.leading, 4 * s)
            .background(
                RoundedRectangle(cornerRadius: 5 * s, style: .continuous)
                    .fill(isSelected ? WinPerfPalette.sidebarSelected : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - PowerLens-Style Sankey Power Flow Diagram & Breakdown List

struct PowerSankeyBranch: Identifiable {
    let id: String
    let label: String
    let watts: Double
    let iconName: String
    let color: Color
}

struct PowerFlowSankeyView: View {
    @Environment(\.uiScale) private var s
    let totalSupplyWatts: Double
    let isPluggedIn: Bool
    let sourceLabel: String
    let branches: [PowerSankeyBranch]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            let srcX: CGFloat = 16 * s
            let srcW: CGFloat = 48 * s
            let srcH: CGFloat = min(max(92, h * 0.56), 220)
            let srcY = (h - srcH) * 0.5

            let hubW: CGFloat = 58 * s
            let hubH: CGFloat = min(max(108, h * 0.66), 250)
            let hubX = w * 0.40
            let hubY = (h - hubH) * 0.5

            let dstW: CGFloat = 44 * s
            let dstH: CGFloat = 42 * s
            let dstX = w - dstW - 16 * s

            let sourceColor = isPluggedIn
                ? Color(red: 0.06, green: 0.56, blue: 0.44)
                : Color(red: 0.10, green: 0.58, blue: 0.48)

            // Precompute vertical spans on Center Hub right edge & Right Node Y positions
            let n = max(1, branches.count)
            let sumW = max(0.1, branches.map { max(0, $0.watts) }.reduce(0, +))
            let hubSpanTotal: CGFloat = hubH * 0.78
            let hubGap: CGFloat = 4.0
            let rawHeights: [CGFloat] = branches.map { b in
                let share = CGFloat(max(0, b.watts) / sumW)
                return max(10.0, share * (hubSpanTotal - CGFloat(n - 1) * hubGap))
            }
            let rawSum = rawHeights.reduce(0, +) + CGFloat(n - 1) * hubGap
            let scale = rawSum > 0 ? min(1.0, hubSpanTotal / rawSum) : 1.0
            let startHeights = rawHeights.map { max(8.0, $0 * scale) }
            let actualSpan = startHeights.reduce(0, +) + CGFloat(n - 1) * hubGap

            let marginPad: CGFloat = max(28, h * 0.17)
            let stepY = n > 1 ? (h - marginPad * 2) / CGFloat(n - 1) : 0

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(red: 0.973, green: 0.978, blue: 0.986))
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(WinPerfPalette.divider, lineWidth: 1)

                // 1. Left Source -> Center Hub Band
                let inHalf1 = srcH * 0.38
                let inHalf2 = hubH * 0.36
                let inTop1 = h * 0.5 - inHalf1
                let inBot1 = h * 0.5 + inHalf1
                let inTop2 = h * 0.5 - inHalf2
                let inBot2 = h * 0.5 + inHalf2
                let inStartX = srcX + srcW
                let inEndX = hubX

                Path { p in
                    let midX = (inStartX + inEndX) * 0.5
                    p.move(to: CGPoint(x: inStartX, y: inTop1))
                    p.addCurve(
                        to: CGPoint(x: inEndX, y: inTop2),
                        control1: CGPoint(x: midX, y: inTop1),
                        control2: CGPoint(x: midX, y: inTop2)
                    )
                    p.addLine(to: CGPoint(x: inEndX, y: inBot2))
                    p.addCurve(
                        to: CGPoint(x: inStartX, y: inBot1),
                        control1: CGPoint(x: midX, y: inBot2),
                        control2: CGPoint(x: midX, y: inBot1)
                    )
                    p.closeSubpath()
                }
                .fill(
                    LinearGradient(
                        colors: [sourceColor.opacity(0.17), sourceColor.opacity(0.09)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )

                Path { p in
                    let midX = (inStartX + inEndX) * 0.5
                    p.move(to: CGPoint(x: inStartX, y: inTop1))
                    p.addCurve(to: CGPoint(x: inEndX, y: inTop2), control1: CGPoint(x: midX, y: inTop1), control2: CGPoint(x: midX, y: inTop2))
                    p.move(to: CGPoint(x: inStartX, y: inBot1))
                    p.addCurve(to: CGPoint(x: inEndX, y: inBot2), control1: CGPoint(x: midX, y: inBot1), control2: CGPoint(x: midX, y: inBot2))
                }
                .stroke(sourceColor.opacity(0.35), lineWidth: 1.0)

                VStack(spacing: 2 * s) {
                    Text(String(format: "%.1f W", totalSupplyWatts))
                        .font(.system(size: 14 * s, weight: .bold).monospacedDigit())
                        .foregroundStyle(WinPerfPalette.textPrimary)
                    Text("\(sourceLabel) →")
                        .font(.system(size: 10.5 * s, weight: .semibold))
                        .foregroundStyle(sourceColor)
                }
                .position(x: (inStartX + inEndX) * 0.5, y: h * 0.5)

                // 2. Center Hub -> Right Destination Sankey Ribbons & Nodes
                let outStartX = hubX + hubW
                let outEndX = dstX

                ForEach(Array(branches.enumerated()), id: \.element.id) { idx, branch in
                    let yOffsetBefore = (0..<idx).map { startHeights[$0] + hubGap }.reduce(0, +)
                    let sTop = (h - actualSpan) * 0.5 + yOffsetBefore
                    let sH = startHeights[idx]
                    let sBot = sTop + sH
                    let sMid = sTop + sH * 0.5

                    let dMid = n > 1 ? (marginPad + CGFloat(idx) * stepY) : h * 0.5
                    let dH = min(34.0, max(10.0, sH * 1.05))
                    let dTop = dMid - dH * 0.5
                    let dBot = dMid + dH * 0.5
                    let ctrlX = outStartX + (outEndX - outStartX) * 0.50

                    // Ribbon Fill
                    Path { p in
                        p.move(to: CGPoint(x: outStartX, y: sTop))
                        p.addCurve(
                            to: CGPoint(x: outEndX, y: dTop),
                            control1: CGPoint(x: ctrlX, y: sTop),
                            control2: CGPoint(x: ctrlX, y: dTop)
                        )
                        p.addLine(to: CGPoint(x: outEndX, y: dBot))
                        p.addCurve(
                            to: CGPoint(x: outStartX, y: sBot),
                            control1: CGPoint(x: ctrlX, y: dBot),
                            control2: CGPoint(x: ctrlX, y: sBot)
                        )
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [branch.color.opacity(0.18), branch.color.opacity(0.10)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                    // Ribbon Top/Bottom Hairlines
                    Path { p in
                        p.move(to: CGPoint(x: outStartX, y: sTop))
                        p.addCurve(to: CGPoint(x: outEndX, y: dTop), control1: CGPoint(x: ctrlX, y: sTop), control2: CGPoint(x: ctrlX, y: dTop))
                        p.move(to: CGPoint(x: outStartX, y: sBot))
                        p.addCurve(to: CGPoint(x: outEndX, y: dBot), control1: CGPoint(x: ctrlX, y: sBot), control2: CGPoint(x: ctrlX, y: dBot))
                    }
                    .stroke(branch.color.opacity(0.38), lineWidth: 0.9)

                    // Branch Wattage + Tag Label
                    let labelX = outStartX + (outEndX - outStartX) * 0.52
                    let labelY = (sMid + dMid) * 0.5
                    VStack(spacing: 0.5 * s) {
                        Text(branch.watts < 10 ? String(format: "%.2f W", branch.watts) : String(format: "%.1f W", branch.watts))
                            .font(.system(size: 12.5 * s, weight: .bold).monospacedDigit())
                            .foregroundStyle(WinPerfPalette.textPrimary)
                        Text(branch.label)
                            .font(.system(size: 10 * s, weight: .medium))
                            .foregroundStyle(branch.color)
                    }
                    .padding(.horizontal, 5 * s)
                    .padding(.vertical, 1 * s)
                    .background(Color(red: 0.973, green: 0.978, blue: 0.986).opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                    .position(x: labelX, y: labelY)

                    // Right Icon Tile
                    ZStack {
                        RoundedRectangle(cornerRadius: 11 * s, style: .continuous)
                            .fill(branch.color.opacity(0.11))
                        RoundedRectangle(cornerRadius: 11 * s, style: .continuous)
                            .strokeBorder(branch.color.opacity(0.34), lineWidth: 1)
                        PowerNodeGlyph(name: branch.iconName, size: 16 * s, color: branch.color)
                    }
                    .frame(width: dstW, height: dstH)
                    .position(x: dstX + dstW * 0.5, y: dMid)
                }

                // 3. Left Source Pill Node
                ZStack {
                    RoundedRectangle(cornerRadius: 15 * s, style: .continuous)
                        .fill(sourceColor.opacity(0.13))
                    RoundedRectangle(cornerRadius: 15 * s, style: .continuous)
                        .strokeBorder(sourceColor.opacity(0.40), lineWidth: 1)
                    Image(systemName: isPluggedIn ? "powerplug.fill" : "battery.75percent")
                        .font(.system(size: 18 * s, weight: .semibold))
                        .foregroundStyle(sourceColor)
                }
                .frame(width: srcW, height: srcH)
                .position(x: srcX + srcW * 0.5, y: srcY + srcH * 0.5)

                // 4. Center MacBook Hub Node
                ZStack {
                    RoundedRectangle(cornerRadius: 15 * s, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: Color.black.opacity(0.04), radius: 3, y: 1)
                    RoundedRectangle(cornerRadius: 15 * s, style: .continuous)
                        .strokeBorder(Color(red: 0.78, green: 0.82, blue: 0.87), lineWidth: 1)
                    VStack(spacing: 4 * s) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: 18 * s, weight: .regular))
                            .foregroundStyle(WinPerfPalette.textPrimary)
                        Text(String(format: "%.1f", totalSupplyWatts))
                            .font(.system(size: 13 * s, weight: .bold).monospacedDigit())
                            .foregroundStyle(WinPerfPalette.textPrimary)
                        Text("供电 W")
                            .font(.system(size: 9.5 * s))
                            .foregroundStyle(WinPerfPalette.textSecondary)
                    }
                }
                .frame(width: hubW, height: hubH)
                .position(x: hubX + hubW * 0.5, y: hubY + hubH * 0.5)
            }
        }
    }
}

/// Renders SF Symbols safely, plus a custom crisp vector vertical USB-C cable plug icon when name == "usbc.plug".
struct PowerNodeGlyph: View {
    let name: String
    let size: CGFloat
    let color: Color

    var body: some View {
        if name == "usbc.plug" {
            Canvas { ctx, sz in
                let cx = sz.width * 0.5
                // Top metal USB-C tongue
                let tipW = sz.width * 0.28
                let tipH = sz.height * 0.20
                let tipRect = CGRect(x: cx - tipW * 0.5, y: sz.height * 0.10, width: tipW, height: tipH)
                ctx.stroke(
                    Path(roundedRect: tipRect, cornerRadius: 1.2),
                    with: .color(color),
                    lineWidth: 1.5
                )

                // Middle plug housing (filled rounded rect)
                let bodyW = sz.width * 0.46
                let bodyH = sz.height * 0.40
                let bodyRect = CGRect(x: cx - bodyW * 0.5, y: tipRect.maxY, width: bodyW, height: bodyH)
                ctx.fill(
                    Path(roundedRect: bodyRect, cornerRadius: 2.6),
                    with: .color(color)
                )

                // Bottom cable tail
                var cord = Path()
                cord.move(to: CGPoint(x: cx, y: bodyRect.maxY))
                cord.addLine(to: CGPoint(x: cx, y: sz.height * 0.92))
                ctx.stroke(cord, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
            .frame(width: size + 4, height: size + 4)
        } else {
            Image(systemName: name)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(color)
        }
    }
}

struct PowerBreakdownListRow: View {
    @Environment(\.uiScale) private var s
    let iconName: String
    let color: Color
    let title: String
    let subtitle: String
    let watts: Double

    var body: some View {
        HStack(spacing: 11 * s) {
            ZStack {
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .fill(color.opacity(0.11))
                RoundedRectangle(cornerRadius: 8 * s, style: .continuous)
                    .strokeBorder(color.opacity(0.28), lineWidth: 1)
                PowerNodeGlyph(name: iconName, size: 14 * s, color: color)
            }
            .frame(width: 32 * s, height: 32 * s)

            VStack(alignment: .leading, spacing: 2 * s) {
                Text(title)
                    .font(.system(size: 12.5 * s, weight: .semibold))
                    .foregroundStyle(WinPerfPalette.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10.5 * s).monospacedDigit())
                    .foregroundStyle(WinPerfPalette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(alignment: .firstTextBaseline, spacing: 3 * s) {
                Text(watts < 10 ? String(format: "%.2f", watts) : String(format: "%.1f", watts))
                    .font(.system(size: 16 * s, weight: .semibold).monospacedDigit())
                    .foregroundStyle(WinPerfPalette.textPrimary)
                Text("W")
                    .font(.system(size: 11 * s, weight: .medium))
                    .foregroundStyle(WinPerfPalette.textSecondary)
            }
        }
        .padding(.horizontal, 12 * s)
        .padding(.vertical, 7.5 * s)
    }
}

/// Subtle bottom-right diagonal resize grip indicator.
struct WindowResizeGrip: View {
    var body: some View {
        Canvas { ctx, sz in
            var p = Path()
            let offsets: [CGFloat] = [3, 7, 11]
            for off in offsets {
                p.move(to: CGPoint(x: sz.width - off, y: sz.height - 2))
                p.addLine(to: CGPoint(x: sz.width - 2, y: sz.height - off))
            }
            ctx.stroke(p, with: .color(Color.black.opacity(0.22)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
        }
        .frame(width: 14, height: 14)
        .allowsHitTesting(false)
    }
}
