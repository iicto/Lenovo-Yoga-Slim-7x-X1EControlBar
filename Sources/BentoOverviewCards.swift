import SwiftUI

// MARK: - 系统概览 Bento 双列卡片集（融合 ErhaiStatus 视觉密度与非透明深空暗黑防闪烁风格）

struct BentoOverviewSection: View {
    @ObservedObject var store: TelemetryStore

    private let rxBlue = Color(red: 0.243, green: 0.667, blue: 1.000)   // #3EAAFF
    private let txPurple = Color(red: 0.922, green: 0.533, blue: 1.000) // #EB88FF
    private let cardFill = Color.white.opacity(0.048)
    private let cardStroke = Color.white.opacity(0.085)

    var body: some View {
        let modules = store.preferences.panelModules
        VStack(spacing: 10) {
            if modules.showCpuAndMemory {
                HStack(alignment: .top, spacing: 8) {
                    cpuBentoCard
                    memoryBentoCard
                }
            }

            if modules.showNetwork {
                networkBentoCard
            }

            if modules.showHardwareOverview {
                hardwareOverviewCard
            }

            if modules.showQuickControls && !store.quickControls.isEmpty {
                quickControlsCard
            }

            if modules.showBootSwitch && store.bootSwitch.isAvailable {
                bootSwitchCard
            }

            overviewExpandFooterStrip
        }
    }

    // MARK: - 1. 左卡：处理器 Bento 卡片（大号百分比 + 30 点迷你折线图 + 渐进式展开三簇/负载）

    private var cpuBentoCard: some View {
        let cpu = store.systemOverview.cpu
        let t = store.thermal
        let pctText = cpu.valid ? "\(Int(cpu.totalPercent.rounded()))%" : "--%"
        let fanShort = t.ecFanRpm >= 0 ? "\(t.ecFanRpm) RPM" : "--"
        let tempShort = t.tsensValid ? String(format: "%.1f°C", t.maxTempC) : "--"

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(rxBlue)
                    Text("处理器")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(pctText)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            MiniSparklineView(
                series: [
                    SparklineSeries(values: cpu.history, color: rxBlue, fillArea: true)
                ],
                fixedMaxY: 100.0
            )
            .frame(height: 30)

            VStack(spacing: 3.5) {
                if store.isOverviewDetailsExpanded {
                    if cpu.loadValid {
                        kvRow("负载", String(format: "%.2f / %.2f / %.2f", cpu.loadAvg1, cpu.loadAvg5, cpu.loadAvg15))
                    }
                    if cpu.valid {
                        kvRow("占比", String(format: "用户 %.0f%% · 系统 %.0f%%", cpu.userPercent, cpu.systemPercent))
                    }
                }
                kvRow(
                    "三簇",
                    String(format: "%.2f / %.2f / %.2fG", Double(t.c0Mhz) / 1000.0, Double(t.c1Mhz) / 1000.0, Double(t.c2Mhz) / 1000.0)
                )
                kvRow("硅温", "\(tempShort) · \(fanShort)")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 2. 右卡：内存 Bento 卡片（三色分段条 + 压力状态灯 + 渐进式展开明细）

    private var memoryBentoCard: some View {
        let mem = store.systemOverview.memory
        let pctText = mem.valid ? "\(Int(mem.usedPercent.rounded()))%" : "--%"
        let pressureColor: Color = {
            switch mem.pressure {
            case .normal: return .green
            case .warning: return .orange
            case .critical: return .red
            case .unknown: return .secondary
            }
        }()

        let totalBytes = max(1.0, Double(mem.totalBytes))
        let appRatio = CGFloat(Double(mem.appBytes) / totalBytes)
        let wiredRatio = CGFloat(Double(mem.wiredBytes) / totalBytes)
        let compRatio = CGFloat(Double(mem.compressedBytes) / totalBytes)
        let usedBytesText = SystemMetricsFormatter.formatBytes(mem.usedBytes)
        let totalBytesText = SystemMetricsFormatter.formatBytes(mem.totalBytes)
        let usedTotalLabel = "\(usedBytesText) / \(totalBytesText)"

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: 4) {
                    Image(systemName: "memorychip")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("内存")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(pctText)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }

            // 三色分段水平条：应用蓝 / 联动橙 / 压缩紫
            GeometryReader { geo in
                let barW: CGFloat = geo.size.width
                let appW: CGFloat = max(0.0, barW * appRatio)
                let wiredW: CGFloat = max(0.0, barW * wiredRatio)
                let compW: CGFloat = max(0.0, barW * compRatio)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    HStack(spacing: 1) {
                        Rectangle().fill(rxBlue).frame(width: appW)
                        Rectangle().fill(Color.orange).frame(width: wiredW)
                        Rectangle().fill(txPurple).frame(width: compW)
                    }
                    .clipShape(Capsule())
                }
            }
            .frame(height: 8)
            .padding(.vertical, 11)

            HStack {
                Text(usedTotalLabel)
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                Spacer(minLength: 2)
                HStack(spacing: 3) {
                    Circle().fill(pressureColor).frame(width: 5.5, height: 5.5)
                    Text(mem.pressure.label)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(pressureColor)
                }
            }

            if store.isOverviewDetailsExpanded && mem.valid {
                VStack(spacing: 3) {
                    kvRow("应用内存", SystemMetricsFormatter.formatBytes(mem.appBytes))
                    kvRow("联动内存", SystemMetricsFormatter.formatBytes(mem.wiredBytes))
                    kvRow("压缩内存", SystemMetricsFormatter.formatBytes(mem.compressedBytes))
                    kvRow("交换空间", mem.swapValid ? SystemMetricsFormatter.formatBytes(mem.swapUsedBytes) : "--")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 3. 实时网络 Bento 卡片（双线 30 点迷你折线图 + IPv4 与报文明细）

    private var networkBentoCard: some View {
        let n = store.network
        let rxParts = NetworkSpeedFormatter.splitDetailedRate(n.rxBytesPerSec)
        let txParts = NetworkSpeedFormatter.splitDetailedRate(n.txBytesPerSec)
        let linkTitle = n.isConnected ? "\(n.primaryKind.rawValue) · \(n.activeInterface)" : "网络未连接"
        let linkColor: Color = n.isConnected ? rxBlue : .secondary
        let totalRxStr = NetworkSpeedFormatter.totalBytes(n.totalRxBytes)
        let totalTxStr = NetworkSpeedFormatter.totalBytes(n.totalTxBytes)
        let totalLabel = "累计 ↓ \(totalRxStr) · ↑ \(totalTxStr)"
        let ipLabel: String = {
            if !n.primaryIPv4.isEmpty { return "\(n.activeInterface) · \(n.primaryIPv4)" }
            return n.activeInterface.isEmpty ? "无地址" : n.activeInterface
        }()
        let rxPktStr = SystemMetricsFormatter.formatPacketCount(n.totalRxPackets)
        let txPktStr = SystemMetricsFormatter.formatPacketCount(n.totalTxPackets)
        let pktText = "收 \(rxPktStr) · 发 \(txPktStr) · 错 \(n.totalErrors)"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: n.primaryKind.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(linkColor)
                Text(linkTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(totalLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("↓")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(rxBlue)
                        Text(rxParts.value)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(rxBlue)
                        Text(rxParts.unit)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(rxBlue.opacity(0.8))
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("↑")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(txPurple)
                        Text(txParts.value)
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(txPurple)
                        Text(txParts.unit)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(txPurple.opacity(0.8))
                    }
                }
                .frame(width: 116, alignment: .leading)

                MiniSparklineView(
                    series: [
                        SparklineSeries(values: n.rxHistory, color: rxBlue, fillArea: true),
                        SparklineSeries(values: n.txHistory, color: txPurple, fillArea: false)
                    ],
                    fixedMaxY: nil
                )
                .frame(height: 36)
            }

            if store.isOverviewDetailsExpanded {
                Divider().opacity(0.25)
                VStack(spacing: 3.5) {
                    kvRow("接口与 IP", ipLabel, monoValue: true)
                    kvRow("网络报文", pktText, monoValue: true)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 4. 硬件与系统总览 Bento 卡片（融合 Wave 1 VPU33 / GPU Slumber / 显示 / 存储 / 运行时间）

    private var hardwareOverviewCard: some View {
        let sys = store.systemOverview
        let t = store.thermal
        let thermalOk = (t.kernelThermalState == 0 && sys.thermalStateRaw == 0)
        let thermalBadge = "热压 \(t.kernelThermalState) · \(SystemMetricsFormatter.thermalStateLabel(sys.thermalStateRaw))"

        let gpuStateText: String = {
            var parts = [sys.gpuModelName.isEmpty ? "Adreno X1-85" : sys.gpuModelName]
            if t.gpuCurMhz > 0 { parts.append("\(t.gpuCurMhz) MHz") }
            if t.tsensValid && t.gpuTempC > 0 { parts.append(String(format: "%.0f°C", t.gpuTempC)) }
            parts.append(t.gpuSlumbering ? "Slumber" : (t.gpuSlumberMode > 0 ? "就绪" : "常亮"))
            return parts.joined(separator: " · ")
        }()

        let storageText: String = {
            guard sys.storage.valid else { return "运行 \(SystemMetricsFormatter.formatUptime(sys.uptimeSeconds))" }
            let used = SystemMetricsFormatter.formatBytes(sys.storage.usedBytes, decimalUnit: true)
            let total = SystemMetricsFormatter.formatBytes(sys.storage.totalBytes, decimalUnit: true)
            return "\(used) / \(total) · 运行 \(SystemMetricsFormatter.formatUptime(sys.uptimeSeconds))"
        }()

        let kernelLine = sys.kernelRelease.isEmpty
            ? sys.osVersionSummary
            : "\(sys.osVersionSummary) · XNU \(sys.kernelRelease)"

        let thermalColor: Color = thermalOk ? .green : .orange

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("硬件与系统总览", systemImage: "laptopcomputer")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(thermalBadge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(thermalColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(thermalColor.opacity(0.14)))
            }

            VStack(spacing: 4) {
                kvRow("GPU", gpuStateText)
                kvRow("屏幕", sys.display.summaryText)
                if !t.vpuStatusSummary.isEmpty {
                    kvRow("视频硬解", t.vpuStatusSummary, valueColor: .green)
                }
                kvRow("存储与运行", storageText)
                if store.isOverviewDetailsExpanded {
                    kvRow("系统内核", kernelLine)
                    if !t.usbIrqModeSummary.isEmpty {
                        kvRow("USB 总线", t.usbIrqModeSummary)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    // MARK: - 5. Control Center 圆形快捷开关网格（支持逐项独立钉选到菜单栏）

    private var quickControlsCard: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("快捷控制中心", systemImage: "bolt.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.actionDelegate?.handleToggleCustomizeMode()
                } label: {
                    Text("支持独立钉选到顶栏")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.85))
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(store.quickControls) { item in
                    quickControlTile(item)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    private func quickControlTile(_ item: QuickControlSnapshot) -> some View {
        let isOn = (item.state == .on)
        let needsAuth = (item.state == .needsAuthorization)
        let accent = colorFromHex(item.accentHex)
        let circleFill: Color = isOn ? accent : Color.white.opacity(0.08)
        let circleStroke: Color = isOn ? accent.opacity(0.6) : Color.white.opacity(0.10)
        let iconTint: Color = isOn ? .white : Color.primary.opacity(0.75)
        let subtitleTint: Color = needsAuth ? .orange : (isOn ? accent : .secondary)
        let shadowTint: Color = isOn ? accent.opacity(0.32) : .clear

        return Button {
            store.actionDelegate?.handleToggleQuickControl(id: item.id)
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Circle()
                        .fill(circleFill)
                        .frame(width: 38, height: 38)
                        .overlay(
                            Circle()
                                .strokeBorder(circleStroke, lineWidth: 1)
                        )
                        .shadow(color: shadowTint, radius: 6, y: 1)
                        .overlay(
                            Image(systemName: isOn ? item.activeSymbol : item.symbol)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(iconTint)
                        )

                    if needsAuth {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.orange)
                            .background(Circle().fill(Color.black).frame(width: 10, height: 10))
                            .offset(x: 3, y: -2)
                    }
                }

                VStack(spacing: 1) {
                    Text(item.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(subtitleTint)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 6. 多系统重启切换卡片（纯应用层 UniXNU iSC Boot Mailbox）

    private var bootSwitchCard: some View {
        let state = store.bootSwitch
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("重启到其他系统", systemImage: "arrow.triangle.2.circlepath.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("iSC Mailbox · 纯应用层")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.85))
            }

            if let pending = state.pendingLabel, !pending.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text("已预约下次启动：\(pending)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button {
                        store.actionDelegate?.handleCancelPendingBootSwitch()
                    } label: {
                        Text("取消")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
            }

            HStack(spacing: 6) {
                ForEach(state.targets) { target in
                    bootTargetButton(target: target, isPending: state.pendingEntryId == target.id)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }

    private func bootTargetButton(target: BootSwitchTarget, isPending: Bool) -> some View {
        let fg: Color = isPending ? .orange : .primary
        let bg: Color = isPending ? Color.orange.opacity(0.15) : Color.white.opacity(0.055)
        let stroke: Color = isPending ? Color.orange.opacity(0.45) : Color.white.opacity(0.08)
        return Button {
            store.actionDelegate?.handleRequestBootSwitch(target)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: target.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(target.label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 7. 渐进式展开/收起条与无痕更新提示胶囊

    private var overviewExpandFooterStrip: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    store.actionDelegate?.handleToggleOverviewDetailsExpanded()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: store.isOverviewDetailsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(store.isOverviewDetailsExpanded ? "收起详细参数" : "展开全部参数")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)

            Spacer()

            updateBadgeButton
        }
    }

    private var updateBadgeInfo: (text: String, color: Color, hasUpdate: Bool) {
        switch store.updateStatus {
        case .updateAvailable(let latest, _, _):
            return ("发现新版 v\(latest)", rxBlue, true)
        case .checking:
            return ("正在检查更新…", .secondary, false)
        default:
            return ("v2.0.0 · 关于与致谢", .secondary, false)
        }
    }

    private var updateBadgeButton: some View {
        let info = updateBadgeInfo
        return Button {
            store.actionDelegate?.handleOpenAboutAndUpdates(triggerCheck: false)
        } label: {
            HStack(spacing: 4) {
                if info.hasUpdate {
                    Circle().fill(rxBlue).frame(width: 5.5, height: 5.5)
                }
                Text(info.text)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(info.color)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(Capsule().fill(Color.white.opacity(0.05)))
        }
        .buttonStyle(.plain)
        .help("查看版本更新、引入代码及开源致谢（ErhaiStatus BSD-2-Clause-Patent）")
    }

    // MARK: - 通用紧凑键值行与颜色解析

    private func kvRow(_ label: String, _ value: String, monoValue: Bool = false, valueColor: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(monoValue
                      ? .system(size: 9.5, weight: .semibold, design: .monospaced)
                      : .system(size: 9.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func colorFromHex(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return rxBlue }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - 零动画轻量级迷你双线/单线折线图（Canvas 原生绘制，省电无 GPU 闪烁）

struct SparklineSeries {
    let values: [Double]
    let color: Color
    let fillArea: Bool
}

struct MiniSparklineView: View {
    let series: [SparklineSeries]
    let fixedMaxY: Double?

    var body: some View {
        Canvas { ctx, size in
            let w: CGFloat = size.width
            let h: CGFloat = size.height
            guard w > 4.0, h > 4.0 else { return }

            var gridPath = Path()
            gridPath.move(to: CGPoint(x: 0.0, y: h * 0.5))
            gridPath.addLine(to: CGPoint(x: w, y: h * 0.5))
            gridPath.move(to: CGPoint(x: 0.0, y: h - 0.5))
            gridPath.addLine(to: CGPoint(x: w, y: h - 0.5))
            ctx.stroke(gridPath, with: .color(Color.white.opacity(0.06)), lineWidth: 0.75)

            var dynamicPeak: Double = 0.0
            for item in series {
                if let m = item.values.max(), m > dynamicPeak {
                    dynamicPeak = m
                }
            }
            let autoTop: Double = max(dynamicPeak * 1.15, 1024.0)
            let maxY: Double = max(fixedMaxY ?? autoTop, 1.0)
            let usableH: CGFloat = h - 4.0

            for item in series {
                let vals = item.values
                guard vals.count >= 2 else { continue }
                let stepX: CGFloat = w / CGFloat(vals.count - 1)
                var linePath = Path()
                var areaPath = Path()

                for idx in 0..<vals.count {
                    let x: CGFloat = CGFloat(idx) * stepX
                    let ratio: Double = vals[idx] / maxY
                    let clamped: Double = min(1.0, max(0.0, ratio))
                    let y: CGFloat = h - 2.0 - CGFloat(clamped) * usableH
                    let pt = CGPoint(x: x, y: y)
                    if idx == 0 {
                        linePath.move(to: pt)
                        areaPath.move(to: CGPoint(x: x, y: h))
                        areaPath.addLine(to: pt)
                    } else {
                        linePath.addLine(to: pt)
                        areaPath.addLine(to: pt)
                    }
                }
                areaPath.addLine(to: CGPoint(x: w, y: h))
                areaPath.closeSubpath()

                if item.fillArea {
                    let grad = Gradient(colors: [item.color.opacity(0.28), item.color.opacity(0.02)])
                    ctx.fill(
                        areaPath,
                        with: .linearGradient(grad, startPoint: CGPoint(x: 0.0, y: 0.0), endPoint: CGPoint(x: 0.0, y: h))
                    )
                }
                ctx.stroke(
                    linePath,
                    with: .color(item.color),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.18)))
    }
}
