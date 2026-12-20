import SwiftUI

/// CPU 实时功率与动态曲线卡片（纯 SwiftUI Canvas 实现，零第三方依赖，支持 PLD 整机/USB 分路融合展示、悬停读数与 30 分钟窗口）
struct PowerCurveView: View {
    @ObservedObject var store: TelemetryStore
    @State private var hoverRatio: CGFloat? = nil

    private var accentColor: Color {
        Self.powerColor(for: store.cpuPower.totalWatts)
    }

    private var hasAnySystemOverlayData: Bool {
        store.powerHistory.contains { $0.batterySystemWatts != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow
            if let pld = store.cpuPower.displayPld {
                pldSummaryStrip(pld: pld)
            }
            chartToolbar
            curveCanvas
            clusterBreakdownRow
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 顶部实时功率数值与均值/峰值统计

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Label("CPU 实时功率", systemImage: "bolt.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    sourceBadge
                }

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%.1f", store.cpuPower.totalWatts))
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(accentColor)
                        .contentTransition(.numericText())
                    Text("W")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)

                    if let sysW = store.cpuPower.batterySystemWatts {
                        Text(String(format: "· 整机 %.1fW", sysW))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.teal)
                            .padding(.leading, 3)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                statPill(label: "均值", value: String(format: "%.1fW", store.powerStats.averageWatts), tint: .secondary)
                statPill(label: "峰值", value: String(format: "%.1fW", store.powerStats.peakWatts), tint: Self.powerColor(for: store.powerStats.peakWatts))
            }
        }
    }

    /// Yoga PLD 硬件分路精简融合条（仅当存在有效 PLD 时出现，旧内核自动隐藏）
    private func pldSummaryStrip(pld: PLDSample) -> some View {
        let nonCpuW: Double? = pld.cpuTotalW.map { max(0, pld.systemW - $0) }
        let usbInText = formatMwCompact(pld.usbIn)
        let usbOutText = formatMwCompact(pld.usbOut)

        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.teal)
                    .frame(width: 5, height: 5)
                Text("PLD 整机")
                    .foregroundStyle(.secondary)
                Text(String(format: "%.2fW", pld.systemW))
                    .foregroundStyle(.teal)
                    .fontWeight(.semibold)
            }

            if let nonCpuW {
                Text("·")
                    .foregroundStyle(.tertiary)
                HStack(spacing: 3) {
                    Text("非CPU")
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.2fW", nonCpuW))
                        .foregroundStyle(.primary)
                }
            }

            Spacer(minLength: 4)

            if pld.usbIn > 50 || pld.usbOut > 50 {
                Text("USB \(usbInText)/\(usbOutText)")
                    .foregroundStyle(.secondary)
            }

            Text(pld.window)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(.teal)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(Color.teal.opacity(0.14)))
        }
        .font(.system(size: 10, weight: .medium))
        .monospacedDigit()
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.teal.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.teal.opacity(0.18), lineWidth: 0.75)
        )
        .help("来自 Yoga 硬件 PLD 功耗传感器（debug.x1e_power）：整机 SYS、整机减三簇 CPU 余量及 USB 输入/输出，GPU 分路功耗暂未校准")
    }

    private var sourceBadge: some View {
        let tint: Color
        switch store.cpuPower.source {
        case .hardwarePld, .hardwareSysctl: tint = .green
        case .x1ePhysicsModel: tint = .blue
        case .demoSimulated: tint = .orange
        }
        let tip: String
        switch store.cpuPower.source {
        case .hardwarePld:
            tip = store.cpuPower.pldHeld
                ? "来自 Yoga PLD 硬件三簇分路实测（当前为 2 秒防锯齿保持帧）"
                : "来自 Yoga PLD 硬件三簇分路实测读数（debug.x1e_power）"
        case .hardwareSysctl:
            tip = "来自 X1E 内核硬件 CPU 功率接口实测读数（debug.x1e_cpu_power_mw）"
        case .x1ePhysicsModel:
            tip = store.cpuPower.batteryClamped
                ? "基于 X1E-78-100 频点/12核忙率/温度物理模型估算（已按整机功耗校验）"
                : "基于 X1E-78-100 13档 OPP 频点、12核真实忙率与 SoC 温度漏电模型实时估算"
        case .demoSimulated:
            tip = "当前为演示模拟波形与模拟 PLD 分路（--demo / X1E_DEMO_MODE=1）"
        }
        return Text(store.cpuPower.source.shortBadge)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
            .help(tip)
    }

    private func statPill(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: - 时间窗切换与整机参考线开关

    private var chartToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(PowerHistoryWindow.allCases) { window in
                    let isSelected = (store.selectedWindow == window)
                    Button {
                        store.selectWindow(window)
                    } label: {
                        Text(window.shortTitle)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.primary.opacity(0.12) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.primary.opacity(0.05)))

            Spacer()

            Button {
                store.showBatterySystemOverlay.toggle()
            } label: {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(store.showBatterySystemOverlay && hasAnySystemOverlayData ? Color.teal : Color.secondary.opacity(0.45))
                        .frame(width: 10, height: 2)
                    Text("整机对比")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(store.showBatterySystemOverlay && hasAnySystemOverlayData ? Color.teal : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill((store.showBatterySystemOverlay && hasAnySystemOverlayData ? Color.teal : Color.primary).opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .help("叠加整机功耗参考虚线（优先 PLD SYS 实测，旧内核离电时自动回退电池实测放电功率）")
        }
    }

    // MARK: - Canvas 平滑功率曲线画布

    private var curveCanvas: some View {
        let samples = store.powerHistory
        let yMax = computeYAxisMax(samples: samples)
        let hoveredSample = sampleAtHover(samples: samples)

        return GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let padTop: CGFloat = 10
                    let padBottom: CGFloat = 16
                    let padLeft: CGFloat = 4
                    let padRight: CGFloat = 34
                    let plotW = max(10, size.width - padLeft - padRight)
                    let plotH = max(10, size.height - padTop - padBottom)
                    let plotRect = CGRect(x: padLeft, y: padTop, width: plotW, height: plotH)

                    // 1. 背景水平虚线参考网格与右侧纵轴刻度
                    let gridLevels: [Double] = [0.0, yMax * 0.5, yMax]
                    for level in gridLevels {
                        let normY = CGFloat(level / max(1.0, yMax))
                        let y = plotRect.maxY - normY * plotRect.height
                        var gridPath = Path()
                        gridPath.move(to: CGPoint(x: plotRect.minX, y: y))
                        gridPath.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                        context.stroke(
                            gridPath,
                            with: .color(Color.primary.opacity(level == 0 ? 0.14 : 0.08)),
                            style: StrokeStyle(lineWidth: 0.75, dash: level == 0 ? [] : [3, 3])
                        )

                        let labelText = level == 0 ? "0W" : String(format: "%.0fW", level)
                        context.draw(
                            Text(labelText)
                                .font(.system(size: 9, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary),
                            at: CGPoint(x: plotRect.maxX + 16, y: y),
                            anchor: .center
                        )
                    }

                    guard !samples.isEmpty else { return }

                    let capacity = max(2, store.selectedWindow.rawValue)
                    let count = samples.count
                    let stepX = plotRect.width / CGFloat(capacity - 1)
                    let startIndex = capacity - count

                    func pointFor(index: Int, watts: Double) -> CGPoint {
                        let x = plotRect.minX + CGFloat(startIndex + index) * stepX
                        let clampedW = min(yMax, max(0, watts))
                        let y = plotRect.maxY - CGFloat(clampedW / max(1.0, yMax)) * plotRect.height
                        return CGPoint(x: x, y: y)
                    }

                    // 2. 可选：整机实测功耗虚线（优先 PLD SYS，否则离电电池放电功率）
                    if store.showBatterySystemOverlay {
                        var segPoints: [CGPoint] = []
                        for (idx, s) in samples.enumerated() {
                            if let bw = s.batterySystemWatts {
                                segPoints.append(pointFor(index: idx, watts: bw))
                            } else if segPoints.count >= 2 {
                                let overlayPath = Self.smoothLinePath(points: segPoints)
                                context.stroke(
                                    overlayPath,
                                    with: .color(Color.teal.opacity(0.65)),
                                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [4, 3])
                                )
                                segPoints.removeAll()
                            } else {
                                segPoints.removeAll()
                            }
                        }
                        if segPoints.count >= 2 {
                            let overlayPath = Self.smoothLinePath(points: segPoints)
                            context.stroke(
                                overlayPath,
                                with: .color(Color.teal.opacity(0.65)),
                                style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [4, 3])
                            )
                        }
                    }

                    // 3. CPU 实时功率主曲线与渐变面积填充
                    let cpuPoints = samples.enumerated().map { idx, s in
                        pointFor(index: idx, watts: s.cpuWatts)
                    }
                    let linePath = Self.smoothLinePath(points: cpuPoints)

                    if let firstPt = cpuPoints.first, let lastPt = cpuPoints.last {
                        var fillPath = linePath
                        fillPath.addLine(to: CGPoint(x: lastPt.x, y: plotRect.maxY))
                        fillPath.addLine(to: CGPoint(x: firstPt.x, y: plotRect.maxY))
                        fillPath.closeSubpath()

                        let areaGradient = Gradient(colors: [
                            accentColor.opacity(0.32),
                            accentColor.opacity(0.08),
                            accentColor.opacity(0.01)
                        ])
                        context.fill(
                            fillPath,
                            with: .linearGradient(
                                areaGradient,
                                startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                                endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                            )
                        )
                    }

                    context.stroke(
                        linePath,
                        with: .color(accentColor),
                        style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                    )

                    // 4. 末尾实时脉冲光点
                    if let lastPt = cpuPoints.last {
                        let haloRect = CGRect(x: lastPt.x - 5.5, y: lastPt.y - 5.5, width: 11, height: 11)
                        context.fill(Path(ellipseIn: haloRect), with: .color(accentColor.opacity(0.25)))
                        let dotRect = CGRect(x: lastPt.x - 3, y: lastPt.y - 3, width: 6, height: 6)
                        context.fill(Path(ellipseIn: dotRect), with: .color(accentColor))
                        context.stroke(Path(ellipseIn: dotRect), with: .color(Color.white.opacity(0.9)), lineWidth: 1)
                    }

                    // 5. 鼠标悬停垂直准星与高亮点
                    if let hovered = hoveredSample {
                        let pt = pointFor(index: hovered.index, watts: hovered.sample.cpuWatts)
                        var vLine = Path()
                        vLine.move(to: CGPoint(x: pt.x, y: plotRect.minY))
                        vLine.addLine(to: CGPoint(x: pt.x, y: plotRect.maxY))
                        context.stroke(
                            vLine,
                            with: .color(Color.primary.opacity(0.35)),
                            style: StrokeStyle(lineWidth: 1, dash: [2, 2])
                        )
                        let markerRect = CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7)
                        context.fill(Path(ellipseIn: markerRect), with: .color(accentColor))
                        context.stroke(Path(ellipseIn: markerRect), with: .color(.white), lineWidth: 1.5)
                    }

                    // 6. 底部时间轴起点/终点标注
                    let leftAxisLabel = "-" + store.selectedWindow.shortTitle
                    context.draw(
                        Text(leftAxisLabel)
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(.tertiary),
                        at: CGPoint(x: plotRect.minX + 14, y: size.height - 6),
                        anchor: .center
                    )
                    context.draw(
                        Text("实时")
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(.tertiary),
                        at: CGPoint(x: plotRect.maxX - 10, y: size.height - 6),
                        anchor: .center
                    )
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let plotW = max(1, geo.size.width - 38)
                        let norm = (location.x - 4) / plotW
                        hoverRatio = min(1, max(0, norm))
                    case .ended:
                        hoverRatio = nil
                    }
                }

                if let hovered = hoveredSample {
                    hoverBadge(sample: hovered.sample, secondsAgo: samples.count - 1 - hovered.index)
                        .padding(.leading, 6)
                        .padding(.top, 4)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: 112)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private func hoverBadge(sample: PowerHistorySample, secondsAgo: Int) -> some View {
        let timeLabel = secondsAgo == 0 ? "此刻" : "-\(secondsAgo)s"
        let sysPart = sample.batterySystemWatts.map { String(format: " · 整机 %.1fW", $0) } ?? ""
        let text = "\(timeLabel)  CPU \(String(format: "%.1fW", sample.cpuWatts))\(sysPart) · \(String(format: "%.0f°C", sample.socTempC)) · \(String(format: "%.0f%%", sample.avgBusyPct))"
        return Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
            )
    }

    // MARK: - 底部三簇频点/负载/功率分解 + GPU 摘要

    private var clusterBreakdownRow: some View {
        let t = store.thermal
        let snap = store.cpuSnapshot
        let fallbackMhz = max(710, t.cpufreqKhz / 1000)
        let mhzList = [
            t.c0Mhz > 0 ? t.c0Mhz : fallbackMhz,
            t.c1Mhz > 0 ? t.c1Mhz : fallbackMhz,
            t.c2Mhz > 0 ? t.c2Mhz : fallbackMhz
        ]
        let utilList: [Int] = [
            (t.cpufreqGov == 0 && snap.valid) ? snap.clusterUtilPct[0] : max(t.c0UtilPct, snap.valid ? snap.clusterUtilPct[0] : 0),
            (t.cpufreqGov == 0 && snap.valid) ? snap.clusterUtilPct[1] : max(t.c1UtilPct, snap.valid ? snap.clusterUtilPct[1] : 0),
            (t.cpufreqGov == 0 && snap.valid) ? snap.clusterUtilPct[2] : max(t.c2UtilPct, snap.valid ? snap.clusterUtilPct[2] : 0)
        ]

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { idx in
                    let watts = idx < store.cpuPower.clusterWatts.count ? store.cpuPower.clusterWatts[idx] : 0
                    clusterCell(
                        name: "C\(idx)",
                        ghz: Double(mhzList[idx]) / 1000.0,
                        utilPct: min(100, max(0, utilList[idx])),
                        watts: watts
                    )
                }
            }

            HStack(spacing: 8) {
                let loadDesc = snap.valid
                    ? String(format: "CPU 整机 %.0f%% · 峰值核 %.0f%% · gov=%d", snap.avgBusyPct, snap.peakCorePct, t.cpufreqGov)
                    : "CPU 负载采样中… · gov=\(t.cpufreqGov)"
                Text(loadDesc)
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Spacer()

                let slumberLabel = t.gpuSlumbering ? "休眠" : (t.gpuSlumberMode > 0 ? "自动休眠" : "常亮")
                Text("GPU \(t.gpuCurMhz) MHz · \(slumberLabel)")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func clusterCell(name: String, ghz: Double, utilPct: Int, watts: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name)
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.2fW", watts))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Self.powerColor(for: watts * 3.0))
                        .frame(width: max(2, geo.size.width * CGFloat(utilPct) / 100.0))
                }
            }
            .frame(height: 3.5)

            HStack {
                Text(String(format: "%.2fG", ghz))
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(utilPct)%")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    // MARK: - 曲线平滑与量程辅助算法

    private func computeYAxisMax(samples: [PowerHistorySample]) -> Double {
        var peak = max(store.cpuPower.totalWatts, 6.0)
        for s in samples {
            if s.cpuWatts > peak { peak = s.cpuWatts }
            if store.showBatterySystemOverlay, let bw = s.batterySystemWatts, bw > peak {
                peak = bw
            }
        }
        let target = peak * 1.18
        let niceSteps: [Double] = [8, 12, 16, 20, 25, 30, 40, 50, 65]
        for step in niceSteps where target <= step {
            return step
        }
        return ceil(target / 10.0) * 10.0
    }

    private func sampleAtHover(samples: [PowerHistorySample]) -> (index: Int, sample: PowerHistorySample)? {
        guard let ratio = hoverRatio, !samples.isEmpty else { return nil }
        let capacity = max(2, store.selectedWindow.rawValue)
        let startIndex = capacity - samples.count
        let slot = Int((ratio * CGFloat(capacity - 1)).rounded())
        let idx = slot - startIndex
        guard idx >= 0 && idx < samples.count else { return nil }
        return (idx, samples[idx])
    }

    private func formatMwCompact(_ mw: Int) -> String {
        guard mw >= 0 else { return "—" }
        return String(format: "%.1fW", Double(mw) / 1000.0)
    }

    /// 根据实时功率区间动态映射柔和语义色：绿(≤6W) → 蓝(6~14W) → 橙(14~24W) → 红(>24W)
    static func powerColor(for watts: Double) -> Color {
        switch watts {
        case ..<6.0:
            return Color(red: 0.16, green: 0.78, blue: 0.48)
        case ..<14.0:
            return Color(red: 0.22, green: 0.58, blue: 0.98)
        case ..<24.0:
            return Color(red: 0.96, green: 0.58, blue: 0.16)
        default:
            return Color(red: 0.95, green: 0.28, blue: 0.28)
        }
    }

    /// Catmull-Rom 转三次贝塞尔平滑路径，兼顾尖峰真实度与顺滑观感
    static func smoothLinePath(points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            return path
        }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[i]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = (i + 2 < points.count) ? points[i + 2] : points[i + 1]

            let cp1 = CGPoint(
                x: p1.x + (p2.x - p0.x) / 6.0,
                y: p1.y + (p2.y - p0.y) / 6.0
            )
            let cp2 = CGPoint(
                x: p2.x - (p3.x - p1.x) / 6.0,
                y: p2.y - (p3.y - p1.y) / 6.0
            )
            path.addCurve(to: p2, control1: cp1, control2: cp2)
        }
        return path
    }
}
